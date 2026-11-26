#!/usr/bin/env bash
# NightOS - messaggi uniformi degli script di build e di scrittura.
# Colorati su terminale, semplici quando l'output e' rediretto.
if [ -t 1 ]; then
  _n_blue=$'\033[1;34m'; _n_cyan=$'\033[1;36m'; _n_green=$'\033[1;32m'
  _n_yellow=$'\033[1;33m'; _n_red=$'\033[1;31m'; _n_off=$'\033[0m'
else
  _n_blue=''; _n_cyan=''; _n_green=''; _n_yellow=''; _n_red=''; _n_off=''
fi

nightos_log()   { printf '%s[nightos]%s %s\n' "$_n_blue" "$_n_off" "$*" >&2; }
nightos_step()  { printf '%s[nightos]%s %s...\n' "$_n_cyan" "$_n_off" "$*" >&2; }
nightos_ok()    { printf '%s[nightos]%s %s\n' "$_n_green" "$_n_off" "$*" >&2; }
nightos_warn()  { printf '%s[nightos] ATTENZIONE:%s %s\n' "$_n_yellow" "$_n_off" "$*" >&2; }
nightos_error() { printf '%s[nightos] ERRORE:%s %s\n' "$_n_red" "$_n_off" "$*" >&2; }
nightos_die()   { nightos_error "$*"; exit 1; }
