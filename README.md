# **🌙 Welcome to NightOS**

**A project born from passion, built with curiosity, and envisioned to grow with the community.**

**NightOS is an independent Linux project created with the ambition of building an operating system focused on simplicity, performance, efficiency and a clean user experience.**

**I'm the creator of NightOS, and I want to be transparent: my programming and Linux development knowledge is still limited. Throughout this journey, I've used Artificial Intelligence as a learning and development assistant to help me bring my ideas to life, understand technologies and build this project.**

**But I don't want NightOS to remain just my personal project.**

**I'm publishing it on GitHub because I believe that great projects can grow beyond the abilities of a single person. My dream is to build a community of developers, Linux enthusiasts and curious people who share the same vision and want to help NightOS evolve.**

**Whether you're an experienced developer, a Linux enthusiast, or someone who simply wants to help, you're welcome here.**

**Every suggestion, bug report, improvement, idea and contribution can make a difference.**

**I want to sincerely thank, in advance, everyone who will dedicate their time, knowledge and passion to helping NightOS grow.**

**Let's learn, build and improve together.**

**Let's make NightOS something great. 🌙**

***Built with passion. Improved with community.***


# NightOS

NightOS is a portable Linux distribution based on Debian 13 ("trixie"), built to run from a USB stick (or an ISO image) without installing anything on the internal disk. It uses the XFCE desktop, boots on both BIOS Legacy and UEFI, and keeps your data on the stick.

English is the default language. At first boot the wizard asks for English or Italian and applies the choice to the whole system; the selection is stored on the USB stick and kept across reboots.

## Strengths

- **Lightweight** — only the components that are actually needed; the running system stays under 3 GB of RAM.

- **Fast** — quick boot, applications open immediately, the interface stays responsive.

- **Smart RAM** — the system image is read on demand into the page cache, so repeated accesses do not go back to the USB stick.

- **Stable** — reliable during long sessions, with a read-only system image and a persistent data partition.

- **Portable** — boots from USB on compatible hardware, BIOS Legacy and UEFI.

- **Persistent** — data and settings are saved on the stick and restored at the next boot.

- **Simple** — a clean XFCE desktop, XFCE settings, and no unnecessary applications.

- **Efficient** — balanced use of RAM, CPU and storage.

## Philosophy

Keep only what is necessary. Maximize performance, simplicity and reliability.

NightOS is lightweight, fast, minimal, stable, portable, efficient, reliable and simple. Stability is never traded for theoretical speed, and no component is added that makes the system heavier without a concrete purpose.

## How it works: RAM + USB

The system lives in a compressed (squashfs) image on the stick and is mounted read-only; the kernel reads the blocks it needs and keeps them in the page cache (memory that can be reclaimed). A background service warms the cache for the components used in normal work, with low I/O and CPU priority.

Your data is not in that image: it lives on a separate ext4 partition (`NIGHTOS-PERSIST`) holding an overlay for system changes and `/home`. Nothing is copied into a RAM disk, and the internal disk is never touched. Two boot modes are available from the menu: load in RAM (default) or run from the USB stick; persistence is active in both.

## Updates and rollback (A/B slots)

The stick holds two independent system slots: **A** (the shipped system) and **B**
(empty until the first update). An update never touches the running system: it
is written to the inactive slot, verified, and activated at the next boot with
three trial boots.

- `sudo update nightos` — installs the latest NightOS **release** (system image,
kernel, initramfs, GRUB menu and bootloader) into the inactive slot. The
manifest is signed (Ed25519) and every file is checked by size and SHA-256; the
current slot keeps running until the reboot. Add `--force` to reinstall the
same version. `--check` only reports whether a newer release exists.
- `sudo nightos-update` — updates the **Debian packages** of the running system
(kernel, initramfs and boot entries included), like a normal Debian system; it
is not the A/B release update.
- `sudo nightos-update --rollback` — boots the previous kernel from the GRUB
menu ("kernel precedente").
- `nightos-version` — version and update status.

