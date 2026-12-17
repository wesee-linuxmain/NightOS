#!/bin/bash
# nightos-release - costruisce e firma i metadati di una release NightOS.
#
# Strumento di distribuzione (host di build), non installato nell'immagine.
#
#   scripts/nightos-release.sh --squashfs build/squashfs/nightos.squashfs \
#       --version 1.3 --out dist/release
#
# La release e' COMPLETA: contiene tutto cio' che serve ad avviare il sistema
# nello slot inattivo.
#
#   nightos-update.txt       manifest (chiave=valore, testo semplice)
#   nightos-update.txt.sig   firma Ed25519 del manifest (openssl)
#   nightos.squashfs         immagine di sistema (radice dello slot)
#   vmlinuz                  kernel dello slot
#   initrd.img               initramfs dello slot
#   grub.cfg                 menu di GRUB (configurazione condivisa)
#   recovery.cfg             menu di recupero
#   BOOTX64.EFI              bootloader UEFI (facoltativo)
#   core.img                 core.img BIOS (facoltativo)
#
# Kernel e initramfs vengono presi dalla build corrente se non indicati: un
# kernel senza i suoi moduli nell'immagine non avvierebbe il sistema, e questo
# strumento lo rifiuta prima di firmare.
#
# La chiave privata non entra mai nel repository: si passa con --key oppure
# NIGHTOS_SIGNING_KEY (percorso, default ~/.nightos/update-signing-key.pem).
# La firma viene verificata con la chiave PUBBLICA FIDATA del progetto
# (config/system/update-pubkey.pem), non con una chiave derivata al momento:
# una privata diversa da quella attesa non puo' produrre una release valida.
set -Eeuo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TRUSTED_PUB="$PROJECT_DIR/config/system/update-pubkey.pem"
BUILD_DIR="$PROJECT_DIR/build"
VERSION=""; SQUASH=""; OUT="$PROJECT_DIR/dist/release"
KERNEL=""; INITRAMFS=""; GRUB_CFG=""; RECOVERY_CFG=""; EFI=""; CORE=""
KEY="${NIGHTOS_SIGNING_KEY:-$HOME/.nightos/update-signing-key.pem}"
ARCH="amd64"; FORCE=0; MIN_RAM=1536

die() { printf 'ERRORE: %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'EOF'
uso: scripts/nightos-release.sh --squashfs FILE --version X.Y [opzioni]

  --squashfs FILE   immagine di sistema da pubblicare
  --version X.Y     versione della release (deve corrispondere a NIGHTOS_VERSION
                    dell'immagine: viene controllata)
  --out DIR         directory di uscita (default dist/release); non viene
                    sovrascritta se esiste, salvo --force
  --kernel FILE     kernel da pubblicare (default: build/rootfs/boot/vmlinuz-<kver>)
  --initramfs FILE  initramfs da pubblicare (default: build/initramfs/initrd.img)
  --grub-cfg FILE   menu GRUB (default: config/grub/grub.cfg)
  --recovery-cfg FILE  menu di recupero (default: config/grub/recovery.cfg)
  --efi FILE        bootloader UEFI (default: build/esp-stage/EFI/BOOT/BOOTX64.EFI)
  --core FILE       core.img BIOS (default: build/core.img)
  --no-efi          non pubblicare il bootloader UEFI
  --no-core         non pubblicare core.img
  --min-ram MB      RAM minima dichiarata nel manifest (default 1536)
  --key FILE        chiave privata Ed25519 (default ~/.nightos/update-signing-key.pem)
  --arch amd64      architettura dichiarata nel manifest (amd64|arm64)
  --force           sostituisce una directory di uscita gia' esistente
EOF
}

WITH_EFI=auto; WITH_CORE=auto
while [ $# -gt 0 ]; do
    case "$1" in
        --squashfs) SQUASH="${2:-}"; shift 2 ;;
        --version)  VERSION="${2:-}"; shift 2 ;;
        --out)      OUT="${2:-}"; shift 2 ;;
        --kernel)   KERNEL="${2:-}"; shift 2 ;;
        --initramfs) INITRAMFS="${2:-}"; shift 2 ;;
        --grub-cfg) GRUB_CFG="${2:-}"; shift 2 ;;
        --recovery-cfg) RECOVERY_CFG="${2:-}"; shift 2 ;;
        --efi)      EFI="${2:-}"; WITH_EFI=yes; shift 2 ;;
        --core)     CORE="${2:-}"; WITH_CORE=yes; shift 2 ;;
        --no-efi)   WITH_EFI=no; shift ;;
        --no-core)  WITH_CORE=no; shift ;;
        --min-ram)  MIN_RAM="${2:-}"; shift 2 ;;
        --key)      KEY="${2:-}"; shift 2 ;;
        --arch)     ARCH="${2:-}"; shift 2 ;;
        --force)    FORCE=1; shift ;;
        --help|-h)  usage; exit 0 ;;
        *) die "opzione sconosciuta: $1" ;;
    esac
