#!/bin/bash
# nightos-keys - chiavi di firma delle release NightOS (Ed25519).
#
#   scripts/nightos-keys.sh gen [--dir DIR]
#   scripts/nightos-keys.sh verify [--dir DIR]
#   scripts/nightos-keys.sh install-pubkey [--dir DIR] [--rotate]
#
# Le chiavi vivono FUORI dal repository e dall'immagine:
#   DIR/update-signing-key.pem   privata (0600) - mai distribuita
#   DIR/update-pubkey.pem        pubblica - copiata in config/system/update-pubkey.pem
#
# Ogni operazione verifica che la chiave privata sia Ed25519 e che la pubblica
# derivata coincida: la pubblica installata nel progetto non viene mai presa
# per buona senza questa prova. La rotazione della chiave definitiva richiede
# --rotate: le installazioni esistenti accettano solo la chiave che hanno, per
# cui una nuova chiave va introdotta da una release firmata con la vecchia.
set -Eeuo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DIR="${NIGHTOS_KEY_DIR:-$HOME/.nightos}"
PROJECT_PUB="$PROJECT_DIR/config/system/update-pubkey.pem"
CMD="${1:-}"; shift || true
ROTATE=0
while [ $# -gt 0 ]; do
    case "$1" in
        --dir)    DIR="${2:-}"; shift 2 ;;
        --rotate) ROTATE=1; shift ;;
        *) printf 'opzione sconosciuta: %s\n' "$1" >&2; exit 2 ;;
    esac
done
KEY="$DIR/update-signing-key.pem"
PUB="$DIR/update-pubkey.pem"

die() { printf 'ERRORE: %s\n' "$*" >&2; exit 1; }

command -v openssl >/dev/null 2>&1 || die "openssl non installato"

is_ed25519_private() {   # <file>
    [ -r "$1" ] || return 1
    openssl pkey -in "$1" -noout -text 2>/dev/null | head -1 | grep -q '^ED25519 Private-Key:'
}
is_ed25519_public() {    # <file>
    [ -r "$1" ] || return 1
    openssl pkey -pubin -in "$1" -noout -text 2>/dev/null | head -1 | grep -q '^ED25519 Public-Key:'
}
# chiave pubblica derivata dalla privata, su stdout (nessun file temporaneo)
derived_pub() {          # <private>
    openssl pkey -in "$1" -pubout 2>/dev/null
}
same_pub() {             # <pem-a> <pem-b>
    [ "$(printf '%s' "$1" | openssl pkey -pubin -outform DER 2>/dev/null | sha256sum | cut -d' ' -f1)" = \
      "$(printf '%s' "$2" | openssl pkey -pubin -outform DER 2>/dev/null | sha256sum | cut -d' ' -f1)" ]
}
pub_fingerprint() {      # <pem>
    printf '%s' "$1" | openssl pkey -pubin -outform DER 2>/dev/null | sha256sum | cut -d' ' -f1
}

