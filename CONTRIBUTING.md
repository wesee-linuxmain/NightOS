# Contributing

NightOS is a small project; contributions are welcome as issues, fixes and
documentation. The rules below keep the codebase small and reviewable.

## Before you start

- Read `docs/DEVELOPMENT.md` (architecture, repository layout, build phases,
  testing) and `docs/RELEASE-NOTES-<version>.md` for the current behaviour.
- Bug reports should include the release, the boot mode (BIOS/UEFI), the
  artifact used (ISO or USB image) and the relevant lines from the boot log or
  `journalctl -b`.

## Principles

- Preserve the design: read-only SquashFS system, overlay and `/home` on
  `NIGHTOS-PERSIST`, A/B slots, signed updates, XFCE, BIOS and UEFI from one
  image.
- No new features in a fix, and no fix without a cause you can demonstrate.
- Prefer removing complexity over adding abstractions. Shared logic belongs in
  `config/system/lib/` (runtime) or `scripts/lib/` (build); do not copy a helper
  into a third script.
- Keep destructive operations guarded: validate the device, require an explicit
  confirmation, never write outside the intended target.

## Checking a change

```sh
bash -n <changed scripts>
./scripts/build.sh verify      # 459 static checks, logs/verify-report.txt
```

For changes that affect boot, persistence, the session or the updater, run the
relevant QEMU tests described in `docs/DEVELOPMENT.md` (BIOS and UEFI, USB image
and ISO) and state in the pull request which tests were run and which were not.

## Style

- Bash with `set -Eeuo pipefail` unless a script documents why it needs `-u`
  relaxed; always quote variables.
- English for code comments and documentation; user messages go through `n_()` /
  `nf_()` with the catalog in `config/system/locale/it.po`.
- One responsibility per script; section headers in reports use
  `nightos_section`.
- Update the documentation together with the code: an outdated instruction is a
  bug.