done

[ -n "$SQUASH" ] && [ -f "$SQUASH" ] || die "immagine non trovata (--squashfs)"
[ -s "$SQUASH" ] || die "immagine vuota: $SQUASH"
echo "$VERSION" | grep -Eq '^[0-9]+(\.[0-9]+)*$' || die "--version richiesto (es. 1.3)"
case "$ARCH" in amd64|arm64) : ;; *) die "--arch non valido (amd64|arm64)" ;; esac
case "${MIN_RAM:-}" in ''|*[!0-9]*) die "--min-ram non valido" ;; esac
command -v openssl    >/dev/null 2>&1 || die "openssl non installato"
command -v unsquashfs >/dev/null 2>&1 || die "unsquashfs non installato (squashfs-tools)"
[ -r "$KEY" ] || die "chiave privata non leggibile: $KEY"
[ -r "$TRUSTED_PUB" ] || die "chiave pubblica fidata assente: $TRUSTED_PUB"

# --- componenti: default dalla build corrente -------------------------------
KVER=""
if [ -r "$BUILD_DIR/initramfs/kernel-version" ]; then
    KVER=$(cat "$BUILD_DIR/initramfs/kernel-version")
fi
[ -n "$KERNEL" ] || [ -n "$KVER" ] || die "kernel non indicato (--kernel)"
[ -n "$KERNEL" ] || KERNEL="$BUILD_DIR/rootfs/boot/vmlinuz-$KVER"
[ -n "$INITRAMFS" ] || INITRAMFS="$BUILD_DIR/initramfs/initrd.img"
[ -n "$GRUB_CFG" ] || GRUB_CFG="$PROJECT_DIR/config/grub/grub.cfg"
[ -n "$RECOVERY_CFG" ] || RECOVERY_CFG="$PROJECT_DIR/config/grub/recovery.cfg"
[ -n "$EFI" ] || EFI="$BUILD_DIR/esp-stage/EFI/BOOT/BOOTX64.EFI"
[ -n "$CORE" ] || CORE="$BUILD_DIR/core.img"

for f in "$KERNEL" "$INITRAMFS" "$GRUB_CFG" "$RECOVERY_CFG"; do
    [ -s "$f" ] || die "componente mancante: $f"
done
if [ "$WITH_EFI" = auto ]; then
    if [ -s "$EFI" ]; then
        WITH_EFI=yes
    else
        WITH_EFI=no
        printf 'avviso: %s assente, bootloader UEFI non pubblicato\n' "$EFI" >&2
    fi
else
    [ -s "$EFI" ] || die "bootloader UEFI mancante: $EFI"
fi
if [ "$WITH_CORE" = auto ]; then
    if [ -s "$CORE" ]; then
        WITH_CORE=yes
    else
        WITH_CORE=no
        printf 'avviso: %s assente, core.img non pubblicato\n' "$CORE" >&2
    fi
else
    [ -s "$CORE" ] || die "core.img mancante: $CORE"
fi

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

# --- kernel, initramfs, menu: validati prima di firmare ---------------------
KMAGIC=$(dd if="$KERNEL" bs=1 skip=514 count=4 status=none 2>/dev/null | tr -d '\0' || true)
[ "$KMAGIC" = "HdrS" ] || die "$KERNEL non e' un kernel bzImage valido"
[ -n "$KVER" ] || KVER=$(file -b "$KERNEL" 2>/dev/null | sed -n 's/.*version \([^ ]*\).*/\1/p' | head -1)
[ -n "$KVER" ] || die "versione del kernel non determinabile: usare la build (build/initramfs/kernel-version)"
# Un kernel senza i propri moduli nella radice non arriva al desktop: la
# release non e' coerente e non va firmata.
if ! unsquashfs -cat "$SQUASH" "lib/modules/$KVER/modules.dep" >/dev/null 2>&1 && \
   ! unsquashfs -cat "$SQUASH" "lib/modules/$KVER/modules.builtin" >/dev/null 2>&1; then
    die "l'immagine non contiene /lib/modules/$KVER: kernel e sistema non corrispondono"
