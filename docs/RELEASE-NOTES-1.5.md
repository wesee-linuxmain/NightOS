# NightOS 1.5

NightOS 1.5 is the final cleanup and stabilization release of the 1.x series.
The architecture is unchanged: a read-only SquashFS system with an overlay and
`/home` on the ext4 `NIGHTOS-PERSIST` partition, A/B slots with signed updates,
XFCE, BIOS Legacy and UEFI boot from the same image.

This release removes the last third-party browser components, fixes the extra
firmware boot entry on the USB image, removes duplicated configuration logic and
aligns documentation, artwork and release checks with the 1.5 version.

## Browser

- **LibreWolf removed completely.** The package, external APT repository, key,
  pin, wrapper, desktop entry and VA-API configuration are gone from the source
  tree and from the built system.
- **Firefox ESR is the only browser and the default.** `firefox-esr` comes from
  the pinned Debian snapshot; `x-www-browser`, `/etc/xdg/mimeapps.list`, the
  XFCE helpers, panel launcher and menu layout point to Firefox ESR.
- The VA-API preference is installed in
  `/usr/lib/firefox-esr/defaults/pref/nightos-vaapi.js`.
- `nightos-selftest` T11 and `verify.sh` check that Firefox ESR is installed
  and selected and that no LibreWolf component remains.

## USB boot menu

- **One recognizable boot entry.** UEFI firmware listed both `Partizione 1`
  (`NIGHTOS-SYS`, type 0xef ESP with `EFI/BOOT/BOOTX64.EFI`) and `Partizione 3`
  (`NIGHTOS-B`, FAT32 type 0x0c) because both are FAT partitions. Slot B holds
  no EFI loader and needs no boot flag.
- The MBR type of slot B is now `0x83` (Linux) in `mk-image.sh`,
  `nightos-migrate-ab` and the adaptive USB writer. The filesystem remains
  FAT32 with the same label, data and offset; slot A remains the only ESP.
  GRUB and Linux read the filesystem, not the MBR type, so slot B and A/B
  updates are unchanged. `verify.sh` checks the partition types and that slot B
  has no EFI path.
- The fix is one reversible MBR type byte. Firmware that lists a partition
  regardless of its type still controls its own menu; the working layout is
  kept in that case.

## Hybrid ISO boot

- **BIOS boot from USB fixed.** `mk-iso.sh` called xorriso `-isohybrid-mbr`
  with GRUB `boot_hybrid.img`; that is the SYSLINUX patcher, so the MBR loaded
  the El Torito CD stub instead of the GRUB core and BIOS boot from a written
  ISO stick stopped at `GRUB _`. It now uses `--grub2-mbr`, which writes the
  core address (+4 sectors) as GRUB expects, and restores the single active
  ISO9660 MBR partition (type 0x17, start 0, full ISO size). El Torito CD boot
  is unchanged; `verify.sh` now checks both the MBR partition and the core
  address.

## Cleanup and optimization

- **Single package source.** `configure-rootfs.sh` reads
  `config/system/packages.list` with one `dpkg-query` scan and installs missing
  packages in one APT pass. Five duplicated package blocks with hardcoded lists
  were removed, so a rootfs created by an earlier release is aligned from the
  same file as a fresh build.
- **Shared helpers.** `nightos-doctor`, `nightos-gpu` and `nightos-hw-report`
  use `nightos_section` from `nightos-common.sh` instead of three local `hdr`
  copies. `nightos-firstboot` calls `nightos-keyboard` instead of keeping a
  second copy of the Xorg keyboard writer.
- **Artwork and metadata.** The wallpaper now shows `PORTABLE 1.5` (it still
  showed 1.3 on the 1.4 image), package list comments match the current
  defaults, and source permissions are uniform (directories 0755, files 0644,
  scripts 0755).
- **Release workflow and payload.** The GitHub workflow now uploads and verifies
  the signed `nightos-update-system` updater and its signature, and checks that
  the ISO asset exists in the published release. `nightos-release.sh` now
  includes `BOOTX64.EFI` and `core.img` when auto-detected in the build: the
  auto branch left the flag unset and silently omitted them. The 1.5 manifest
  lists both bootloaders.
- No new service, daemon or background process was added. The existing
  optimization choices are kept: read-only squashfs, idle-priority prefetch,
  unused Debian timers disabled and NetworkManager as the only network manager.

## Verification

- Static verification: `scripts/verify.sh` passes 463 checks with 0 failures
  and 0 warnings.
- Firefox ESR was started headless in the configured rootfs and produced a
  screenshot; `--version` reports `Mozilla Firefox 153.5.1esr`.
- QEMU tests with KVM: BIOS and UEFI boot from the 1.5 ISO (both El Torito CD
  and USB/disk hybrid path) and from the 1.5 USB image all reach the NightOS
  first-setup screen. The ISO runs in temporary RAM mode (no persistence on
  ISO9660); the image finds `NIGHTOS-PERSIST` and the empty FAT32 `NIGHTOS-B`
  slot.
- The USB stick written with the ISO was also booted in QEMU (read-only
  snapshot): BIOS and UEFI both reach first setup, find `NIGHTOS-PERSIST` and
  report the persistence space. The readback matches the ISO byte for byte from
  sector 1; MBR boot code and ISO9660 entry match too.
- The ISO is hybrid (BIOS + UEFI), the USB image keeps the three-partition
  layout, and ISO/USB checksums are published in `SHA256SUMS-1.5`.

## Compatibility

- Same partition layout, labels, manifest format, signing key and update
  protocol as 1.3 and 1.4: updates from 1.4 follow the normal A/B path.
- Media created by 1.0 (one system partition) still needs
  `sudo nightos-migrate-ab`; 1.1/1.2 media are upgraded in place.
- BIOS Legacy and UEFI, XFCE, Nemo, Konsole and LibreOffice are unchanged.

## Known limitations

- Release artifacts are full images: there are no delta updates.
- Only releases signed with the project key are accepted.
- A confirmed slot keeps the previous image in the other slot; rolling back a
  confirmed release means booting the other slot from the GRUB menu.
- Firmware controls its boot menu: if it lists partitions independently of the
  MBR type, a second entry can still appear.
- Tests on real hardware firmware and physical USB media are not part of the
  automated validation.
