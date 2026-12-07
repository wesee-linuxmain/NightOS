#!/usr/bin/env bash
# NightOS - scrittura di un artefatto NightOS su una chiavetta USB.
#
# OPERAZIONE DISTRUTTIVA: richiede --device, la conferma digitata e supera i
# controlli di sicurezza di scripts/lib/usb.sh (solo USB, mai il disco interno,
# mai una partizione, capacita' sufficiente).
#
#   scripts/write-usb.sh --device /dev/sdX [--artifact iso|image]
#                        [--no-fill] [--no-persist] [--full] [--assume-confirmed]
#
# --artifact image (default): immagine A/B a 3 partizioni; la persistenza
#   viene estesa a tutta la capacita' della chiavetta.
#   Scrittura adattiva (predefinita): si copia solo l'area di sistema
#   (MBR + NIGHTOS-SYS, ~1,1 GiB) e la persistenza viene creata ext4 alla
#   dimensione reale del supporto; --full copia l'intera immagine (8 GiB).
# --artifact iso: ISO ibrida scritta byte per byte. L'ISO non contiene la
#   partizione persistente (un'immagine ISO9660 non puo' contenerne una), ma
#   dopo la scrittura lo spazio libero rimasto sulla chiavetta viene usato per
#   creare NIGHTOS-PERSIST: la chiavetta resta persistente. Le partizioni
#   esistenti non vengono toccate: si scrive solo una voce libera della MBR e
#   si formatta la nuova partizione. --no-persist lascia la chiavetta come
#   semplice Live (modalita' temporanea).
#
# --assume-confirmed e' usato da scrittura.sh dopo che la conferma e' stata
#   raccolta: non salta i controlli, solo la domanda.
set -Eeuo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
. "$PROJECT_DIR/scripts/lib/log.sh"
. "$PROJECT_DIR/scripts/lib/config.sh"
. "$PROJECT_DIR/scripts/lib/usb.sh"
nightos_config_load || { printf 'ERRORE: configurazione centrale non valida\n' >&2; exit 1; }

DEV=""
ARTIFACT="image"
ASSUME=0
FILL="yes"
FULL=0
PERSIST="yes"

usage() {
  cat <<EOF
uso: $0 --device /dev/sdX [--artifact iso|image] [--no-fill] [--no-persist]
          [--full] [--assume-confirmed]

  --full        copia l'intera immagine invece della sola area di sistema
  --no-persist  con --artifact iso non crea NIGHTOS-PERSIST nello spazio libero
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --device)           DEV="${2:-}"; shift 2 ;;
    --artifact|--artefatto) ARTIFACT="${2:-}"; shift 2 ;;
    --assume-confirmed) ASSUME=1; shift ;;
    --yes)              ASSUME=1; shift ;;
    --fill)             FILL="yes"; shift ;;
    --no-fill)          FILL="no"; shift ;;
    --full)             FULL=1; shift ;;
    --no-persist|--no-persistenza) PERSIST="no"; shift ;;
    -h|--help)          usage; exit 0 ;;
    *) nightos_die "opzione sconosciuta: $1 (vedi --help)" ;;
  esac
done

case "$ARTIFACT" in iso|image) : ;; *) nightos_die "artefatto non valido: $ARTIFACT (iso|image)" ;; esac
[ -n "$DEV" ] || nightos_die "specificare il dispositivo con --device /dev/sdX (nessun default)"
[ -b "$DEV" ] || nightos_die "$DEV non e' un dispositivo a blocchi"

FILE=$(nightos_artifact_path "$ARTIFACT") || nightos_die "artefatto sconosciuto: $ARTIFACT"
[ -f "$FILE" ] || nightos_die "artefatto non trovato: $FILE (eseguire prima la build)"
if [ -f "$FILE.sha256" ]; then
  ( cd "$NIGHTOS_DIST" && sha256sum -c "$(basename "$FILE").sha256" >/dev/null ) \
    || nightos_die "checksum non valido per $(basename "$FILE"): artefatto obsoleto o danneggiato"
  nightos_ok "checksum verificato: $(basename "$FILE")"
fi

MIN_BYTES=$(( USB_MIN_SIZE_MB * 1024 * 1024 ))
if ! REASON=$(usb_refuse_reason "$DEV" "$MIN_BYTES"); then
  nightos_die "scrittura rifiutata: $REASON"
fi

nightos_log "artefatto: $FILE ($(( $(stat -c %s "$FILE") / 1024 / 1024 )) MiB)"
usb_show "$DEV"

if [ "$ASSUME" -ne 1 ]; then
  usb_confirm "$DEV" || nightos_die "annullato dall'utente"
