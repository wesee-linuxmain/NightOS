#!/usr/bin/env bash
# NightOS - verifica degli strumenti richiesti.
# L'elenco ha una voce per riga: <comando>:<pacchetto Debian>.
# Stampa una riga per comando e torna 1 se ne manca almeno uno.

deps_check() {
  local list="$1" label="${2:-strumenti}" cmd pkg missing=0
  printf '  %s (%s)\n' "$label" "$(printf '%s\n' "$list" | grep -c .)" >&2
  while IFS=: read -r cmd pkg; do
    cmd=${cmd//[[:space:]]/}
    pkg=${pkg# }
    [ -n "$cmd" ] || continue
    case "$cmd" in \#*) continue ;; esac
    if command -v "$cmd" >/dev/null 2>&1; then
      printf '  %-22s OK\n' "$cmd" >&2
    else
      printf '  %-22s MANCANTE (%s)\n' "$cmd" "$pkg" >&2
      missing=1
    fi
  done <<< "$list"
  return "$missing"
}
