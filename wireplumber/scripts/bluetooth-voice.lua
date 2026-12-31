-- Voice over Bluetooth when the sound does not go through the Bluetooth
-- socket but over a PCM interface from the ADSP to the Bluetooth chip.
--
-- SPDX-License-Identifier: MIT
--
-- With "bluez5.hw-offload-sco" WirePlumber creates a sink and a source for the
-- headset and opens the link when one of them runs. This script does the part
-- that depends on the device:
--   1. open the two sound devices of that interface and connect the headset,
--   2. set the sound card to 8 or 16 kHz, by the codec of the headset,
--   3. keep the link while one of the two still runs,
--   4. let programs play to the headset during the call.
-- The mixer of the sound card is set by the UCM files. The two devices are not
-- in there: with one that can never be unplugged PipeWire would take a profile
-- for good that needs a headset with a cable.

lutils = require ("linking-utils")
cutils = require ("common-utils")
log = Log.open_topic ("s-bluetooth-voice")

-- Microsoft Lumia 950 XL: MultiMedia4 and MultiMedia5
CARD_NAME = "cityman-speaker"
CARD_SINK = "alsa_output.bluetooth-voice"
CARD_SOURCE = "alsa_input.bluetooth-voice"
CARD_RATE_CONTROL = "AUX PCM SampleRate"
CARD_NODES = {
  { ["factory.name"] = "api.alsa.pcm.sink", ["node.name"] = CARD_SINK,
    ["media.class"] = "Audio/Sink/Internal", device = 3,
    ["api.alsa.bind-ctls"] = "[ \"" .. CARD_RATE_CONTROL .. "\" ]" },
  { ["factory.name"] = "api.alsa.pcm.source", ["node.name"] = CARD_SOURCE,
    ["media.class"] = "Audio/Source/Internal", device = 4 },
}

CARD_RATES = { ["cvsd"] = 8000, ["msbc"] = 16000 }

-- The sink and the source that WirePlumber creates for a headset
function isHeadsetNode (props)
  local name = props ["node.name"] or ""
  return name:find ("^input%.bluez_output%.") ~= nil or
      name:find ("^output%.bluez_input%.") ~= nil
end

-- 1. The devices are "Internal", so nobody can choose them by mistake. They
-- have no volume, the headset has its own.
card_nodes = {}

SimpleEventHook {
  name = "device/bluetooth-voice-add-nodes",
  interests = {
    EventInterest {
      Constraint { "event.type", "=", "device-added" },
      Constraint { "device.api", "=", "alsa" },
    },
  },
  execute = function (event)
    local card = event:get_subject ().properties
    if card ["api.alsa.card.name"] ~= CARD_NAME then
      return
    end

    card_nodes = {}
    for _, def in ipairs (CARD_NODES) do
      local props = {
        ["api.alsa.path"] = card ["api.alsa.path"] .. "," .. def.device,
        ["audio.channels"] = 1,
        ["audio.position"] = "[ MONO ]",
        ["node.description"] = "Bluetooth voice",
        ["node.pause-on-idle"] = false,
        ["session.suspend-timeout-seconds"] = 1,
      }
      for k, v in pairs (def) do
        if k ~= "device" then
          props [k] = v
        end
      end

      log:info ("create " .. def ["node.name"] .. " on " .. props ["api.alsa.path"])
      local node = Node ("adapter", props)
      node:activate (Feature.Proxy.BOUND, function (_, err)
        if err then
          log:warning ("failed to create " .. def ["node.name"] .. ": " ..
              tostring (err))
        end
      end)
      table.insert (card_nodes, node)
    end
  end
}:register ()

SimpleEventHook {
  name = "device/bluetooth-voice-remove-nodes",
  interests = {
    EventInterest {
      Constraint { "event.type", "=", "device-removed" },
      Constraint { "device.api", "=", "alsa" },
    },
  },
  execute = function (event)
    if event:get_subject ().properties ["api.alsa.card.name"] ~= CARD_NAME then
      return
    end

    for _, node in ipairs (card_nodes) do
      node:request_destroy ()
    end
    card_nodes = {}
  end
}:register ()

-- Without a target these streams would go to the default devices, the
-- microphone of the headset to the loudspeaker for example
function findTarget (om, si_props)
  local name = si_props ["node.name"] or ""

  if name:find ("^output%.bluez_output%.") then
    return true, om:lookup { type = "SiLinkable",
      Constraint { "node.name", "=", CARD_SINK } }
  elseif name:find ("^input%.bluez_input%.") then
    return true, om:lookup { type = "SiLinkable",
      Constraint { "node.name", "=", CARD_SOURCE } }
  end

  -- The source that programs see all the time, it switches from music to call
  local address = name:match ("^bluez_capture_internal%.(.*)$")
  if address then
    for si in om:iterate { type = "SiLinkable" } do
      local props = si.properties
      if (props ["node.name"] or ""):find ("^output%.bluez_input%.") and
          props ["api.bluez5.address"] == address then
        return true, si
      end
    end
    return true, nil
  end

  return false, nil