Rollback is automatic. GRUB counts the attempts in `grubenv`: a boot that does
not reach the desktop (panic, hang, power loss before the health service) is
counted before the kernel is loaded, and after three attempts GRUB boots the
fallback slot. The initramfs also checks that the image of the booted slot is a
valid squashfs and, if it is not, switches to the other slot and realigns the
state on disk (`slot-state` and `grubenv`). The `nightos-slot-health` service
confirms the slot only after the greeter (or an XFCE session) has really started
and the root filesystem is healthy; the confirmation clears the attempt
counter.

Media created by 1.0 (one system partition) cannot be updated A/B: the updater
refuses and points to `sudo nightos-migrate-ab`. Media created by 1.1 and 1.2
(three partitions, kernel in `/boot`) are upgraded in place: the first update
also writes the `/boot/a` chain, so the fallback slot never boots with the old
initramfs that ignored `nightos.slot=`. From 1.3 the layout is complete.

Known limits: releases must be signed with the project key (no unsigned or
third-party releases); downloads are full images (no delta updates); plain
HTTP is accepted only with `NIGHTOS_UPDATE_INSECURE=1` for local tests. After a
slot has been confirmed, the previous image remains in the other slot until
the next update, so rolling back a confirmed release means booting the other
slot from GRUB (or the "previous kernel" entry), not a button in the desktop.

## Download

