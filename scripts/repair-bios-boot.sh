#!/usr/bin/env bash
# NightOS - riparazione dell'area di avvio BIOS di un'immagine gia' scritta.
#
# Le immagini NightOS 1.2 per USB non raggiungono il menu GRUB in BIOS: il
# core.img incorporato contiene il vecchio config/grub/embedded.cfg, che usa
# commenti e 'if'. GRUB esegue il config incorporato in modalita' sourcecode,
# dove '#' e 'if' non esistono: lo script si interrompe prima di cercare la
# partizione e di caricare il menu, e GRUB resta al prompt 'grub>' (prefix e
# root vuoti). La partizione, i file e i moduli sono sani: basta riscrivere
# l'area di avvio con un core.img che incorpora config/grub/core.cfg.
#
# Attenzione: l'immagine riparata NON e' piu' quella pubblicata (cambiano i
# byte e l'hash) e va ri-testata. Per una release nuova usare mk-image.sh, che
# scrive gia' l'area corretta; questo script serve per una chiavetta 1.2 gia'
# scritta (o per verificare la correzione su una copia).
#
# Uso: repair-bios-boot.sh <immagine> [--core FILE] [--yes]
#   --core FILE  core.img da scrivere (default: build/core.img o core.img
#                accanto allo script/build corrente)
set -Eeuo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="$PROJECT_DIR/tools/root/usr/bin:$PATH:/usr/sbin:/sbin"
die() { printf 'repair-bios-boot: ERRORE: %s\n' "$*" >&2; exit 1; }

IMG=${1:-}; shift || true
CORE="${PROJECT_DIR}/build/core.img"
YES=0
while [ $# -gt 0 ]; do
    case "$1" in
        --core) CORE="${2:-}"; shift 2 ;;
        --yes)  YES=1; shift ;;
        -h|--help)
            sed -n '2,23p' "$0" | sed 's/^# \{0,1\}//'
            exit 0 ;;
        *) die "opzione sconosciuta: $1" ;;
    esac
done
[ -n "$IMG" ] && [ -f "$IMG" ] || die "immagine mancante (uso: repair-bios-boot.sh <immagine>)"
[ -f "$CORE" ] || die "core.img non trovato ($CORE): eseguire prima 'scripts/build.sh image'"
[ "$(id -u)" = 0 ] || [ -w "$IMG" ] || die "immagine non scrivibile"

sig=$(dd if="$IMG" bs=1 skip=510 count=2 status=none | od -An -tx1 | tr -d ' \n')
[ "$sig" = "55aa" ] || die "firma MBR 55AA assente: non sembra un'immagine NightOS"

BACKUP="${IMG}.mbr-backup"
[ -e "$BACKUP" ] || dd if="$IMG" of="$BACKUP" bs=512 count=2048 status=none \
    || die "backup del MBR non riuscito"

if [ "$YES" != 1 ]; then
    printf 'Immagine : %s\n' "$IMG"
    printf 'core.img : %s (%s byte)\n' "$CORE" "$(stat -c %s "$CORE")"
    printf 'Verranno riscritti solo MBR e area di embedding (settori 0-%s), tabella delle partizioni preservata.\n' \
        "$(( $(parted -s -m "$IMG" unit B print 2>/dev/null | awk -F: '$1==1{gsub(/B$/,"",$2);print $2}') / 512 - 1 ))"
    printf 'Backup del settore di avvio: %s\n' "$BACKUP"
    printf 'Continuare? [s/N] '
    read -r a || a=""
    case "$a" in s|S|si|Si|SI|y|Y) : ;; *) die "annullato" ;; esac
fi

bash "$PROJECT_DIR/scripts/write-bios-boot.sh" "$IMG" "$CORE"

# Verifica indipendente: tabella identica al backup, firma presente, struttura
# delle partizioni invariata.
dd if="$IMG" bs=1 skip=446 count=64 status=none | cmp -s - <(dd if="$BACKUP" bs=1 skip=446 count=64 status=none) \
    || die "la tabella delle partizioni non coincide con il backup"
sha256sum "$IMG" > "$IMG.sha256"
printf 'immagine riparata: %s\n' "$IMG"
cat "$IMG.sha256"
printf 'Riavviare in BIOS (o in QEMU BIOS) per verificare il menu GRUB; la riparazione cambia l'"'"'hash dell'"'"'immagine.\n'
