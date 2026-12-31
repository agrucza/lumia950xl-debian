# Debian on the Microsoft Lumia 950 XL (cityman)

Step-by-step guide to boot mainline Linux (Debian trixie, arm64) on a Microsoft Lumia 950 XL.

**Status:** Debian boots from microSD to a login prompt on the display (framebuffer console). Short-pressing the power key shuts the system down cleanly.
USB networking works with the patches in `patches/`: the phone shows up on the PC as a USB network adapter (NCM) and you can log in over SSH. The display driver (`msm`, MDP5 + both DSI links + the Sergej panel) works with the display patches (03xx) and loads at boot ([12.6](#126-display-driver-msm)). See [Known issues](#14-known-issues) for what does not work yet.
Everything marked *(untested)* is planned but not yet verified on real hardware.

## Repository layout

| Path | Content |
|---|---|
| `README.md` | This guide |
| `patches/` | Kernel patches, applied with `git am` on top of the tested kernel commit (see [step 8](#8-build-the-kernel)) |
| `ucm2/` | Description of the sound card for ALSA and PipeWire (see [12.13](#1213-audio)) |
| `wireplumber/` | Settings and a script for sound and voice over Bluetooth (see [12.7](#127-bluetooth)) |
| `modem/` | Services that start the modem and activate the SIM (see [12.14](#1214-modem)) |

The kernel is [EpicLPer/linux](https://github.com/EpicLPer/linux) (branch `octagon-next`) plus the patches in `patches/`. They are grouped by area (01xx USB, 02xx PCIe and Wi-Fi, 03xx display and GPU, 04xx Bluetooth, 05xx power, 06xx sensors, 07xx USB-C, 08xx audio, 09xx modem, see [8.3](#83-apply-the-patches)) and keep their original authors in the `From:` header: 0101-0103 are by Ankit (from the Lumia 950 postmarketOS port [linux-talkman](https://github.com/ankitsagwekar/linux-talkman)), 0201 and 0202 are PCIe fixes from linux-talkman, the rest are from this repo. You do **not** need to download linux-talkman to follow this guide: everything needed is in `patches/`.

Tested on: Lumia 950 XL **RM-1085** (single SIM). The dual-SIM RM-1116 should behave the same but has not been tested.

> ⚠️ **Disclaimer:** You do all of this at your own risk. Unlocking the bootloader and editing the boot configuration can leave your phone unbootable. Read every step before you run it, and make the full eMMC backup in step 3.

---

## Contents

1. [How the boot chain works](#1-how-the-boot-chain-works)
2. [Requirements](#2-requirements)
3. [Restore stock firmware, unlock, full backup](#3-restore-stock-firmware-unlock-full-backup)
4. [Install BootShim and the UEFI on the EFIESP](#4-install-bootshim-and-the-uefi-on-the-efiesp)
5. [Add a boot entry and map it to Volume Down](#5-add-a-boot-entry-and-map-it-to-volume-down)
6. [Install GRUB (test menu)](#6-install-grub-test-menu)
7. [Prepare and test the microSD card](#7-prepare-and-test-the-microsd-card)
8. [Build the kernel](#8-build-the-kernel)
9. [Build the Debian rootfs](#9-build-the-debian-rootfs)
10. [Configure the rootfs](#10-configure-the-rootfs)
11. [GRUB: Linux boot entries](#11-grub-linux-boot-entries)
12. [First boot](#12-first-boot)
13. [Debugging without a keyboard](#13-debugging-without-a-keyboard)
14. [Known issues](#14-known-issues)
15. [Hardware bring-up plan](#15-hardware-bring-up-plan)
16. [Recovery](#16-recovery)
17. [Credits](#17-credits)

---

## 1. How the boot chain works

The phone keeps Windows 10 Mobile and its boot manager. A second boot entry starts our own chain:

```
Windows Boot Manager (bootarm.efi, ARM32)
├── default after 5 s timeout → Windows 10 Mobile
├── Volume Up                 → FFU Loader (flash mode)
└── Volume Down               → BootShim.efi
                                └── UEFI.elf (Lumia950XLPkg, AArch64 UEFI)
                                    └── \EFI\boot\bootaa64.efi (GRUB, on the EFIESP)
                                        └── /boot/Image + /boot/cityman.dtb (on microSD)
                                            └── Debian rootfs (on microSD)
```

| Component | Where | Role |
|---|---|---|
| `bootarm.efi` | EFIESP `\EFI\boot\` | Stock Windows Phone boot manager. **Do not touch.** |
| `BootShim.efi` | EFIESP root | Loads the AArch64 UEFI. The stock boot manager is ARM32 and cannot start ARM64 binaries directly. |
| `UEFI.elf` | EFIESP root | AArch64 UEFI (Lumia950XLPkg). Starts `\EFI\boot\bootaa64.efi`. |
| `bootaa64.efi` | EFIESP `\EFI\boot\` | GRUB with an embedded config. Finds the SD card and loads kernel and device tree. |
| Kernel, DTB, rootfs | microSD | Debian. Kept off the eMMC during bring-up, so a broken build only costs you a re-flashed SD card. |

The EFIESP is only 32 MB (about 20 MB free after this guide), so the kernel lives on the SD card, not on the EFIESP.

---

## 2. Requirements

### Hardware

- Microsoft Lumia 950 XL
- USB cable (tested: USB-A to USB-C), plugged directly into a mainboard port, not a hub
- microSD card from a known brand, A1/A2 rated. Test it first (step 7). **Do not use no-name cards** that came with other devices.
- microSD card reader
- Optional: USB-C OTG adapter + USB keyboard (host mode: [12.12](#1212-usb-c-uc120))

### Software

- **Windows 10/11 PC:** [WPinternals](https://github.com/ReneLergner/WPinternals) (current version), `bcdedit` (built in)
- **Linux PC** (this guide uses Debian trixie, x86-64) for imaging, GRUB, kernel and rootfs
- Stock FFU for your exact model (RM-xxxx)

---

## 3. Restore stock firmware, unlock, full backup

### 3.1 Restore stock firmware

Flash the stock FFU for your model, for example with WPinternals. This gives a clean, known starting point with Windows 10 Mobile.

### 3.2 Unlock the bootloader

In WPinternals: **Unlock Bootloader**, then follow the prompts.

- If it reports a failure and asks you to retry: let the phone boot fully into Windows 10 Mobile, then try again. This is a known safety fallback on the 950/950 XL, not a defect. A second attempt usually works.
- After the unlock, the iris scanner no longer works. This is a limitation of the unlock method.
- A new tiny partition `IS_UNLOCKED` appears at the end of the eMMC.

### 3.3 Full eMMC backup (Linux)

Boot Windows 10 Mobile, then in WPinternals: **Switch to Mass Storage Mode**. Plug the phone into the Linux PC.

Identify the phone. It shows up as a ~29 GB disk with model `Phone MMC Stor` and partitions like `DPP`, `MODEM_FSG`, `EFIESP`, `MainOS`, `Data`, `IS_UNLOCKED`:

```
lsblk -o NAME,SIZE,MODEL,PARTLABEL,MOUNTPOINTS
```

Your desktop may auto-mount several partitions. Unmount them first. Replace `sdX` with the phone's device:

```
sudo umount /dev/sdX?*
```

Create the image (about 25 minutes over USB 2.0):

```
sudo dd if=/dev/sdX of=cityman-<IMEI>-stock-unlocked-<date>.img bs=4M status=progress conv=fsync
sha256sum cityman-<IMEI>-stock-unlocked-<date>.img > cityman-<IMEI>-stock-unlocked-<date>.img.sha256
sync
udisksctl power-off -b /dev/sdX
```

Expected size: 31 268 536 320 bytes (29.1 GiB).

> Keep this image permanently. It contains device-specific data (IMEI, MAC addresses, calibration) that an FFU cannot restore. An image of another 950 XL is **not** a substitute.

---

## 4. Install BootShim and the UEFI on the EFIESP

### 4.1 Get the files

| File | Source | Notes |
|---|---|---|
| `UEFI.elf` | [WOA-Project/Lumia950XLPkg releases](https://github.com/WOA-Project/Lumia950XLPkg/releases), version **2.24b** | Use the **MSM8994 / Lumia 950 XL** file, not MSM8992 (that is the Lumia 950). |
| `BootShim.efi` | [LumiaWoA Azure pipeline, build 174](https://dev.azure.com/LumiaWoA/Boot%20Shim/_build/results?buildId=174&view=results) → "1 published" → artifact | Built from branch **`msm8994-pcie`** of [imbushuo/boot-shim](https://github.com/imbushuo/boot-shim/tree/msm8994-pcie), commit `fa123f79`. |

> ⚠️ **Do not use the BootShim from the imbushuo/boot-shim GitHub releases page.** Those builds are older. With UEFI 2.24b they boot, but the UEFI stops with **"Preloader needs upgrade"**.

The artifact also contains `BootShim.pdb` (debug symbols). You do not need it on the phone.

### 4.2 Copy to the EFIESP (Windows)

1. Put the phone into Mass Storage Mode (WPinternals) and connect it to the Windows PC. Cancel any "format this drive" prompts.
2. Give the EFIESP a drive letter: run `diskmgmt.msc`, find the ~29 GB phone disk, right-click the **32 MB FAT** partition → *Change Drive Letter and Paths* → *Add* → `E:`. Check that you have the right partition:

```
dir E:\EFI\Microsoft\Boot\BCD
```

3. Copy both files to the **root** of the EFIESP:

```
copy "<path>\UEFI.elf" E:\
copy "<path>\BootShim.efi" E:\
dir E:\
```

`UEFI.elf` must be in the root, because BootShim loads it from there. The location of `BootShim.efi` only has to match the `path` in the boot entry (step 5).

---

## 5. Add a boot entry and map it to Volume Down

All commands: Windows, Command Prompt **as Administrator**, EFIESP mounted as `E:`.

### 5.1 Create the BootShim entry

```
bcdedit /store E:\EFI\Microsoft\Boot\BCD /create {18846b2c-4e4f-4504-9fcd-519f59901941} /application BOOTAPP /d "BootShim"
bcdedit /store E:\EFI\Microsoft\Boot\BCD /set {18846b2c-4e4f-4504-9fcd-519f59901941} device partition=E:
bcdedit /store E:\EFI\Microsoft\Boot\BCD /set {18846b2c-4e4f-4504-9fcd-519f59901941} path \BootShim.efi
bcdedit /store E:\EFI\Microsoft\Boot\BCD /set {18846b2c-4e4f-4504-9fcd-519f59901941} nointegritychecks on
```

`nointegritychecks` is required because BootShim is not signed by Microsoft. This only works on an unlocked phone.

### 5.2 Why the boot menu alone does not work

You can show a boot menu (`displaybootmenu yes`, `timeout 5`, both entries in `displayorder`), but **you cannot move the selection**:

- The phone sends Volume Up/Down as the keyboard arrow keys (scan codes `0x48` / `0x50`).
- The stock BCD maps exactly these keys to "custom actions" (Volume Up → FFU Loader, Volume Down → Reset My Phone app). The boot manager runs these actions before the menu ever sees the key.
- Setting `processcustomactionsfirst No` has **no effect** on this phone.

Relevant part of the stock `{bootmgr}` entry:

```
customactions           0x1000048000001
                        0x54000001
                        0x1000050000001
                        0x54000002
custom:54000001         {0ff5f24a-3785-4aeb-b8fe-4226215b88c4}   FFU Loader (User Invoked)
custom:54000002         {bd8951c4-eabd-4c6f-aafb-4ddb4eb0469b}   Reset My Phone Application
```

`custom:5400000x` are BCD elements of format 4 (object list), i.e. they hold the GUID of the entry to start (see Microsoft's `BcdElementType` documentation: 4 bits class, 4 bits format, 24 bits subtype).

> ⚠️ On the stock phone, Volume Down in the boot menu opens the **"!" screen** of the Reset My Phone app. Do not press further key combinations there, or you may trigger a factory reset. Hold Power to reboot.

### 5.3 Remap Volume Down to BootShim

Point `custom:54000002` to BootShim instead of the reset app:

```
bcdedit /store E:\EFI\Microsoft\Boot\BCD /set {bootmgr} custom:54000002 {18846b2c-4e4f-4504-9fcd-519f59901941}
```

Optionally show the menu for a few seconds as a visual cue:

```
bcdedit /store E:\EFI\Microsoft\Boot\BCD /displayorder {18846b2c-4e4f-4504-9fcd-519f59901941} /addlast
bcdedit /store E:\EFI\Microsoft\Boot\BCD /set {bootmgr} displaybootmenu yes
bcdedit /store E:\EFI\Microsoft\Boot\BCD /set {bootmgr} timeout 5
```

Check the result:

```
bcdedit /store E:\EFI\Microsoft\Boot\BCD /enum {bootmgr}
```

Result:

| Action at boot | Starts |
|---|---|
| nothing (timeout) | Windows 10 Mobile (unchanged default) |
| Volume Up | Flash mode (unchanged) |
| Volume Down | BootShim → UEFI |

Windows 10 Mobile stays the default, so WPinternals from a running Windows 10 Mobile remains your recovery path.

To restore the original Volume Down action:

```
bcdedit /store E:\EFI\Microsoft\Boot\BCD /set {bootmgr} custom:54000002 {bd8951c4-eabd-4c6f-aafb-4ddb4eb0469b}
```

### 5.4 Test

Remove the drive letter, eject the phone safely, reboot. Press **Volume Down** in the boot menu.

Expected: the **Lumia UEFI menu** with "Failed to boot OS: No useable Boot entry found". That is correct at this stage: there is nothing to boot yet.

---

## 6. Install GRUB (test menu)

GRUB goes onto the EFIESP as `\EFI\boot\bootaa64.efi`, the default file name an AArch64 UEFI looks for.
(The postmarketOS port for the Lumia 950 reports that systemd-boot does not start on this UEFI, so GRUB is used.)

This first GRUB only shows a test menu, to verify the chain before the kernel is ready. The real entries follow in [step 11](#11-grub-linux-boot-entries).

### 6.1 Build a standalone GRUB (Linux)

```
sudo apt install grub-efi-arm64-bin
mkdir -p ~/lumia950xl/grub
cd ~/lumia950xl/grub
```

Create `grub-embed.cfg`:

```
set timeout=15
menuentry "Test: GRUB runs on the Lumia 950 XL" {
echo "GRUB runs. Rebooting in 30 seconds."
sleep 30
reboot
}
menuentry "Reboot" {
reboot
}
menuentry "Back to UEFI menu" {
fwsetup
}
```

Build it. `--install-modules` keeps the file small (about 1.3 MB instead of 11 MB). By default `grub-mkstandalone` embeds every module, font and locale, and the EFIESP has little space. The module list already contains what step 11 needs.

```
grub-mkstandalone -O arm64-efi -o bootaa64.efi --install-modules="part_gpt part_msdos fat ext2 normal echo sleep reboot efifwsetup linux fdt search search_fs_uuid search_label ls cat configfile test" --modules="part_gpt fat ext2 normal echo sleep reboot efifwsetup search search_label linux fdt" --locales="" --fonts="" --themes="" "boot/grub/grub.cfg=grub-embed.cfg"
ls -lh bootaa64.efi
```

### 6.2 Copy to the EFIESP

`bootaa64.efi` goes onto the phone's **EFIESP** (eMMC), not onto the SD card. The config is embedded in the file, so `grub-embed.cfg` does not need to be copied anywhere.

Phone in Mass Storage Mode, connected to the Linux PC. The EFIESP is usually auto-mounted. The folder is called `boot` (lowercase):

```
ls -la /media/$USER/EFIESP/EFI/
cp ~/lumia950xl/grub/bootaa64.efi /media/$USER/EFIESP/EFI/boot/
ls -la /media/$USER/EFIESP/EFI/boot/
df -h /media/$USER/EFIESP
sync
sudo umount /dev/sdX?*
udisksctl power-off -b /dev/sdX
```

`EFI/boot/` should now contain `bootarm.efi` (unchanged) and `bootaa64.efi` (new). `umount` reports "not mounted" for most partitions; that is expected.

### 6.3 Test

Reboot, press **Volume Down**. Expected: the GRUB menu.

In GRUB, **Volume Up/Down move the selection and Power selects**. No keyboard needed.

---

## 7. Prepare and test the microSD card

Test every card, especially ones of unknown origin. In our tests, a no-name 64 GB card passed `f3probe` but **lost 240 KB** in the full `f3write`/`f3read` test (corrupted and overwritten sectors). Silent corruption like that makes debugging a port impossible.

```
sudo apt install f3
lsblk -o NAME,SIZE,MODEL,TRAN,MOUNTPOINTS
```

Replace `sdX` with your **card**. Double-check: this erases the device.

```
sudo umount /dev/sdX?*
sudo wipefs -a /dev/sdX
```

### 7.1 Quick check: real capacity (destructive, a few minutes)

```
sudo f3probe --destructive --time-ops /dev/sdX
```

Expect "Good news: The device ... is the real thing".

Note: `--destructive` does not erase the whole card. It only skips restoring the blocks it overwrote. Old partitions can still be visible afterwards; remove them with `sudo wipefs -a /dev/sdX` before partitioning.

### 7.2 Full test (hours, recommended for unknown cards)

```
sudo parted /dev/sdX --script mklabel gpt mkpart f3test ext4 1MiB 100%
sudo mkfs.ext4 -L f3test /dev/sdX1
sudo mkdir -p /mnt/f3test
sudo mount /dev/sdX1 /mnt/f3test
sudo f3write /mnt/f3test
sudo f3read /mnt/f3test
sudo umount /mnt/f3test
sudo rmdir /mnt/f3test
```

`Data LOST` must be `0.00 Byte`. Otherwise, do not use the card.

### 7.3 Partition for the rootfs

One GPT partition. Its **GPT partition name** and its **filesystem label** are both `lumia-root`:

- The kernel finds the root partition by the GPT partition name (`root=PARTLABEL=lumia-root`).
- GRUB (`search --label`) and fstab (`LABEL=`) find it by the filesystem label.

```
sudo wipefs -a /dev/sdX
sudo parted /dev/sdX --script mklabel gpt mkpart lumia-root ext4 1MiB 100%
sudo mkfs.ext4 -L lumia-root /dev/sdX1
lsblk -o NAME,SIZE,PARTLABEL,LABEL,FSTYPE /dev/sdX
```

---

## 8. Build the kernel

Base: [EpicLPer/linux](https://github.com/EpicLPer/linux), branch `octagon-next`, kernel **7.2.0**.
It contains the device trees `msm8994-msft-lumia-octagon-cityman.dts` (950 XL), `msm8992-msft-lumia-octagon-talkman.dts` (950) and the shared `msm8994-msft-lumia-octagon.dtsi`, plus the config `arch/arm64/configs/mmo_defconfig`. Compared to plain mainline it already has, for the 950 XL: PCIe and the QCA6174 Wi-Fi, charger (SMBCHG) and fuel gauge with a BV-T4D battery profile, audio, and work-in-progress display support.

**Tested commit:** `e276e3582379718492cdbc8d861271c89a9e720a`. The repository is a moving target; the patches in `patches/` are made for exactly this commit.

> Earlier versions of this guide used [Android4Lumia950/linux](https://github.com/Android4Lumia950/linux) (7.3.0-rc2). It has no PCIe support for MSM8994, so no Wi-Fi; see the git history of this repo for that setup.

### 8.1 Toolchain

```
sudo apt install gcc-aarch64-linux-gnu build-essential bc bison flex libssl-dev libelf-dev cpio kmod rsync dwarves
```

### 8.2 Sources at the tested commit

Fetch only this one commit (a full clone of the kernel history would be several GB):

```
mkdir -p ~/lumia950xl/kernel
cd ~/lumia950xl/kernel
git init
git remote add origin https://github.com/EpicLPer/linux.git
git fetch --depth 1 origin e276e3582379718492cdbc8d861271c89a9e720a
git checkout -b cityman FETCH_HEAD
make kernelversion
```

### 8.3 Apply the patches

`git am` needs a git identity for the commits it creates (it is only stored locally):

```
git config user.name "<your name>"
git config user.email "<your email>"
git am <path-to-this-repo>/patches/*.patch
git log --format='%h %an: %s' -34
```

Expected: 34 commits on top of the tested commit, the oldest three by Ankit.

The patches are numbered by area: the first two digits are the area (01 USB, 02 PCIe and Wi-Fi, 03 display and GPU, 04 Bluetooth, 05 power, 06 sensors, 07 USB-C, 08 audio), the last two the order within it. A later fix to an existing patch is folded into that patch; new work gets the next number of its area.

| Patch | Author | What it does |
|---|---|---|
| **01xx** | | **USB** |
| 0101 | Ankit | dwc3-qcom-legacy: initialise the MSM8994/8992 Synopsys USB2 PHY through QSCRATCH and drive the D+ pull-up |
| 0102 | Ankit | dwc3-qcom-legacy: wake the USB2 PHY via its CSR block (the firmware can leave it parked) |
| 0103 | Ankit | dwc3-qcom-legacy: route the primary USB port to DWC3 via TCSR |
| 0104 | this repo | Lumia 950 XL device tree: PHY rails, PHY CSR/TCSR regs, tuning value, extra clocks (DIV_CLK3 on PM8994 GPIO 17, function as in the Windows ACPI tables); no USB2 LPM in gadget mode (`snps,usb2-gadget-lpm-disable`, see [Known issues](#14-known-issues)); VBUS detection from the charger (`extcon = <&pmi8994_smbchg>`), as the vendor kernel does from the charger's notification, so the phone notices when the cable is unplugged. **Changes the device tree**: install the new `cityman.dtb` and add the Bluetooth address again ([12.7](#127-bluetooth)) |
| 0105 | this repo | USB (`dwc3-qcom-legacy`): before a system suspend, wait for the USB PHY's low-power state (L2) only while a cable is connected. The vendor kernel only needs L2 while connected; after an unplug it enters low power without it. Before, suspend was aborted every time (`Abort PM suspend!! (USB is outside LPM)`) |
| 0106 | this repo | USB (`dwc3-qcom-legacy`): follow the role the Type-C controller sets. In host mode use the PHY tuning Windows uses there (`0x00d191a7`, from `QcXhciFilter8994.sys`) and no forced "VBUS valid", also when a hub charges the phone meanwhile; reset the PHYs and switch the clock gating off on the way to host mode, as Windows does |
| **02xx** | | **PCIe, Wi-Fi** |
| 0201 | linux-talkman (author line: Claude) | PCIe: keep the root port awake while the controller is brought up a second time (avoids a crash) |
| 0202 | linux-talkman (author line: Claude) | PCIe: wait up to 10 s for the slow QCA6174 link |
| 0203 | this repo | `gcc-msm8994`: keep the PCIe power domains (GDSCs) on through suspend (`PWRSTS_RET_ON`, as on sc7280/sm8450). The Wi-Fi link stays up over `s2idle`, but the power domain was switched off underneath the running PCIe controller; switching it back on at resume reset the phone |
| 0204 | this repo | Lumia 950 XL device tree: describe the Wi-Fi chip with `qcom,calibration-variant = "MS_Lumia_950XL"`, so ath10k can load the phone's own board data ([12.5](#125-wi-fi)). **Changes the device tree**: install the new `cityman.dtb` and add the Bluetooth address again ([12.7](#127-bluetooth)) |
| **03xx** | | **Display, GPU** |
| 0301 | this repo | Export the MSM8994 display helpers of `qcom_iommu` and the Sergej panel, so `msm` can be built as a module (`DRM_MSM=m`, see [8.4](#84-configure)) |
| 0302 | this repo | Display SMMU (`qcom_iommu`) and `mdp5`: restore the MDSS secure configuration (TrustZone call `restore_sec_cfg`) every time the MDSS power domain powers up, as the vendor kernel of the Nexus 6P (same SoC) does from its GDSC notifier and Windows does on every power-up of the display, then reprogram the context bank. Without it the SMMU stays in bypass, or its next access crashes the kernel. **Changes the device tree**: install the new `cityman.dtb` and add the Bluetooth address again ([12.7](#127-bluetooth)) |
| 0307 | this repo | DSI: keep the DSI interrupt sources masked while the host IRQ is still off. Link errors latched during the takeover otherwise caused an interrupt storm in the MDSS interrupt handler (about 1 in 4 takeovers: green stripes, system hang) |
| 0308 | this repo | GPU SMMU (`qcom_iommu`): do not power the SMMU before the GPU rails are on (they are switched on when the GPU is first opened). Before, every resume at boot tried to start the GFX3D clock and logged `oxili_gfx3d_clk status stuck at 'off'` with a backtrace (6 times per boot) |
| 0309 | this repo | Display (`msm`): do not touch the hardware for screens that are off (as `drm_atomic_helper_commit_tail_rpm()`). Before, every console update while the display was off powered the display hardware up and waited in vain for the panel (`pp done time out`, about eight times a second) |
| 0310 | this repo | Display (`mdp5`): after a system resume, give the screen plane a fresh hardware pipe if the saved plane state still names one that was released at suspend. The suspend helpers save plane states but not mdp5's global state (which pipe and which SMP buffer blocks belong to which plane), so after resume the pipe ran without SMP blocks: striped noise on the panel and `pp done time out`. A second suspend would have hit a `WARN_ON`. Known in mainline since 2020 ([dri-devel thread](https://lore.kernel.org/dri-devel/20200625115746.13396-1-shawnguo@kernel.org/)); fixed in the driver, as the DRM maintainers suggested there |
| 0311 | this repo | Clock controller (`mmcc-msm8994`): switch the display the UEFI left running off at boot, so `msm` starts it from scratch. Replaces the earlier patches 0303-0306, which tried to take the running display over. The display is dark from about 7 s after the kernel start until `msm` is loaded |
| 0312 | this repo | Display supply (`qcom-labibb`): let the Sergej panel switch the OLED supplies LAB and IBB itself through its S-Wire output (`qcom,swire-control`), with the register values of Microsoft's UEFI (`DisplayDxe`, OLED branch). Before, the driver forced both on, before the panel was initialised, and forced IBB to 4.0 V. Fixes the green stripes that sometimes grew until the whole display glowed green, see [Known issues](#14-known-issues). **Changes the device tree**: install the new `cityman.dtb` and add the Bluetooth address again ([12.7](#127-bluetooth)) |
| **04xx** | | **Bluetooth** |
| 0401 | this repo | Power sequencer (`pwrseq-qcom-wcn`): power the QCA6174 from its module LDO and sleep clock, and give the Bluetooth part its BT_EN (`bluetooth` target); WLAN_EN stays with the PCIe controller |
| 0402 | this repo | Device tree binding: a `qcom,qca6174-bt` powered by the sequencer needs no `clocks`/`enable-gpios` of its own |
| 0403 | this repo | `hci_qca`: power a ROME without `enable-gpios` through the power sequencer, as for the WCN chips |
| 0404 | this repo | Lumia device tree (`octagon.dtsi`): Bluetooth power, sleep clock and BT_EN through `wcn_pmu`. Before, Bluetooth's first power-on always timed out because only the WLAN side switched the module LDO on. **Changes the device tree**: install the new `cityman.dtb` and add the Bluetooth address again ([12.7](#127-bluetooth)) |
| **05xx** | | **Power: RPM, charger, fuel gauge, regulators, suspend** |
| 0501 | this repo | `qcom_smd`: keep the interrupt of the SMD link to the RPM enabled during the late (noirq) phases of suspend and resume, as Mainline's glink-rpm does. Power domains, regulators and interconnects talk to the RPM there; without the interrupt every request ran into the 5 s RPM timeout (three 5 s pauses per suspend) |
| 0502 | this repo | Charger (`qcom-smbchg`): revert the Quick Charge (HVDCP) handshake. The Lumia 950 XL is not a Quick Charge phone (5 V / 3 A USB-C charger, Windows sets `HVDCP = 0`, the vendor kernel switches it off). With the handshake, some wall chargers dropped VBUS: the charger logged "USB present" / "USB gone" about once a second and the battery was not charged |
| 0503 | this repo | Charger (`qcom-smbchg`): report only extcon cables whose state changed (as `extcon_set_state_sync()`). Before, every update re-sent all cables; on unplug the USB driver got "USB = 0", then an unchanged "USB host = 0", and the second message switched the forced "VBUS valid" back on. Charger (`qcom-smbchg`): do not restart charger detection (APSD) on every plug-in, only wait for the result the hardware detects by itself, as the vendor kernel does. The restart caused the same present/gone loop on some chargers. Charger (`qcom-smbchg`): report `Not charging` when a charger is connected but the battery is not charged (no charge cycle or hold-off), and `Full` on charge inhibit, as the vendor kernel does. Before, the battery always showed `Charging` while a charger was connected |
| 0504 | this repo | Fuel gauge (`qcom-pmi8994-fg`): read voltage, current, temperature and charge together in the background, every 10 s and when the charger or the sleep state changes, and answer queries from the last sample, as the vendor kernel does. The gauge grants access only once per 1.47 s cycle, so reading on every query took seconds. Originally the driver gave up after 50 ms and `current_now` could stay at the same value for minutes. Fuel gauge: report `charge_now` (µAh) from the gauge's 24-bit battery SOC × nominal capacity, as the vendor kernel derives it. One step is about 0.2 µAh, so changes in consumption show within minutes instead of whole percent. Fuel gauge: learn the real capacity (`charge_full`) as the vendor kernel does, by measuring the charge from at most 15 % up to full, and use the resistance values for charging from the battery profile. Tested with one complete charge. **Changes the device tree**: install the new `cityman.dtb` and add the Bluetooth address again ([12.7](#127-bluetooth)) |
| 0505 | this repo | `pm8994.dtsi`: mark the CPU cluster rails `s8` (A53) and `s11` (A57) always-on. No driver enables them, so without `regulator_ignore_unused` the kernel switched them off under the running CPUs. Lumia device tree (`octagon.dtsi`): do not keep the LDOs `l3`, `l11`, `l13`, `l17`, `l18`, `l21`, `l22`, `l23`, `l25` and `l29` always on (and drop the fixed load on `l13`/`l21`); their consumers (SD card, touch, sensors, cameras) switch them as needed. Tested: Bluetooth, Wi-Fi, SD card, touch and suspend still work. Lumia 950 XL: drop the `fan53526` regulator, which does not exist on this phone. **Changes the device tree**: install the new `cityman.dtb` and add the Bluetooth address again ([12.7](#127-bluetooth)) |
| 0506 | this repo | PM core: log the `talkman-pm` suspend trace of EpicLPer's tree (about 2000 lines per suspend) at debug level instead of info. On the console it delayed every resume by about 9 s; it now stays out of the log unless the kernel is built with `CONFIG_DYNAMIC_DEBUG` and it is switched on |
| 0507 | this repo | Charger (`qcom-smbchg`) and fuel gauge (`qcom-pmi8994-fg`), battery limits as in the Windows ACPI tables and the charger configuration in Microsoft's UEFI: no charging below 0 °C (was -10 °C), reduced current below 10 °C (900 mA), reduced current and voltage above 45 °C (900 mA, 4.18 V), a time limit for one charge. Added here, not from Microsoft: from 43 °C the current alone drops to 950 mA until the battery is back at 40 °C, because the charger has no hysteresis at 45 °C and the fuel gauge stops measuring the capacity there. Also added: an adjustable charge limit (`charge_control_end_threshold`, 100 % by default, see [Known issues](#14-known-issues)). End of charge recognised from 4340 mV (was 4378 mV, above the 4350 mV the charger reaches), 0 % at 3.2 V as Windows sets it (was 2.8 V), and a clean shutdown when the battery is empty; the charger watchdog, which Microsoft's UEFI leaves running after charging an empty battery, is stopped (without that, charging stopped soon after booting), recharge at 95 % (was 99 %). Input current as Microsoft's battery manager sets it: up to 3 A from a USB-C charger, 2 A from other wall chargers, 500 mA from a PC port, and 1 A until unplugged after a charger collapsed under load (that fallback and the PC port not yet tested). Tested: a charge from 72 % ends with 100 % and status `Full`. The effect with a cold battery is not tested. **Changes the device tree**: install the new `cityman.dtb` and add the Bluetooth address again ([12.7](#127-bluetooth)). Lets the UC120 driver take the charger offline while the phone supplies VBUS itself, so that it does not charge the battery from its own 5 V |
| **06xx** | | **Sensors** |
| 0601 | this repo | New IIO driver `inv_icm20628` for the phone's 6-axis IMU (accelerometer, gyroscope, temperature), see [12.11](#1211-sensors). The chip is not the MPU6500 the device tree named: it has the banked ICM-20628 register map and reports `WHO_AM_I` `0xab`. Polled raw readings, selectable full scale, runtime PM; no DMP firmware |
| 0602 | this repo | Lumia device tree (`octagon.dtsi`): describe the IMU at `0x68` as `invensense,icm20628` instead of `invensense,mpu6500` (which `inv_mpu6050` rejected: `invalid whoami 0x00`). Lumia device tree (`octagon.dtsi`): mount matrix for the AK09912 magnetometer (X and Z inverted against the IMU, as the Windows ACPI table `SEN1.MROT` says; measured on the phone). **Changes the device tree**: install the new `cityman.dtb` and add the Bluetooth address again ([12.7](#127-bluetooth)) |
| 0603 | this repo | Lumia device tree: pull-ups on the volume-up, camera and focus keys, as in the Windows ACPI tables; the focus position of the camera key reports `KEY_CAMERA_FOCUS` instead of `KEY_VOLUMEUP`. Without the pull-ups the console came back at once when the display was turned off (tested: it now stays off). Removes a debug driver of the EpicLPer tree that restarted the phone when the camera key was pressed. **Changes the device tree**: install the new `cityman.dtb` and add the Bluetooth address again ([12.7](#127-bluetooth)) |
| **07xx** | | **USB-C (UC120)**, see [12.12](#1212-usb-c-uc120) |
| 0701 | this repo | UC120 driver: read registers in one full-duplex SPI transfer, as the Windows driver does (WOA-Project `Ice5Lp2k`, `IOCTL_SPB_FULL_DUPLEX`), instead of two transfers that sample one byte too late; split anything over 16 bytes into pieces under one chip select, because `spi-qup` uses block or DMA mode for it, and such transfers failed on the phone; read register 5 back after the start-up writes and fail the probe if the chip does not answer. Attach, detach and VBUS handling as in Microsoft's `ice5lp_2k.sys` (32-bit ARM build). USB PD as a sink, as Microsoft's Type-C controller driver does it: request the 5 V offer with the highest current (up to 3 A), hard reset when the charger does not answer, report the contract to the charger driver. No higher voltages. Host mode: supplies VBUS and VCONN, takes the USB host role, offers 5 V/900 mA over USB PD and accepts data, power and VCONN role swaps |
| 0702 | this repo | Lumia device tree for the UC120: mux the SPI clock pin (gpio56; the SoC default state muxes only gpio53-55, so the chip never got a clock), chip select as a GPIO, 4.8 MHz bus clock (Windows: 5 MHz, which the clock driver would round up to 9.6 MHz), drive strength and pulls as Windows sets them, and the logic clock DIV_CLK3 with its divider in the PM8994 set to 19.2 MHz, as the Windows ACPI tables request. Before, nothing set the divider. Needs patch 0703 and `SPMI_PMIC_CLKDIV=y` ([8.4](#84-configure)). **Changes the device tree**: install the new `cityman.dtb` and add the Bluetooth address again ([12.7](#127-bluetooth)). Host mode: 5 V boost and VBUS switch (PMI8994 GPIO 5), link between the UC120 and the USB controller, host tuning of the USB2 PHY. **Changes the device tree** |
| 0703 | this repo | PMIC clock divider driver: allow the device tree to name the outputs. The RPM clock driver already uses the name `div_clk3`, so the divider could not be registered |
| 0704 | this repo | RPM regulator driver: add the 5 V boost of the PMI8994 (`bstb`), which supplies VBUS and VCONN |
| **08xx** | | **Audio**, see [12.13](#1213-audio) |
| 0801 | this repo | ADSP start (`qcom_q6v5_pas`): VDD_CX at turbo and the crypto engine clock on while TrustZone checks the firmware, as the 3.10 vendor kernel does. **Changes the device tree** |
| 0802 | this repo | Loudspeaker amplifier TAS2553: right start-up value for the reserved register 0x0d, battery limiter, boost bypass and largest gain (15 dB) as in the Windows ACPI tables. The headset part is left out of the sound card here; patch 0804 adds it again, once the WCD9330 starts by itself. **Changes the device tree**: install the new `cityman.dtb` and add the Bluetooth address again ([12.7](#127-bluetooth)) |
| 0803 | this repo | Compressor for the loudspeaker in the ADSP, with the values from the phone's own `Speaker_cal_8994.acdb` ([12.13](#1213-audio)). Without that file the amplifier is limited to 6 dB. **Changes the device tree** |
| 0804 | this repo | Headphone codec WCD9330: its 9.6 MHz clock (divider and output of DIV_CLK1 in the PM8994, as in the Windows ACPI tables), start by itself when the ADSP is up, register values for revision 2.0 of the chip, order at start and stop as in Qualcomm's driver (the stream starts after the converters, otherwise its input overflows and the headphones stay silent), and requests refused by the ADSP are reported ([12.13](#1213-audio)). One request at a time on the SLIMbus: there is a single register for the answers, and when two came together one got lost and plugging in headphones went unnoticed until the next boot. **Changes the device tree** |
| 0805 | this repo | Earpiece, recording, the digital microphones and the headset microphone, with a check whether a plug has a microphone. Own sound device for the loudspeaker, 16 bits only, and streams that can be paused and started again, as PipeWire needs. Clock, voltages and gains are those of Windows ([12.13](#1213-audio)). Voice over Bluetooth: the PCM interface between the ADSP and the QCA6174 at 8 and 16 kHz, with the same rate control as Qualcomm's kernel, and the setup of the voice link in the Bluetooth driver ([12.7](#127-bluetooth)). Needs `SND_SOC_BT_SCO` ([8.4](#84-configure)). **Changes the device tree**: install the new `cityman.dtb` and add the Bluetooth address again ([12.7](#127-bluetooth)) |
| **09xx** | | **Modem**, see [12.14](#1214-modem) |
| 0901 | this repo | Start the modem as Windows does: memory for its loader and its storage, supplies, halt registers and clocks as in the Windows ACPI tables and Qualcomm's 3.10 kernel. The clock of the modem registers was called by the name of another clock, so the kernel switched it off at boot, and starting the modem reset the phone. The same mix-ups were found by EpicLPer and by davigamer987 / Lorenzo Giannoccaro. **Changes the device tree**: add the Bluetooth address again ([12.7](#127-bluetooth)) |

0101-0103 are the driver parts of linux-talkman patches 0009, 0011 and 0012 ([linux-talkman](https://github.com/ankitsagwekar/linux-talkman) (Lumia 950 postmarketOS port)). 0104 adapts the device tree parts of their patches 0008, 0009, 0011 and 0012 to the 950 XL. 0201 and 0202 are linux-talkman patches 0014 and 0015, ported to this kernel (they carry the author line of the original patches).

Background for 0302 and 0311: the Lumia950XLPkg UEFI leaves the panel running in DSI command mode with autorefresh from a framebuffer at `0x00400000`. The display SMMU stays in bypass until TrustZone restores its secure configuration. The Windows display driver (`qcdxkm8994.sys`) issues that call (`restore_sec_cfg`, device MDSS) only while the whole display component is powered; earlier, it resets the phone.

The applied commits make the kernel version string change (git commit hash in `kernel.release`). Always install the modules of the kernel you copy to the SD card (step 10.1).

### 8.4 Configure

Build out of tree (`O=../build`) to keep the source tree clean.

```
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- O=../build mmo_defconfig
```

`mmo_defconfig` already contains what the stock arm64 `defconfig` lacks for this phone, among others:

| Option | Purpose |
|---|---|
| `PINCTRL_MSM8994`, `MSM_GCC_8994` | Pin control, clock controller |
| `FB_SIMPLE` | Text console on the display that the UEFI already turned on, until `msm` takes over. Patch 0311 ends it about 7 s after the kernel start |
| `MMC_SDHCI_MSM` | eMMC and SD card |
| `USB_DWC3`, `USB_CONFIGFS`, `USB_CONFIGFS_NCM` | USB gadget (networking to the PC) |
| `PCIE_QCOM`, `PHY_QCOM_QMP_PCIE_8994`, `ATH10K_PCI` | PCIe and the QCA6174 Wi-Fi |
| `NR_CPUS=8` | All 8 cores (4× Cortex-A53, 4× Cortex-A57) |

Change these options:

```
./scripts/config --file ../build/.config --disable QCOM_CLK_CPU_MSM8994 --disable CPUFREQ_DT
./scripts/config --file ../build/.config --disable USB_ETH --disable USB_MASS_STORAGE --disable USB_G_SERIAL --disable USB_G_ACM_MS
./scripts/config --file ../build/.config --module DRM_MSM --disable FW_LOADER_USER_HELPER_FALLBACK --disable FW_LOADER_USER_HELPER
./scripts/config --file ../build/.config --module CFG80211 --module MAC80211 --module ATH10K --module ATH10K_PCI
./scripts/config --file ../build/.config --module BT --module BT_HCIUART --module BT_QCA --module BT_HIDP
./scripts/config --file ../build/.config --module BT_RFCOMM --enable BT_RFCOMM_TTY --module BT_BNEP --enable BT_BNEP_MC_FILTER --enable BT_BNEP_PROTO_FILTER --module UHID
./scripts/config --file ../build/.config --disable MODULE_COMPRESS_GZIP --enable MODULE_COMPRESS_XZ --enable DEVFREQ_THERMAL
./scripts/config --file ../build/.config --enable FTRACE --enable ENABLE_DEFAULT_TRACERS
./scripts/config --file ../build/.config --module INV_ICM20628 --disable INV_MPU6050_SPI
./scripts/config --file ../build/.config --enable SPMI_PMIC_CLKDIV
./scripts/config --file ../build/.config --module QCOM_Q6V5_PAS
./scripts/config --file ../build/.config --enable SND_SOC_BT_SCO
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- O=../build olddefconfig
```

- **CPU frequency scaling** (`QCOM_CLK_CPU_MSM8994`, `CPUFREQ_DT`): linux-talkman removed the same scaling on the Lumia 950 because the phone froze with it (see [Known issues](#14-known-issues)). Without it the cores keep the clocks the UEFI sets. Not tested with scaling on the 950 XL.
- **Display driver as a module** (`DRM_MSM=m`): built in, the GPU part asks for `qcom/a420_pm4.fw` before the root filesystem is mounted and the boot stalls. As a module it loads later, with the firmware from `/lib/firmware` ([12.6](#126-display-driver-msm)). Needs patch 0301. The firmware loader fallback (`FW_LOADER_USER_HELPER*`) is off in the tested configuration.
- **Wi-Fi as modules** (`CFG80211`, `MAC80211`, `ATH10K`, `ATH10K_PCI` = `m`): built in, `ath10k_pci` probes as soon as PCIe has its link (about 9 s) and asks for `ath10k/QCA6174/hw3.0/firmware-*.bin` before the root filesystem is mounted; it fails (`could not fetch firmware files (-2)`) and never retries, so there is no Wi-Fi interface. Built-in `cfg80211` fails the same way on `regulatory.db`. As modules, udev loads them after the root filesystem is mounted. `WCN36XX` (Wi-Fi of other Qualcomm SoCs, unused here) becomes a module with them.
- **Bluetooth as modules** (`BT`, `BT_HCIUART`, `BT_QCA`, `BT_HIDP` = `m`): built in, `hci_qca` sets up the controller before the root filesystem is mounted; without `qca/rampatch_00440302.bin` and `qca/nvm_00440302.bin` it silently keeps running the controller's ROM firmware (`QCA Failed to request file … (-2)`). As modules, udev loads them later.
- **Bluetooth protocols** (`BT_RFCOMM`, `BT_BNEP`, `UHID` = `m`): `mmo_defconfig` leaves them out. RFCOMM carries the hands-free profile, which Windows has on this phone too; without it BlueZ logs `RFCOMM server failed for Hands-Free Voice gateway: Protocol not supported (93)`. BlueZ uses UHID for Bluetooth keyboards and mice, BNEP is networking over Bluetooth. Only sound over Bluetooth is tested.
- **Module compression XZ** (`MODULE_COMPRESS_XZ`): `mmo_defconfig` turns module compression on, which defaults to gzip (`.ko.gz`). Debian's `kmod` is built without zlib (`kmod --version` shows `-ZLIB`), so `depmod` writes an empty `modules.dep`, `modprobe` finds nothing and no module loads (no display driver, Wi-Fi, Bluetooth). XZ is what Debian's own kernels use.
- **GPU cooling device** (`DEVFREQ_THERMAL`): lets the GPU register as a cooling device (`devfreq-fdb00000.gpu` in `/sys/class/thermal`). Without it `msm` logs `Couldn't register GPU cooling device`. The device tree has no throttling rule for the GPU yet (only the critical trip at 115 °C).
- **Trace events** (`FTRACE`, `ENABLE_DEFAULT_TRACERS`): tracepoints such as `clk:clk_disable` or the power events `powertop` uses, without the function tracer. They cost nothing while they are off. Used to check which clocks the kernel switches off at boot ([11](#11-grub-linux-boot-entries)).
- **IMU driver** (`INV_ICM20628` = `m`, needs patch 0601; `INV_MPU6050_SPI` off): the phone's accelerometer/gyroscope is an ICM-20628 class chip on I2C ([12.11](#1211-sensors)). `mmo_defconfig` builds the MPU6050 driver for SPI only, where no such chip is connected; the MPU6050 driver can not drive this chip anyway.
- **PMIC clock divider** (`SPMI_PMIC_CLKDIV` = `y`, needs patches 0702 and 0703): the USB controller and the UC120 take the PM8994 clock DIV_CLK3 through this driver. As a module it loads too late: USB waits for the clock and is missing until the root filesystem is mounted.
- **Bluetooth voice** (`SND_SOC_BT_SCO` = `y`, needs patch 0805): stands for the Bluetooth chip at the end of the voice interface of the sound card ([12.7](#127-bluetooth)).
- **ADSP loader as a module** (`QCOM_Q6V5_PAS` = `m`): built in, it asks for `qcadsp8994.mbn` before the root filesystem is mounted, fails (`-2`) and does not try again. As a module, udev loads it later ([12.13](#1213-audio)).
- **Legacy USB gadgets** (`USB_ETH`, `USB_MASS_STORAGE`, `USB_G_SERIAL`, `USB_G_ACM_MS`): built in, they take the USB controller at boot (the PC sees an "RNDIS/Ethernet Gadget"), and the configfs gadget of [10.5](#105-usb-networking-ncm-gadget-needs-the-usb-patches-01xx) cannot bind. Configfs functions (NCM, ACM, mass storage, …) stay available.

Check:

```
grep -E "CONFIG_SPMI_PMIC_CLKDIV=|CONFIG_QCOM_CLK_CPU_MSM8994|CONFIG_CPUFREQ_DT=|CONFIG_USB_ETH=|CONFIG_USB_MASS_STORAGE|CONFIG_USB_G_SERIAL|CONFIG_USB_G_ACM_MS|CONFIG_USB_CONFIGFS_NCM|CONFIG_NR_CPUS=|CONFIG_ATH10K_PCI|CONFIG_CFG80211=|CONFIG_MAC80211=|CONFIG_BT=|CONFIG_BT_HCIUART=|CONFIG_BT_RFCOMM=|CONFIG_BT_BNEP=|CONFIG_UHID=|CONFIG_DRM_MSM=|CONFIG_FW_LOADER_USER_HELPER|CONFIG_MODULE_COMPRESS_(GZIP|XZ)|CONFIG_DEVFREQ_THERMAL|CONFIG_EVENT_TRACING=|CONFIG_FUNCTION_TRACER=|CONFIG_INV_ICM20628|CONFIG_INV_MPU6050_SPI|CONFIG_QCOM_Q6V5_PAS=|CONFIG_SND_SOC_BT_SCO=" ../build/.config
```

Expected: `is not set` for the six disabled options and both `FW_LOADER_USER_HELPER` options, `=y` for `USB_CONFIGFS_NCM`, `SPMI_PMIC_CLKDIV` and `SND_SOC_BT_SCO`, `=m` for `ATH10K_PCI`, `CFG80211`, `MAC80211`, `BT`, `BT_HCIUART`, `BT_RFCOMM`, `BT_BNEP`, `UHID` and `DRM_MSM`, `CONFIG_NR_CPUS=8`, `=y` for `MODULE_COMPRESS_XZ`, `DEVFREQ_THERMAL` and `EVENT_TRACING`, `is not set` for `MODULE_COMPRESS_GZIP` and `FUNCTION_TRACER`, `=m` for `INV_ICM20628` and `QCOM_Q6V5_PAS`, `is not set` for `INV_MPU6050_SPI`.

### 8.5 Build

```
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- O=../build -j$(nproc) Image dtbs modules
ls -lh ../build/arch/arm64/boot/Image
ls -lh ../build/arch/arm64/boot/dts/qcom/msm8994-msft-lumia-octagon-cityman.dtb
```

Outputs: `Image` (about 29 MB) and `msm8994-msft-lumia-octagon-cityman.dtb`. A few `.ko` modules for other Qualcomm SoCs are built too; the phone never loads them.

### Notes on the device tree

- `sdhc1` (eMMC) is enabled and limited to HS200 on purpose: some batches have a Samsung eMMC (`BGND3R`) with an HS400 quirk.
- `sdhc2` (microSD) is enabled. `vqmmc-supply` is `vreg_l13a_2p95`, so the card probably runs in High Speed mode (no 1.8 V switching for UHS-I). *(unverified)*
- The USB controller (`usb3_dwc3`) is a device by default and becomes host when the UC120 reports a connected device (patches 0106, 0701, 0702). It is limited to high-speed and has **no PHY node**. Without patches 0101-0104 the Synopsys USB2 PHY stays uninitialised on Lumia UEFI. Patch 0104 also adds `snps,usb2-gadget-lpm-disable` (see [Known issues](#14-known-issues)).
- PCIe controller `pcie1` with the QCA6174 Wi-Fi, display (MDSS, both DSI links) and GPU are enabled.

### 8.6 Update the kernel on a running phone

Once the phone runs and is reachable over USB networking ([10.5](#105-usb-networking-ncm-gadget-needs-the-usb-patches-01xx)), a new kernel can be installed without taking the SD card out. The device tree is not replaced here: it carries the Bluetooth address added in [12.7](#127-bluetooth). If a patch changes the device tree, copy the new `cityman.dtb` as well and repeat that step.

On the PC (after [8.5](#85-build)):

```
R=$(make -s ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- O=../build kernelrelease); echo $R
S=$(mktemp -d); echo $S
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- O=../build INSTALL_MOD_PATH=$S INSTALL_MOD_STRIP=1 modules_install
ls $S/lib/modules/$R/kernel/drivers/gpu/drm/msm/
tar -C $S/lib/modules -czf ~/modules-$R.tar.gz $R
scp ../build/arch/arm64/boot/Image ~/modules-$R.tar.gz <user>@172.16.42.1:/tmp/
```

Expected: `msm.ko.xz` (not `.ko.gz`, see [8.4](#84-configure)). On the phone:

```
R=$(ls /tmp/modules-*.tar.gz | sed 's|/tmp/modules-||;s|\.tar\.gz||'); echo $R
sudo tar --no-same-owner -C /lib/modules -xzf /tmp/modules-$R.tar.gz
sudo depmod -a $R
ls -l /lib/modules/$R/modules.dep
sudo modinfo -n msm -k $R
sudo cp /boot/Image /boot/Image.old
sudo cp /tmp/Image /boot/Image
sudo reboot
```

Expected: `modules.dep` larger than 0 bytes, the path to `msm.ko.xz`. `--no-same-owner` makes the files belong to `root`; without it `tar` keeps the PC user as owner, and that user could then replace kernel modules. After the reboot `uname -r` shows the new release. Keep `/boot/Image.old` until the new kernel works; if it does not boot, put the SD card in the PC and copy `boot/Image.old` back to `boot/Image`. Then remove `/boot/Image.old` and the old `/lib/modules/` directory on the phone, and the `mktemp` directory and the archive on the PC.

---

## 9. Build the Debian rootfs

```
sudo apt install debootstrap qemu-user-static binfmt-support
sudo mkdir -p /mnt/lumia-root
sudo mount /dev/sdX1 /mnt/lumia-root
sudo debootstrap --arch=arm64 --include=dbus,openssh-server,sudo,systemd-resolved,locales,ca-certificates,nano trixie /mnt/lumia-root http://deb.debian.org/debian
```

`qemu-user-static` + `binfmt-support` run the ARM64 package scripts on an x86 PC.

> ⚠️ **Include `dbus` explicitly.** Without it, `systemd-resolved` fails to configure ("depends on default-dbus-system-bus | dbus-system-bus"), because debootstrap does not resolve this virtual dependency for `--include` packages. If that happened, reformat the partition and start over (`sudo mkfs.ext4 -F -L lumia-root /dev/sdX1`) rather than repairing a half-configured system.

Expected end of output: `Base system installed successfully`.

---

## 10. Configure the rootfs

The SD card stays mounted at `/mnt/lumia-root` for this whole step.

### 10.1 Kernel modules

```
cd ~/lumia950xl/kernel
sudo make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- O=../build INSTALL_MOD_PATH=/mnt/lumia-root INSTALL_MOD_STRIP=1 modules_install
cat ../build/include/config/kernel.release
ls /mnt/lumia-root/lib/modules/
```

The directory under `/lib/modules/` must match `kernel.release`.

### 10.2 Kernel and device tree

Fixed, short names keep the GRUB config simple. For a new kernel, just overwrite both files.

```
sudo cp ../build/arch/arm64/boot/Image /mnt/lumia-root/boot/Image
sudo cp ../build/arch/arm64/boot/dts/qcom/msm8994-msft-lumia-octagon-cityman.dtb /mnt/lumia-root/boot/cityman.dtb
```

### 10.3 Hostname, hosts, fstab

```
echo lumia950xl | sudo tee /mnt/lumia-root/etc/hostname
printf '127.0.0.1\tlocalhost\n127.0.1.1\tlumia950xl\n' | sudo tee /mnt/lumia-root/etc/hosts
printf 'LABEL=lumia-root\t/\text4\tdefaults,noatime\t0\t1\n' | sudo tee /mnt/lumia-root/etc/fstab
```

`LABEL=` is fine in fstab, because systemd resolves it. Only the kernel's `root=` parameter needs `PARTLABEL=` (see step 11). `noatime` avoids a write on every read access.

### 10.4 User

Runs inside a chroot through qemu. Pick your own user name:

```
sudo chroot /mnt/lumia-root useradd -m -s /bin/bash -G sudo,video,render,audio <user>
sudo chroot /mnt/lumia-root passwd <user>
```

`video` and `render` give access to the display and GPU device nodes (`/dev/dri/card0`, `/dev/dri/renderD128`), `audio` to the sound card (without it `aplay -l` finds no card over SSH). A graphical session gets that access from logind anyway, but programs started over SSH (tests in [12.9](#129-gpu-adreno-430)) need the groups; without them Mesa falls back to software rendering (`llvmpipe`). On an existing install: `sudo usermod -aG render,video <user>`, then log in again.

### 10.5 USB networking (NCM gadget) *(needs the USB patches 01xx)*

The phone has no keyboard, so it should appear on the PC as a USB network adapter at boot. A script creates a USB gadget with an NCM function via configfs. `systemd-networkd` gives `usb0` a fixed address and hands out a fixed address to the PC via DHCP.

Both ends of the USB link get fixed MAC addresses (`02:…` = locally administered, `09:50` for 950): phone `02:09:50:00:00:01`, PC `02:09:50:00:00:02`. Without them they are random on every boot, the adapter name on the PC changes, and the PC gets a different address each time. With them the PC's adapter is always `enx020950000002` with `172.16.42.2`, and the phone can use the PC as its gateway (see [12.2](#122-internet-over-usb)).

`/mnt/lumia-root/usr/local/sbin/usb-gadget.sh`:

```
#!/bin/sh
set -e
modprobe libcomposite 2>/dev/null || true
G=/sys/kernel/config/usb_gadget/lumia
[ -d "$G" ] && exit 0
mkdir -p "$G"
cd "$G"
echo 0x1d6b > idVendor
echo 0x0104 > idProduct
echo 0x0100 > bcdDevice
echo 0x0200 > bcdUSB
mkdir -p strings/0x409
echo lumia950xl > strings/0x409/serialnumber
echo Debian > strings/0x409/manufacturer
echo "Lumia 950 XL" > strings/0x409/product
mkdir -p configs/c.1/strings/0x409
echo NCM > configs/c.1/strings/0x409/configuration
mkdir -p functions/ncm.usb0
echo 02:09:50:00:00:01 > functions/ncm.usb0/dev_addr
echo 02:09:50:00:00:02 > functions/ncm.usb0/host_addr
ln -s functions/ncm.usb0 configs/c.1/
for i in $(seq 1 30); do
UDC=$(ls /sys/class/udc 2>/dev/null | head -n1)
[ -n "$UDC" ] && break
sleep 1
done
[ -n "$UDC" ] || { echo "usb-gadget: no UDC found" >&2; exit 1; }
echo "$UDC" > UDC

# Workaround: when the gadget is bound at boot, DWC3 stays "not attached"
# (DCTL RUN_STOP = 0). A soft disconnect/connect starts it. Cause unknown.
sleep 2
if [ "$(cat /sys/class/udc/$UDC/state)" = "not attached" ]; then
echo disconnect > /sys/class/udc/$UDC/soft_connect
sleep 1
echo connect > /sys/class/udc/$UDC/soft_connect
fi
```

The last block works around a controller that does not start by itself after the gadget is bound at boot (see [Known issues](#14-known-issues)). It only acts if the UDC is still `not attached` two seconds after binding.

```
sudo chmod 755 /mnt/lumia-root/usr/local/sbin/usb-gadget.sh
```

`/mnt/lumia-root/etc/systemd/system/usb-gadget.service`:

```
[Unit]
Description=USB NCM gadget
After=sys-kernel-config.mount
Requires=sys-kernel-config.mount
Before=systemd-networkd.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/usb-gadget.sh

[Install]
WantedBy=multi-user.target
```

`/mnt/lumia-root/etc/systemd/network/50-usb0.network`:

```
[Match]
Name=usb0

[Network]
Address=172.16.42.1/24
DNS=1.1.1.1
DNS=9.9.9.9
DHCPServer=yes

[DHCPServer]
PoolOffset=10
PoolSize=10
EmitDNS=no
EmitRouter=no

[DHCPServerStaticLease]
MACAddress=02:09:50:00:00:02
Address=172.16.42.2

[Route]
Gateway=172.16.42.2
Metric=1024
```

- `[DHCPServerStaticLease]`: the PC side (MAC `…:02`) always gets `172.16.42.2`, outside the normal pool `.11`-`.20`.
- `[Route]` with `Metric=1024`: internet over USB through the PC, as a fallback. Wi-Fi ([12.5](#125-wi-fi)) gets metric 600 from NetworkManager and wins whenever it is connected. Without `Metric=`, networkd uses 0 and USB would always win. SSH over USB to `172.16.42.1` uses the direct route `172.16.42.0/24` and works either way.
- `DNS=`: DNS servers for when the phone is on USB only. Do **not** add `Domains=~.`: it would send every DNS query over `usb0` only, and since the gadget does not notice when the cable is unplugged (see [Known issues](#14-known-issues)), name resolution then fails on Wi-Fi.
- This only reaches the internet once the PC shares its connection ([12.2](#122-internet-over-usb)); until then SSH over USB works as before.
- `EmitRouter=no` keeps the phone from becoming the PC's default gateway.

Enable the services directly on the mounted rootfs:

```
sudo systemctl --root=/mnt/lumia-root enable usb-gadget.service systemd-networkd.service ssh.service
```

### 10.6 Unmount

```
sync
sudo umount /mnt/lumia-root
udisksctl power-off -b /dev/sdX
```

---

## 11. GRUB: Linux boot entries

The GRUB built into `bootaa64.efi` only loads the menu from the SD card. The real boot entries live in `/boot/grub/grub.cfg` on the rootfs, so they can be changed without rebuilding GRUB. A fallback entry stays built in, in case the SD menu is missing.

Replace `~/lumia950xl/grub/grub-embed.cfg`:

```
set timeout=10
search --no-floppy --label lumia-root --set=root
if [ -f /boot/grub/grub.cfg ]; then
configfile /boot/grub/grub.cfg
fi
menuentry "Fallback: Debian (SD, debug)" {
linux /boot/Image root=PARTLABEL=lumia-root rootwait rw acpi=no console=tty0 loglevel=8 ignore_loglevel clk_ignore_unused pd_ignore_unused regulator_ignore_unused initcall_debug
devicetree /boot/cityman.dtb
}
menuentry "Reboot" {
reboot
}
menuentry "Back to UEFI menu" {
fwsetup
}
```

Build and copy as in [6.1](#61-build-a-standalone-grub-linux) and [6.2](#62-copy-to-the-efiesp).

Create the menu on the SD card (still mounted at `/mnt/lumia-root`):

```
sudo mkdir -p /mnt/lumia-root/boot/grub
sudo nano /mnt/lumia-root/boot/grub/grub.cfg
```

Content:

```
set timeout=10
set default=0
search --no-floppy --label lumia-root --set=root
menuentry "Debian (SD)" {
linux /boot/Image root=PARTLABEL=lumia-root rootwait rw acpi=no console=tty0 consoleblank=60 quiet
devicetree /boot/cityman.dtb
}
menuentry "Debian (SD, debug)" {
linux /boot/Image root=PARTLABEL=lumia-root rootwait rw acpi=no console=tty0 loglevel=8 ignore_loglevel initcall_debug
devicetree /boot/cityman.dtb
}
menuentry "Reboot" {
reboot
}
menuentry "Back to UEFI menu" {
fwsetup
}
```

Later changes to the boot entries: edit `/boot/grub/grub.cfg` on the phone, no GRUB rebuild needed.

### Kernel parameters

| Parameter | Why |
|---|---|
| `root=PARTLABEL=lumia-root` | Root by **GPT partition name**. ⚠️ `root=LABEL=…` does **not** work without an initramfs: the kernel cannot resolve filesystem labels and panics with `VFS: Unable to mount root fs on unknown-block(0,0)`. |
| `rootwait` | Wait until the SD card is detected. |
| `rw` | Mount root read-write. |
| `acpi=no` | Use the device tree, not the Windows ACPI tables provided by the UEFI. |
| `console=tty0` | Kernel messages on the framebuffer console. |
| `consoleblank=60` | Normal entry only: blank the text console after 60 s without input, so that it does not burn into the AMOLED display. |
| `quiet` | Normal entry only: show only warnings and errors on the console (console loglevel 4); `dmesg` and the journal still have everything. The kernel tree logs about 2000 lines per suspend; printing them on the framebuffer console after a resume took about 9 s, with `quiet` the resume takes about 0.6 s. |
| (no `clk_ignore_unused`) | Not needed: checked by booting once without it and with `trace_event=clk:clk_disable tp_printk`. At boot the kernel switches off PCIe0, the USB 3 PHY, the unused USB HS controller and clocks of hardware without a running driver yet (modem, audio DSP, codec master clock, video); display, Wi-Fi, Bluetooth, touch, USB networking and suspend keep working. The built-in fallback entry keeps it. |
| (no `pd_ignore_unused`) | Not needed: the only power domains it kept on are `oxili_cx_gdsc` (always-on in the clock driver for this board) and the unused `pcie_0` (stays on anyway, see patch 0203). Tested with Wi-Fi, Bluetooth and suspend. The built-in fallback entry keeps it. |
| (no `regulator_ignore_unused`) | Not needed since patch 0505: without it the kernel switched off the CPU rails `s8`/`s11` 30 s after boot, because no driver enables them. The built-in fallback entry keeps it. |
| (no `initcall_blacklist`) | Earlier versions of this guide blocked `qcom_iommu_init` (hard reset in the IOMMU probe) and `msm_drm_register` (hang in the display probe). With the display patches (03xx) both run; `msm` is a module and loads at boot once its firmware is installed ([12.6](#126-display-driver-msm)). Tested with both entries. |
| `loglevel=8 ignore_loglevel initcall_debug` | Debug entry only: print every initcall with its return value. Shows exactly where a boot hangs. |

`search --label` in GRUB works with filesystem labels; that is how GRUB finds `/boot/Image` and `/boot/grub/grub.cfg` on the SD card.

---

## 12. First boot

### 12.1 Boot and log in

1. Insert the SD card into the phone.
2. Reboot → **Volume Down** → GRUB → "Debian (SD)".

Expected: kernel messages, then `Debian GNU/Linux 13 lumia950xl tty1` and a login prompt on the display. The UEFI's Microsoft logo stays in the background.

Expected and harmless messages at this stage:

| Message | Meaning |
|---|---|
| `sync_state() pending due to …gpu / …mdss` | Clock and interconnect drivers keep their state until `msm` is loaded ([12.6](#126-display-driver-msm)). Intended. |
| `… returned -517` / `deferred probe pending` | "Try again later"; some drivers wait for others (e.g. sound). |
| `Bluetooth: hci0: … tx timeout` / `Reading QCA version information failed (-110)` | Bluetooth not working yet. |
| `Direct firmware load for qcadsp8994.mbn failed with error -2` | ADSP firmware not installed. |
| `clk: Disabling unused clocks`, `PM: genpd: Disabling unused power domains` | The kernel switches off clocks and power domains no driver uses. Intended. |
| Wrong date/time (e.g. April) | The hardware clock cannot be used (see [Known issues](#14-known-issues)). Fixed in [12.3](#123-time-systemd-timesyncd). |

**SSH over USB:** connect the phone to the PC with the USB cable. About 40 seconds after the kernel starts, the PC shows a new network adapter (`dmesg`: `cdc_ncm … enx020950000002: renamed from usb0`) and gets the address `172.16.42.2` via DHCP. Then log in from the PC:

```
ip -br addr | grep 172.16.42
ssh <user>@172.16.42.1
```

The login takes a few seconds (the CPU runs at the firmware clocks, see [Known issues](#14-known-issues)).

Optional: log in with your SSH key instead of the password (asks for the password one last time):

```
ssh-copy-id <user>@172.16.42.1
```

**Shut down:** short-press the power key, or `sudo poweroff` over SSH. systemd-logind shuts the phone down cleanly.

### 12.2 Internet over USB

The phone has no other network yet. The PC can share its internet connection over the USB cable: it forwards the phone's traffic and replaces the sender address with its own (NAT). The phone side is already set up by the network file in [10.5](#105-usb-networking-ncm-gadget-needs-the-usb-patches-01xx) (gateway `172.16.42.2` with metric 1024, DNS). Once Wi-Fi works ([12.5](#125-wi-fi)) this is only needed when there is no Wi-Fi. Only the PC needs the commands below, and they are temporary: run them again after every PC reboot.

On the **PC**, find the interface the PC uses for the internet:

```
ip route show default
```

Below, `wlp0s20f3` stands for it (the word after `dev`). Replace it with yours.

Check whether IP forwarding is already on (`1`); if it shows `0`, turn it on:

```
cat /proc/sys/net/ipv4/ip_forward
sudo sysctl -w net.ipv4.ip_forward=1
```

Add a NAT rule in a table of its own, so it can be removed in one step:

```
sudo nft add table ip lumia-nat
sudo nft add chain ip lumia-nat postrouting '{ type nat hook postrouting priority srcnat ; }'
sudo nft add rule ip lumia-nat postrouting ip saddr 172.16.42.0/24 oifname "wlp0s20f3" masquerade
```

**If Docker runs on the PC**, it sets the forwarding policy to `DROP` (check: `sudo iptables -S FORWARD | head -n 1` shows `-P FORWARD DROP`). Allow the phone's traffic in Docker's chain for user rules:

```
sudo iptables -I DOCKER-USER -s 172.16.42.0/24 -o wlp0s20f3 -j ACCEPT
sudo iptables -I DOCKER-USER -d 172.16.42.0/24 -i wlp0s20f3 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
```

Test on the **phone**:

```
ping -c 3 deb.debian.org
```

To remove the PC side before the next PC reboot (run the `iptables -D` lines only if you added the Docker rules; leave `ip_forward` alone if it was already `1`):

```
sudo nft delete table ip lumia-nat
sudo iptables -D DOCKER-USER -s 172.16.42.0/24 -o wlp0s20f3 -j ACCEPT
sudo iptables -D DOCKER-USER -d 172.16.42.0/24 -i wlp0s20f3 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
```

### 12.3 Time (systemd-timesyncd)

The hardware clock cannot be used (see [Known issues](#14-known-issues)), so the time has to come from the network. `systemd-timesyncd` gets it from an NTP server whenever the phone has internet, and saves it regularly and at shutdown. On the next boot, systemd starts from the saved time instead of a fixed date months in the past; without network the clock is then behind by the time the phone was off.

With internet over USB ([12.2](#122-internet-over-usb)), first set the time once from the PC, otherwise `apt` rejects the package lists as "not valid yet":

```
ssh -t <user>@172.16.42.1 "sudo date -u -s @$(date -u +%s)"
```

`$(date -u +%s)` is evaluated on the PC. Then on the phone:

```
sudo apt update
sudo apt install systemd-timesyncd
sudo timedatectl set-timezone Europe/Berlin
timedatectl
```

Expected: `NTP service: active`, `System clock synchronized: yes`. `RTC time` stays in 1970; that is correct. Use your own time zone instead of `Europe/Berlin`.

Once set up, the phone gets the exact time by itself on every boot, as soon as the PC shares its connection.

### 12.4 Locales

The `locales` package is already installed (step 9), but no locale is generated yet. Over SSH the PC passes its own `LANG` (for example `de_DE.UTF-8`), which then causes `setlocale` warnings. Generate English (system default, easier to search error messages) and your own language:

```
sudo sed -i -E 's/^# *(en_US\.UTF-8 UTF-8)/\1/; s/^# *(de_DE\.UTF-8 UTF-8)/\1/' /etc/locale.gen
sudo locale-gen
sudo update-locale LANG=en_US.UTF-8
locale -a
```

Replace `de_DE` with your language. `locale -a` must list both. After logging in again over SSH, `locale` shows no warnings.

### 12.5 Wi-Fi

The QCA6174 comes up by itself at boot (PCIe, `ath10k_pci` loaded by udev, see [8.4](#84-configure)) and shows up as `wlP1p1s0`. It needs firmware, and a program that joins networks. NetworkManager is used for that, because desktop and phone shells (GNOME, KDE, Phosh, `nm-applet`) talk to it. `usb0` stays with systemd-networkd ([10.5](#105-usb-networking-ncm-gadget-needs-the-usb-patches-01xx)). All steps on the phone, with internet over USB ([12.2](#122-internet-over-usb)).

**Firmware.** It is in `firmware-atheros`, in Debian's `non-free-firmware` section, which `debootstrap` does not enable. Check the sources first:

```
cat /etc/apt/sources.list
```

If it is the single line `deb http://deb.debian.org/debian trixie main`:

```
sudo sed -i 's/ trixie main$/ trixie main non-free-firmware/' /etc/apt/sources.list
sudo apt update
sudo apt install firmware-atheros
```

**Regulatory database.** `cfg80211` loads the Wi-Fi rules of your country from `regulatory.db` (package `wireless-regdb`, installed with NetworkManager below) and only accepts it with a valid signature. Debian points `regulatory.db` to a copy signed with Debian's own key, which only Debian's kernels know; this kernel knows the upstream keys. Switch to the upstream copy (its signature `regulatory.db.p7s` follows):

```
sudo apt install wireless-regdb
sudo update-alternatives --set regulatory.db /lib/firmware/regulatory.db-upstream
```

After the next boot, `sudo dmesg | grep regulatory` must not show `loaded regulatory.db is malformed or signature is missing/invalid`. Without it, only the restrictive world rules apply.

**Board data.** The QCA6174 reports no PCI subsystem IDs and has no board ID in its OTP, so `board-2.bin` from `firmware-atheros` has no entry for it, and ath10k falls back to the generic `board.bin`. The board data the phone was designed with is `bdwlan30.bin` from the Windows driver (8124 bytes, customer field `RM1085…`). It is not in this repository, because it is part of Microsoft's/Qualcomm's driver: take it from your own phone's MainOS partition. Patch 0204 gives the chip the variant `MS_Lumia_950XL`; a small `board-2.bin` with one entry under that name goes to `/lib/firmware/updates/`, which the firmware loader searches before `/lib/firmware`, so the package's files stay untouched.

On the PC, with the full eMMC image from [3.3](#33-full-emmc-backup-linux). Find the MainOS partition (`PARTLABEL` `MainOS`) and mount it read-only:

```
sudo losetup -r -P -f --show cityman-<IMEI>-stock-unlocked-<date>.img
lsblk -o NAME,SIZE,PARTLABEL /dev/loopN
mkdir /tmp/lumia-bd /tmp/lumia-bd/mainos
sudo mount -o ro /dev/loopNpM /tmp/lumia-bd/mainos
```

(`loopN` is the device `losetup` printed, `pM` the MainOS partition from `lsblk`.) Build `board-2.bin` with `ath10k-bdencoder` from qca-swiss-army-knife:

```
cd /tmp/lumia-bd
git clone -q --depth 1 https://github.com/qca/qca-swiss-army-knife.git
cp mainos/Windows/System32/Drivers/bdwlan30.bin .
printf '[\n    {"names": ["bus=pci,vendor=168c,device=003e,subsystem-vendor=0000,subsystem-device=0000,variant=MS_Lumia_950XL"], "data": "bdwlan30.bin"}\n]\n' > board-2.json
python3 qca-swiss-army-knife/tools/scripts/ath10k/ath10k-bdencoder -c board-2.json -o board-2.bin
python3 qca-swiss-army-knife/tools/scripts/ath10k/ath10k-bdencoder -i board-2.bin
```

Expected: one board, `BoardLength[0]: 8124`, `BoardCRC32[0]: 0385862e`. Copy it to the phone, then clean up on the PC:

```
scp board-2.bin <user>@172.16.42.1:~/
cd ~
sudo umount /tmp/lumia-bd/mainos
sudo losetup -d /dev/loopN
rm -rf /tmp/lumia-bd
```

On the phone:

```
sudo mkdir -p /lib/firmware/updates/ath10k/QCA6174/hw3.0
sudo mv ~/board-2.bin /lib/firmware/updates/ath10k/QCA6174/hw3.0/board-2.bin
```

After the next boot, `sudo dmesg | grep board_file` shows `board_file api 2` (the CRC there is the one of the whole `board-2.bin`, not of the board data) and no `failed to fetch board data` line before it.


**MAC address.** The Wi-Fi chip only carries the placeholder `00:03:7f:50:00:01` (it is also in the board data). The phone's own addresses are in the device provisioning partition (`DPP`, FAT, `QCOM/WLAN.PROVISION`: a 3-byte header, then 4 consecutive addresses); Windows reads the first one from there. A systemd `.link` file sets it when the interface appears, before NetworkManager uses it. It is a copy of `99-default.link` (a matching `.link` file replaces the default one completely, including the naming rules) with its own match and the address. On the phone, the DPP is mounted read-only and unmounted again:

```
P=$(udevadm info -q property -p /sys/class/net/wlP1p1s0 | sed -n 's/^ID_PATH=//p'); echo $P
sudo mkdir /mnt/dpp
sudo mount -o ro /dev/disk/by-partlabel/DPP /mnt/dpp
M=$(sudo od -A n -t x1 -j 3 -N 6 /mnt/dpp/QCOM/WLAN.PROVISION | tr -s ' ' ':' | sed 's/^://;s/:$//'); echo $M
sudo umount /mnt/dpp
sudo rmdir /mnt/dpp
sed -e "s|^OriginalName=\*|Path=$P|" -e "s|^MACAddressPolicy=.*|MACAddress=$M|" -e '/^#/d' /usr/lib/systemd/network/99-default.link | sed '/./,$!d' | sudo tee /etc/systemd/network/10-lumia-wlan.link
```

Expected: `P` is `platform-fc528000.pcie-pci-0001:01:00.0`, `M` starts with `5c:ca:1a`, and the file has `Path=` and `MACAddress=` lines. After the next boot, `ip link show wlP1p1s0` shows the new address (`permaddr 00:03:7f:50:00:01` stays visible). The router gives the phone a new IP address, because it sees a new device.

**NetworkManager.** First tell it to leave `usb0` alone, *before* installing it: it starts right after installation and would otherwise take over `usb0` and break the USB connection.

```
sudo mkdir -p /etc/NetworkManager/conf.d
printf '[keyfile]\nunmanaged-devices=interface-name:usb0\n' | sudo tee /etc/NetworkManager/conf.d/10-usb0-unmanaged.conf
printf '[connection]\nwifi.powersave = 2\n' | sudo tee /etc/NetworkManager/conf.d/20-wifi-powersave-off.conf
sudo apt install network-manager iw
nmcli dev status
```

Expected: `usb0` as `unmanaged`, `wlP1p1s0` as `wifi`, `disconnected`.

`wifi.powersave = 2` turns Wi-Fi power saving off. With power saving on, the firmware fetches frames buffered at the access point only about once a second, so pings to the phone take 150-800 ms (average about 350-400 ms) and SSH over Wi-Fi becomes sluggish. Power saving does save energy: about 100 mA at idle with the display on (-532 mA off, -436 mA on, measured with `current_now`). Setting the listen interval or turning QPower off explicitly in ath10k did not change the wake-up pattern; the cause is open. Earlier kernel versions also lost broadcast frames (ARP) with power saving on; that does not happen any more with the current setup.

**Join a network.** `--ask` asks for the password, so it does not end up in the shell history. NetworkManager saves the network and reconnects after every reboot.

```
nmcli dev wifi list
sudo nmcli dev wifi connect "YOUR-SSID" --ask
```

Getting an address via DHCP takes a few seconds. Then:

```
ip -4 addr show wlP1p1s0
ip route
sudo iw dev wlP1p1s0 get power_save
```

Expected: an address from your network, a default route via `wlP1p1s0` with metric 600 (before `usb0` with 1024), `Power save: off`. `iw` is in `/usr/sbin`, so as a normal user it needs `sudo`.

**SSH over Wi-Fi** from the PC, with the address from above:

```
ssh <user>@<phone-wifi-address>
```

The USB cable can be unplugged now.

---

### 12.6 Display driver (msm)

*(needs the display patches 03xx and `DRM_MSM=m`, see [8.4](#84-configure))*

`msm` drives the panel itself (1440x2560). It is a module. The kernel switches the UEFI's display off about 7 s after its start (patch 0311) and the display stays dark until `msm` is loaded. Load it early instead of waiting for udev; with this the console was there about 14 s after the kernel start:

```
echo msm | sudo tee /etc/modules-load.d/msm.conf
```

**GPU firmware** (`qcom/a420_pm4.fw`, `qcom/a420_pfp.fw`): in `firmware-qcom-soc`, `non-free-firmware` section (enabled in [12.5](#125-wi-fi)):

```
sudo apt install firmware-qcom-soc
ls /lib/firmware/qcom/a420*
```

If you followed an earlier version of this guide, remove the blacklist that kept `msm` from loading at boot:

```
sudo rm -f /etc/modprobe.d/zz-msm-manual.conf
```

Reboot.

Expected after boot: the console has switched to `msm` (`dmesg`: `Console: switching to colour frame buffer device 180x160`, `fb0: msmdrmfb frame buffer device`) and the console shows on the whole display. Check that the display SMMU reports no faults (no output expected):

```
sudo dmesg | grep -i -E "context fault|unhandled"
sudo dmesg | grep "fsr=" | grep -v "fsr=00000000"
```

**Turning the display off and on** *(needs patches 0302 and 0309)*. `setterm --blank force` blanks the console until it is explicitly unblanked (key presses do not wake it):

```
sudo sh -c 'TERM=linux setterm --blank force </dev/tty1 >/dev/tty1'
sleep 10
sudo sh -c 'TERM=linux setterm --blank poke </dev/tty1 >/dev/tty1'
sudo dmesg | grep -c "pp done time out"
```

Expected: the display stays black for 10 seconds and comes back with the console, and the count is `0`. While the display is off, the display hardware is powered down; it is powered up again, including the TrustZone restore of its secure configuration, only when the display is turned on. (`echo 1 > /sys/class/graphics/fb0/blank` works as well, but any key event turns the console back on. Without patch 0603 it came back at once although no key was pressed.)

**Display after suspend** *(needs patch 0310)*. The display is turned off before the system suspends and turned on again afterwards, with the console. See [12.10](#1210-suspend-s2idle).

### 12.7 Bluetooth

*(needs the Bluetooth patches 04xx and Bluetooth as modules, see [8.4](#84-configure))*

`hci_uart` loads at boot and sets up the QCA6174 Bluetooth controller (`hci0`) with `qca/rampatch_00440302.bin` and `qca/nvm_00440302.bin`. Check:

```
sudo dmesg | grep -E "hci0"
```

Expected: `QCA Downloading qca/rampatch_00440302.bin`, `QCA Downloading qca/nvm_00440302.bin`, `QCA setup on UART is completed`, no `tx timeout` and no `Failed to request file`.

**BlueZ:**

```
sudo apt install bluez
```

**Address.** The controller only has the placeholder address from the NVM file, so the kernel keeps it *unconfigured* (`sudo btmgmt info` shows `Index list with 0 items`) until it gets a real one. The kernel takes it from the device tree (`local-bd-address`, normally filled in by a bootloader); the phone's own address is in the DPP partition (`QCOM/BT.PROVISION`: 2-byte header, then the address). Write it into the installed device tree, in the reversed byte order the property uses. On the phone:

```
sudo apt install device-tree-compiler
N=$(dirname $(sudo find /sys/firmware/devicetree/base -path '*bluetooth*' -name compatible -exec grep -l qca6174-bt {} +) | sed 's|^/sys/firmware/devicetree/base||'); echo $N
sudo mkdir -p /mnt/dpp
sudo mount -o ro /dev/disk/by-partlabel/DPP /mnt/dpp
B=$(sudo od -A n -t x1 -j 2 -N 6 /mnt/dpp/QCOM/BT.PROVISION | awk '{for(i=NF;i>0;i--) printf "%s ", $i}'); echo $B
sudo umount /mnt/dpp
sudo rmdir /mnt/dpp
sudo fdtput -t bx /boot/cityman.dtb $N local-bd-address $B
sudo fdtget -t bx /boot/cityman.dtb $N local-bd-address
```

Expected: `N` is `/soc@0/serial@f995e000/bluetooth`, `B` ends with `ca 5c` (the address `5C:CA:…` reversed), `fdtget` prints the same bytes. ⚠️ Repeat this after every new `cityman.dtb` ([10.2](#102-kernel-and-device-tree)). After the next boot:

```
sudo btmgmt info
bluetoothctl list
```

Expected: `hci0: Primary controller` with your address and empty `missing options`, and the controller in `bluetoothctl list`.

**Pair a device.** Run the scan and the pairing in the same `bluetoothctl` session (devices found by a scan are forgotten shortly after it ends), with the other device visible:

```
bluetoothctl
```

Then, inside `bluetoothctl`: `agent on`, `default-agent`, `scan on` (wait for the device's `[NEW] Device XX:XX:… name` line), `pair XX:XX:…`, confirm the passkey on both devices (`yes`), `scan off`, `info XX:XX:…` (expected: `Paired: yes`, `Bonded: yes`), `quit`. For headphones also `trust XX:XX:…`, so that they may connect by themselves later.

**Headphones that connect by themselves.** Set `Client = false` in the `[GATT]` section of `/etc/bluetooth/main.conf`:

```
sudo sed -i 's/^\[GATT\]$/&\nClient = false/' /etc/bluetooth/main.conf
grep -A1 '^\[GATT\]' /etc/bluetooth/main.conf
sudo systemctl restart bluetooth
```

Expected: `Client = false` below `[GATT]`. BlueZ (5.82) otherwise searches every device that connects to the phone for GATT services and at the end writes its `Client Supported Features`. The headphones tested here (Marshall Motif II A.N.C.) never answer that write and go silent within 77 ms; the link ends with `Connection Timeout`, they connect again, and so on about every 10 seconds, without a sound output. Seen in all seven recorded connections, gone with this setting. It only concerns devices that connect to the phone, not those the phone connects to.

**Sound and voice over Bluetooth** need PipeWire 1.6 and WirePlumber from backports with the files in `ucm2/` ([12.13](#1213-audio)), an experimental feature of BlueZ, and the files in `wireplumber/`. On the phone, with `wireplumber/` copied to `/tmp`:

```
sudo sed -i 's/^\[General\]$/&\nKernelExperimental = a6695ace-ee7f-4fb9-881a-5fac66c629af/' /etc/bluetooth/main.conf
grep '^KernelExperimental' /etc/bluetooth/main.conf
sudo systemctl restart bluetooth
sudo mkdir -p /etc/wireplumber/wireplumber.conf.d /usr/local/share/wireplumber/scripts
sudo cp /tmp/wireplumber/wireplumber.conf.d/*.conf /etc/wireplumber/wireplumber.conf.d/
sudo cp /tmp/wireplumber/scripts/*.lua /usr/local/share/wireplumber/scripts/
systemctl --user restart wireplumber
```

Expected: one line `KernelExperimental = a6695ace-…`. It lets BlueZ tell the kernel which codec a call uses.

- `50-bluetooth-ohne-anmeldung.conf`: WirePlumber handles Bluetooth only for a user who is logged in at the screen. Over SSH, without a graphical session, there would be no Bluetooth sound. Remove it once a desktop runs.
- `51-bluetooth-telefon.conf`: the phone offers itself as a phone (music source and hands-free gateway) with the usual codecs. The default is every role and codec PipeWire knows. Tested with this file; whether it works without it is not tested.
- `52-bluetooth-voice.conf` and `bluetooth-voice.lua`: music goes to the Bluetooth chip through BlueZ, voice does not. It has its own PCM interface between the ADSP and the chip, as in Windows. WirePlumber opens the voice link; the script connects the headset with the sound card (`hw:0,3` out, `hw:0,4` in) and sets the control `AUX PCM SampleRate` to 8000 (CVSD) or 16000 (mSBC), the codec the headset chose.

As soon as a program records from the headset, the phone changes from music to voice, and back afterwards. In voice mode the headset plays in telephone quality.

Tested with the Marshall Motif II A.N.C.: they connect when taken out of the case, the sound moves to them and back to the loudspeaker when they are put away, left and right are correct. Voice in both directions with mSBC (16 kHz), and the change between music and voice. The very first sound after connecting can be missing. ⚠️ Not tested: a headset with CVSD (8 kHz) through PipeWire (only in an emulation with the drivers of this kernel), a voice link that the headset opens, phone calls (there is no modem support yet), keyboards, networking over Bluetooth.

### 12.8 Touchscreen

*(nothing to patch or configure: the device tree node comes from EpicLPer's kernel tree, the RMI4 driver is built in by `mmo_defconfig`)*

The Synaptics S3708 touch controller sits on `blsp1_i2c1` at address `0x4b` and is driven by `rmi4_i2c`. Check:

```
sudo dmesg | grep -i rmi4
grep -A4 "Synaptics S3708AR" /proc/bus/input/devices
```

Expected: `rmi4_f01: found RMI device, manufacturer: Synaptics, product: S3708AR`, and an input device `Synaptics S3708AR` with an `eventN` handler.

**Test touches** with `evtest`, which prints every touch with its coordinates:

```
sudo apt install evtest
E=$(grep -l "Synaptics S3708AR" /sys/class/input/event*/device/name | sed 's|/device/name||;s|.*/||'); echo $E
sudo evtest /dev/input/$E
```

Expected: `ABS_MT_POSITION_X` 0-1439 and `ABS_MT_POSITION_Y` 0-2559 (the panel's 1440x2560), `INPUT_PROP_DIRECT`. Tested: a tap at the top left gives about (73, 120), one at the bottom right about (1282, 2474), so the origin is at the top left of the portrait display and the axes are not swapped; two fingers show up in separate slots (`ABS_MT_SLOT` 0 and 1). Stop `evtest` with Ctrl+C.

### 12.9 GPU (Adreno 430)

*(nothing to patch or configure: the A430 bring-up, GPU SMMU and device tree come from EpicLPer's kernel tree; `msm` is a module, see [8.4](#84-configure))*

`msm` binds the GPU together with the display and loads `qcom/a420_pm4.fw` and `qcom/a420_pfp.fw` (the A430 uses the A420 microcode, from `firmware-qcom-soc`). Check:

```
sudo dmesg | grep -E "a420_p|fdb00000.gpu"
ls /dev/dri/
```

Expected: `loaded qcom/a420_pm4.fw`, `loaded qcom/a420_pfp.fw`, `bound fdb00000.gpu`, and `card0` plus `renderD128`.

The GPU itself is only powered up when a program opens it for the first time. Test with Mesa (freedreno), as a user in the groups `video` and `render` ([10.4](#104-user)):

```
sudo apt install mesa-utils kmscube
eglinfo -B -p surfaceless
timeout 15 kmscube
sudo dmesg | tail -30
```

Expected: renderer `FD430` (OpenGL 3.1, OpenGL ES 3.1; not `llvmpipe`), a spinning cube on the display for 15 seconds, and no new kernel messages (no `fault`, `hang`, `timeout`, `recover`). Tested: `kmscube` ran at about 30 fps in one run and about 50 fps in another (cause of the difference not examined).

The GPU is powered only when it is first opened, so the GPU SMMU must not be started before that. With patch 0308 the boot log has no `oxili_gfx3d_clk status stuck at 'off'` warnings (`sudo dmesg | grep -c "stuck at 'off'"` prints `0`), and with `DEVFREQ_THERMAL` ([8.4](#84-configure)) no `Couldn't register GPU cooling device`.

### 12.10 Suspend (s2idle)

*(needs patches 0104, 0105, 0203, 0310, 0501 and 0503; Wi-Fi, Bluetooth, display and touch as in 12.5-12.8)*

Only `s2idle` ("freeze") is offered (`cat /sys/power/mem_sleep` shows `[s2idle]`). **Unplug the USB cable first**: while a cable is connected, the USB controller blocks suspend (`Abort PM suspend!! (USB is outside LPM)`), as in the vendor kernel. Test over Wi-Fi (`ssh <user>@<Wi-Fi address>`), with a wakeup by the RTC after 20 seconds:

```
grep -H . /sys/class/extcon/*/state
sudo systemd-run --unit=s2idle-test --collect rtcwake -m freeze -s 20
```

Wait a minute, reconnect if needed, then:

```
sudo dmesg | grep -E "PM: suspend (entry|exit)|Abort PM|WARNING|SError"
cat /sys/power/suspend_stats/success
ip -br link show wlP1p1s0
```

Expected: `USB=0` before the test; the display goes off and comes back by itself after about 20 seconds, with the console; `dmesg` shows `suspend entry (s2idle)` and `suspend exit`, and no `Abort`, `WARNING` or `SError`; the success counter has gone up; `wlP1p1s0` is `UP` again. The kernel clock stops while the phone sleeps, so the timestamps in `dmesg` do not show the 20 seconds of sleep. The detailed `talkman-pm` trace of every suspend step is at debug level since patch 0506 (needs `CONFIG_DYNAMIC_DEBUG` to switch it on).

What happens during the sleep: the display is off, the GPU stays powered (as before), the PCIe controller and the Wi-Fi link stay up with their power domain in retention (patch 0203), the USB clocks stay on (the controller only goes to its low-power state with a cable connected). The CPUs reach their deepest idle state (A53: power collapse, A57: retention), but the L2 caches, the clusters and the rest of the SoC do not go to sleep, so the RPM never switches off the crystal or lowers the voltages. Power in `s2idle` is not reliably measured yet. Runs of 30 minutes gave between about 74 and 420 mA by the gauge's `charge_now`, but the gauge loses charge much faster at a lower state of charge (for example 74 mA at 51 → 49 %, 525 mA at 34 → 29 %), so runs at different charge levels cannot be compared, and an earlier comparison with and without the `*_ignore_unused` parameters is not conclusive. Awake with display and Wi-Fi on the phone draws about 0.6 A (summed `current_now`).

Before patch 0506 the `talkman-pm` trace put about 2000 lines into the log for every suspend; without `quiet` in the boot entry ([11](#11-grub-linux-boot-entries)) the console printed them after the resume, which took about 9 s. With `quiet` the resume took about 0.6 s.

### 12.11 Sensors

*(IMU needs patches 0601 and 0602 and `INV_ICM20628` ([8.4](#84-configure)); the magnetometer mount matrix is in 0602; the barometer needs nothing)*

| Sensor | Chip | Bus, address | IIO name | Driver |
|---|---|---|---|---|
| Accelerometer, gyroscope, temperature | InvenSense, ICM-20628 class (`WHO_AM_I` `0xab`, exact part unknown) | `blsp1_i2c5`, `0x68` | `icm20628` | `inv_icm20628` (patch 0601) |
| Magnetometer | AKM AK09912 | `blsp1_i2c5`, `0x0c` | `2-000c` | `ak8975` |
| Barometer | Murata ZPA2326 | `blsp1_i2c5`, `0x5c` | `zpa2326` | `zpa2326` |

Under Windows the ADSP reads these sensors (its firmware `qcadsp8994.mbn` has drivers for InvenSense, AK09911/AK09912 and ZPA2326). Linux reads them directly over I2C. All three are powered from `lvs2` (1.8 V); the drivers switch it off when nobody reads them (runtime PM).

**Why not MPU6500:** the device tree named the IMU `invensense,mpu6500`, but `inv_mpu6050` read `0x00` from the MPU `WHO_AM_I` register (`0x75`) and refused it. The chip has the banked register map of InvenSense's ICM-20628 class: four banks selected through register `0x7f`, `WHO_AM_I` at bank 0 register `0x00` (here `0xab`), power-on values `PWR_MGMT_1` `0x41`, bank 2 `GYRO_CONFIG_1` and `ACCEL_CONFIG` `0x01`. InvenSense's own GPL driver for this class ([`inv_mpu/inv530`](https://github.com/antmicro/tx2-deep-learning-kit-bsp/tree/master/kernel/kernel-4.4/drivers/iio/imu/inv_mpu/inv530), parts ICM-20628, ICM-20645, ICM-20630) reads the sensors only through the on-chip DMP; patch 0601 uses the raw output registers instead (accelerometer `0x2d`, gyroscope `0x33`, temperature `0x39`), so no DMP firmware is needed. No public table maps `0xab` to a part number.

Check:

```
grep -H . /sys/bus/iio/devices/*/name
D=$(dirname $(grep -lx icm20628 /sys/bus/iio/devices/*/name)); echo $D
for a in x y z; do echo "$a $(awk -v r=$(cat $D/in_accel_${a}_raw) -v s=$(cat $D/in_accel_scale) 'BEGIN{printf "%.2f m/s2", r*s}')"; done
awk -v r=$(cat $D/in_temp_raw) -v o=$(cat $D/in_temp_offset) -v s=$(cat $D/in_temp_scale) 'BEGIN{printf "%.1f C\n", (r+o)*s/1000}'
cat $(dirname $(grep -lx 2-000c /sys/bus/iio/devices/*/name))/in_mount_matrix
```

Expected: the names `icm20628`, `2-000c` and `zpa2326` in the list; with the phone lying flat, display up, `z` about +9.8 m/s² and `x`, `y` near 0; a temperature of 25-40 °C; the matrix `-1, 0, 0; 0, 1, 0; 0, 0, -1`.

**Axes** (Linux convention, looking at the display: X to the right, Y to the top edge, Z out of the display). Tested on the IMU: lying flat display up `z` 9.38 m/s², standing on the bottom edge `y` 9.87 m/s², standing on the left edge (right edge up) `x` 9.92 m/s², a counter-clockwise turn on the table gives positive `z` rotation (up to about 1.1 rad/s). So the IMU needs no mount matrix (Windows `SEN1.AROT`/`GROT` are identity too).

For the magnetometer, the vertical part of the Earth field was read with each axis pointing up and then down (the difference cancels the phone's own magnetic offset): X +0.83 G, Y -1.07 G, Z +0.77 G. Pointing up should give a negative difference (the field points down in Europe), so X and Z are inverted; patch 0602 describes this as the mount matrix (as Windows `SEN1.MROT`). The matrix does not change the raw values: programs such as `iio-sensor-proxy` apply it. The large constant part of the readings (for example `y` about -1.4 G in every position) comes from magnets and steel in the phone and has to be calibrated by software.

Not yet done for the IMU: buffered reading (FIFO), the interrupt line and the sample rate setting; values are read on demand.

### 12.12 USB-C (UC120)

*(needs patches 0701-0703 and `SPMI_PMIC_CLKDIV=y` ([8.4](#84-configure)); host mode also 0106, 0507 and 0704)*

The USB-C port is handled by the UC120, a Lattice iCE5LP2K FPGA on `blsp2_spi4`. Microsoft's UEFI loads its logic at every boot; Linux only drives it. It detects the cable and its orientation, reads the current the charger offers on the CC pin and carries the USB PD messages. The phone only charges at 5 V, but it speaks USB PD: a PD charger that gets no answer resets the connection and switches VBUS off again and again.

**Calibration.** The phone's own values are in the DPP partition (`MMO/ice5lp_2k_cal.bin`, 11 bytes: a version byte and 10 values). Microsoft's driver writes them to the chip at start-up; the Linux driver loads them as firmware. On the phone, the DPP is mounted read-only and unmounted again:

```
sudo mkdir -p /mnt/dpp /lib/firmware/lattice
sudo mount -o ro /dev/disk/by-partlabel/DPP /mnt/dpp
sudo cp /mnt/dpp/MMO/ice5lp_2k_cal.bin /lib/firmware/lattice/
sudo umount /mnt/dpp
sudo rmdir /mnt/dpp
ls -l /lib/firmware/lattice/
```

After a reboot without a cable:

```
sudo dmesg | grep uc120
sudo cat /sys/kernel/debug/clk/blsp2_qup4_spi_apps_clk_src/clk_rate
```

Expected: `applied lattice/ice5lp_2k_cal.bin`, no `init failed`; `4800000`. Connect a USB-C PD charger and wait 5 seconds:

```
ls /sys/class/typec
grep . /sys/class/typec/port0/{power_role,data_role,power_operation_mode,orientation}
sudo dmesg | grep -E "uc120|USB (present|gone|source)"
```

Expected: `port0` and `port0-partner`; `[sink]`, `[device]`, `usb_power_delivery`, `normal` or `reverse`; `PD source: ... offers` followed by `PD contract: 5 V, ... mA`. Two things look like errors but are normal:

- With a USB-A-to-C cable or a charger without USB PD: one `PD hard reset 1`, because no offer arrives within 500 ms (Microsoft's driver does the same), and `power_operation_mode` is `default` or the current from the CC pin.
- After booting with a PD charger connected: one `PD hard reset 1` with `USB gone` and `USB present` about 2 seconds later, then the contract.

After a source collapsed under load the phone limits it to 1 A until it is unplugged for more than 3 seconds (`USB source collapsed, limiting it to 1000 mA`), as Microsoft's battery manager does.

**Host mode** (USB stick, keyboard, hub). Tested with a USB stick and a keyboard (details in [Known issues](#14-known-issues)). When a device is attached, the phone switches its 5 V boost on, connects it to VBUS and becomes USB host, in the order and with the delays of Microsoft's driver. It offers 900 mA. A hub with its own charger may ask to supply the phone; the phone then charges and stays the host.

Connect a USB stick and check:

```
sudo dmesg | grep -E "uc120|usb [0-9]|usb-storage" | tail -n 12
grep . /sys/class/typec/port0/{power_role,data_role}
lsblk
```

Expected: `supplying VBUS` and `USB host`; `new high-speed USB device`; `[source]` and `[host]`; the stick as `sda`. After unplugging: `USB device`, and `[sink]`, `[device]`.

- The phone never switches its 5 V on when something else already supplies VBUS (`VBUS comes from the device`).
- Below 3.5 V battery voltage it does not supply a device (`battery too low to supply VBUS`), and below 3.4 V it stops (`battery low, VBUS off`). Both limits are ours, not Microsoft's: the boost can pull a weak battery down until the phone resets.
- USB networking to the PC ([10.5](#105-usb-networking-ncm-gadget-needs-the-usb-patches-01xx)) is off in host mode; the kernel starts the gadget again afterwards.
- High-speed (USB 2.0) only.
- A USB-C-to-A adapter alone already counts as a device: the phone supplies 5 V as long as it is plugged in.

### 12.13 Audio

*(needs patches 0801-0805 and `QCOM_Q6V5_PAS=m`, see [8.4](#84-configure).)*

The audio DSP (ADSP) feeds the loudspeaker amplifier (TAS2553) over I2S and the codec (WCD9330: headphones, earpiece, microphones) over SLIMbus. There is one loudspeaker; its amplifier plays the average of left and right.

**Firmware.** `qcadsp8994.mbn` (the program of the ADSP) and `Speaker_cal_8994.acdb` (settings for the loudspeaker) are Microsoft's/Qualcomm's and not in this repository. Take them from your own phone's MainOS partition; `ntfscat` only reads it. On the phone:

```
sudo apt install ntfs-3g alsa-utils
sudo ntfscat /dev/disk/by-partlabel/MainOS Windows/System32/qcadsp8994.mbn > /tmp/qcadsp8994.mbn
sudo install -D -m 644 /tmp/qcadsp8994.mbn /lib/firmware/qcom/msft/cityman/qcadsp8994.mbn
sudo ntfscat /dev/disk/by-partlabel/MainOS Windows/System32/Speaker_cal_8994.acdb > /tmp/Speaker_cal_8994.acdb
sudo install -m 644 /tmp/Speaker_cal_8994.acdb /lib/firmware/qcom/msft/cityman/
```

After a reboot, `cat /sys/class/remoteproc/remoteproc*/{name,state}` shows `adsp` as `running`, and `aplay -l` the card `cityman-speaker` (the user must be in the group `audio`). `sudo dmesg | grep "speaker compressor"` shows `topology 0x10317, 10 parameters, 3 bands on`.

**Loudspeaker.** Connect the playback device to the amplifier and set the gain. 13 is 6 dB; the range is 0 (-7 dB) to 22 (15 dB, what Windows uses, only with the compressor):

```
amixer -c 0 cset name='QUAT_MI2S_RX Audio Mixer MultiMedia1' on
amixer -c 0 cset name='Speaker Driver Playback Volume' 13
aplay -D plughw:0,0 /usr/share/sounds/alsa/Front_Center.wav
```

Both settings survive a reboot (`alsa-utils` stores them).

**Compressor.** Windows gives the amplifier 15 dB. To allow that without overloading the small speaker, the kernel uses a compressor of the ADSP firmware (patch 0803): what is louder than -15 dBFS is compressed 20:1, separately for low, middle and high tones. The values come from Microsoft's calibration file, but the compressor is switched off in it; using it is our addition. If the file is missing or the ADSP refuses the compressor, the kernel limits the gain to 13 (6 dB; our own careful limit, not a value from a data sheet) and logs `speaker compressor off, volume limited`. Quiet passages stay as they are. Measured on the phone with a loud 900 Hz tone: 3.7 dB less; the same module of the firmware, run in an emulator on the PC, gives 3.6 dB (900 Hz lies between two bands), and about 7 dB at 150 Hz.

**Headphones.** Music plays with patch 0804. The codec starts a moment after the ADSP, and the sound card waits for it. `sudo dmesg | grep "9.6 MHz"` shows whether it gets its clock (`9.6 MHz clock ok`). Connect the playback device to it:

```
amixer -c 0 cset name='SLIMBUS_0_RX Audio Mixer MultiMedia1' on
amixer -c 0 cset name='SLIM RX1 MUX' AIF1_PB
amixer -c 0 cset name='SLIM RX2 MUX' AIF1_PB
amixer -c 0 cset name='RX1 MIX1 INP1' RX1
amixer -c 0 cset name='RX2 MIX1 INP1' RX2
amixer -c 0 cset name='CLASS_H_DSM MUX' DSM_HPHL_RX1
amixer -c 0 cset name='HPHL DAC Switch' on
amixer -c 0 cset name='RX1 Digital Volume' 54
amixer -c 0 cset name='RX2 Digital Volume' 54
```

`RX1` is left, `RX2` right; 54 is -30 dB, 84 is 0 dB. ⚠️ Start low, before you put the headphones on. Playback runs only with a plug in the jack. Tested: left and right are correct, music is clean up to 0 dB (very loud).

**Earpiece and microphones.** Patch 0805 adds them. The headset works: a plug with a microphone is recognized (`sudo dmesg | grep jack:`) and records. The earpiece plays clean speech up to the highest level tested (74, -10 dB). It takes the place of the headphones, both together do not work:

```
amixer -c 0 cset name='HPHL DAC Switch' off
amixer -c 0 cset name='SLIM RX2 MUX' ZERO
amixer -c 0 cset name='DAC1 Switch' on
amixer -c 0 cset name='RX1 Digital Volume' 54
```

Recording uses its own device, `plughw:0,1`. This connects the main microphone; for the others use `DEC3`/`DMIC3` and so on (table below), for the headset `DEC5`/`ADC2`:

```
amixer -c 0 cset name='MultiMedia2 Mixer SLIMBUS_0_TX' on
amixer -c 0 cset name='AIF1_CAP Mixer SLIM TX7' on
amixer -c 0 cset name='DEC1 MUX' DMIC1
amixer -c 0 cset name='SLIM TX7 MUX' DEC1
arecord -D plughw:0,1 -f S16_LE -r 48000 -c 1 -d 5 test.wav
```

The phone has four microphones:

| Input | Place | Faces |
|---|---|---|
| `DMIC1` | bottom | front |
| `DMIC5` | bottom | back |
| `DMIC3` | top | back |
| `DMIC4` | top | front |

`DMIC2` and `DMIC6` exist in the codec, but give exactly the signal of `DMIC1` and `DMIC5`. Place and direction are from the Windows driver settings (`cityman_qcaud8994.inf`) and fit recordings made while speaking at and scratching on the ends of the phone. All four at once, as Windows records: four `SLIM TX` ports (TX7 to TX10) and `arecord -c 4`.

**Switching by itself.** PipeWire and WirePlumber choose the output, with the description of the sound card in `ucm2/` (ALSA Use Case Manager, the way other phones do it). On the phone, with `ucm2/` copied to `/tmp`:

```
echo "deb http://deb.debian.org/debian trixie-backports main" | sudo tee /etc/apt/sources.list.d/backports.list
sudo apt update
sudo apt install -t trixie-backports pipewire pipewire-bin pipewire-audio libspa-0.2-modules libspa-0.2-bluetooth wireplumber
sudo cp -r /tmp/ucm2/* /usr/share/alsa/ucm2/
systemctl --user enable --now pipewire pipewire-pulse wireplumber
wpctl status
```

| Mode | Output, first that is there | Microphone |
|---|---|---|
| `HiFi` (normal) | headphones, loudspeaker | headset, main microphone |
| `Voice Call` | headphones, earpiece, loudspeaker | headset, main microphone |

WirePlumber comes from backports because version 0.5.8 in trixie remembers 100 % as the volume of an output that is not plugged in, so headphones start at full volume. Fixed in 0.5.11; tested with 0.5.12. PipeWire comes from there because voice over Bluetooth ([12.7](#127-bluetooth)) needs version 1.6; tested with 1.6.9.

Expected: under "Sinks" a `*` in front of "Loudspeaker". WirePlumber starts new outputs at 40 %; `wpctl set-volume @DEFAULT_AUDIO_SINK@ 60%` changes the current one.

Tested: sound moves to the headphones when they are plugged in and back to the loudspeaker when they are pulled, without a click; the earpiece in `Voice Call`; playing and recording many times in a row; the headset microphone through PipeWire; headphones starting at 40 %; Bluetooth headphones ([12.7](#127-bluetooth)). Nothing selects `Voice Call` by itself yet, that is for a phone app. WirePlumber chooses again when a plug changes and then goes back to `HiFi`, according to its code.

The sound devices are `0,0` headphones and earpiece, `0,1` microphones, `0,2` loudspeaker, `0,3` and `0,4` voice to and from the Bluetooth chip. The microphone gains (+20 dB, headset +14 dB) are our choice: without the processing of Windows the recordings are quiet. The kernel offers 16 bits only: the ADSP firmware of the phone plays 24 bits as silence, and Windows has 16 bits for the loudspeaker, the headphones and the earpiece as well. The `amixer` commands in this section are for tests without PipeWire.

Loudspeaker tested: sine tones, speech and music, clean at every step up to 15 dB; the ADSP starts at boot, the accelerometer still works (Windows leaves it to the ADSP), and `s2idle` works with the ADSP running.

### 12.14 Modem

*(needs patch 0901.)*

> ⚠️ The partitions `MODEM_FS1`, `MODEM_FS2`, `MODEM_FSG` and `MODEM_FSC` hold the IMEI and the calibration of the radio. **Never write to them**, and have the backup from [3.3](#33-full-emmc-backup-linux). The setup below only reads them, and what the modem changes is kept in memory until it stops.

**Firmware.** `qcdsp1v28994.mbn` (the loader) and `qcdsp28994.mbn` (the program of the modem) are Microsoft's/Qualcomm's and not in this repository. Take them from your own phone's MainOS partition, as in [12.13](#1213-audio). On the phone:

```
sudo ntfscat /dev/disk/by-partlabel/MainOS Windows/System32/qcdsp1v28994.mbn > /tmp/qcdsp1v28994.mbn
sudo ntfscat /dev/disk/by-partlabel/MainOS Windows/System32/qcdsp28994.mbn > /tmp/qcdsp28994.mbn
sudo install -m 644 /tmp/qcdsp1v28994.mbn /tmp/qcdsp28994.mbn /lib/firmware/qcom/msft/cityman/
```

They are 371920 and 56293392 bytes long.

**Programs.** `rmtfs` gives the modem its storage and starts it, `ModemManager` handles SIM, network and SMS (NetworkManager uses it), `lumia-modem` from this repository does what is needed in between. Mask `rmtfs` first: Debian's service would start the modem right away and look for the partitions under Android's names.

```
sudo systemctl mask rmtfs.service
sudo apt install rmtfs modemmanager libqmi-utils python3
```

With `modem/` copied to `/tmp`:

```
sudo cp -r /tmp/modem/systemd/system/* /etc/systemd/system/
sudo cp /tmp/modem/tmpfiles.d/modem-fs.conf /etc/tmpfiles.d/
sudo install -m 755 /tmp/modem/lumia-modem /usr/local/sbin/lumia-modem
sudo systemctl unmask rmtfs.service
sudo systemctl daemon-reload
sudo systemctl enable lumia-modem.service
sudo reboot
```

About a minute after the start:

```
sudo journalctl -b -u lumia-modem
sudo mmcli -m any | grep -E "state|operator name|access tech|signal"
```

`mmcli -m any` without the `grep` also prints the IMEI and the phone number; leave them out when you post the output somewhere. **A SIM with a PIN is not tested yet.** `lumia-modem` is written for it, but so far only a SIM without a PIN has been used on the phone. To be safe, switch the PIN off in another phone first: three wrong attempts lock the SIM.

What `lumia-modem` does, in the order of the LineageOS port for this phone:

1. The modem opens its control port (`/dev/wwan0qmi0`) only when asked through its Data Port Mapper service.
2. After a start it reports the mode "shutting down". It is put into low power; ModemManager switches the radio on.
3. It puts the SIM on the primary session. Without that ModemManager reports `sim-missing`.
4. The modem then waits for the answer that the SIM may be used, after the PIN if there is one.
5. The first subscription is made the active one. With none active the modem looks for no cell.

`qmicli` and `ModemManager` do not know the messages for 4 and 5. While ModemManager runs, call `qmicli` with `-p`, otherwise both read from the same port and lose answers.

If the phone does not start any more because of the modem, put the SD card into the PC and mask the service there: `sudo ln -sf /dev/null /mnt/lumia-root/etc/systemd/system/rmtfs.service`.

Tested with a Telekom SIM without a PIN: registered on LTE, ModemManager shows the network and the signal, the modem can be stopped and started again. Not yet: mobile data (ModemManager can not set up the data format), SMS, calls, GPS, a SIM with a PIN, suspend with the modem running, the second SIM of the RM-1116.

## 13. Debugging without a keyboard

### Film the screen

Boot messages scroll too fast to read. Film the screen with another phone and step through the video frame by frame:

```
mpv --pause <video>
```

`.` = next frame, `,` = previous frame.

### Read the journal offline

Debian keeps a persistent journal in `/var/log/journal`. Shut the phone down (power key), put the SD card into the PC and read it there:

```
sudo mount /dev/sdX1 /mnt/lumia-root
sudo journalctl -D /mnt/lumia-root/var/log/journal --list-boots
sudo journalctl -D /mnt/lumia-root/var/log/journal -b -0 --no-pager
sudo journalctl -D /mnt/lumia-root/var/log/journal -b -0 -k --no-pager
```

`-b -0` is the last boot in that journal, `-k` shows kernel messages only.

### Temporary diagnostic services

To get runtime state (sysfs, debugfs) out of the phone, add a temporary oneshot service that prints it to the journal, then read the journal offline.
Example used for USB (`/usr/local/sbin/usb-debug.sh` + `usb-debug.service`, `After=usb-gadget.service`):

```
#!/bin/sh
sleep 20
echo "== udc =="
ls /sys/class/udc
for u in /sys/class/udc/*; do echo "$u state: $(cat $u/state)"; echo "$u speed: $(cat $u/current_speed)"; done
echo "== dwc3 mode (debugfs) =="
mount -t debugfs none /sys/kernel/debug 2>/dev/null
cat /sys/kernel/debug/usb/*/mode 2>&1
echo "== extcon =="
for e in /sys/class/extcon/*; do echo "$e: $(cat $e/name 2>&1) $(cat $e/state 2>&1)"; done
echo "== usb0 =="
ip -br addr show usb0 2>&1
```

Remove such services again once the issue is solved (`systemctl --root=/mnt/lumia-root disable …`, then delete the unit and the script).

### Logs from crashes and hangs (pstore)

The kernel keeps its console output and crash reports in a reserved RAM area (ramoops), which survives a reset, even one with a long press of the power key. At the next boot `systemd-pstore` moves them to `/var/lib/systemd/pstore` and empties `/sys/fs/pstore`, so look there:

```
sudo ls -l /var/lib/systemd/pstore
sudo tail -40 /var/lib/systemd/pstore/console-ramoops-0
```

`console-ramoops-0` is the console of the previous boot, `dmesg-ramoops-*` a crash report (panic, oops). By default the kernel stops writing to its consoles during the late phases of suspend; for a hang there, keep them running and detach the framebuffer console from the display first (the display is already off at that point):

```
echo 0 | sudo tee /sys/class/vtconsole/vtcon1/bind
echo N | sudo tee /sys/module/printk/parameters/console_suspend
```

Both are back to normal after a reboot.

---

## 14. Known issues

| Area | Status |
|---|---|
| USB gadget / networking | ✅ With the USB patches 01xx (see [8.3](#83-apply-the-patches)) and the gadget script in [10.5](#105-usb-networking-ncm-gadget-needs-the-usb-patches-01xx). Background: Lumia UEFI leaves the Synopsys USB2 PHY uninitialised (no D+ pull-up) and the primary USB port is not routed to DWC3, so without 0101-0104 the UDC stays `not attached` and the PC sees nothing. We diagnosed this independently; the fix comes from the Lumia 950 port [linux-talkman](https://github.com/ankitsagwekar/linux-talkman). |
| USB: controller does not start at boot | ⚠️ Workaround. After the gadget is bound at boot, the UDC stays `not attached` (`DCTL.RUN_STOP = 0`), although runtime PM is off for the controller. `echo disconnect`, then `echo connect` to `/sys/class/udc/f9200000.usb/soft_connect` starts it; the gadget script does this. Cause unknown. |
| USB: SSH extremely slow (fixed) | ✅ Fixed by patch 0104. Symptom: an SSH login took 50 s to 3 min, while `ping` was fast. A capture (`tcpdump`) showed that packets written by programs (sshd) stuck on the phone until the PC sent something again, often a TCP retransmission seconds later. Cause: the phone advertised USB2 LPM (Link Power Management), the PC put the idle link to sleep, and the phone did not wake it up. Proof: `echo n \| sudo tee /sys/bus/usb/devices/<port>/power/usb2_hardware_lpm` on the PC made the login take seconds. Patch 0104 stops the phone from advertising LPM, so no setting on the PC is needed. |
| Flash mode via Volume Up | Phone shows up as `QUALCOMM MSM DEVICE` (`USB\VID_045E&PID_062A`) without a matching driver on Windows 11, WPinternals does not detect it. Keep Windows 10 Mobile as the default boot entry and use WPinternals from there. |
| Wi-Fi (QCA6174) | ✅ Works with NetworkManager, see [12.5](#125-wi-fi) (tested: WPA2, 5 GHz, SSH over Wi-Fi, ~10-20 ms). PCIe trains the link on the second pass (`PCIe Gen.1 x1 link up`), `ath10k_pci` loads the firmware from `firmware-atheros`. **Power saving is off** (`wifi.powersave = 2`): with it on, the firmware fetches buffered frames only about once a second (pings 150-800 ms); it would save about 100 mA. Cause open, see [12.5](#125-wi-fi). Notes: it uses the phone's own board data (patch 0204 and `board-2.bin`, see [12.5](#125-wi-fi)); the phone's own MAC address comes from the DPP partition (see [12.5](#125-wi-fi)). |
| USB: cable unplug | ✅ Noticed with patches 0503 and 0104: the charger reports the cable as an extcon device (`/sys/class/extcon/extcon0/state`: `USB=1`/`USB=0`) and the USB driver then switches its forced "VBUS valid" off and on. After unplugging, `/sys/class/net/usb0/carrier` is `0`; after plugging in again it is `1` and USB networking works. Before, the forced "VBUS valid" stayed on, so `usb0` stayed up. ⚠️ If the phone boots **without** a cable, "VBUS valid" is still switched on at boot and only switched off at the first unplug (start-up logic of the USB driver). |
| Suspend (`s2idle`) | ✅ With patches 0104, 0105, 0203, 0310, 0501 and 0503 and the USB cable unplugged ([12.10](#1210-suspend-s2idle)): tested once with a 20-second sleep and a wakeup by the RTC; display, console and Wi-Fi come back. With a cable connected, suspend is aborted (as in the vendor kernel). Not yet tested: wakeup by the power key, several suspends in a row, long sleeps, power consumption during sleep. Only `s2idle` is offered (`/sys/power/mem_sleep`). Planned: let the USB controller and the PCIe link go to their low-power states during sleep (vendor kernel behaviour). |
| IOMMU (`qcom_iommu`) | ✅ Probes at boot (no `initcall_blacklist` any more). The display SMMU translates once TrustZone has restored its secure configuration (patch 0302). The GPU SMMU starts only once the GPU is first used (patch 0308); before that it logged `oxili_gfx3d_clk status stuck at 'off'` warnings at every boot. |
| Display (`msm`) | ✅ Works with the display patches 03xx ([12.6](#126-display-driver-msm)): MDP5, both DSI links and the Sergej panel, console at 1440x2560, no SMMU faults, turning the display off and on. **Green display:** on some boots green stripes appeared and grew until the whole display glowed green, because the kernel switched the OLED supplies on by itself, before the panel was initialised. Patch 0312 leaves that to the panel, as Microsoft's UEFI does. With it: seven boots and one cold start with the battery removed, no green. If it ever comes back, switch the display off at once. |
| USB-C (UC120) | ✅ Charging with patches 0701-0703 ([12.12](#1212-usb-c-uc120)): plug orientation, Type-C current, USB PD at 5 V. Tested with a USB-C PD charger (cable both ways round, unplugging, booting with it connected), a USB-A-to-C cable, several reboots and a cold start with the battery removed. ✅ Host mode with 5 V for the device (patches 0106, 0507, 0701, 0702, 0704): a USB stick runs at high speed and reads 200 MiB without errors; unplugging, charging and USB networking to the PC work afterwards. ✅ A keyboard (Keychron K2 Pro) works through a USB-A-to-C adapter. ❌ The same keyboard connected directly to the phone, without the adapter, is not detected (no `attached` message); not known yet whether the cause is the keyboard, the cable or the phone. ⚠️ Not tested yet: hubs, role swaps with a hub that has its own charger, low battery cut-off. ❌ Not yet: DisplayPort, SuperSpeed. |
| Bluetooth | ✅ With the Bluetooth patches 04xx: `hci0` comes up on the first try, loads its firmware and uses the phone's own address from the DPP; scanning (BR/EDR and LE) and pairing work ([12.7](#127-bluetooth)). Tested: pairing with a phone (Secure Simple Pairing). Headphones connect by themselves and play music, with `Client = false` in BlueZ's `main.conf` ([12.7](#127-bluetooth)). ⚠️ Seen once: after the firmware setup the controller did not answer the next `HCI_Reset` (`Bluetooth: hci0: Opcode 0x0c03 failed: -110`), so there was no controller (`btmgmt info`: `Index list with 0 items`); after a reboot it worked. Cause unknown. |
| GPU (Adreno 430) | ✅ Works without changes ([12.9](#129-gpu-adreno-430)): freedreno `FD430` with OpenGL 3.1 / OpenGL ES 3.1, `kmscube` renders on the display without kernel errors. 30-50 fps in `kmscube` (not examined; CPU frequency scaling is off). Not yet tested: a graphical session, long runs, suspend. |
| Touchscreen (Synaptics S3708, RMI4) | ✅ Works without changes ([12.8](#128-touchscreen)): reported range matches the panel (0-1439 x 0-2559), origin at the top left, multi-touch (separate slots per finger). Not yet tested in a graphical session. |
| Sensors | ✅ IMU (accelerometer, gyroscope, temperature) with patches 0601-0602, magnetometer (with mount matrix, 0602) and barometer, see [12.11](#1211-sensors). Axes checked on the phone. Not yet: buffered/interrupt-driven IMU readings, a test with `iio-sensor-proxy` (screen rotation), compass calibration. Proximity and ambient light sensor not looked at yet. |
| Audio | ✅ Loudspeaker with patches 0801-0803 ([12.13](#1213-audio)): music and speech, clean up to the 15 dB gain of Windows, with a compressor to protect the speaker. ✅ Headphones with patch 0804: music plays, the jack is detected. ✅ Earpiece, all four microphones, headset microphone and its detection with patch 0805. ✅ Switching between loudspeaker and headphones by itself with PipeWire and `ucm2/`. ✅ Bluetooth headphones, voice and microphone of a Bluetooth headset ([12.7](#127-bluetooth)). ⚠️ Phone calls are not set up yet. |
| Modem | ✅ With patch 0901 and `modem/` ([12.14](#1214-modem)): starts and stops, SIM, registered on LTE, ModemManager. ⚠️ Not yet: mobile data, calls, GPS. SMS and a SIM with a PIN are not tested. |
| CPU cores | ✅ All 8 cores online (`CONFIG_NR_CPUS=8` in `mmo_defconfig`). Load test (a shell loop on every core at once for 2.5 minutes, no hang; PMIC temperature 47 °C → 56 °C) was done with the previous Android4Lumia kernel. |
| Temperature sensors | ✅ `/sys/class/thermal`: one sensor per CPU core (`cpu0-thermal` … `cpu7-thermal`), GPU, eMMC, PMIC, battery and others. `pa-therm1` and `quiet-therm` read -40 °C (not connected). |
| Battery (fuel gauge) | ✅ `/sys/class/power_supply/battery`: capacity, `charge_now`, voltage, current, temperature, with the BV-T4D 3340 mAh profile (`microsoft_bvt4d_3340mah`). **Empty battery:** as in Windows, the phone shuts down by itself at 1 % when no charger is connected, and also at 3.2 V in case the percentage is wrong (patch 0507). Tested: at 1 % (3.31 V under load) it shut down cleanly. Microsoft's UEFI starts an operating system only from 7 %, so charge it first. Current is negative while discharging (about -0.6 A at idle with display and Wi-Fi on). The profile is byte for byte the one Microsoft stores on the phone (`PLAT` partition, `PROVISION/BATTERY.PROVISION`). Patch 0504 measures the real capacity while charging from at most 15 % up to full without interruption; the result is `charge_full`, and `sudo dmesg \| grep "capacity"` shows the measured value. One charge moves `charge_full` by at most +0.5 % or -10 %, so an aged battery needs several. Tested with one complete charge: the measurement starts, ends with status `Full` and the new value is stored. The measured value was not checked against an external meter; it depends on the individual battery and its age. `charge_now` uses the learned value; the percentage comes from the gauge and is not corrected by it. |
| Charging (SMBCHG) | ✅ On wall chargers (tested with two that did not charge before 0502/0503, one of them a USB-C PD charger) and when booting with the charger connected: `qcom-smbchg-usb` `online=1`, `usb_type` DCP, `charge_type` Fast, battery `Charging` at about +1.2 to +1.35 A; plugging and unplugging are detected within seconds. 5 V only: no Quick Charge (the phone does not support it). From USB-C chargers the phone draws up to 3 A at 5 V, as agreed over USB PD or signalled on the CC pin ([12.12](#1212-usb-c-uc120); tested with a charger that offers 2.4 A). Charging ends by itself: from 72 % to 100 %, then status `Full`, about 0 A at 4.33 V, battery at 38.5 °C. Tested with a warm battery: at 43 °C the current drops from 2 A to 0.95 A, the battery cools down slowly, and at 40 °C the full current is back; it stayed below the 45 °C limit of the charger. Not yet tested: the limits for a cold battery, the time limit, charging from a PC port, recharging at 95 %. **Settings** (patch 0507): `echo 80 \| sudo tee /sys/class/power_supply/battery/charge_control_end_threshold` stops charging at 80 %; it goes on at `charge_control_start_threshold`, by default 5 % lower. `echo 1000000 \| sudo tee /sys/class/power_supply/qcom-smbchg-usb/constant_charge_current` limits the charge current to 1 A (0.3 to 2 A). Both are back to the defaults after a reboot; to keep them, put e.g. `w /sys/class/power_supply/battery/charge_control_end_threshold - - - - 80` into `/etc/tmpfiles.d/charging.conf`. With a limit below 100 % the capacity is not measured. Both tested; at the limit the status is `Not charging`, about 0 A into the battery. ⚠️ The limit works only while the system is awake: a charge that goes on during suspend stops only after the wake-up. |
| CPU frequency | ⚠️ No CPU frequency scaling: the cores run at the clocks the Lumia UEFI sets. A shell loop runs about 25 times slower than on a desktop PC. This kernel has a CPU clock driver (`QCOM_CLK_CPU_MSM8994`) with `cpufreq-dt`, but it is turned off in [8.4](#84-configure): linux-talkman used the same kind of driver on the Lumia 950 and dropped it (changing the A57 clock hangs the phone, A53-only scaling froze under load, small gain). Not tested on the 950 XL. |
| Clock (RTC) | ⚠️ The PM8994 RTC is detected (`rtc-pm8xxx`) but counts from 1970, so the kernel cannot take the time from it. The Windows-on-Qualcomm offset in the UEFI variable `RTCInfo` (`qcom,uefi-rtc-info`) does not work: the variable does not exist, and Lumia UEFI does not keep UEFI variables across reboots (the counter variable `MTC` reads 1 after every boot). Setting the RTC directly is **not possible**: with `allow-set-time` in the device tree, `hwclock -w` reset the phone instantly, and the RTC was unchanged. Do not add `allow-set-time`. Without it the driver refuses writes before they reach the hardware. Workaround: `systemd-timesyncd`, see [12.3](#123-time-systemd-timesyncd). |
| Power key | ✅ Clean shutdown. |
| eMMC, microSD | ✅ Detected (`mmcblk1` eMMC, `mmcblk2` SD). |

---

## 15. Hardware bring-up plan

1. Debug channel: framebuffer console ✅, USB networking/SSH ✅
2. Basics: eMMC/SD ✅, 8 cores ✅, thermal sensors ✅, battery gauge ✅, charging ✅ (wall charger, USB-C PD), CPU frequency ❌
3. Display (MDSS/DSI panel) ✅, IOMMUs ✅ (display SMMU), touch (RMI4) ✅, GPU (Adreno 430, freedreno) ✅
4. Wi-Fi ✅, Bluetooth ✅
5. Suspend ✅ (s2idle, basic), charge limit (built in, not during suspend), battery capacity learning ✅, USB-C (UC120): charging ✅, host mode ✅ (USB stick)
6. Audio: loudspeaker ✅ (TAS2553), headphones ✅ (WCD9330), earpiece ✅, microphones ✅, headset microphone ✅, automatic switching ✅ (cable, Bluetooth), Bluetooth headphones ✅, Bluetooth headset microphone ✅, phone calls
7. Modem: start ✅, SIM and LTE registration ✅ (ModemManager), mobile data, SMS, calls, SIM PIN
8. Camera (CAMSS, IMX230)
9. GPS, NFC, vibrator, sensors (IMU ✅, magnetometer ✅, barometer ✅, proximity/ambient light)

---

## 16. Recovery

| Situation | Way back |
|---|---|
| Linux/GRUB broken, Windows 10 Mobile still the default | Just let the timeout run, Windows boots. Fix things via WPinternals → Mass Storage Mode. |
| Broken rootfs | Take out the SD card and fix or rebuild it on the PC. The eMMC is not involved. |
| Undo the Volume Down mapping | `bcdedit ... /set {bootmgr} custom:54000002 {bd8951c4-eabd-4c6f-aafb-4ddb4eb0469b}` |
| Remove GRUB | Delete `\EFI\boot\bootaa64.efi` on the EFIESP. **Never delete `bootarm.efi`.** |
| Anything else | Mass Storage Mode → write back your full image with `dd` |

---

## 17. Credits

- [WOA-Project / LumiaWOA](https://github.com/WOA-Project): Lumia950XLPkg UEFI, BootShim builds
- Ben Wang (imbushuo): boot-shim, original Lumia 950 XL UEFI work
- Konrad Dybcio, Gustave Monce: mainline device trees and USB support for MSM8994 / Lumia 950 (XL)
- EpicLPer ([EpicLPer/linux](https://github.com/EpicLPer/linux)): the kernel this guide builds on (`octagon-next`), with PCIe and QCA6174 Wi-Fi, charger, fuel gauge and audio for the Lumia 950 XL
- [Android4Lumia950](https://github.com/Android4Lumia950): mainline kernel work, UC120 driver (kernel base of earlier versions of this guide)
- Ankit ([linux-talkman](https://github.com/ankitsagwekar/linux-talkman), postmarketOS port for the Lumia 950): USB2 PHY init, D+ pull-up, PHY CSR wake and TCSR port routing (patches 0101-0103 in this repo), the device tree changes that patch 0104 adapts, and the PCIe fixes in patches 0201-0202
- Lorenzo Giannoccaro ([LineageOS port for the Lumia 950 XL](https://github.com/giannoccarol/linux/tree/lineage-24-cityman)) and davigamer987 (msm8994-mainline): the clock of the modem registers, and the messages and their order in `modem/lumia-modem`
- René Lergner (HeathCliff74): [WPinternals](https://github.com/ReneLergner/WPinternals)

## License

This repository is licensed under the **GNU General Public License v2.0** (see `LICENSE`), the same license as the Linux kernel.

- `patches/`: changes to the Linux kernel, licensed under GPL-2.0 like the files they modify. Each patch keeps its original author.
- `modem/`, guide, scripts and configuration snippets: GPL-2.0.
