#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
exec {LOG_FD}>&1

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
DEPLOY_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"
BACKUP_DIR="${BACKUP_DIR:-$DEPLOY_DIR/backups}"
WIN_BACKUP_DIR="${WIN_BACKUP_DIR:-/mnt/e/Backups/milionchik/daily}"
KEEP_DAYS=14
FILE_PREFIX="milionchik-"
RUN_ID="$(date +%Y%m%d%H%M%S)-$$"
STARTED_MS="$(date +%s%3N)"
STEP="init"
WORK_DIR=""
ERR_FILE=""
PARTIAL_FILE=""

usage() {
  cat <<'EOF'
Использование: deploy/home/backup-home.sh

Домашний хост: запускает deploy/backup.sh (дамп в deploy/backups, 14 дней), затем
копирует новый дамп на диск Windows (по умолчанию /mnt/e/Backups/milionchik/daily)
со сверкой sha256 и удаляет там копии старше 14 дней. Копии удаляются только
после удачной новой копии.

Переменные окружения:
  BACKUP_DIR      папка дампов в WSL (по умолчанию deploy/backups)
  WIN_BACKUP_DIR  папка копий на диске Windows (по умолчанию /mnt/e/Backups/milionchik/daily)
  LOG_LEVEL       debug | info | warn | error (по умолчанию info)

Коды выхода: 0 - готово, 1 - ошибка (в логе шаг и причина), 2 - неверные аргументы.
EOF
}

case "${LOG_LEVEL:-info}" in
  debug) LOG_THRESHOLD=10 ;;
  info) LOG_THRESHOLD=20 ;;
  warn) LOG_THRESHOLD=30 ;;
  error) LOG_THRESHOLD=40 ;;
  *) LOG_THRESHOLD=20 ;;
esac

log() {
  local level="$1" rank
  shift
  case "$level" in
    debug) rank=10 ;;
    info) rank=20 ;;
    warn) rank=30 ;;
    *) rank=40 ;;
  esac
  (( rank >= LOG_THRESHOLD )) || return 0
  printf '%s %-5s [backup-copy] %s run=%s\n' "$(date +%Y-%m-%dT%H:%M:%S.%3N%:z)" "${level^^}" "$*" "$RUN_ID" >&"$LOG_FD"
}

q() {
  local value="$1" pattern='[[:space:]"=]'
  if [[ -z "$value" || "$value" =~ $pattern ]]; then
    value="${value//\\/\\\\}"
    value="${value//\"/\\\"}"
    printf '"%s"' "$value"
  else
    printf '%s' "$value"
  fi
}

now_ms() {
  date +%s%3N
}

elapsed_ms() {
  echo $(( $(now_ms) - $1 ))
}

err_text() {
  if [[ -z "$ERR_FILE" || ! -s "$ERR_FILE" ]]; then
    return 0
  fi
  local size text
  size="$(wc -c <"$ERR_FILE")"
  text="$(head -c 2000 -- "$ERR_FILE" | tr -s '\r\n\t ' ' ' | sed -e 's/^ //' -e 's/ $//')"
  if (( size > 2000 )); then
    text="$text ... (truncated, total ${size} bytes)"
  fi
  printf '%s' "$text"
}

fail() {
  local code="$1" detail
  shift
  detail="$(err_text)"
  if [[ -n "$detail" ]]; then
    log error "$* exit_code=$code error=$(q "$detail")"
  else
    log error "$* exit_code=$code"
  fi
  exit "$code"
}

on_err() {
  (( BASH_SUBSHELL == 0 )) || return 0
  log error "unexpected command failure step=$STEP line=$1 exit_code=$2 command=$(q "$3")"
}

on_signal() {
  log warn "backup copy interrupted signal=$1 step=$STEP"
  exit "$2"
}

on_exit() {
  local code=$?
  trap - ERR
  if [[ -n "$PARTIAL_FILE" && -e "$PARTIAL_FILE" ]]; then
    rm -f -- "$PARTIAL_FILE" || true
    log warn "unfinished copy removed file=$(q "$PARTIAL_FILE")"
  fi
  if [[ -n "$WORK_DIR" ]]; then
    rm -rf -- "$WORK_DIR" || true
  fi
  if (( code != 0 )); then
    log error "backup copy failed step=$STEP exit_code=$code in $(elapsed_ms "$STARTED_MS")ms"
  fi
  exit "$code"
}

trap 'on_err "$LINENO" "$?" "$BASH_COMMAND"' ERR
trap 'on_signal INT 130' INT
trap 'on_signal TERM 143' TERM
trap on_exit EXIT