The published release is
[NightOS 1.5](https://github.com/wesee-linuxmain/NightOS/releases/tag/v1.5)
(`NightOS-1.5-x86_64.iso`, `NightOS-1.5.img.gz`, `SHA256SUMS-1.5`).
Changes are listed in [`docs/RELEASE-NOTES-1.5.md`](docs/RELEASE-NOTES-1.5.md)
and [`CHANGELOG.md`](CHANGELOG.md). Release 1.4 and its artifacts remain
available for historical reference.

The artifacts of the current source tree are built locally (see
[`docs/DEVELOPMENT.md`](docs/DEVELOPMENT.md)) and are named after the version
in `config/build.conf`: `NightOS-<version>.img` (USB image) and
`NightOS-<version>-x86_64.iso` (hybrid ISO). The examples below use
`<version>` for that value.

Always verify the artifacts before writing them.

## Install on USB

The project ships two artifacts, and they are **not** interchangeable when it
comes to saving data:

| File | Contents | Persistence |
| --- | --- | --- |
| `NightOS-<version>.img` | complete portable system (8 GiB): `NIGHTOS-SYS`, `NIGHTOS-PERSIST`, `NIGHTOS-B` | **yes**, already present at the first boot |
| `NightOS-<version>-x86_64.iso` | hybrid ISO for BIOS and UEFI (also usable with `-cdrom` in a virtual machine) | only when written with `scripts/write-usb.sh`, or after `sudo nightos-persist add` |

An ISO9660 image cannot contain a partition. A hybrid ISO written with `dd`
therefore boots NightOS but **runs in temporary mode**: the account, documents
and settings live in RAM and are lost at shutdown, and the boot log shows
`no persistent partition (LABEL=NIGHTOS-PERSIST)`. That is not a fault of the
stick: it is what the ISO alone can provide.

### Persistent USB stick (recommended)

Use a stick of at least 8 GB. The target is the whole device (for example
`/dev/sdX`), never a partition such as `/dev/sdX1`; all data on it will be
lost.

```sh
sha256sum -c SHA256SUMS-<version>
gzip -t NightOS-<version>.img.gz
gzip -dc NightOS-<version>.img.gz | sudo dd of=/dev/sdX bs=4M status=progress conv=fsync
sync
```

The image contains the persistent partition already formatted
(`LABEL=NIGHTOS-PERSIST`, ext4). The first boot finds it, and accounts,
passwords, documents, downloads, desktop settings and installed programs are
stored there and restored at the next boot. The same layout can be written with
the project script, which also extends the persistence to the real capacity of
the stick:

```sh
./scrittura.sh --write /dev/sdX
```

### ISO on a USB stick

Written with the project script, the stick stays persistent: after copying
the ISO, the free space left on the stick (at least 1 GiB) is used to create
`NIGHTOS-PERSIST` and format it ext4. No existing partition is modified; only
a free entry of the partition table is used.

```sh
sudo scripts/write-usb.sh --device /dev/sdX --artifact iso
```

Add `--no-persist` for a plain live stick.

If the ISO was already written with `dd`, the persistence can be added later
from the running system without rewriting anything:

```sh
sudo nightos-persist add
```

The command uses the free space after the last partition, asks for an explicit
confirmation, and never deletes existing data. A reboot activates it. In a
virtual machine the ISO runs in temporary mode, or uses a `NIGHTOS-PERSIST`
partition present on another attached stick.

Do not copy an image as a file onto a filesystem: it must be written at block
level.

## First boot

NightOS starts with the GRUB menu (BIOS Legacy or UEFI) and then the first-boot
wizard. Choose the language and create the user account and password; the
keyboard starts as Italian and Alt+Shift switches to English. The choices are
stored on the persistent partition and survive reboots. The default session is
XFCE with Nemo, Konsole and Firefox ESR.

## Recovery and troubleshooting

The GRUB menu includes the previous boot entry and a recovery menu with
filesystem checks, an emergency shell and a return to the main menu. A slot
that fails three trial boots is replaced automatically by the fallback slot.
For a BIOS 1.2 stick that stops at the GRUB prompt, use
`sudo scripts/repair-bios-boot.sh --image /dev/sdX --yes`; the script preserves
the partition table and repairs only the boot area. For update problems run
`sudo update nightos --status`; the log is `/var/log/nightos-update.log`.

## Documentation

| Document | Contents |
| --- | --- |
| [`docs/DEVELOPMENT.md`](docs/DEVELOPMENT.md) | architecture, repository layout, build phases, tests, BIOS repair, release process |
| [`docs/RELEASE-NOTES-1.5.md`](docs/RELEASE-NOTES-1.5.md) | what changed in 1.5 |
| [`CHANGELOG.md`](CHANGELOG.md) | changes of every published release |
| [`SECURITY.md`](SECURITY.md) | security policy and guarantees enforced by the code |
| [`CONTRIBUTING.md`](CONTRIBUTING.md) | how to report, change and verify a contribution |

## Compatibility

- **BIOS Legacy** and **UEFI** boot, from the same image (hybrid ISO).

- x86\_64 hardware, 1.5 GB of RAM minimum (2 GB recommended), no dedicated GPU required (software rendering is supported).

- USB stick: 8 GB with persistence (USB image, or ISO written with
  `scripts/write-usb.sh`); a 2 GB stick is enough for a temporary live system.

## Desktop

XFCE: panel with application menu, launchers, task list, network and audio indicators, clock, and a NightOS wallpaper and logo. The default browser is Firefox ESR; the file manager is Nemo and the terminal is Konsole.

## License

NightOS is licensed under the **GNU General Public License v3.0 or later (GPL-3.0-or-later)**.

You are free to:

- Use NightOS for any purpose, including commercial use.

- Study how NightOS works.

- Modify the source code.

- Redistribute original or modified versions.

- Sell copies of NightOS.

Under the terms of the GPL-3.0-or-later license, anyone distributing modified versions must comply with its requirements, including providing the corresponding source code under the applicable GPL terms.

The NightOS name and logo are not automatically covered by this software license. Permission to use the official project identity is not granted by the GPL.

**Full license:** [https://www.gnu.org/licenses/gpl-3.0.html](https://www.gnu.org/licenses/gpl-3.0.html)

**License identifier:** `GPL-3.0-or-later`

