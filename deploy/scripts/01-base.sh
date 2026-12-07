#!/usr/bin/env bash
# Шаг 1: базовые пакеты и локаль. Идемпотентен.
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$ROOT/lib/common.sh"

require_root
step_begin "базовая система"

: "${TZ_NAME:=Europe/Moscow}"

PACKAGES=(
    ca-certificates curl wget git jq unzip zip rsync
    ripgrep tmux htop less nano vim-tiny
    sqlite3 build-essential pkg-config
    python3 python3-venv python3-dev python3-pip
    libffi-dev libssl-dev
    locales tzdata
    fail2ban
)

apt_install "${PACKAGES[@]}"

# Локаль ru_RU.UTF-8 — нужна для корректной работы OCR/голоса с кириллицей.
if ! locale -a 2>/dev/null | grep -qi '^ru_RU.utf8$'; then
    info "генерирую локаль ru_RU.UTF-8"
    run sed -i 's/^# *ru_RU.UTF-8 UTF-8/ru_RU.UTF-8 UTF-8/' /etc/locale.gen
    run locale-gen ru_RU.UTF-8
else
    info "локаль ru_RU.UTF-8 уже есть"
fi

# Часовой пояс (по умолчанию Москва — поменяй TZ_NAME в hermes.env).
if [[ "$(cat /etc/timezone 2>/dev/null)" != "$TZ_NAME" ]]; then
    info "часовой пояс → $TZ_NAME"
    run ln -sf "/usr/share/zoneinfo/$TZ_NAME" /etc/localtime
    run bash -c "printf '%s\n' '$TZ_NAME' > /etc/timezone"
else
    info "часовой пояс уже $TZ_NAME"
fi

# Каталоги для скриптов и логов.
run install -d -m 755 /etc/hermes-deploy
run install -d -m 750 "$HERMES_USER_HOME/.hermes-deploy"
run chown "$HERMES_USER:$HERMES_USER" "$HERMES_USER_HOME/.hermes-deploy"
run install -d -m 755 "$HERMES_USER_HOME/artifacts"
run chown "$HERMES_USER:$HERMES_USER" "$HERMES_USER_HOME/artifacts"

info "базовая система готова"
