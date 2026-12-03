#!/bin/bash
# nightos-release - costruisce e firma i metadati di una release NightOS.
#
# Strumento di distribuzione (host di build), non installato nell'immagine.
#
#   scripts/nightos-release.sh --squashfs build/squashfs/nightos.squashfs \
#       --version 1.1 --out dist/release
#
# Produce (in --out, solo a fine verifica):
#   nightos-update.txt       manifest (chiave=valore, testo semplice)
#   nightos-update.txt.sig   firma Ed25519 del manifest (openssl)
#   nightos.squashfs         copia dell'immagine da pubblicare
#
# La chiave privata non entra mai nel repository: si passa con --key oppure
# NIGHTOS_SIGNING_KEY (percorso, default ~/.nightos/update-signing-key.pem).
# La firma viene verificata con la chiave PUBBLICA FIDATA del progetto
# (config/system/update-pubkey.pem), non con una chiave derivata al momento:
# una privata diversa da quella attesa non puo' produrre una release valida.
set -Eeuo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TRUSTED_PUB="$PROJECT_DIR/config/system/update-pubkey.pem"
VERSION=""; SQUASH=""; OUT="$PROJECT_DIR/dist/release"
KEY="${NIGHTOS_SIGNING_KEY:-$HOME/.nightos/update-signing-key.pem}"
ARCH="amd64"; FORCE=0; MIN_RAM=1536

die() { printf 'ERRORE: %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'EOF'
uso: scripts/nightos-release.sh --squashfs FILE --version X.Y [--out DIR] [--key FILE]
                                [--arch amd64] [--force]

  --squashfs FILE   immagine di sistema da pubblicare
  --version X.Y     versione della release (deve corrispondere a NIGHTOS_VERSION
                    dell'immagine: viene controllata)
  --out DIR         directory di uscita (default dist/release); non viene
                    sovrascritta se esiste, salvo --force
  --key FILE        chiave privata Ed25519 (default ~/.nightos/update-signing-key.pem)
  --arch amd64      architettura dichiarata nel manifest (amd64|arm64)
  --force           sostituisce una directory di uscita gia' esistente
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --squashfs) SQUASH="${2:-}"; shift 2 ;;
        --version)  VERSION="${2:-}"; shift 2 ;;
        --out)      OUT="${2:-}"; shift 2 ;;
        --key)      KEY="${2:-}"; shift 2 ;;
        --arch)     ARCH="${2:-}"; shift 2 ;;
        --force)    FORCE=1; shift ;;
        --help|-h)  usage; exit 0 ;;
        *) die "opzione sconosciuta: $1" ;;
    esac
done

[ -n "$SQUASH" ] && [ -f "$SQUASH" ] || die "immagine non trovata (--squashfs)"
[ -s "$SQUASH" ] || die "immagine vuota: $SQUASH"
echo "$VERSION" | grep -Eq '^[0-9]+(\.[0-9]+)*$' || die "--version richiesto (es. 1.1)"
case "$ARCH" in amd64|arm64) : ;; *) die "--arch non valido (amd64|arm64)" ;; esac
command -v openssl    >/dev/null 2>&1 || die "openssl non installato"
command -v unsquashfs >/dev/null 2>&1 || die "unsquashfs non installato (squashfs-tools)"
[ -r "$KEY" ] || die "chiave privata non leggibile: $KEY"
[ -r "$TRUSTED_PUB" ] || die "chiave pubblica fidata assente: $TRUSTED_PUB"

# --- chiave: Ed25519, permessi stretti, corrispondenza con la chiave fidata --
MODE=$(stat -c %a "$KEY")
case "$MODE" in
    600|400) : ;;
    *) die "permessi della chiave privata $MODE: devono essere 600 (chmod 600 $KEY)" ;;
esac
openssl pkey -in "$KEY" -noout -text 2>/dev/null | head -1 | grep -q '^ED25519 Private-Key:' \
    || die "$KEY non e' una chiave privata Ed25519"
openssl pkey -pubin -in "$TRUSTED_PUB" -noout -text 2>/dev/null | head -1 | grep -q '^ED25519 Public-Key:' \
    || die "$TRUSTED_PUB non e' una chiave pubblica Ed25519"
