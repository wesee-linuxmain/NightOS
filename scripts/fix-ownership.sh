#!/usr/bin/env bash
# NightOS - normalizza i proprietari del rootfs.
#
# Se una fase gira per errore fuori dalla user namespace (uid 0 = utente host),
# i file creati finiscono con uid host dell'utente. Nella namespace di build
# (uid 0 = 100000) quei file risultano di "nobody" e non sono piu' modificabili.
#
# Questo script entra in una namespace con DUE mappature:
#   ns 0    -> host <uid utente>   (per possedere i file "sbagliati")
#   ns 1000 -> host <base subuid>  (uid 0 della namespace di build)
# e sposta i file dall'una all'altra.
set -Eeuo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

BUILD_ROOT="${BUILD_ROOT:-/var/tmp/nightos-build}"
ROOTFS="$BUILD_ROOT/rootfs"
USER_UID="$(id -u)"
USER_GID="$(id -g)"
BASE_U="$(awk -F: -v u="$(id -un)" '$1==u{print $2}' /etc/subuid | head -1)"
COUNT_U="$(awk -F: -v u="$(id -un)" '$1==u{print $3}' /etc/subuid | head -1)"
BASE_G="$(awk -F: -v u="$(id -un)" '$1==u{print $2}' /etc/subgid | head -1)"
COUNT_G="$(awk -F: -v u="$(id -un)" '$1==u{print $3}' /etc/subgid | head -1)"

[ -d "$ROOTFS" ] || { echo "[fix-ownership] rootfs assente: $ROOTFS" >&2; exit 1; }

# Rootfs piatto (root reale o albero dell'utente): i file sono gia' del
# proprietario che li deve possedere nella namespace; i proprietari dei
# pacchetti vengono applicati al momento della creazione del squashfs.
if [ "$(stat -c %u "$ROOTFS" 2>/dev/null)" = "$(id -u)" ]; then
  echo "[fix-ownership] rootfs piatto: nessuna correzione necessaria"
  exit 0
fi

# Build come root reale: il rootfs e' gia' scritto con gli uid/gid definitivi,
# non esiste alcuna mappatura subuid da normalizzare.
if [ "${NIGHTOS_ROOT_BUILD:-0}" = 1 ] && [ "$(id -u)" = 0 ]; then
  echo "[fix-ownership] build root: proprietari gia' definitivi"
  exit 0
fi

if [ "$(id -u)" = 0 ] && [ "$BASE_U" != "0" ]; then
  # gia' dentro la namespace di correzione
  n=$(find "$ROOTFS" -xdev \( -uid 0 -o -gid 0 \) 2>/dev/null | wc -l)
  if [ "$n" -eq 0 ]; then
    echo "[fix-ownership] nessun file con proprietario errato"
    exit 0
  fi
  echo "[fix-ownership] correggo $n elementi con proprietario host"
  find "$ROOTFS" -xdev \( -uid 0 -o -gid 0 \) -print0 2>/dev/null \
    | xargs -0 -r chown -h 1000:1000
  left=$(find "$ROOTFS" -xdev \( -uid 0 -o -gid 0 \) 2>/dev/null | wc -l)
  echo "[fix-ownership] residui: $left"
  [ "$left" -eq 0 ]
  exit
fi

exec unshare --user \
  --map-users "0:${USER_UID}:1" --map-users "1000:${BASE_U}:${COUNT_U}" \
  --map-groups "0:${USER_GID}:1" --map-groups "1000:${BASE_G}:${COUNT_G}" \
  --setuid 0 --setgid 0 \
  --mount --pid --fork --mount-proc \
  bash "$0" "$@"
