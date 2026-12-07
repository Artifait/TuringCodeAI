#!/usr/bin/env bash
# Шаг 5: мессенджеры — Telegram. Запасной вынесен в заглушку 05b-extra-messenger.sh.
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$ROOT/lib/common.sh"

require_root
load_deploy_env
step_begin "мессенджеры"

hermes_installed || die "сначала шаг hermes"

configured=0

# --- Telegram ---------------------------------------------------------------
if [[ -n "${TELEGRAM_BOT_TOKEN:-}" ]]; then
    [[ -n "${TELEGRAM_ALLOWED_USERS:-}" ]] || die "задай TELEGRAM_ALLOWED_USERS (твой numeric user id), иначе бот будет открыт всем"

    # Проверка токена до записи в конфиг.
    if [[ "$DRY_RUN" != "1" ]]; then
        resp="$(curl -fsS --max-time 20 "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/getMe" 2>/dev/null || true)"
        if ! grep -q '"ok":true' <<<"$resp"; then
            die "Telegram отверг токен (getMe). Проверь TELEGRAM_BOT_TOKEN"
        fi
        info "Telegram: бот @$(sed -E 's/.*"username":"([^"]+)".*/\1/' <<<"$resp")"
    fi

    env_ensure TELEGRAM_BOT_TOKEN "$TELEGRAM_BOT_TOKEN"
    env_ensure TELEGRAM_ALLOWED_USERS "$TELEGRAM_ALLOWED_USERS"
    configured=$((configured+1))
else
    warn "TELEGRAM_BOT_TOKEN не задан — Telegram пропущен"
fi

# --- Запасной мессенджер ---------------------------------------------------
# Вынесен в отдельную заглушку scripts/05b-extra-messenger.sh: сервис ещё не
# выбран, интеграцию дописывает другой участник. В `all` шаг не входит.
info "запасной мессенджер не настраивается здесь — см. шаг extra-messenger"

if ((configured == 0)); then
    warn "ни один мессенджер не настроен, gateway не трогаю"
    exit 0
fi

gateway_ensure

if [[ "$DRY_RUN" != "1" ]]; then
    info "статус gateway:"
    hermes_run gateway status 2>&1 | sed -n '1,25p' | tee -a "$LOG_FILE"
fi