fi

ADAPTIVE=0
PREFIX=""
if [ "$ARTIFACT" = "image" ] && [ "$FILL" = "yes" ] && [ "$FULL" -eq 0 ] \
   && command -v mke2fs >/dev/null 2>&1; then
  ADAPTIVE=1
  PREFIX=$(usb_image_prefix_bytes "$FILE") || PREFIX=""
  if [ -z "$PREFIX" ]; then
    nightos_warn "tabella partizioni non leggibile: uso la copia completa"
    ADAPTIVE=0
  fi
fi

if [ "$ADAPTIVE" -eq 1 ]; then
  nightos_log "scrittura adattiva: solo l'area di sistema, persistenza creata sul supporto"
  usb_write_adaptive "$FILE" "$DEV" "$PREFIX" || nightos_die "scrittura non riuscita"
else
  usb_write "$FILE" "$DEV" || nightos_die "scrittura non riuscita"
fi

# Confronto byte per byte subito dopo dd, prima che l'espansione della
# persistenza modifichi la tabella delle partizioni. Nella scrittura adattiva
# si confronta l'area di sistema effettivamente copiata.
nightos_step "verifica dei dati scritti"
usb_verify_prefix "$FILE" "$DEV" "$PREFIX" || nightos_die "il supporto non corrisponde all'artefatto"

EXPAND_FAILED=0
if [ "$ADAPTIVE" -eq 1 ]; then
  nightos_ok "persistenza creata alla capacita' del supporto (nessuna espansione da fare)"
elif [ "$ARTIFACT" = "image" ] && [ "$FILL" = "yes" ]; then
  nightos_step "espansione della persistenza"
  usb_expand_persist "$DEV" || EXPAND_FAILED=1
fi

nightos_step "verifica delle strutture di avvio"
usb_verify_structure "$ARTIFACT" "$DEV" || nightos_die "strutture di avvio non verificate"

# ISO scritta su chiavetta: la persistenza non e' dentro l'immagine ISO9660, si
# crea nello spazio libero che resta sul supporto. Nessuna partizione esistente
# viene modificata: si aggiunge una voce libera della tabella e si formatta solo
# quella (vedi usb_create_persist in scripts/lib/usb.sh).
PERSIST_PART=""
if [ "$ARTIFACT" = "iso" ] && [ "$PERSIST" = "yes" ]; then
  nightos_step "creazione della partizione persistente nello spazio libero"
  if PERSIST_PART=$(usb_create_persist "$DEV" "${USB_PERSIST_MIN_MB:-1024}"); then
    nightos_ok "persistenza creata: $PERSIST_PART (LABEL=NIGHTOS-PERSIST, ext4)"
  else
    PERSIST_PART=""
    nightos_warn "persistenza non creata: la chiavetta avvia NightOS in modalita' temporanea"
    nightos_warn "spazio libero insufficiente o tabella non gestibile (minimo ${USB_PERSIST_MIN_MB:-1024} MiB)"
  fi
fi
# Controllo di sola lettura del filesystem di sistema: la copia e' gia' identica
# byte per byte, serve solo a intercettare un'immagine con FAT incoerente
# (era il controllo di scripts/usb-finish.sh, assorbito qui).
if [ "$ARTIFACT" = "image" ] && command -v fsck.fat >/dev/null 2>&1; then
  SYS_PART=$(usb_part "$DEV" 1)
  if [ -n "${SYS_PART:-}" ]; then
    if fsck.fat -n "$SYS_PART" >/dev/null 2>&1; then
      nightos_ok "fsck.fat: filesystem di sistema coerente ($SYS_PART)"
    else
      nightos_warn "fsck.fat segnala anomalie su $SYS_PART: immagine da verificare"
    fi
  fi
fi
sync
if [ "$EXPAND_FAILED" -eq 1 ]; then
  nightos_warn "supporto scritto e avviabile, ma la persistenza NON e' stata estesa: eseguire 'nightos-storage --grow' sulla chiavetta o ripetere la scrittura"
  exit 1
fi
nightos_ok "supporto pronto: $DEV"
case "$ARTIFACT" in
  iso)
    if [ -n "$PERSIST_PART" ]; then
      nightos_ok "sistema portatile: ISO + dati persistenti su $PERSIST_PART"
    else
      nightos_warn "supporto Live: le modifiche non vengono salvate (nessuna NIGHTOS-PERSIST)"
    fi ;;
  image)
    nightos_ok "sistema portatile: slot A/B + dati persistenti (NIGHTOS-PERSIST)" ;;
esac
