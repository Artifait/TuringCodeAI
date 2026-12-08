#!/usr/bin/env bash
# shellcheck shell=bash
# Общая библиотека для скриптов развёртывания Hermes.
# Подключается через `source lib/common.sh` в каждом шаге.
set -Eeuo pipefail

DEPLOY_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

# Файл параметров читаем ДО вычисления путей: в нём задаётся HERMES_USER.
: "${DEPLOY_ENV_FILE:=${HERMES_DEPLOY_ENV:-/etc/hermes-deploy/hermes.env}}"
if [[ -f "$DEPLOY_ENV_FILE" ]]; then
    set -a
    # shellcheck disable=SC1090
    . "$DEPLOY_ENV_FILE"
    set +a
fi

# --- Настройки по умолчанию -------------------------------------------------
: "${DRY_RUN:=0}"                 # 1 = показать команды, ничего не менять
: "${FORCE:=0}"                   # 1 = переустановить/перезаписать даже готовое
: "${HERMES_USER:=hermes}"        # служебный пользователь Hermes (переопредели в hermes.env)
: "${HERMES_MODEL:=deepseek/deepseek-v4-flash}"
: "${ROUTERAI_BASE_URL:=https://routerai.ru/api/v1}"
: "${STT_MODEL:=small}"           # tiny|base|small|medium|large-v3
: "${TTS_VOICE:=ru-RU-SvetlanaNeural}"
: "${SWAP_SIZE:=4G}"
: "${SWAP_FILE:=/swapfile}"
: "${BACKUP_REPO:=/srv/git/hermes-backup.git}"
: "${BACKUP_WORKTREE:=}"          # по умолчанию ~/hermes-backup
: "${DEPLOY_ENV_FILE:=${HERMES_DEPLOY_ENV:-/etc/hermes-deploy/hermes.env}}"
: "${LOG_DIR:=/var/log/hermes-deploy}"

# --- Пользователь и пути ----------------------------------------------------
if ! getent passwd "$HERMES_USER" >/dev/null 2>&1; then
    if [[ "${HELP:-0}" == "1" ]]; then
        HERMES_USER_HOME="/home/$HERMES_USER"
    else
        echo "Нет пользователя $HERMES_USER (создай его или задай HERMES_USER)" >&2
        exit 1
    fi
fi
HERMES_USER_HOME="${HERMES_USER_HOME:-$(getent passwd "$HERMES_USER" | cut -d: -f6)}"
HERMES_HOME="${HERMES_HOME:-$HERMES_USER_HOME/.hermes}"
BACKUP_WORKTREE="${BACKUP_WORKTREE:-$HERMES_USER_HOME/hermes-backup}"
HERMES_BIN="$HERMES_USER_HOME/.local/bin/hermes"

# --- Логи -------------------------------------------------------------------
_SCRIPT_NAME="$(basename "${BASH_SOURCE[1]:-deploy}" .sh)"
LOG_FILE="${LOG_FILE:-$LOG_DIR/${_SCRIPT_NAME}.log}"
mkdir -p "$LOG_DIR" 2>/dev/null || true

_c() { [[ -t 1 ]] && printf '\033[%sm' "$1" || true; }
_r() { [[ -t 1 ]] && printf '\033[0m' || true; }

_log() {
    local level="$1"; shift
    printf '%s [%s] %s\n' "$(date '+%F %T')" "$level" "$*" | tee -a "$LOG_FILE" >&2
}
info() { _log INFO "$*"; }
warn() { _log WARN "$*"; }
die()  { _log ERROR "$*"; exit 1; }

step_begin() {
    info "=============================================================="
    info "ШАГ: $*"
}

# --- Проверки ---------------------------------------------------------------
require_root() {
    [[ ${EUID:-$(id -u)} -eq 0 || "${ALLOW_NONROOT:-0}" == "1" ]] \
        || die "нужен root: запусти через sudo"
}

need_cmd() {
    command -v "$1" >/dev/null 2>&1 || die "не найдена команда: $1"
}

# --- Выполнение команд ------------------------------------------------------
run() {
    if [[ "$DRY_RUN" == "1" ]]; then
        printf 'DRY-RUN: %q ' "$@" >&2; printf '\n' >&2
        return 0
    fi
    info "+ $*"
    "$@"
}