case "$CMD" in
    gen)
        [ ! -e "$KEY" ] || die "chiave privata gia' presente ($KEY): non viene sovrascritta"
        [ ! -e "$PUB" ] || die "chiave pubblica gia' presente ($PUB): non viene sovrascritta"
        mkdir -p "$DIR"
        chmod 0700 "$DIR" 2>/dev/null || true
        ( umask 077; openssl genpkey -algorithm ed25519 -out "$KEY" ) >/dev/null 2>&1 \
            || die "generazione della chiave non riuscita"
        chmod 0600 "$KEY"
        is_ed25519_private "$KEY" || { rm -f "$KEY"; die "la chiave generata non e' Ed25519"; }
        derived_pub "$KEY" > "$PUB" || { rm -f "$KEY" "$PUB"; die "derivazione della pubblica non riuscita"; }
        chmod 0644 "$PUB"
        is_ed25519_public "$PUB" || die "la chiave pubblica derivata non e' Ed25519"
        same_pub "$(cat "$PUB")" "$(derived_pub "$KEY")" \
            || die "la pubblica derivata non coincide con quella scritta"
        printf 'coppia Ed25519 generata in %s\n' "$DIR"
        printf '  privata : %s (0600, non distribuire)\n' "$KEY"
        printf '  pubblica: %s (sha256 %s)\n' "$PUB" "$(pub_fingerprint "$(cat "$PUB")")"
        printf 'installare la pubblica con: %s install-pubkey --dir %s\n' "$0" "$DIR"
        ;;
    verify)
        [ -r "$KEY" ] || die "chiave privata assente ($KEY)"
        is_ed25519_private "$KEY" || die "$KEY non e' una chiave privata Ed25519"
        [ -r "$PUB" ] || die "chiave pubblica assente ($PUB)"
        is_ed25519_public "$PUB" || die "$PUB non e' una chiave pubblica Ed25519"
        [ -r "$PROJECT_PUB" ] || die "chiave pubblica del progetto assente ($PROJECT_PUB)"
        is_ed25519_public "$PROJECT_PUB" || die "$PROJECT_PUB non e' una chiave pubblica Ed25519"
        DERIVED="$(derived_pub "$KEY")"
        same_pub "$DERIVED" "$(cat "$PUB")" \
            || die "la pubblica in $PUB non corrisponde alla privata"
        same_pub "$DERIVED" "$(cat "$PROJECT_PUB")" \
            || die "la chiave privata NON corrisponde alla chiave pubblica fidata del progetto"
        MODE=$(stat -c %a "$KEY")
        case "$MODE" in
            600|400) : ;;
            *) die "permessi della privata $MODE: devono essere 600 (chmod 600 $KEY)" ;;
        esac
        printf 'chiavi coerenti: privata Ed25519 0600, pubblica = %s\n' \
            "$(pub_fingerprint "$(cat "$PROJECT_PUB")")"
        ;;
    install-pubkey)
        [ -r "$KEY" ] || die "chiave privata assente ($KEY): la pubblica va derivata, non copiata"
        is_ed25519_private "$KEY" || die "$KEY non e' una chiave privata Ed25519"
        MODE=$(stat -c %a "$KEY")
        case "$MODE" in
            600|400) : ;;
            *) die "permessi della privata $MODE: devono essere 600 (chmod 600 $KEY)" ;;
        esac
        DERIVED="$(derived_pub "$KEY")"
        [ -n "$DERIVED" ] || die "derivazione della pubblica non riuscita"
        if [ -r "$PUB" ]; then
            is_ed25519_public "$PUB" || die "$PUB non e' una chiave pubblica Ed25519"
            same_pub "$(cat "$PUB")" "$DERIVED" \
                || die "$PUB non corrisponde alla chiave privata $KEY"
        fi
        if [ -r "$PROJECT_PUB" ]; then
            is_ed25519_public "$PROJECT_PUB" \
                || die "$PROJECT_PUB non e' una chiave pubblica Ed25519"
        fi
        if [ -r "$PROJECT_PUB" ] && ! same_pub "$(cat "$PROJECT_PUB")" "$DERIVED"; then
            [ "$ROTATE" -eq 1 ] || die "la chiave fidata del progetto e' diversa: rotazione non autorizzata (usare --rotate dopo aver verificato la procedura)"
            printf 'ATTENZIONE: rotazione della chiave pubblica del progetto.\n' >&2
            printf '  le installazioni esistenti accettano solo la chiave vecchia:\n' >&2
            printf '  la nuova va introdotta da una release firmata con la vecchia chiave.\n' >&2
        fi
        TMP="$PROJECT_PUB.tmp.$$"
        ( umask 022; printf '%s\n' "$DERIVED" > "$TMP" ) || die "scrittura temporanea non riuscita"
        chmod 0644 "$TMP"
        is_ed25519_public "$TMP" || { rm -f "$TMP"; die "la chiave derivata non e' Ed25519"; }
        mv -f "$TMP" "$PROJECT_PUB" || { rm -f "$TMP"; die "installazione non riuscita"; }
        printf 'chiave pubblica installata in config/system/update-pubkey.pem\n'
        printf '  sha256: %s\n' "$(pub_fingerprint "$(cat "$PROJECT_PUB")")"
        printf '  la chiave privata resta in %s (0600)\n' "$KEY"
        ;;
    *)
        printf 'uso: %s gen|verify|install-pubkey [--dir DIR] [--rotate]\n' "$0" >&2
        exit 2
        ;;
esac
