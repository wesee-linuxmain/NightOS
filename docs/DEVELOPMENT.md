# NightOS — Developer guide

This document describes how NightOS is put together and how to build, test and
repair it. User-facing documentation lives in [`README.md`](../README.md).

## Design

NightOS is a Debian 13 ("trixie") live system built around XFCE, Nemo, Konsole
and Firefox ESR. It boots on BIOS Legacy and UEFI from the same hybrid image and
never installs to the internal disk.

- **Read-only system.** `/` comes from a squashfs image mounted read-only. The
  kernel reads blocks on demand and keeps them in the page cache, so the USB
  stick is not re-read for hot files.
- **Persistence.** A separate ext4 partition labelled `NIGHTOS-PERSIST` holds
  `/home` and an overlay for system changes. Nothing is copied to a RAM disk;
  both boot modes (load in RAM / run from USB) use the same persistence.
- **A/B slots.** The stick has two system slots. Slot A is the shipped system,
  slot B receives updates. The bootloader records boot attempts in `grubenv`;
  after three failed attempts it falls back to the other slot. The initramfs
  validates the squashfs of the selected slot and realigns `slot-state` and
  `grubenv` if the bootloader picked a broken slot. `nightos-slot-health`
  confirms a slot only after the greeter or an XFCE session has started (it
  waits up to 75 s, because the unit starts together with LightDM) and `/` is
  healthy: a system that reaches the login screen but cannot open the session
  is not confirmed.
- **Updater.** `update nightos` installs a signed release manifest plus image
  into the inactive slot (Ed25519 signature, SHA-256 and size for every file).
  `nightos-update` is the normal Debian package update and is a different tool.

Layout of a USB image (8 GiB nominal):

| Area | Contents |
| --- | --- |
| MBR + gap | BIOS boot code (`boot.img` + `core.img` from `core.cfg`) |
| `NIGHTOS-SYS` (FAT, p1) | kernel, initramfs, GRUB, squashfs, boot metadata |
| `NIGHTOS-PERSIST` (ext4, p2) | `/home` and overlay |
| `NIGHTOS-B` (FAT32, MBR type 0x83, p3) | slot B kernel/initramfs after the first update |

The order matters: the persistence sits between the two slots, so an update
writes only `p3` and the user data in `p2` is never part of what is replaced.
No component writes to the whole device while running.

**Single boot entry.** UEFI firmware lists FAT32 partitions as boot choices
even when they contain no `EFI/BOOT` loader: with slot B typed 0x0c the boot
menu showed both "Partition 1" and "Partition 3". Only `p1` is an EFI System
Partition (type 0xef, boot flag) and holds `/EFI/BOOT/BOOTX64.EFI`; `p3` is
still FAT32 for slot B but has MBR type 0x83 (Linux) and no boot flag. GRUB
and Linux read the filesystem, not the MBR type, so slot B and A/B updates are
unchanged. Some firmware may still list any partition it recognizes: the boot
menu belongs to the firmware, and in that case the working layout is kept.
The change is one MBR type byte and is reversible without touching data.

The ISO is a hybrid image: El Torito BIOS boot plus an EFI system partition,
sharing the same kernel, initramfs and squashfs.

## Persistence

`NIGHTOS-PERSIST` is created by the build, not by the user:

| Artifact | How the persistence is created |
| --- | --- |
| USB image (`mk-image.sh`) | third-to-last step of the layout: p2 spans all the space between the slots, `mke2fs -L NIGHTOS-PERSIST`; `verify.sh` re-reads the label from the superblock at the partition offset |
| ISO written by `write-usb.sh --artifact iso` | the ISO9660 image cannot contain a partition, so after the copy the writer adds a free MBR entry in the space left on the stick and formats it (`usb_create_persist` in `scripts/lib/usb.sh`) |
| ISO written by `dd` | nothing: the stick runs in temporary mode. `sudo nightos-persist add` from the running system creates the partition in the free space, without touching existing data |

The initramfs finds the partition by label on every block device whose medium
is USB/removable (`nightos_device_authorized`), never by a fixed name such as
`/dev/sda2`. The filesystem type is read from the superblock (`blkid -p`), not
from the `blkid` cache, and retried for a few seconds after `mdev`: a newly
formatted partition has no cache entry and used to be reported as unknown,
which silently switched a valid stick to temporary mode.

