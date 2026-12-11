#!/usr/bin/env bash
# Шаг 5: мессенджеры — Telegram. Запасной (VK) вынесен в 05b-extra-messenger.sh.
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

    # 1. Проверка токена до записи в конфиг. Сначала без сети вообще понятно,
    #    что токен задан; потом отделяем «сеть заблокирована» от «токен плохой».
    if [[ "$DRY_RUN" != "1" ]]; then
        resp="$(telegram_getme "$TELEGRAM_BOT_TOKEN")"
        tg_ip=""
        if ! grep -q '"ok":true' <<<"$resp"; then
            # Возможно, DNS отдаёт недоступный из этой сети IP Bot API —
            # пробуем остальные адреса напрямую, прежде чем винить токен.
            tg_ip="$(telegram_api_ip || true)"
            if [[ -n "$tg_ip" ]]; then
                resp="$(telegram_getme "$TELEGRAM_BOT_TOKEN" "$tg_ip")"
            fi
        fi
        if grep -q '"ok":true' <<<"$resp"; then
            bot="$(sed -E 's/.*"username":"([^"]+)".*/\1/' <<<"$resp")"
            info "Telegram: бот @${bot}"
            if [[ -n "$tg_ip" ]]; then
                warn "DNS-адрес Bot API из этой сети недоступен, рабочий: $tg_ip"
                hosts_pin api.telegram.org "$tg_ip"
                : "${TELEGRAM_CONNECT_TIMEOUT:=4}"
            fi
        elif [[ -z "$resp" ]]; then
            die "api.telegram.org недоступен из этой сети (ни DNS-адрес, ни seed-адреса). Проверь исходящий 443 или задай прокси; токен не проверен."
        else
            die "Telegram отверг токен: $(grep -oE '"description":"[^"]*"' <<<"$resp" | head -1). Проверь TELEGRAM_BOT_TOKEN"
        fi
    fi

    env_ensure TELEGRAM_BOT_TOKEN "$TELEGRAM_BOT_TOKEN"
    env_ensure TELEGRAM_ALLOWED_USERS "$TELEGRAM_ALLOWED_USERS"

    # 2. Python-зависимости платформы: без них адаптер не поднимается и gateway
    #    пишет «No adapter available for enabled telegram».
    if [[ "$DRY_RUN" != "1" ]]; then
        platform_extra_install telegram telegram || \
            warn "extra telegram не установился — hermes pm install --extra telegram"
    fi

    # 3. В сетях, где часть Bot API IP недоступна, короткий connect timeout даёт
    #    плагину уйти на рабочий IP внутри общего бюджета (30 с).
    if [[ -n "${TELEGRAM_CONNECT_TIMEOUT:-}" ]]; then
        env_ensure HERMES_TELEGRAM_HTTP_CONNECT_TIMEOUT "$TELEGRAM_CONNECT_TIMEOUT"
    fi
    configured=$((configured+1))
else
    warn "TELEGRAM_BOT_TOKEN не задан — Telegram пропущен"
fi

# --- Запасной мессенджер (VK) ----------------------------------------------
# Реализован в scripts/05b-extra-messenger.sh. В `all` шаг не входит —
# включается отдельно через VK_ENABLED=1.
info "запасной мессенджер (VK) настраивается шагом extra-messenger"

if ((configured == 0)); then
    warn "ни один мессенджер не настроен, gateway не трогаю"
    exit 0
fi

# Вердикты платформ читаем только из строк этого запуска gateway.
GW_SINCE="$(date +%s)"
gateway_ensure

if [[ "$DRY_RUN" != "1" ]]; then
    info "статус gateway:"
    hermes_run gateway status 2>&1 | sed -n '1,12p' | tee -a "$LOG_FILE"

    # Платформы поднимаются не мгновенно: ждём вердикт из лога и говорим прямо,
    # что именно не подключилось.
    verdict="$(gateway_wait_platforms 90 telegram)"
    info "платформы: $verdict"
    case "$verdict" in
        *telegram=failed*)
            warn "Telegram не подключился. Смотри: tail -50 $HERMES_HOME/logs/gateway.log"
            warn "Частые причины: сеть до api.telegram.org (см. /etc/hosts, TELEGRAM_CONNECT_TIMEOUT), отсутствует extra telegram, сокет занят ручным gateway" ;;
        *telegram=unknown*)
            warn "Telegram не отчитался за 90 с — проверь журнал gateway" ;;
    esac
fi
