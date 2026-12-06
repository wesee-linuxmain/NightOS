#!/usr/bin/env bash
# NightOS - configurazione centrale.
# Carica config/build.conf (unica sorgente di nomi, percorsi e capacita') e ne
# deriva le variabili usate da build, verifica e scrittura USB.

nightos_config_load() {
  local project="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
  [ -r "$project/config/build.conf" ] || return 1
  # shellcheck disable=SC1091
  . "$project/config/build.conf" || return 1
  export SOURCE_DATE_EPOCH NIGHTOS_SOURCE_DATE LIBREWOLF_VERSION
  export PERSIST_FS_UUID FAT_SERIAL_A FAT_SERIAL_B FAT_SERIAL_EFI

  PROJECT_DIR="$project"
  NIGHTOS_DIST="$project/$DIST_DIR"
  NIGHTOS_LOGS="$project/$LOG_DIR"
  NIGHTOS_BUILD="$project/$BUILD_LINK_DIR"
  TOOLS_ROOT="$project/tools/root"
  export PROJECT_DIR NIGHTOS_DIST NIGHTOS_LOGS NIGHTOS_BUILD TOOLS_ROOT

  # Toolchain locale (mmdebstrap, mtools, xorriso) e strumenti di sistema
  # (parted, mkfs, grub) vivono fuori dal PATH di un utente normale.
  case ":$PATH:" in
    *":$TOOLS_ROOT/usr/bin:"*) : ;;
    *) PATH="$TOOLS_ROOT/usr/bin:$TOOLS_ROOT/usr/sbin:$PATH:/usr/sbin:/sbin" ;;
  esac
  export PATH
  if [ -d "$TOOLS_ROOT/usr/lib/x86_64-linux-gnu" ]; then
    LD_LIBRARY_PATH="$TOOLS_ROOT/usr/lib/x86_64-linux-gnu:$TOOLS_ROOT/lib/x86_64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    export LD_LIBRARY_PATH
  fi
  return 0
}

# nightos_artifact_path iso|image: percorso del file in DIST_DIR.
nightos_artifact_path() {
  case "${1:-}" in
    iso)   printf '%s/%s' "$NIGHTOS_DIST" "$ARTIFACT_ISO_NAME" ;;
    image) printf '%s/%s' "$NIGHTOS_DIST" "$ARTIFACT_IMAGE_NAME" ;;
    *)     return 1 ;;
  esac
}
