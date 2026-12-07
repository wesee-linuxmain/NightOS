# Security

## Reporting a vulnerability

Open a private security advisory on the project repository
(`Security` → `Report a vulnerability`) instead of a public issue. Please
include the affected version, the steps to reproduce and the impact. Reports
about the signed update chain, device selection, archive restore or the
first-boot wizard are especially welcome.

## Scope and guarantees

NightOS never installs to, or writes on, the internal disk. The guarantees the
code enforces are:

| Area | Rule |
| --- | --- |
| Persistent layer | Only USB, optical or firmware-removable media (`nightos_device_authorized`, `dev_is_medium` in the initramfs), including explicit `nightos.persistence=/dev/...` paths |
| USB writing | Whole block device, USB transport required, excluded `/dev/nvme*`, `/dev/mmcblk*`, `/dev/md*`, `/dev/dm-*`, `/dev/loop*`, `/dev/ram*`, typed confirmation |
| Updates | Manifest signed with the project Ed25519 key; every asset verified by size and SHA-256; only the inactive slot is written; activation is the last step |
| Rollback | Boot attempts counted in `grubenv`; three failed boots fall back to the previous slot; the initramfs rejects an invalid squashfs and realigns the state |
| Backup | Archives are written as `.part`, verified by re-reading them, then renamed |
| Restore | Whole archive validated before extraction (absolute paths, `..`, roots outside `home/` and `overlay/upper/`, devices, pipes, links escaping the tree, entries written through a link) |
| Accounts | The image ships no user account; the wizard creates it and verifies it can authenticate |

## Secrets and keys

The release signing private key is never stored in the repository. It is passed
to `scripts/nightos-release.sh` with `--key` or `NIGHTOS_SIGNING_KEY` (default
`~/.nightos/update-signing-key.pem`); only `config/system/update-pubkey.pem` is
tracked. Build and verification logs must not contain credentials; temporary
files are created with `mktemp`.

## Out of scope

NightOS is a live system on removable media: physical access to the stick,
firmware attacks and malicious USB devices are outside the threat model. There
is no full-disk encryption; anyone with the stick can read the data on it.
