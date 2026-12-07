# Changelog

All notable changes to NightOS. Releases follow the artifact names in
`config/build.conf`; per-release details are in `docs/RELEASE-NOTES-<version>.md`.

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