fi
gzip -t "$INITRAMFS" 2>/dev/null || die "$INITRAMFS non e' un archivio gzip valido"
grep -qs 'menuentry ' "$GRUB_CFG" || die "$GRUB_CFG non contiene voci di menu"
grep -qs 'initrd' "$GRUB_CFG" || die "$GRUB_CFG non carica un initramfs"
grep -qs 'menuentry ' "$RECOVERY_CFG" || die "$RECOVERY_CFG non contiene voci di menu"
if [ "$WITH_EFI" = yes ]; then
    EMAGIC=$(dd if="$EFI" bs=1 count=2 status=none 2>/dev/null || true)
    [ "${EMAGIC:-}" = "MZ" ] || die "$EFI non e' un eseguibile UEFI valido"
fi

# --- costruzione atomica: si scrive in una directory temporanea -------------
OUT_PARENT=$(dirname "$OUT")
mkdir -p "$OUT_PARENT"
if [ -e "$OUT" ]; then
    [ "$FORCE" -eq 1 ] || die "$OUT esiste gia': usare una nuova directory o --force"
fi
TMP=$(mktemp -d "$OUT_PARENT/.release.XXXXXX") || die "directory temporanea non creabile"
trap 'rm -rf "$TMP"' EXIT

# nome nell'archivio -> file sorgente
ASSET_IMG="nightos.squashfs"
ASSET_KER="vmlinuz"
ASSET_INT="initrd.img"
ASSET_GRB="grub.cfg"
ASSET_REC="recovery.cfg"
ASSET_EFI="BOOTX64.EFI"
ASSET_COR="core.img"

cp -f "$SQUASH"       "$TMP/$ASSET_IMG" || die "copia dell'immagine non riuscita"
cp -f "$KERNEL"       "$TMP/$ASSET_KER" || die "copia del kernel non riuscita"
cp -f "$INITRAMFS"    "$TMP/$ASSET_INT" || die "copia dell'initramfs non riuscita"
cp -f "$GRUB_CFG"     "$TMP/$ASSET_GRB" || die "copia del menu GRUB non riuscita"
cp -f "$RECOVERY_CFG" "$TMP/$ASSET_REC" || die "copia del menu di recupero non riuscita"
[ "$WITH_EFI" = yes ]  && { cp -f "$EFI"  "$TMP/$ASSET_EFI" || die "copia del bootloader UEFI non riuscita"; }
[ "$WITH_CORE" = yes ] && { cp -f "$CORE" "$TMP/$ASSET_COR" || die "copia di core.img non riuscita"; }

field() { stat -c %s "$TMP/$1"; }
sum()   { sha256sum "$TMP/$1" | cut -d' ' -f1; }
check_copy() {   # <file> <sha attesa>
    [ "$(sha256sum "$TMP/$1" | cut -d' ' -f1)" = "$2" ] || die "copia corrotta: $1"
}
check_copy "$ASSET_IMG" "$SHA"

{
    echo "nightos-update 2"
    echo "version=$VERSION"
    echo "arch=$ARCH"
    echo "released=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "min_ram_mb=$MIN_RAM"
    echo "kernel_version=$KVER"
    echo "image=$ASSET_IMG"
    echo "image_size=$(field "$ASSET_IMG")"
    echo "image_sha256=$(sum "$ASSET_IMG")"
    echo "kernel=$ASSET_KER"
    echo "kernel_size=$(field "$ASSET_KER")"
    echo "kernel_sha256=$(sum "$ASSET_KER")"
    echo "initramfs=$ASSET_INT"
    echo "initramfs_size=$(field "$ASSET_INT")"
    echo "initramfs_sha256=$(sum "$ASSET_INT")"
    echo "grub=$ASSET_GRB"
    echo "grub_size=$(field "$ASSET_GRB")"
    echo "grub_sha256=$(sum "$ASSET_GRB")"
    echo "recovery=$ASSET_REC"
    echo "recovery_size=$(field "$ASSET_REC")"
    echo "recovery_sha256=$(sum "$ASSET_REC")"
    if [ "$WITH_EFI" = yes ]; then
        echo "efi=$ASSET_EFI"
        echo "efi_size=$(field "$ASSET_EFI")"
        echo "efi_sha256=$(sum "$ASSET_EFI")"
    fi
    if [ "$WITH_CORE" = yes ]; then
        echo "bios_core=$ASSET_COR"
        echo "bios_core_size=$(field "$ASSET_COR")"
        echo "bios_core_sha256=$(sum "$ASSET_COR")"
    fi
} > "$TMP/nightos-update.txt"