`nightos-persist add` writes one MBR entry and formats only the new area: it
refuses internal disks and GPT media, requires root, and asks for a typed
confirmation (`PERSISTENZA`). It is never called from boot, from an update or
from `write-usb.sh`'s image path. If the kernel cannot expose the new node yet
(the system partition is mounted, so `BLKRRPART` fails), the ext4 filesystem is
created at the partition offset with `mke2fs -E offset` and the partition
appears at the next boot.

## Repository layout

```
config/
  build.conf              single source for version, paths, artifact names
  grub/                   GRUB configuration and core.cfg (BIOS embedded config)
  initramfs/              init and shutdown scripts
  system/                 packages, services, updater, keyboard, sudoers, ...
  xfce/                   panel, menus, icons, helpers
scripts/
  build.sh                phase orchestrator (prepare ... verify)
  prepare.sh              local toolchain bootstrap in tools/
  apply-config.sh         mounts and runs configure-rootfs.sh in the chroot
  configure-rootfs.sh     idempotent rootfs configuration (runs in chroot)
  mk-initramfs.sh         initramfs generation
  mk-image.sh             USB image (MBR, FAT slots, persistence)
  mk-iso.sh               hybrid ISO
  write-bios-boot.sh      shared MBR/core.img writer (build and repair)
  repair-bios-boot.sh     repairs already-written 1.2 BIOS media
  verify.sh               static and image-level verification (463 checks)
  write-usb.sh            safe writer (image, or ISO + automatic persistence)
  nightos-release.sh      signed release manifest generation
  nightos-keys.sh         project signing key management
  lib/                    config, logging, dependency and USB helpers
tools/                    local toolchain and cached .deb packages (generated)
build/                    symlinks to the work area and build outputs (generated)
dist/                     release artifacts (generated, not tracked)
logs/                     build and verification logs (generated, not tracked)
docs/                     developer documentation and release notes
```

Shared code has one home: `config/system/lib/nightos-common.sh` (paths,
labels, device authorization, section/formatting helpers, used by the system
commands) and `config/system/lib/nightos-initramfs.sh` (initramfs assembly,
shared by the build and by `nightos-mkinitramfs`). Build-side helpers live in
`scripts/lib/`. A helper used by a second script must move into a library, not
be copied.

Documents: [`RELEASE-NOTES-<version>.md`](RELEASE-NOTES-1.5.md) for a release,
[`../CHANGELOG.md`](../CHANGELOG.md) for the history,
[`../SECURITY.md`](../SECURITY.md) for the guarantees,
[`../CONTRIBUTING.md`](../CONTRIBUTING.md) for the workflow.

Source, configuration and generated data are kept separate: only `config/`,
`scripts/`, `docs/`, `README.md` and the license are tracked sources.
`tools/`, `build/`, `dist/` and `logs/` are produced by the build and ignored by
git.

## Building

Requirements: Linux x86_64, bash, user namespaces with a subuid range, about
25 GiB free. Everything else (mmdebstrap, mtools, xorriso, GRUB tools) is
installed under `tools/` by `prepare`.

```sh
./scripts/build.sh prepare      # local toolchain, cached packages
./scripts/build.sh rootfs       # mmdebstrap Debian trixie (once; --force rebuilds)
./scripts/build.sh configure    # system configuration inside the rootfs
./scripts/build.sh initramfs
./scripts/build.sh squashfs
./scripts/build.sh image        # build/out/NightOS-<version>.img
./scripts/build.sh iso          # dist/NightOS-<version>-x86_64.iso
./scripts/build.sh verify       # static verification, writes logs/verify-report.txt
```

`./scripts/build.sh all` runs every phase in order. Builds are reproducible:
`SOURCE_DATE_EPOCH` and the Debian snapshot mirror (which pins the package
versions, including Firefox ESR) are set in `config/build.conf`.

The ISO is written directly to `dist/`; the USB image is built in `build/out/`
so that a test build cannot silently replace a released artifact. GitHub
Releases accept less than 2 GiB per asset, while the raw USB image is 8 GiB:
the release workflow publishes `NightOS-<version>.img.gz` and its checksum,
and keeps the raw sparse image only in `dist/`. To publish a verified image
locally, copy it and its checksum into `dist/` and refresh the combined
checksum file:

```sh
cp build/out/NightOS-<version>.img dist/
(cd dist && sha256sum NightOS-<version>.img > NightOS-<version>.img.sha256 \
  && sha256sum NightOS-<version>-x86_64.iso NightOS-<version>.img > SHA256SUMS-<version>)
```

Change the release version only in `config/build.conf` (`NIGHTOS_VERSION`).
The version is propagated to `/etc/nightos-release`, the GRUB entries, the
artifact names and the updater metadata; build scripts have no private copy.
The version printed on the desktop/greeter wallpaper is part of the artwork:
update `config/xfce/wallpaper.png` as well when bumping the release.
`scripts/build-as-root.sh` is the fallback for hosts where user namespaces are
unavailable; it requires root and uses `NIGHTOS_ROOT_BUILD=1`.

## Testing

`verify.sh` checks the source tree and the built artifacts: BIOS core image
(canary: `core.img` must be larger than the no-config `core-nocfg.img`), GRUB
menu, initramfs contents, permissions and setuid bits, updater signature and
rollback logic, persistence layout, and the artifact checksums. A failing check
returns non-zero; the report is `logs/verify-report.txt`.

Boot tests are run in QEMU from temporary copies, never from `dist/`:

```sh
# BIOS and UEFI, USB image and ISO
qemu-system-x86_64 -m 2048 -drive file=copy.img,format=raw -boot c
qemu-system-x86_64 -m 2048 -bios /usr/share/OVMF/OVMF_CODE.fd \
  -drive file=copy.img,format=raw -boot c
qemu-system-x86_64 -m 2048 -cdrom copy.iso -boot d
qemu-system-x86_64 -m 2048 -bios /usr/share/OVMF/OVMF_CODE.fd -cdrom copy.iso -boot d
```

Check at least: GRUB menu, kernel and initramfs load, first-boot wizard or
LightDM, and for updates the inactive slot activation, three-failure rollback
(BIOS and UEFI) and persistence of `/home` across reboots. Use a serial console
and screenshots; a menu alone is not a boot test.

## BIOS boot repair

Media built with the 1.2 build script embedded `config/grub/embedded.cfg` in
`core.img`. GRUB runs an embedded config in sourcecode mode, where `#` comments
and `if` are not valid: the image stopped at `grub>` with empty `prefix`/`root`.

The build now uses the linear `config/grub/core.cfg`, and `mk-image.sh` fails if
the embedded config is missing or contains comments/conditionals. Already
written media can be repaired without touching partitions:

```sh
sudo scripts/repair-bios-boot.sh --image /dev/sdX --yes
```

The script backs up the old MBR (`*.mbr-backup`), rewrites the MBR code and the
embedding area with `write-bios-boot.sh`, preserves the partition table, and
verifies the `55AA` signature. It is not needed for images built from the
current tree.

## Security notes

- The updater accepts only signed manifests from the project key; every file is
  verified by size and SHA-256 before activation. Plain HTTP is allowed only
  with `NIGHTOS_UPDATE_INSECURE=1` for local tests.
- Build and update temporary files use `mktemp`; no fixed-name files in `/tmp`.
- `write-usb.sh` refuses partitions, the internal disk, and too-small devices;
  it asks for an explicit confirmation and offers no unattended mode except the
  internal `--assume-confirmed` used after `scrittura.sh` collected it.
- Default accounts are created by the first-boot wizard; the image ships no
  fixed password and no user account at all (`configure-rootfs.sh` fails the
  build if `/etc/passwd` contains a user with a real shell and uid >= 1000).
  Test credentials used during development must never be baked into artifacts.
- The wizard owns the home of the account it creates (`chown` only when the
owner is wrong) and checks `passwd -S` before leaving: an account that cannot
authenticate, or a home it cannot write, is what makes LightDM return to the
greeter after a correct password.

## Releases

`nightos-release.sh` builds `nightos.squashfs`, `nightos-update.txt` and its
signature with the project key; the private key is never stored in the
repository (CI reads it from a secret). `dist/` holds only the final ISO, USB
image and their `.sha256` files. The release workflow publishes the signed
manifest, the signature, the squashfs, the kernel/initramfs/GRUB components,
the SHA-256 file and, for images larger than 2 GiB, the verified `.img.gz`
asset. Release notes are in `docs/RELEASE-NOTES-<version>.md`.
