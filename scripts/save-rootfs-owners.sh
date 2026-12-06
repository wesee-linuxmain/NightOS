#!/usr/bin/env bash
# NightOS - salva la mappa dei proprietari di uno squashfs.
#
# Serve quando il rootfs viene estratto senza privilegi (tutti i file
# appartengono all'utente): la mappa conserva gli uid/gid originali dei
# pacchetti e viene usata da mksquashfs con le pseudo-definizioni.
#
# Uso: scripts/save-rootfs-owners.sh <squashfs> <file-tsv>
set -Eeuo pipefail

SQUASH="${1:?uso: $0 <squashfs> <file-tsv>}"
OUT="${2:?uso: $0 <squashfs> <file-tsv>}"
[ -f "$SQUASH" ] || { echo "squashfs non trovato: $SQUASH" >&2; exit 1; }

python3 - "$SQUASH" "$OUT" <<'PY'
import subprocess
import sys

squash, out_path = sys.argv[1:3]
listing = subprocess.run(
    ["unsquashfs", "-lln", squash],
    check=False, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL
).stdout.decode("utf-8", "surrogateescape")

with open(out_path, "w", encoding="utf-8", errors="surrogateescape") as out:
    for line in listing.splitlines():
        parts = line.split(None, 5)
        if len(parts) < 6:
            continue
        try:
            uid, gid = parts[1].split("/", 1)
            uid, gid = int(uid), int(gid)
        except ValueError:
            continue
        path = parts[5]
        if " -> " in path:
            path = path.split(" -> ", 1)[0]
        prefix = "squashfs-root/"
        if path == "squashfs-root":
            continue
        if not path.startswith(prefix):
            continue
        out.write("%s\t%d\t%d\n" % (path[len(prefix):], uid, gid))
print("mappa proprietari: %s" % out_path)
PY
