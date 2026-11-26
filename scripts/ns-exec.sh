#!/usr/bin/env bash
# NightOS - esecuzione in user namespace con la mappatura corretta.
#
# mmdebstrap (--mode=unshare) scrive i file del rootfs con uid/gid nel range
# subuid dell'utente (tipicamente 100000+). Per leggere quei file come root,
# preservando i gruppi speciali (shadow, messagebus, tty, ...), serve una
# namespace che mappi l'inizio del range subuid su uid 0:
#
#   host 100000 -> ns 0     (root)
#   host 100042 -> ns 42    (shadow)
#   host 100996 -> ns 996   (messagebus)
#
# Questo script calcola il range da /etc/subuid e /etc/subgid.
#
# Uso: scripts/ns-exec.sh <comando> [argomenti...]
set -Eeuo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

if [ "$#" -eq 0 ]; then
  echo "uso: $0 <comando> [argomenti...]" >&2
  exit 2
fi

# gia' root (dentro la namespace): esegue direttamente
if [ "$(id -u)" = 0 ]; then
  exec "$@"
fi

USER_NAME="$(id -un)"
BASE_U="$(awk -F: -v u="$USER_NAME" '$1==u{print $2}' /etc/subuid 2>/dev/null | head -1)"
COUNT_U="$(awk -F: -v u="$USER_NAME" '$1==u{print $3}' /etc/subuid 2>/dev/null | head -1)"
BASE_G="$(awk -F: -v u="$USER_NAME" '$1==u{print $2}' /etc/subgid 2>/dev/null | head -1)"
COUNT_G="$(awk -F: -v u="$USER_NAME" '$1==u{print $3}' /etc/subgid 2>/dev/null | head -1)"

if [ -z "$BASE_U" ] || [ -z "$COUNT_U" ]; then
  echo "[ns-exec] nessun range subuid per $USER_NAME; uso --map-auto" >&2
  exec unshare --map-auto --map-root-user --mount --pid --fork --mount-proc "$@"
fi

exec unshare --user \
  --map-users "0:${BASE_U}:${COUNT_U}" \
  --map-groups "0:${BASE_G:-$BASE_U}:${COUNT_G:-$COUNT_U}" \
  --setuid 0 --setgid 0 \
  --mount --pid --fork --mount-proc \
  "$@"
