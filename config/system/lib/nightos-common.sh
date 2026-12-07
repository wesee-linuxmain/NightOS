# NightOS - funzioni condivise dai comandi di sistema
# ---------------------------------------------------------------
# Sorgente: /usr/local/lib/nightos/common.sh (installata da
# configure-rootfs.sh insieme ai comandi in /usr/local/sbin).
#
# Contiene SOLO cio' che era duplicato in piu' comandi:
#   * percorsi dello stato del sistema Live (definiti dall'initramfs);
#   * etichette delle partizioni (incluse quelle dei supporti 0.2);
#   * ricerca di un dispositivo per etichetta;
#   * verifica dei privilegi di root.
#
# Non ha effetti collaterali: definisce variabili e funzioni, non esegue nulla.
# Chi la usa deve avere "set -u": tutte le variabili lette usano ${VAR:-}.
# ---------------------------------------------------------------

# --- percorsi dello stato del sistema Live (scritti dall'initramfs) ----------
NIGHTOS_RUN=${NIGHTOS_RUN:-/run/nightos}
NIGHTOS_PERSIST=${NIGHTOS_PERSIST:-$NIGHTOS_RUN/persist}
NIGHTOS_MEDIUM=${NIGHTOS_MEDIUM:-$NIGHTOS_RUN/medium}
NIGHTOS_STATE=${NIGHTOS_STATE:-$NIGHTOS_RUN}

# --- etichette del supporto -------------------------------------------------
# Le NIGHTOS-* sono quelle correnti. Le MYLINUX-* restano accettate perche' i
# supporti scritti con MyLinux Portable 0.2 (stesso layout, stesse partizioni)
# devono continuare ad avviarsi e a riusare la loro persistenza.
NIGHTOS_LABEL_SYS=NIGHTOS-SYS
NIGHTOS_LABEL_SYS_LEGACY=MYLINUX-SYS
NIGHTOS_LABEL_SYS_FALLBACK=NIGHTOS-ESP
NIGHTOS_LABEL_SYS_LEGACY_FALLBACK=MYLINUX-ESP
NIGHTOS_LABEL_PERSIST=NIGHTOS-PERSIST
NIGHTOS_LABEL_PERSIST_LEGACY=MYLINUX-PERSIST

# --- colori per i messaggi (ogni comando formatta le proprie righe) ---------
if [ -t 1 ]; then
    NIGHTOS_BLUE=$'\033[1;34m'; NIGHTOS_GREEN=$'\033[1;32m'
    NIGHTOS_YELLOW=$'\033[1;33m'; NIGHTOS_RED=$'\033[1;31m'
else
    NIGHTOS_BLUE=''; NIGHTOS_GREEN=''; NIGHTOS_YELLOW=''; NIGHTOS_RED=''
fi
NIGHTOS_N=$'\033[0m'
# nomi brevi usati dagli script esistenti
BLUE=$NIGHTOS_BLUE; GREEN=$NIGHTOS_GREEN; YELLOW=$NIGHTOS_YELLOW
RED=$NIGHTOS_RED; N=$NIGHTOS_N

# --- primitive condivise dai comandi -----------------------------------------
# Erano copiate in piu' comandi con varianti diverse (larghezza, riga vuota
# iniziale, controllo dell'uscita): ora c'e' una sola definizione.

# nightos_section TESTO...: intestazione di sezione del report.
nightos_section() {
    printf '\n%s== %s ==%s\n' "$BLUE" "$*" "$N"
}

# nightos_have COMANDO: vero se il comando e' disponibile nel PATH.
nightos_have() {
    command -v "${1:-}" >/dev/null 2>&1
}

# nightos_parent_disk PERCORSO: disco che contiene una partizione
# (/dev/sda1 -> /dev/sda, /dev/nvme0n1p2 -> /dev/nvme0n1).
nightos_parent_disk() {
    case "${1:-}" in
        /dev/nvme*|/dev/mmcblk*) printf '%s' "$(printf '%s' "$1" | sed 's/p[0-9]*$//')" ;;
        /dev/sd*|/dev/vd*|/dev/hd*) printf '%s' "$(printf '%s' "$1" | sed 's/[0-9]*$//')" ;;
        *) printf '%s' "$1" ;;
    esac
}

# nightos_device_authorized PERCORSO
#   Vero se il dispositivo e' USB, ottico o dichiarato rimovibile dal firmware.
#   Serve a impedire che un comando NightOS legga o scriva un disco interno.
nightos_device_authorized() {
    local dev sys rem
    dev=$(readlink -f "${1:-}" 2>/dev/null) || return 1
    case "$dev" in /dev/loop*|/dev/dm-*|/dev/md*|/dev/zram*|/dev/ram*|"") return 1 ;; esac
    sys=$(readlink -f "/sys/class/block/$(basename "$dev")" 2>/dev/null) || return 1
    case "$sys" in
        *"/usb"*|*"/sr"*) return 0 ;;
    esac
    case "$dev" in /dev/sr*) return 0 ;; esac
    rem=$(cat "/sys/class/block/$(basename "$dev")/removable" 2>/dev/null || true)
    [ "$rem" = 1 ] && return 0
    return 1
}