DERIVED=$(openssl pkey -in "$KEY" -pubout 2>/dev/null) || die "derivazione della pubblica non riuscita"
FPR=$(printf '%s' "$DERIVED" | openssl pkey -pubin -outform DER 2>/dev/null | sha256sum | cut -d' ' -f1)
TOPFPR=$(openssl pkey -pubin -in "$TRUSTED_PUB" -outform DER 2>/dev/null | sha256sum | cut -d' ' -f1)
[ -n "$FPR" ] && [ "$FPR" = "$TOPFPR" ] \
    || die "la chiave privata non corrisponde alla chiave pubblica fidata del progetto"

# --- immagine: versione, sistema avviabile, dimensione ----------------------
IMG_VERSION=$(unsquashfs -cat "$SQUASH" etc/nightos-release 2>/dev/null \
    | sed -n 's/^NIGHTOS_VERSION="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' | head -1) || true
[ -n "${IMG_VERSION:-}" ] || die "$SQUASH non e' un squashfs leggibile"
[ "$IMG_VERSION" = "$VERSION" ] || die "immagine $IMG_VERSION ma --version $VERSION"
unsquashfs -cat "$SQUASH" bin/sh >/dev/null 2>&1 \
    || die "l'immagine non contiene /bin/sh: non e' un sistema avviabile"
SIZE=$(stat -c %s "$SQUASH")
[ "$SIZE" -gt 0 ] || die "dimensione dell'immagine non valida"
SHA=$(sha256sum "$SQUASH" | cut -d' ' -f1)
case "$SHA" in *[!0-9a-f]*|'') die "sha256 non calcolabile" ;; esac
[ "${#SHA}" -eq 64 ] || die "sha256 di lunghezza errata"

# --- costruzione atomica: si scrive in una directory temporanea -------------
OUT_PARENT=$(dirname "$OUT")
mkdir -p "$OUT_PARENT"
if [ -e "$OUT" ]; then
    [ "$FORCE" -eq 1 ] || die "$OUT esiste gia': usare una nuova directory o --force"
fi
TMP=$(mktemp -d "$OUT_PARENT/.release.XXXXXX") || die "directory temporanea non creabile"
trap 'rm -rf "$TMP"' EXIT

ASSET="nightos.squashfs"
{
    echo "nightos-update 1"
    echo "version=$VERSION"
    echo "arch=$ARCH"
    echo "released=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "squashfs=$ASSET"
    echo "size=$SIZE"
    echo "sha256=$SHA"
    echo "min_ram_mb=$MIN_RAM"
} > "$TMP/nightos-update.txt"
cp -f "$SQUASH" "$TMP/$ASSET" || die "copia dell'immagine non riuscita"
chmod 0644 "$TMP/nightos-update.txt" "$TMP/$ASSET"

openssl pkeyutl -sign -inkey "$KEY" -rawin \
    -in "$TMP/nightos-update.txt" -out "$TMP/nightos-update.txt.sig" \
    || die "firma non riuscita"
chmod 0644 "$TMP/nightos-update.txt.sig"

# verifica con la chiave FIDATA (non con una derivata dalla privata)
openssl pkeyutl -verify -pubin -inkey "$TRUSTED_PUB" -rawin \
    -in "$TMP/nightos-update.txt" -sigfile "$TMP/nightos-update.txt.sig" >/dev/null 2>&1 \
    || die "la firma non si verifica con la chiave pubblica fidata"

# l'immagine copiata deve essere identica a quella firmata
[ "$(sha256sum "$TMP/$ASSET" | cut -d' ' -f1)" = "$SHA" ] || die "copia dell'immagine corrotta"

# --- pubblicazione atomica ---------------------------------------------------
if [ -e "$OUT" ]; then
    OLD="$OUT.previous.$$"
    mv -f "$OUT" "$OLD" || die "sostituzione della release precedente non riuscita"
    mv -f "$TMP" "$OUT" || { mv -f "$OLD" "$OUT"; die "pubblicazione non riuscita"; }
    rm -rf "$OLD"
else
    mv -f "$TMP" "$OUT" || die "pubblicazione non riuscita"
fi
trap - EXIT

printf 'release %s pronta in %s\n' "$VERSION" "$OUT"
printf '  chiave   : Ed25519 %s (verificata con la pubblica fidata)\n' "$FPR"
printf '  manifest : %s/nightos-update.txt (%s byte)\n' "$OUT" "$(stat -c %s "$OUT/nightos-update.txt")"
printf '  firma    : %s/nightos-update.txt.sig\n' "$OUT"
printf '  immagine : %s/%s (%s MiB, sha256 %s)\n' "$OUT" "$ASSET" "$((SIZE / 1024 / 1024))" "$SHA"
printf '  pubblicare questi tre file come asset della release GitHub.\n'
