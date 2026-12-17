# Changelog

All notable changes to NightOS. Releases follow the artifact names in
`config/build.conf`; per-release details are in `docs/RELEASE-NOTES-<version>.md`.

## 1.5 — 2026-12-17

Final cleanup and stabilization release.

- Browser: LibreWolf removed completely (package, repository, key, pin, wrapper,
  desktop entry, VA-API configuration); Firefox ESR is the only browser and the
  default for `x-www-browser`, MIME associations, XFCE menu/panel/helpers and
  the VA-API preference.
- Boot: slot B (`NIGHTOS-B`) keeps FAT32 but uses MBR type 0x83 instead of
  0x0c, so UEFI firmware no longer lists it as a second boot partition; slot A
  stays the only ESP (0xef) with `BOOTX64.EFI`. One reversible MBR byte.
- Hybrid ISO BIOS boot: `mk-iso.sh` uses `--grub2-mbr` (not the SYSLINUX
  `-isohybrid-mbr` patcher) and keeps the single active ISO9660 MBR partition,
  so BIOS boot from a written ISO USB stick reaches GRUB and first setup.
- Cleanup: `configure-rootfs.sh` reads `packages.list` once and installs any
  missing packages in one APT pass, replacing five duplicated package blocks;
  duplicate section and keyboard helpers removed; source permissions uniform.
- Artwork and docs: wallpaper updated to `PORTABLE 1.5`; release notes,
  changelog, README, developer guide and contributing guide updated.
- Release workflow uploads and verifies the signed `nightos-update-system`
  updater and checks the ISO asset; `nightos-release.sh` includes
  `BOOTX64.EFI` and `core.img` in auto mode when present. Static verification:
  463 checks.

## 1.4 — 2026-12-07

Maintenance and correctness release.

- Persistence: ISO written by `write-usb.sh` stays persistent; new
  `nightos-persist add`; filesystem type read from the superblock with retries;
  clearer temporary-mode message.
- Device safety: explicit `nightos.persistence=/dev/...` paths now go through
  the removable-medium check; `/dev/disk/by-*` links resolved before the check.
- Session: no account in the image, password validated by the wizard, home
  ownership fixed before the desktop, console layout applied before the
  password.
- A/B: slot confirmed only with a running greeter or XFCE session (75 s
  bounded wait); `openssl` presence checked before use.
- Backup/restore: `tar` exit 1 no longer aborts a backup; restore validates the
  whole archive (roots, traversal, links, devices) before extraction.
- Refactoring: shared helpers consolidated in `nightos-common.sh`,
  documentation reorganized in English, 21 new regression checks.
- Documentation: `docs/RELEASE-NOTES-1.4.md`, `CHANGELOG.md`,
  `CONTRIBUTING.md`, `SECURITY.md`.

## 1.3 — 2026-12-06

- A/B slots completed: slot B receives updates, kernel and initramfs are
  installed per slot under `/boot/a` and `/boot/b`, the initramfs validates the
  squashfs and realigns `slot-state`/`grubenv` when the bootloader picks a
  broken slot.
- Values of `nightos.slot=` and `nightos.medium` are validated before use.
- Recovery menu, "previous kernel" entry and `nightos-migrate-ab`.
- Signed release updates (`update nightos`) with Ed25519 manifest and per-file
  SHA-256 and size checks.

## 1.1 — 2026-12-03

- First release with the A/B partition layout and signed updates support.
- BIOS boot fixed for media written with the 1.2 build script
  (`core.cfg` instead of the embedded config).
- Reproducible builds (`SOURCE_DATE_EPOCH`, pinned snapshot mirror).

## 0.1.0 — 2026-11-26

- Initial public release: read-only SquashFS system, persistent ext4 partition,
  XFCE desktop, XZ-compressed USB image.