end

SimpleEventHook {
  name = "linking/find-bluetooth-voice-target",
  before = { "linking/find-media-role-target", "linking/find-defined-target",
             "linking/find-filter-target", "linking/prepare-link" },
  interests = {
    EventInterest {
      Constraint { "event.type", "=", "select-target" },
    },
  },
  execute = function (event)
    local _, om, si, si_props, si_flags, target =
        lutils:unwrap_select_target_event (event)
    if target then
      return
    end

    local ours, found = findTarget (om, si_props)
    if not ours then
      return
    end

    if found then
      log:info (si, si_props ["node.name"] .. " -> " ..
          found.properties ["node.name"])
      si_flags.can_passthrough = false
      event:set_data ("target", found)
    else
      -- A rescan follows when the target appears
      log:info (si, si_props ["node.name"] .. " waits for its target")
      event:stop_processing ()
    end
  end
}:register ()

-- 2. One control for both directions. It takes effect when the sound card is
-- opened, so close it first.
SimpleEventHook {
  name = "node/bluetooth-voice-rate",
  interests = {
    EventInterest {
      Constraint { "event.type", "=", "node-added" },
      Constraint { "node.name", "#", "*.bluez_*put.*" },
      Constraint { "api.bluez5.codec", "+" },
    },
  },
  execute = function (event)
    local props = event:get_subject ().properties
    local rate = CARD_RATES [props ["api.bluez5.codec"]]
    if not isHeadsetNode (props) or not rate then
      return
    end

    log:info ("codec " .. props ["api.bluez5.codec"] .. ", " .. rate .. " Hz")
    local node_om = event:get_source ():call ("get-object-manager", "node")
    for _, name in ipairs { CARD_SOURCE, CARD_SINK } do
      local node = node_om:lookup { Constraint { "node.name", "=", name } }
      if node then
        node:send_command ("Suspend")
        if name == CARD_SINK then
          node:set_param ("Props", Pod.Object {
            "Spa:Pod:Object:Param:Props", "Props",
            params = Pod.Struct {
              "api.alsa.bind-ctl." .. CARD_RATE_CONTROL, Pod.Int (rate)
            }
          })
        end
      end
    end
  end
}:register ()

-- 3. WirePlumber closes the link when one of the two nodes stops, so without
-- sound from the phone the microphone would stop too. PipeWire waits a second
-- before it closes the link.
SimpleEventHook {
  name = "node/bluetooth-voice-keep-link",
  interests = {
    EventInterest {
      Constraint { "event.type", "=", "node-state-changed" },
      Constraint { "node.name", "#", "*.bluez_*put.*" },
    },
  },
  execute = function (event)
    local props = event:get_subject ().properties
    if event:get_properties () ["event.subject.new-state"] == "running" or
        not isHeadsetNode (props) then
      return
    end

    local source = event:get_source ()
    local node_om = source:call ("get-object-manager", "node")
    for node in node_om:iterate {
      Constraint { "device.id", "=", props ["device.id"] }
    } do
      if isHeadsetNode (node.properties) and node.state == "running" then
        local device = source:call ("get-object-manager", "device"):lookup {
          Constraint { "bound-id", "=", props ["device.id"], type = "gobject" }
        }
        if device then
          device:set_param ("Props", Pod.Object {
            "Spa:Pod:Object:Param:Props", "Props", bluetoothOffloadActive = true
          })
        end
        return
      end
    end
  end
}:register ()

-- 4. WirePlumber gives the other sinks of a headset this priority, but not the
-- one for calls, and the sound would go to the loudspeaker
HEADSET_PRIORITY = 1010

SimpleEventHook {
  name = "default-nodes/find-bluetooth-voice-default-node",
  after = "default-nodes/find-best-default-node",
  before = "default-nodes/apply-default-node",
  interests = {
    EventInterest {
      Constraint { "event.type", "=", "select-default-node" },
      Constraint { "default-node.type", "=", "audio.sink" },
    },
  },
  execute = function (event)
    local available_nodes = event:get_data ("available-nodes")
    available_nodes = available_nodes and available_nodes:parse ()
    if not available_nodes or HEADSET_PRIORITY <=
        (event:get_data ("selected-node-priority") or 0) then
      return
    end

    for _, props in ipairs (available_nodes) do
      if isHeadsetNode (props) then
        event:set_data ("selected-node-priority", HEADSET_PRIORITY)
        event:set_data ("selected-node", props ["node.name"])
        return
      end
    end
  end
}:register ()
