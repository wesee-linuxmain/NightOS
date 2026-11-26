#!/usr/bin/env bash
# NightOS - orchestrazione di build e scrittura USB.
#
#   ./scrittura.sh                 build completa (immagine + ISO) e verifica
#   ./scrittura.sh --image         solo immagine USB (con persistenza)
#   ./scrittura.sh --iso           solo ISO ibrida (BIOS + UEFI)
#   ./scrittura.sh --verify        verifica statica degli artefatti presenti
#   ./scrittura.sh --write /dev/sdX [--full]
#                                  scrive l'immagine su una chiavetta USB
#
# Percorsi, nomi e fasi vengono da config/build.conf: qui non ci sono valori
# duplicati da tenere allineati.
set -Eeuo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$PROJECT_DIR"
. "$PROJECT_DIR/scripts/lib/log.sh"
. "$PROJECT_DIR/scripts/lib/config.sh"
nightos_config_load || nightos_die "configurazione centrale non valida"

build_phases() {
  local phase
  for phase in $1; do
    nightos_step "fase $phase"
    bash "$PROJECT_DIR/$BUILD_ENTRYPOINT" "$phase" || nightos_die "fase $phase non riuscita"
  done
}

run_verify() {
  nightos_step "verifica statica"
  bash "$PROJECT_DIR/$BUILD_ENTRYPOINT" "$VERIFY_PHASE"
}

write_usb() {
  local dev="$1" full="${2:-}"
  [ -n "$dev" ] || nightos_die "specificare il dispositivo: --write /dev/sdX"
  nightos_warn "operazione distruttiva su $dev"
  local args=(--device "$dev" --artifact "$DEFAULT_USB_ARTIFACT")
  [ "$full" = "--full" ] && args+=(--full)
  bash "$PROJECT_DIR/$WRITE_ENTRYPOINT" "${args[@]}"
}

case "${1:-}" in
  "")
    build_phases "$ARTIFACT_IMAGE_PHASES"
    build_phases "$ARTIFACT_ISO_PHASES"
    run_verify
    ;;
  --image)  build_phases "$ARTIFACT_IMAGE_PHASES"; run_verify ;;
  --iso)    build_phases "$ARTIFACT_ISO_PHASES"; run_verify ;;
  --verify) run_verify ;;
  --write)  shift; write_usb "${1:-}" "${2:-}" ;;
  -h|--help)
    sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
    ;;
  *) nightos_die "opzione sconosciuta: $1 (vedi --help)" ;;
esac
