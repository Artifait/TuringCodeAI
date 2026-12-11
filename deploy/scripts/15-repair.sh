#!/usr/bin/env bash
# Шаг 15: repair — идемпотентно лечит типовые поломки, которые не видно из verify.
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$ROOT/lib/common.sh"

require_root
load_deploy_env
step_begin "ремонт конфигурации"

hermes_installed || die "Hermes не установлен для $HERMES_USER — сначала шаг hermes"

FIXES=()
add_fix() { FIXES+=("$1"); info "исправлено: $1"; }

# 1. Telegram -----------------------------------------------------------------
TOKEN="$(env_get TELEGRAM_BOT_TOKEN || true)"
if [[ -n "${TOKEN:-}" ]]; then
    tg_dns="$(getent ahostsv4 api.telegram.org 2>/dev/null | awk 'NR==1{print $1}')"
    tg_ok="$(telegram_api_ip || true)"

    if [[ -z "$tg_ok" ]]; then
        warn "ни один адрес Bot API не открывается с этой машины — Telegram не поднимется (нужен исходящий 443 или прокси)"
    else
        if [[ -n "$tg_dns" && "$tg_dns" != "$tg_ok" ]] && ! tcp_open "$tg_dns" 443 3; then
            hosts_pin api.telegram.org "$tg_ok"
            env_ensure HERMES_TELEGRAM_HTTP_CONNECT_TIMEOUT "${TELEGRAM_CONNECT_TIMEOUT:-4}"
            add_fix "DNS-адрес Bot API ($tg_dns) недоступен: закреплён $tg_ok, connect timeout = ${TELEGRAM_CONNECT_TIMEOUT:-4} с"
        elif [[ -d "$HERMES_HOME" ]] && ! grep -q "^HERMES_TELEGRAM_HTTP_CONNECT_TIMEOUT=" "$HERMES_HOME/.env" 2>/dev/null; then
            env_ensure HERMES_TELEGRAM_HTTP_CONNECT_TIMEOUT "${TELEGRAM_CONNECT_TIMEOUT:-4}"
            add_fix "задан HERMES_TELEGRAM_HTTP_CONNECT_TIMEOUT=${TELEGRAM_CONNECT_TIMEOUT:-4}"
        fi
    fi

    py="$(hermes_venv_python || true)"
    if [[ -n "$py" ]] && ! sudo -u "$HERMES_USER" -H "$py" -c "import telegram" >/dev/null 2>&1; then
        if [[ "$DRY_RUN" == "1" ]]; then
            info "DRY-RUN: hermes pm install --extra telegram"
        else
            platform_extra_install telegram telegram
            add_fix "установлен extra telegram (python-telegram-bot)"
        fi
    fi
fi

# 2. Почта --------------------------------------------------------------------
ADDR="$(env_get EMAIL_ADDRESS || true)"
if [[ -n "${ADDR:-}" ]]; then
    EMAIL_ADDRESS="$ADDR"
    EMAIL_IMAP_HOST="$(env_get EMAIL_IMAP_HOST || true)"
    EMAIL_SMTP_HOST="$(env_get EMAIL_SMTP_HOST || true)"
    imap_before="$EMAIL_IMAP_HOST"; smtp_before="$EMAIL_SMTP_HOST"
    email_host_sanity "$ADDR" EMAIL_IMAP_HOST EMAIL_SMTP_HOST
    if [[ "$EMAIL_IMAP_HOST" != "$imap_before" ]]; then
        env_ensure EMAIL_IMAP_HOST "$EMAIL_IMAP_HOST"
        add_fix "EMAIL_IMAP_HOST: $imap_before → $EMAIL_IMAP_HOST"
    fi
    if [[ "$EMAIL_SMTP_HOST" != "$smtp_before" ]]; then
        env_ensure EMAIL_SMTP_HOST "$EMAIL_SMTP_HOST"
        add_fix "EMAIL_SMTP_HOST: $smtp_before → $EMAIL_SMTP_HOST"
    fi

    # Включённая, но нерабочая платформа засоряет журнал переподключениями.
    if [[ "$(hermes_run config get platforms.email.enabled 2>/dev/null | tail -n1)" == "true" ]] && [[ "$DRY_RUN" != "1" ]]; then
        if ! EMAIL_ADDRESS="$ADDR" \
             EMAIL_PASSWORD="$(env_get EMAIL_PASSWORD || true)" \
             EMAIL_IMAP_HOST="$EMAIL_IMAP_HOST" \
             EMAIL_IMAP_PORT="$(env_get EMAIL_IMAP_PORT || echo 993)" \
             python3 - >>"$LOG_FILE" 2>&1 <<'PY'
import imaplib, os
c = imaplib.IMAP4_SSL(os.environ["EMAIL_IMAP_HOST"], int(os.environ["EMAIL_IMAP_PORT"]))
c.login(os.environ["EMAIL_ADDRESS"], os.environ["EMAIL_PASSWORD"]); c.logout()
print("imap ok")
PY
        then
            cfg_set platforms.email.enabled false
            add_fix "IMAP-логин не проходит — платформа email выключена (включай после починки пароля)"
        fi
    fi
fi

# 2b. Голос: кнопка «поговорить с Hermes» молчит, если STT включён, а провайдера
#     нет (типовая ошибка «No STT provider available. Install faster-whisper…»).
if [[ "$(hermes_run config get stt.enabled 2>/dev/null | tail -n1)" == "true" ]]; then
    VPY="$(hermes_venv_python 2>/dev/null || true)"
    module_ok() { [[ -n "$VPY" ]] && sudo -u "$HERMES_USER" -H "$VPY" -c "import $1" >/dev/null 2>&1; }
    need_stt=0; need_tts=0
    module_ok faster_whisper || need_stt=1
    tts_voice="$(hermes_run config get tts.edge.voice 2>/dev/null | tail -n1)"
    [[ -n "$tts_voice" ]] && { module_ok edge_tts || need_tts=1; }
    if (( need_stt == 1 || need_tts == 1 )); then
        if [[ "$DRY_RUN" == "1" ]]; then
            info "DRY-RUN: hermes pm install --extra voice --extra edge-tts"
        else
            (( need_stt == 1 )) && platform_extra_install voice faster_whisper
            (( need_tts == 1 )) && platform_extra_install edge-tts edge_tts
            add_fix "доустановлены extras голоса (STT/TTS) — кнопка «поговорить» работает"
        fi
    fi
fi

# 3. Gateway: сервис, а не ручной процесс -------------------------------------
GW_SINCE="$(date +%s)"
GW="$(hermes_run gateway status 2>&1 || true)"
if grep -qi "running manually" <<<"$GW"; then
    gateway_ensure
    add_fix "gateway переведён из ручного запуска в user-сервис"
elif ! grep -q "hermes-gateway.service" <<<"$GW"; then
    gateway_ensure
    add_fix "установлен user-сервис hermes-gateway"
fi

# 4. Итог ---------------------------------------------------------------------
if [[ "$DRY_RUN" != "1" ]]; then
    info "платформы: $(gateway_wait_platforms 60 telegram email)"
fi
if (( ${#FIXES[@]} == 0 )); then
    info "ремонт не понадобился"
else
    info "применено исправлений: ${#FIXES[@]}"
    printf '  - %s\n' "${FIXES[@]}"
fi
