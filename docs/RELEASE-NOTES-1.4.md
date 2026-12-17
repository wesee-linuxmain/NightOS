# NightOS 1.4

NightOS 1.4 is a correctness and maintenance release. The architecture is
unchanged: a read-only SquashFS system with an overlay and `/home` on the ext4
`NIGHTOS-PERSIST` partition, A/B slots with signed updates, XFCE, BIOS Legacy
and UEFI boot from the same image.

This release collects the fixes developed after 1.3, the hardening of device
selection, backup/restore and slot confirmation, and a cleanup pass that
removes duplicated helpers and reorganizes the documentation.

## Data integrity and persistence

- **A USB stick written from the ISO stays persistent.** `write-usb.sh
  --artifact iso` creates `NIGHTOS-PERSIST` in the free space left after the
  ISO copy and formats it ext4. No existing partition is modified: one free
  MBR entry is used. `--no-persist` keeps the temporary live behaviour.
- **`nightos-persist add`** creates the persistence on sticks already written
  with `dd`, without rewriting the medium and without deleting data. It
  refuses internal disks and GPT media, requires root and a typed confirmation
  (`PERSISTENZA`), and is never called at boot.
- **Filesystem type read from the superblock.** The initramfs reads the type of
  the persistent partition with `blkid -p` instead of the `blkid` cache and
  retries for a few seconds after `mdev`: a freshly formatted partition had no
  cache entry, was reported as unknown, and a valid persistence was silently
  downgraded to temporary mode.
- **Useful fallback message.** In temporary mode the boot log explains why the
  persistence is missing (ISO booted without a dedicated partition, or no
  partition at all) and points to `sudo nightos-persist add` or the USB image.
- **Persistence retention.** `nightos-save` flushes the data before shutdown
  and `nightos-storage --grow` extends the partition to the real capacity of
  the stick; the filesystem is grown at the next boot by the initramfs.

## Device selection and safety

- **Explicit device paths are checked.** `spec_dev()` in the initramfs now
  applies the same rule to a path given with `nightos.persistence=/dev/...`
  as to an automatic search: the path is resolved (`readlink -f`), must be a
  block device, and must be a USB, optical or firmware-removable medium.
  Before this release an explicit path bypassed `ALLOW_INTERNAL=0` and could
  use an internal disk for the persistent layer.
- **Symlinks in `/dev/disk/by-*`** are resolved before the check, so a label
  link cannot point an internal disk past the removable-medium test.
- `write-usb.sh`, `nightos-persist format`, `nightos-storage --grow` and
  `nightos-migrate-ab` keep their existing guards: whole device required, USB
  transport required, excluded prefixes, explicit typed confirmation, and a
  re-read of the partition table after every write.

## Session and account creation

- **No user account in the image.** `configure-rootfs.sh` empties `/home` and
  fails the build if `/etc/passwd` contains a user with a real shell and
  uid >= 1000.
- **The wizard verifies that the account can log in** (`passwd -S`) before
  leaving and asks for the password again if it is not usable.
- **Home ownership is corrected before the desktop starts**: a home owned by
  another uid made the XFCE session exit immediately and LightDM return to the
  greeter after a correct password.
- **Keyboard layout applied before the password**: the wizard calls `setupcon`
  explicitly, so the characters typed on the console and in the greeter match.

## A/B updates

- **Slot confirmation requires a working desktop.** `nightos-slot-health` no
  longer confirms a slot only because LightDM is running: it waits up to 75
  seconds for the greeter or an XFCE session, and fails the check if neither
  appears, so an update that reaches the login screen but cannot open the
  session is not confirmed. The greeter is detected by command line because
  `pgrep -x` compares the first 15 characters of `comm` and cannot match
  `lightdm-gtk-greeter`.
- **`nightos-update-system` checks for `openssl` before using it.** Without the
  binary the error used to be reported as an invalid public key.
- The trial counter, automatic rollback after three failed boots, signed
  manifest (Ed25519), per-file SHA-256 and size verification, staging and
  atomic rename, and the "inactive slot only" rule are unchanged.

## Backup and restore

- **A file changed while the archive is being read no longer aborts the
  backup.** `tar` exit status 1 (file changed as we read it) is a warning:
  the archive is kept and verified. Only exit status 2 or higher fails the
  backup and removes the incomplete `.part` file.
- **Restore validates the whole archive before extraction.** The new
  `validate_listing()` rejects absolute paths and `..`, entries outside
  `home/` and `overlay/upper/`, block/character devices and pipes, symbolic
  links whose target leaves the restored tree, hard links to absolute paths,
  and any entry written through a link created by the archive itself. The
  listing is produced with `LC_ALL=C` so the parser does not depend on the
  system locale.
- **Localized warning fixed**: a quoted heredoc printed `$(n_ '...')` literally
  instead of the translated message.

## Refactoring and cleanup

- Shared primitives moved into `config/system/lib/nightos-common.sh`
  (`nightos_section`, `nightos_have`, `nightos_parent_disk`) and the eight
  copies in the system commands removed. Output formatting of section headings
  is now identical everywhere.
- `nightos-gpu` loads the shared library instead of its own i18n bootstrap.
- Documentation reorganized in English: this file, `CHANGELOG.md`,
  `CONTRIBUTING.md`, `SECURITY.md`; `README.md` and `docs/DEVELOPMENT.md`
  updated to the 1.4 behaviour. The draft notes of the unpublished 1.3.1
  candidate were folded into this document.
- `scripts/verify.sh` grew by 21 regression checks (459 total), including unit
  tests of `spec_dev()` and `validate_listing()` extracted from the scripts.

## Compatibility

- Same partition layout, labels, manifest format, signing key and update
  protocol as 1.3: updates between 1.3 and 1.4 follow the normal A/B path.
- Media created by 1.0 (one system partition) still needs
  `sudo nightos-migrate-ab`; 1.1/1.2 media are upgraded in place.
- BIOS Legacy and UEFI, XFCE, Firefox ESR, Nemo and Konsole are unchanged.

## Known limitations

- Release artifacts are full images: there are no delta updates.
- Only releases signed with the project key are accepted.
- A confirmed slot keeps the previous image in the other slot; rolling back a
  confirmed release means booting the other slot from the GRUB menu.
- The wallpaper still shows the release series artwork; it is redrawn only when
  the artwork changes, not on every release.