# nightos_authorized_devices
#   Elenca (una per riga) le partizioni dei dispositivi autorizzati.
nightos_authorized_devices() {
    local p name dev
    for p in /sys/class/block/*; do
        name=$(basename "$p")
        case "$name" in loop*|ram*|zram*|dm-*|md*) continue ;; esac
        dev="/dev/$name"
        [ -b "$dev" ] || continue
        case "$name" in
            sr*) : ;;
            *) [ -f "$p/partition" ] || continue ;;
        esac
        nightos_device_authorized "$dev" || continue
        printf '%s\n' "$dev"
    done
}

# nightos_label_device ETICHETTA...
#   Stampa il dispositivo che porta una delle etichette indicate (la prima che
#   esiste). Usa /dev/disk/by-label (istantaneo, creato da udev) verificando che
#   la destinazione sia un dispositivo autorizzato; solo da root completa con
#   blkid -p ristretto ai dispositivi autorizzati. `blkid -L` non viene usato:
#   esaminerebbe anche i dischi interni per cercare l'etichetta.
nightos_label_device() {
    local label dev d
    for label in "$@"; do
        [ -n "$label" ] || continue
        if [ -e "/dev/disk/by-label/$label" ]; then
            dev=$(readlink -f "/dev/disk/by-label/$label")
            if nightos_device_authorized "$dev"; then
                printf '%s' "$dev"
                return 0
            fi
        fi
        [ "$(id -u)" -eq 0 ] || continue
        for d in $(nightos_authorized_devices); do
            if [ "$(blkid -p -o value -s LABEL "$d" 2>/dev/null)" = "$label" ]; then
                printf '%s' "$d"
                return 0
            fi
        done
    done
    return 1
}

# nightos_boot_partition
#   Partizione che contiene /boot e /system (kernel, initramfs, GRUB, squashfs).
#   Il layout attuale usa NIGHTOS-SYS; NIGHTOS-ESP e le etichette 0.2 coprono i
#   supporti scritti dalle versioni precedenti.
nightos_boot_partition() {
    nightos_label_device "$NIGHTOS_LABEL_SYS" "$NIGHTOS_LABEL_SYS_LEGACY" \
                         "$NIGHTOS_LABEL_SYS_FALLBACK" "$NIGHTOS_LABEL_SYS_LEGACY_FALLBACK"
}

# nightos_persist_partition
#   Partizione ext4 dei dati (overlay di sistema + /home).
nightos_persist_partition() {
    nightos_label_device "$NIGHTOS_LABEL_PERSIST" "$NIGHTOS_LABEL_PERSIST_LEGACY"
}

# nightos_persist_active
#   Vero se la persistenza e' montata (cioe' se le modifiche vengono salvate).
nightos_persist_active() {
    mountpoint -q "$NIGHTOS_PERSIST" 2>/dev/null
}

# write_le32 FILE OFFSET VALORE
#   Scrive un intero little-endian a 4 byte all'offset indicato (voci della
#   tabella di partizione MBR). printf emette i byte direttamente nella pipe:
#   passare per una command substitution perderebbe i byte nulli e sfaserebbe
#   la voce. Usata da nightos-persist e nightos-storage.
write_le32() {
    local v=$3
    printf "\\$(printf '%03o' $(( v & 255 )))\\$(printf '%03o' $(( (v >> 8) & 255 )))\\$(printf '%03o' $(( (v >> 16) & 255 )))\\$(printf '%03o' $(( (v >> 24) & 255 )))" \
        | dd of="$1" bs=1 seek="$2" conv=notrunc status=none
}

# nightos_require_root [messaggio]
nightos_require_root() {
    if [ "$(id -u)" -ne 0 ]; then
        printf '%s\n' "$(n_ 'ERROR: run as root (use sudo)')${1:+ ($1)}" >&2
        exit 1
    fi
}

# messaggi localizzati (/usr/local/lib/nightos/i18n.sh): n_ e nf_
# Nel sistema installato la libreria si chiama i18n.sh; nell'albero del progetto
# conserva il prefisso (nightos-i18n.sh). Si accettano entrambi i nomi.
_nightos_i18n_dir=$(dirname "${BASH_SOURCE[0]}")
for _nightos_i18n in "$_nightos_i18n_dir/i18n.sh" "$_nightos_i18n_dir/nightos-i18n.sh"; do
    if [ -r "$_nightos_i18n" ]; then
        . "$_nightos_i18n"
        break
    fi
done
unset _nightos_i18n _nightos_i18n_dir