chmod 0644 "$TMP"/*

openssl pkeyutl -sign -inkey "$KEY" -rawin \
    -in "$TMP/nightos-update.txt" -out "$TMP/nightos-update.txt.sig" \
    || die "firma non riuscita"
chmod 0644 "$TMP/nightos-update.txt.sig"

# verifica con la chiave FIDATA (non con una derivata dalla privata)
openssl pkeyutl -verify -pubin -inkey "$TRUSTED_PUB" -rawin \
    -in "$TMP/nightos-update.txt" -sigfile "$TMP/nightos-update.txt.sig" >/dev/null 2>&1 \
    || die "la firma non si verifica con la chiave pubblica fidata"

# Migrazione dai supporti 1.x: il loro updater conosce solo il manifest 1 e non
# installa kernel/initramfs/GRUB. La release pubblica quindi il NUOVO updater
# firmato, che un sistema 1.2 puo' scaricare e verificare con la chiave pubblica
# gia' presente sul supporto (/usr/share/nightos/update/pubkey.pem) prima di
# eseguirlo: e' l'unico passaggio che richiede la rete e un comando manuale.
cp -f "$PROJECT_DIR/config/system/nightos-update-system" "$TMP/nightos-update-system" \
    || die "copia dell'updater non riuscita"
chmod 0755 "$TMP/nightos-update-system"
openssl pkeyutl -sign -inkey "$KEY" -rawin \
    -in "$TMP/nightos-update-system" -out "$TMP/nightos-update-system.sig" \
    || die "firma dell'updater non riuscita"
chmod 0644 "$TMP/nightos-update-system.sig"
openssl pkeyutl -verify -pubin -inkey "$TRUSTED_PUB" -rawin \
    -in "$TMP/nightos-update-system" -sigfile "$TMP/nightos-update-system.sig" >/dev/null 2>&1 \
    || die "la firma dell'updater non si verifica con la chiave pubblica fidata"

# ogni file elencato nel manifest deve esistere con la sua impronta
while IFS='=' read -r k v; do
    case "$k" in
        *_sha256)
            base=${k%_sha256}
            f=$(sed -n "s/^${base}=//p" "$TMP/nightos-update.txt" | head -1)
            [ -f "$TMP/$f" ] || die "manifest: $f mancante nella release"
            [ "$(sha256sum "$TMP/$f" | cut -d' ' -f1)" = "$v" ] \
                || die "manifest: impronta di $f diversa dal file"
            ;;
    esac
done < "$TMP/nightos-update.txt"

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
printf '  immagine : %s/%s (%s MiB, sha256 %s)\n' "$OUT" "$ASSET_IMG" "$((SIZE / 1024 / 1024))" "$SHA"
printf '  kernel   : %s (%s, %s MiB)\n' "$ASSET_KER" "$KVER" "$(( $(stat -c %s "$OUT/$ASSET_KER") / 1024 / 1024 ))"
printf '  initramfs: %s (%s MiB)\n' "$ASSET_INT" "$(( $(stat -c %s "$OUT/$ASSET_INT") / 1024 / 1024 ))"
printf '  GRUB     : %s + %s\n' "$ASSET_GRB" "$ASSET_REC"
[ "$WITH_EFI" = yes ]  && printf '  UEFI     : %s\n' "$ASSET_EFI"
[ "$WITH_CORE" = yes ] && printf '  BIOS     : %s\n' "$ASSET_COR"
printf '  pubblicare TUTTI questi file come asset della release GitHub.\n'