parse_args() {
  STEP="args"
  if (( $# == 0 )); then
    return 0
  fi
  if [[ "$1" == "-h" || "$1" == "--help" ]]; then
    usage
    exit 0
  fi
  usage >&2
  fail 2 "unknown arguments args=$(q "$*")"
}

prepare() {
  STEP="prepare"
  WORK_DIR="$(mktemp -d)"
  ERR_FILE="$WORK_DIR/stderr"
  log info "backup copy started backup_dir=$(q "$BACKUP_DIR") win_dir=$(q "$WIN_BACKUP_DIR") keep_days=$KEEP_DAYS log_level=${LOG_LEVEL:-info}"
}

dump() {
  STEP="dump"
  local started code
  started="$(now_ms)"
  log info "running backup.sh script=$(q "$DEPLOY_DIR/backup.sh")"
  if BACKUP_DIR="$BACKUP_DIR" "$DEPLOY_DIR/backup.sh"; then
    log info "backup.sh finished in $(elapsed_ms "$started")ms"
  else
    code=$?
    : >"$ERR_FILE"
    fail "$code" "backup.sh failed, nothing copied (its ERROR line is above) in $(elapsed_ms "$started")ms"
  fi
}

copy() {
  STEP="copy"
  local newest name target started src_sum dst_sum size mount_root
  newest="$(find "$BACKUP_DIR" -maxdepth 1 -type f -name "${FILE_PREFIX}*.dump" -printf '%T@ %p\n' | sort -nr | head -1 | cut -d' ' -f2-)"
  if [[ -z "$newest" ]]; then
    : >"$ERR_FILE"
    fail 1 "no dump found to copy dir=$(q "$BACKUP_DIR")"
  fi
  mount_root="$(cut -d/ -f1-3 <<<"$WIN_BACKUP_DIR")"
  if ! mountpoint -q -- "$mount_root"; then
    : >"$ERR_FILE"
    fail 1 "Windows disk is not mounted mount=$(q "$mount_root") (WSL automount off or disk missing), dump stays only in WSL file=$(q "$newest")"
  fi
  if mkdir -p -- "$WIN_BACKUP_DIR" 2>"$ERR_FILE"; then
    :
  else
    fail "$?" "Windows backup dir create failed dir=$(q "$WIN_BACKUP_DIR")"
  fi
  name="$(basename -- "$newest")"
  target="$WIN_BACKUP_DIR/$name"
  if [[ -e "$target" ]]; then
    log warn "copy already exists, checking it file=$(q "$target")"
  fi
  started="$(now_ms)"
  size="$(wc -c <"$newest")"
  src_sum="$(sha256sum -- "$newest" | cut -d' ' -f1)"
  PARTIAL_FILE="$target.partial"
  log debug "copying file=$(q "$newest") to=$(q "$PARTIAL_FILE") size_bytes=$size"
  if cp -- "$newest" "$PARTIAL_FILE" 2>"$ERR_FILE"; then
    :
  else
    fail "$?" "copy to Windows disk failed file=$(q "$newest") to=$(q "$PARTIAL_FILE")"
  fi
  dst_sum="$(sha256sum -- "$PARTIAL_FILE" | cut -d' ' -f1)"
  if [[ "$src_sum" != "$dst_sum" ]]; then
    : >"$ERR_FILE"
    fail 1 "copy checksum mismatch file=$(q "$name") src_sha256=${src_sum:0:12} dst_sha256=${dst_sum:0:12}"
  fi
  if mv -f -- "$PARTIAL_FILE" "$target" 2>"$ERR_FILE"; then
    :
  else
    fail "$?" "rename of finished copy failed file=$(q "$target")"
  fi
  PARTIAL_FILE=""
  COPY_FILE="$target"
  COPY_SIZE="$size"
  log info "dump copied to Windows disk file=$(q "$target") size_bytes=$size sha256=${src_sum:0:12} in $(elapsed_ms "$started")ms"
}

retention() {
  STEP="retention"
  local started max_age_min list_file old age_days now_s code failed=0 kept
  started="$(now_ms)"
  max_age_min=$(( KEEP_DAYS * 24 * 60 ))
  list_file="$WORK_DIR/old"
  log debug "looking for copies older than keep_days=$KEEP_DAYS dir=$(q "$WIN_BACKUP_DIR")"
  if find "$WIN_BACKUP_DIR" -maxdepth 1 -type f \( -name "${FILE_PREFIX}*.dump" -o -name "${FILE_PREFIX}*.dump.partial" \) -mmin "+$max_age_min" -print0 >"$list_file" 2>"$ERR_FILE"; then
    :
  else
    fail "$?" "search for old copies failed dir=$(q "$WIN_BACKUP_DIR")"
  fi
  DELETED=0
  now_s="$(date +%s)"
  while IFS= read -r -d '' old; do
    age_days=$(( (now_s - $(stat -c %Y -- "$old")) / 86400 ))
    if rm -f -- "$old" 2>"$ERR_FILE"; then
      DELETED=$(( DELETED + 1 ))
      log info "old copy deleted file=$(q "$old") age_days=$age_days"
    else
      code=$?
      failed=$(( failed + 1 ))
      log error "old copy delete failed file=$(q "$old") age_days=$age_days exit_code=$code error=$(q "$(err_text)")"
    fi
  done <"$list_file"
  kept="$(find "$WIN_BACKUP_DIR" -maxdepth 1 -type f -name "${FILE_PREFIX}*.dump" -printf '.' | wc -c)"
  log info "copy retention done deleted=$DELETED failed=$failed kept=$kept keep_days=$KEEP_DAYS in $(elapsed_ms "$started")ms"
  if (( failed > 0 )); then
    : >"$ERR_FILE"
    fail 1 "some old copies were not deleted failed=$failed"
  fi
}

main() {
  parse_args "$@"
  prepare
  dump
  copy
  retention
  STEP="done"
  log info "backup copy finished file=$(q "$COPY_FILE") size_bytes=$COPY_SIZE deleted_old=$DELETED in $(elapsed_ms "$STARTED_MS")ms"
}

main "$@"
