#!/usr/bin/env bash
set -Eeuo pipefail
umask 022
exec {LOG_FD}>&1

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_URL="${REPO_URL:-https://github.com/MASHINKA34/tracer-deneg.git}"
APP_DIR="${APP_DIR:-/opt/milionchik}"
TIMEZONE="${TIMEZONE:-Europe/Moscow}"
DOCKER_REPO="https://download.docker.com/linux/ubuntu"
RUN_ID="$(date +%Y%m%d%H%M%S)-$$"
STARTED_MS="$(date +%s%3N)"
STEP="init"
WORK_DIR=""
ERR_FILE=""

usage() {
  cat <<'EOF'
Использование: deploy/home/wsl-setup.sh

Готовит дистрибутив WSL milionchik (запускать от root внутри него):
/etc/wsl.conf (systemd, пользователь root, без путей Windows в PATH), часовой пояс,
выключенный systemd-timesyncd (часы ведёт сам WSL по часам Windows),
Docker Engine и docker compose из download.docker.com, автообновления Ubuntu,
код в /opt/milionchik (git clone), юниты бэкапа из deploy/home.
Повторный запуск безопасен: сделанное пропускается.

Переменные окружения:
  REPO_URL    откуда клонировать (по умолчанию GitHub MASHINKA34/tracer-deneg)
  APP_DIR     куда (по умолчанию /opt/milionchik)
  TIMEZONE    часовой пояс (по умолчанию Europe/Moscow)
  LOG_LEVEL   debug | info | warn | error (по умолчанию info)

Коды выхода: 0 - готово, 1 - ошибка (в логе шаг и причина), 2 - неверные аргументы,
3 - systemd ещё не запущен: выполнить в Windows wsl --terminate milionchik и запустить снова.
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
  printf '%s %-5s [wsl-setup] %s run=%s\n' "$(date +%Y-%m-%dT%H:%M:%S.%3N%:z)" "${level^^}" "$*" "$RUN_ID" >&"$LOG_FD"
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

out_tail() {
  if [[ -z "$ERR_FILE" || ! -s "$ERR_FILE" ]]; then
    return 0
  fi
  local size text
  size="$(wc -c <"$ERR_FILE")"
  text="$(tail -c 2000 -- "$ERR_FILE" | tr -s '\r\n\t ' ' ' | sed -e 's/^ //' -e 's/ $//')"
  if (( size > 2000 )); then
    text="... (last 2000 of ${size} bytes) $text"
  fi
  printf '%s' "$text"
}

fail() {
  local code="$1" detail
  shift
  detail="$(out_tail)"
  if [[ -n "$detail" ]]; then
    log error "$* exit_code=$code output=$(q "$detail")"
  else
    log error "$* exit_code=$code"
  fi
  exit "$code"
}

run() {
  local what="$1" started code
  shift
  started="$(now_ms)"
  log debug "running step=$STEP command=$(q "$*")"
  if "$@" </dev/null >"$ERR_FILE" 2>&1; then
    log info "$what done in $(elapsed_ms "$started")ms"
  else
    code=$?
    fail "$code" "$what failed step=$STEP command=$(q "$*") in $(elapsed_ms "$started")ms"
  fi
}

on_err() {
  (( BASH_SUBSHELL == 0 )) || return 0
  log error "unexpected command failure step=$STEP line=$1 exit_code=$2 command=$(q "$3")"
}

on_signal() {
  log warn "setup interrupted signal=$1 step=$STEP"
  exit "$2"
}

on_exit() {
  local code=$?
  trap - ERR
  if [[ -n "$WORK_DIR" ]]; then
    rm -rf -- "$WORK_DIR" || true
  fi
  if (( code != 0 && code != 3 )); then
    log error "setup failed step=$STEP exit_code=$code in $(elapsed_ms "$STARTED_MS")ms"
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
  ERR_FILE="$WORK_DIR/out"
  local kernel distro
  kernel="$(uname -r)"
  distro="$(. /etc/os-release && echo "$PRETTY_NAME")"
  log info "setup started distro=$(q "$distro") kernel=$kernel app_dir=$APP_DIR repo=$REPO_URL timezone=$TIMEZONE log_level=${LOG_LEVEL:-info}"
  if (( EUID != 0 )); then
    : >"$ERR_FILE"
    fail 1 "must run as root uid=$EUID (wsl -d milionchik -u root)"
  fi
  if ! grep -qi microsoft /proc/version; then
    log warn "kernel does not look like WSL, continuing kernel=$kernel"
  fi
}

wsl_conf() {
  STEP="wsl_conf"
  local wanted="$WORK_DIR/wsl.conf" pid1
  printf '%s\n' '[boot]' 'systemd=true' '' '[user]' 'default=root' '' '[interop]' 'appendWindowsPath=false' >"$wanted"
  if [[ -f /etc/wsl.conf ]] && cmp -s "$wanted" /etc/wsl.conf; then
    log info "wsl.conf already up to date"
  else
    if [[ -f /etc/wsl.conf ]]; then
      cp -p /etc/wsl.conf "/etc/wsl.conf.bak-$RUN_ID"
      log info "old wsl.conf saved file=/etc/wsl.conf.bak-$RUN_ID"
    fi
    install -m 0644 "$wanted" /etc/wsl.conf
    log info "wsl.conf written systemd=true default_user=root append_windows_path=false"
  fi
  pid1="$(ps -p 1 -o comm= | tr -d ' ')"
  if [[ "$pid1" != "systemd" ]]; then
    log warn "systemd is not PID 1 (pid1=$pid1) → restart the distro from Windows: wsl --terminate milionchik, then run this script again"
    exit 3
  fi
  log info "systemd is PID 1 state=$(q "$(systemctl is-system-running 2>/dev/null || true)")"
}

apt_base() {
  STEP="apt_base"
  export DEBIAN_FRONTEND=noninteractive
  run "apt update" apt-get update
  run "base packages install (ca-certificates curl git gnupg tzdata unattended-upgrades)" apt-get install -y --no-install-recommends ca-certificates curl git gnupg tzdata unattended-upgrades
}

timezone() {
  STEP="timezone"
  local current
  current="$(timedatectl show -p Timezone --value 2>/dev/null || true)"
  if [[ "$current" == "$TIMEZONE" ]]; then
    log info "timezone already set timezone=$TIMEZONE"
  else
    run "timezone set from=$(q "$current") to=$TIMEZONE" timedatectl set-timezone "$TIMEZONE"
  fi
  log info "clock now=$(q "$(date '+%Y-%m-%d %H:%M:%S %Z %:z')") ntp_synchronized=$(timedatectl show -p NTPSynchronized --value 2>/dev/null || echo unknown)"
}

clock() {
  STEP="clock"
  local active enabled
  active="$(systemctl is-active systemd-timesyncd 2>/dev/null || true)"
  enabled="$(systemctl is-enabled systemd-timesyncd 2>/dev/null || true)"
  if [[ "$active" != "active" && "$active" != "activating" && "$enabled" != "enabled" ]]; then
    log info "systemd-timesyncd already off active=$(q "$active") enabled=$(q "$enabled") (WSL keeps the clock in sync with Windows by its own chronyd)"
    return 0
  fi
  log info "systemd-timesyncd is on active=$(q "$active") enabled=$(q "$enabled") -> turning it off: it steps the clock to NTP while the WSL chronyd pulls it to the Windows clock, and the clock of the whole WSL VM saws by seconds"
  run "systemd-timesyncd off (timedatectl set-ntp false)" timedatectl set-ntp false
  log info "systemd-timesyncd now active=$(q "$(systemctl is-active systemd-timesyncd 2>/dev/null || true)") enabled=$(q "$(systemctl is-enabled systemd-timesyncd 2>/dev/null || true)") ntp=$(timedatectl show -p NTP --value 2>/dev/null || echo unknown)"
}

docker_install() {
  STEP="docker"
  export DEBIAN_FRONTEND=noninteractive
  local codename arch list
  codename="$(. /etc/os-release && echo "${UBUNTU_CODENAME:-$VERSION_CODENAME}")"
  arch="$(dpkg --print-architecture)"
  list=/etc/apt/sources.list.d/docker.list
  if [[ ! -s /etc/apt/keyrings/docker.asc ]]; then
    run "keyrings dir create" install -m 0755 -d /etc/apt/keyrings
    run "docker gpg key download url=$DOCKER_REPO/gpg" curl -fsSL --retry 3 -o /etc/apt/keyrings/docker.asc "$DOCKER_REPO/gpg"
    chmod a+r /etc/apt/keyrings/docker.asc
  else
    log info "docker gpg key already present file=/etc/apt/keyrings/docker.asc"
  fi
  printf 'deb [arch=%s signed-by=/etc/apt/keyrings/docker.asc] %s %s stable\n' "$arch" "$DOCKER_REPO" "$codename" >"$WORK_DIR/docker.list"
  if [[ -f "$list" ]] && cmp -s "$WORK_DIR/docker.list" "$list"; then
    log info "docker apt source already present file=$list codename=$codename arch=$arch"
  else
    install -m 0644 "$WORK_DIR/docker.list" "$list"
    log info "docker apt source written file=$list codename=$codename arch=$arch"
    run "apt update with docker repo" apt-get update
  fi
  if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
    log info "docker already installed version=$(q "$(docker --version)") compose=$(q "$(docker compose version --short)")"
  else
    run "docker packages install (docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin)" apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  fi
  printf '%s\n' '{' '  "log-driver": "json-file",' '  "log-opts": { "max-size": "10m", "max-file": "5" }' '}' >"$WORK_DIR/daemon.json"
  if [[ -f /etc/docker/daemon.json ]] && cmp -s "$WORK_DIR/daemon.json" /etc/docker/daemon.json; then
    log info "docker daemon.json already up to date"
  else
    install -m 0644 -D "$WORK_DIR/daemon.json" /etc/docker/daemon.json
    log info "docker daemon.json written log_driver=json-file max_size=10m max_file=5"
    run "docker restart to apply daemon.json" systemctl restart docker
  fi
  run "docker service enable" systemctl enable docker.service containerd.service
  log info "docker ready version=$(q "$(docker --version)") compose=$(q "$(docker compose version --short)") active=$(systemctl is-active docker)"
}

auto_upgrades() {
  STEP="auto_upgrades"
  printf '%s\n' 'APT::Periodic::Update-Package-Lists "1";' 'APT::Periodic::Unattended-Upgrade "1";' >"$WORK_DIR/20auto-upgrades"
  if [[ -f /etc/apt/apt.conf.d/20auto-upgrades ]] && cmp -s "$WORK_DIR/20auto-upgrades" /etc/apt/apt.conf.d/20auto-upgrades; then
    log info "auto upgrades already enabled"
  else
    install -m 0644 "$WORK_DIR/20auto-upgrades" /etc/apt/apt.conf.d/20auto-upgrades
    log info "auto upgrades enabled file=/etc/apt/apt.conf.d/20auto-upgrades"
  fi
  run "unattended-upgrades service enable" systemctl enable --now unattended-upgrades.service
}

clone() {
  STEP="clone"
  if [[ -d "$APP_DIR/.git" ]]; then
    log info "code already cloned dir=$APP_DIR head=$(git -C "$APP_DIR" log -1 --format=%h) branch=$(git -C "$APP_DIR" rev-parse --abbrev-ref HEAD)"
    return 0
  fi
  run "git clone repo=$REPO_URL dir=$APP_DIR" git clone "$REPO_URL" "$APP_DIR"
  log info "code cloned dir=$APP_DIR head=$(q "$(git -C "$APP_DIR" log -1 --oneline)")"
}

units() {
  STEP="units"
  local src="$APP_DIR/deploy/home" unit changed=0
  for unit in milionchik-backup.service milionchik-backup.timer; do
    if [[ ! -f "$src/$unit" ]]; then
      log warn "unit not found in repo, skipped file=$src/$unit (update the code: git pull, then run again)"
      return 0
    fi
    if [[ -f "/etc/systemd/system/$unit" ]] && cmp -s "$src/$unit" "/etc/systemd/system/$unit"; then
      log info "unit already installed unit=$unit"
    else
      install -m 0644 "$src/$unit" "/etc/systemd/system/$unit"
      log info "unit installed unit=$unit"
      changed=1
    fi
  done
  if (( changed )); then
    run "systemd daemon-reload" systemctl daemon-reload
  fi
  run "backup timer enable" systemctl enable --now milionchik-backup.timer
  log info "backup timer next=$(q "$(systemctl show milionchik-backup.timer -p NextElapseUSecRealtime --value)")"
}

main() {
  parse_args "$@"
  prepare
  wsl_conf
  apt_base
  timezone
  clock
  docker_install
  auto_upgrades
  clone
  units
  STEP="done"
  log info "setup finished script_dir=$SCRIPT_DIR in $(elapsed_ms "$STARTED_MS")ms"
}

main "$@"