run_as_user() {
    local user="$1"; shift
    if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
        [[ "$(id -un)" == "$user" ]] || die "запусти от root или от $user"
        run "$@"
        return
    fi
    local home; home="$(getent passwd "$user" | cut -d: -f6)"
    run sudo -u "$user" -H env \
        HOME="$home" \
        PATH="$home/.local/bin:/usr/local/bin:/usr/bin:/bin" \
        "$@"
}

# systemctl --user из-под root требует XDG_RUNTIME_DIR, иначе «Failed to connect to bus».
user_systemctl() {
    local user="${1:-$HERMES_USER}"; shift
    local uid; uid="$(id -u "$user")"
    if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
        sudo -u "$user" -H env XDG_RUNTIME_DIR="/run/user/$uid" \
            systemctl --user "$@"
    else
        XDG_RUNTIME_DIR="/run/user/$uid" systemctl --user "$@"
    fi
}

run_as_user_shell() {
    local user="$1"; shift
    local home; home="$(getent passwd "$user" | cut -d: -f6)"
    if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
        run bash -c "$*"
        return
    fi
    run sudo -u "$user" -H env HOME="$home" \
        PATH="$home/.local/bin:/usr/local/bin:/usr/bin:/bin" \
        bash -c "$*"
}

# --- APT --------------------------------------------------------------------
apt_refresh() {
    info "обновляю индекс пакетов"
    run env DEBIAN_FRONTEND=noninteractive apt-get update -qq
}

