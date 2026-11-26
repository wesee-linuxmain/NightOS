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

