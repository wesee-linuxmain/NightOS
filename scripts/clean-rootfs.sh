#!/usr/bin/env bash
# Rimuove l'area di build.
# I file dell'utente (inputs, out) si cancellano normalmente; quelli del rootfs
# appartengono all'uid 100000 (mmdebstrap --map-auto) e vanno rimossi dentro la
# stessa user namespace, dove quell'uid e' root. La directory del rootfs resta:
# mmdebstrap accetta una destinazione esistente ma vuota.
set -Eeuo pipefail
BUILD_ROOT="${BUILD_ROOT:-/var/tmp/nightos-build}"
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

if [ "$(id -u)" != 0 ]; then
  rm -rf "$BUILD_ROOT/inputs" "$BUILD_ROOT/out" 2>/dev/null || true
  # dentro la namespace la home dell'utente (0700) non e' raggiungibile:
  # lo script viene passato via stdin invece che per percorso
  "$(dirname "$0")/ns-exec.sh" bash -s "$@" < "$0" || true
  echo "[clean] area di build ripulita: $BUILD_ROOT"
  exit 0
fi

if [ -d "$BUILD_ROOT/rootfs" ]; then
  find "$BUILD_ROOT/rootfs" -mindepth 1 -delete 2>/dev/null || \
    find "$BUILD_ROOT/rootfs" -mindepth 1 -exec rm -rf {} + 2>/dev/null || true
  echo "[clean] contenuto di $BUILD_ROOT/rootfs rimosso"
fi
