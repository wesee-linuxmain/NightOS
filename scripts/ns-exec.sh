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

flat_fallback() {
  # Rootfs piatto (file dell'utente): unshare -r lo rende root nella namespace
  # senza bisogno di newuidmap. E' la modalita' usata quando il sandbox
  # impedisce la mappatura del range subuid (NoNewPrivs=1).
  echo "[ns-exec] mappatura subuid non disponibile: uso unshare -r" >&2
  exec unshare --map-root-user --mount --pid --fork --mount-proc "$@"
}

# Rootfs piatto (albero dell'utente, proprietari dei pacchetti applicati solo
# con le pseudo-definizioni di mksquashfs): la mappatura multi-uid renderebbe
# root un uid del range subuid, che NON possiede i file del rootfs, e ogni
# scrittura in /etc o /usr finirebbe con "Permesso negato". In quel caso serve
# la mappatura singola (root = utente), come gia' fa fix-ownership.sh.
FLAT_ROOTFS="${BUILD_ROOT:-/var/tmp/nightos-build}/rootfs"
if [ -d "$FLAT_ROOTFS" ] && [ "$(stat -c %u "$FLAT_ROOTFS" 2>/dev/null)" = "$(id -u)" ]; then
  flat_fallback "$@"
fi

if [ -z "$BASE_U" ] || [ -z "$COUNT_U" ]; then
  flat_fallback "$@"
fi

# La mappatura multi-uid richiede newuidmap; se il sandbox lo impedisce si
# continua con la mappatura singola, valida per un rootfs gia' dell'utente.
if ! unshare --user \
       --map-users "0:${BASE_U}:${COUNT_U}" \
       --map-groups "0:${BASE_G:-$BASE_U}:${COUNT_G:-$COUNT_U}" \
       --setuid 0 --setgid 0 \
       --mount --pid --fork --mount-proc true 2>/dev/null; then
  flat_fallback "$@"
fi

exec unshare --user \
  --map-users "0:${BASE_U}:${COUNT_U}" \
  --map-groups "0:${BASE_G:-$BASE_U}:${COUNT_G:-$COUNT_U}" \
  --setuid 0 --setgid 0 \
  --mount --pid --fork --mount-proc \
  "$@"