apt_install() {
    local missing=() p
    for p in "$@"; do
        if ! dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q 'install ok installed'; then
            missing+=("$p")
        fi
    done
    if ((${#missing[@]} == 0)); then
        info "пакеты уже установлены: $*"
        return 0
    fi
    apt_refresh
    info "устанавливаю: ${missing[*]}"
    run env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${missing[@]}"
}

# --- Файл с секретами / настройками (/etc/hermes-deploy/hermes.env) ---------
load_deploy_env() {
    if [[ -f "$DEPLOY_ENV_FILE" ]]; then
        # shellcheck disable=SC1090
        set -a; source "$DEPLOY_ENV_FILE"; set +a
        info "загружен $DEPLOY_ENV_FILE"
    else
        info "файл $DEPLOY_ENV_FILE ещё не создан"
    fi
}

env_get() {
    local key="$1" file="${2:-$DEPLOY_ENV_FILE}"
    [[ -f "$file" ]] || return 1
    local line
    line="$(grep -E "^${key}=" "$file" | tail -n1 || true)"
    [[ -n "$line" ]] || return 1
    printf '%s' "${line#*=}" | sed -E 's/^"(.*)"$/\1/'
}

# env_ensure KEY VALUE [FILE] — идемпотентно пишет в .env Hermes (не путать
# с /etc/hermes-deploy/hermes.env — это источник параметров развёртывания).
env_ensure() {
    local key="$1" value="$2" file="${3:-$HERMES_HOME/.env}"
    if [[ -z "$value" ]]; then die "env_ensure: пустое значение для $key"; fi
    if [[ -f "$file" ]] && [[ "$(env_get "$key" "$file" || true)" == "$value" ]]; then
        info "$key уже задан"
        return 0
    fi
    if [[ "$DRY_RUN" == "1" ]]; then
        info "DRY-RUN: записал бы $key в $file"
        return 0
    fi
    install -d -m 700 "$(dirname "$file")"
    KEY="$key" VALUE="$value" FILE="$file" python3 - <<'PY'
import os, re, pathlib
key, val, path = os.environ["KEY"], os.environ["VALUE"], pathlib.Path(os.environ["FILE"])
def quote(v: str) -> str:
    if re.fullmatch(r"[A-Za-z0-9_@.:/,+=~%!$^*?()\[\]{}-]+", v):
        return v
    return '"' + v.replace("\\", "\\\\").replace('"', '\\"') + '"'
lines = path.read_text(encoding="utf-8").splitlines() if path.exists() else []
out, done = [], False
for line in lines:
    if line.startswith(key + "="):
        if not done:
            out.append(f"{key}={quote(val)}"); done = True
        continue
    out.append(line)
if not done:
    out.append(f"{key}={quote(val)}")
path.write_text("\n".join(out) + "\n", encoding="utf-8")
PY
    chmod 600 "$file"
    chown "$HERMES_USER:$HERMES_USER" "$file" 2>/dev/null || true
    info "$key записан в $file"
}

# --- Hermes -----------------------------------------------------------------
hermes_installed() { [[ -x "$HERMES_BIN" ]]; }

hermes_run() {
    hermes_installed || die "Hermes не установлен для $HERMES_USER ($HERMES_BIN)"
    if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
        sudo -u "$HERMES_USER" -H env \
            HOME="$HERMES_USER_HOME" HERMES_HOME="$HERMES_HOME" \
            PATH="$HERMES_USER_HOME/.local/bin:/usr/local/bin:/usr/bin:/bin" \
            "$HERMES_BIN" "$@"
    else
        env HOME="$HERMES_USER_HOME" HERMES_HOME="$HERMES_HOME" "$HERMES_BIN" "$@"
    fi
}

# cfg_set ключ значение — через `hermes config set`, без ручной правки YAML.
cfg_set() {
    local key="$1" value="$2"
    if [[ "$DRY_RUN" == "1" ]]; then
        info "DRY-RUN: hermes config set $key $value"
        return 0
    fi
    hermes_run config set "$key" "$value" >/dev/null
    info "config: $key = $value"
}

gateway_ensure() {
    if [[ "$DRY_RUN" == "1" ]]; then
        info "DRY-RUN: hermes gateway install/restart"
        return 0
    fi
    if hermes_run gateway status >/dev/null 2>&1; then
        info "перезапускаю gateway"
        hermes_run gateway restart >/dev/null
    else
        info "устанавливаю gateway как user-сервис"
        hermes_run gateway install --start-now >/dev/null
    fi
}

# --- SOUL.md ----------------------------------------------------------------
# soul_block BEGIN END FILE — идемпотентно вставляет/заменяет блок между маркерами.
soul_block() {
    local begin="$1" end="$2" file="$3" content="$4"
    if [[ "$DRY_RUN" == "1" ]]; then
        info "DRY-RUN: обновил бы блок $begin в $file"
        return 0
    fi
    touch "$file"
    BLOCK_BEGIN="$begin" BLOCK_END="$end" BLOCK_BODY="$content" FILE="$file" python3 - <<'PY'
import os, pathlib, re
path = pathlib.Path(os.environ["FILE"])
begin, end = os.environ["BLOCK_BEGIN"], os.environ["BLOCK_END"]
body = os.environ["BLOCK_BODY"].strip("\n")
text = path.read_text(encoding="utf-8") if path.exists() else ""
block = f"{begin}\n{body}\n{end}"
if begin in text and end in text:
    text = re.sub(re.escape(begin) + r".*?" + re.escape(end), block, text, flags=re.S)
else:
    text = (text.rstrip("\n") + "\n\n" + block + "\n") if text.strip() else block + "\n"
path.write_text(text, encoding="utf-8")
PY
    chown "$HERMES_USER:$HERMES_USER" "$file" 2>/dev/null || true
    info "обновлён блок $begin в $file"
}

# --- Проверки готовности ----------------------------------------------------
check_bool() { [[ "$1" == "1" ]]; }

# --- Память -----------------------------------------------------------------
# MEM_* можно переопределить переменными окружения — удобно для проверки логики.
mem_total_mb()     { printf '%s' "${MEM_TOTAL_MB:-$(awk '/^MemTotal:/{printf "%d", $2/1024}' /proc/meminfo)}"; }
mem_available_mb() { printf '%s' "${MEM_AVAILABLE_MB:-$(awk '/^MemAvailable:/{printf "%d", $2/1024}' /proc/meminfo)}"; }
swap_free_mb()     { printf '%s' "${SWAP_FREE_MB:-$(awk '/^SwapFree:/{printf "%d", $2/1024}' /proc/meminfo)}"; }

summary_row() { printf '  %-28s %s\n' "$1" "$2" | tee -a "$LOG_FILE"; }
