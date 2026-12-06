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
confirms the slot only after LightDM and the root filesystem are healthy; the
confirmation clears the attempt counter.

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

The official release is published on GitHub:

- Release page: [NightOS 1.3](https://github.com/wesee-linuxmain/NightOS/releases/tag/v1.3)
- ISO: `NightOS-1.3-x86_64.iso` (BIOS and UEFI)
- USB image: `NightOS-1.3.img.gz` (8 GiB image, compressed for the GitHub
  2 GiB per-asset limit; decompress before writing)
- Checksums: `SHA256SUMS-1.3` and `NightOS-1.3.img.gz.sha256`

Always verify the downloaded files before writing them.

## Install on USB

Use a USB stick of at least 8 GB. The target is the whole device (for example
`/dev/sdX`), never a partition such as `/dev/sdX1`; all data on it will be
lost.

```sh
sha256sum -c SHA256SUMS-1.3
gzip -t NightOS-1.3.img.gz
sha256sum -c NightOS-1.3.img.gz.sha256
gzip -dc NightOS-1.3.img.gz | sudo dd of=/dev/sdX bs=4M status=progress conv=fsync
sync
```

The ISO can be written to a USB stick with the same `dd` method or used
directly in a virtual machine. Do not copy the image as a file onto a
filesystem: it must be written at block level.

## First boot

NightOS starts with the GRUB menu (BIOS Legacy or UEFI) and then the first-boot
wizard. Choose the language, create the user account and password, and confirm
the keyboard layout. The choices are stored on the persistent partition and
survive reboots. The default session is XFCE with Nemo, Konsole and LibreWolf.

## Recovery and troubleshooting

The GRUB menu includes the previous boot entry and a recovery menu with
filesystem checks, an emergency shell and a return to the main menu. A slot
that fails three trial boots is replaced automatically by the fallback slot.
For a BIOS 1.2 stick that stops at the GRUB prompt, use
`sudo scripts/repair-bios-boot.sh --image /dev/sdX --yes`; the script preserves
the partition table and repairs only the boot area. For update problems run
`sudo update nightos --status`; the log is `/var/log/nightos-update.log`.

## Development

Build, test and repair instructions, the repository layout and the internals
of the A/B updater are documented in [`docs/DEVELOPMENT.md`](docs/DEVELOPMENT.md).

## Compatibility

- **BIOS Legacy** and **UEFI** boot, from the same image (hybrid ISO).

- x86\_64 hardware, 1.5 GB of RAM minimum (2 GB recommended), no dedicated GPU required (software rendering is supported).

- USB stick: 2 GB for the ISO, 8 GB for the image with persistence.

## Desktop

XFCE: panel with application menu, launchers, task list, network and audio indicators, clock, and a NightOS wallpaper and logo. The default browser is LibreWolf; the file manager is Nemo and the terminal is Konsole.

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

