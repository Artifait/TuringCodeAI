#!/usr/bin/env bash
# Шаг 14: дымовые тесты — модель, вызов инструментов, память, OCR, бэкап.
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$ROOT/lib/common.sh"

require_root
load_deploy_env
step_begin "smoke-тесты"

# SMOKE_QUICK=1 — без обращений к платной модели (только инфраструктура).
QUICK="${SMOKE_QUICK:-0}"
FAIL=0
declare -a ROWS=()

ok()   { ROWS+=("ok|$1|$2"); }
bad()  { ROWS+=("FAIL|$1|$2"); FAIL=$((FAIL+1)); }
skip() { ROWS+=("--|$1|$2"); }

# --- Модель -----------------------------------------------------------------
if [[ "$QUICK" == "1" ]]; then
    skip "Модель" "пропущено (SMOKE_QUICK=1)"
elif ! hermes_installed; then
    bad "Модель" "Hermes не установлен"
else
    info "спрашиваю модель (до 3 минут)"
    OUT="$(timeout 180 sudo -u "$HERMES_USER" -H env \
        HOME="$HERMES_USER_HOME" HERMES_HOME="$HERMES_HOME" \
        PATH="$HERMES_USER_HOME/.local/bin:/usr/local/bin:/usr/bin:/bin" \
        "$HERMES_BIN" chat -q 'Ответь ровно одним словом: PONG' 2>&1 || true)"
    if grep -q 'PONG' <<<"$OUT"; then
        ok "Модель" "$(hermes_run config get model.default 2>/dev/null | tail -n1)"
    else
        bad "Модель" "ответа PONG нет (см. $LOG_FILE)"
        printf '%s\n' "$OUT" | tail -n 15 >>"$LOG_FILE"
    fi
fi

# --- Вызов инструментов -----------------------------------------------------
if [[ "$QUICK" == "1" ]]; then
    skip "Инструменты" "пропущено (SMOKE_QUICK=1)"
elif hermes_installed; then
    info "проверяю вызов инструмента (терминал)"
    OUT="$(timeout 240 sudo -u "$HERMES_USER" -H env \
        HOME="$HERMES_USER_HOME" HERMES_HOME="$HERMES_HOME" \
        PATH="$HERMES_USER_HOME/.local/bin:/usr/local/bin:/usr/bin:/bin" \
        "$HERMES_BIN" chat -q 'Выполни в терминале команду echo SMOKE_TOOL_OK и покажи вывод' 2>&1 || true)"
    if grep -q 'SMOKE_TOOL_OK' <<<"$OUT"; then
        ok "Инструменты" "терминал вызван"
    else
        bad "Инструменты" "агент не вызвал терминал"
        printf '%s\n' "$OUT" | tail -n 15 >>"$LOG_FILE"
    fi
fi

# --- Встроенная память ------------------------------------------------------
if hermes_installed; then
    MS="$(hermes_run memory status 2>&1 || true)"
    grep -q 'Memory injection:.*enabled' <<<"$MS" \
        && ok "Память (встроенная)" "MEMORY.md/USER.md включены" \
        || bad "Память (встроенная)" "выключена"
    grep -q 'Provider:.*hindsight' <<<"$MS" \
        && ok "Провайдер памяти" "hindsight" \
        || skip "Провайдер памяти" "не hindsight"

    if grep -q 'available ✓' <<<"$MS"; then
        ok "Hindsight (плагин)" "available"
    else
        bad "Hindsight (плагин)" "недоступен"
    fi
else
    skip "Память" "Hermes не установлен"
fi

# --- Hindsight API ----------------------------------------------------------
HPORT="${HINDSIGHT_PORT:-8888}"
if command -v docker >/dev/null 2>&1 && docker ps --format '{{.Names}}' 2>/dev/null | grep -qx hindsight; then
    CODE="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://127.0.0.1:$HPORT/health" || true)"
    [[ "$CODE" == "200" ]] && ok "Hindsight API" "health 200" || bad "Hindsight API" "health $CODE"
    RSS="$(docker stats --no-stream --format '{{.MemUsage}}' hindsight 2>/dev/null | awk -F'/' '{print $1}')"
    ok "Hindsight RAM" "${RSS:-—}"
else
    skip "Hindsight API" "контейнер не запущен"
fi

# --- OCR --------------------------------------------------------------------
if command -v ocr >/dev/null 2>&1 && command -v convert >/dev/null 2>&1; then
    TMP="$(mktemp -d /tmp/hermes-smoke.XXXXXX)"
    convert -size 800x200 xc:white -font DejaVu-Sans -pointsize 52 \
        -fill black -annotate +40+120 'Проверка 123' "$TMP/t.png" 2>/dev/null || true
    if [[ -f "$TMP/t.png" ]]; then
        OUT="$(ocr "$TMP/t.png" 2>/dev/null | tr '\n' ' ')"
        grep -q '123' <<<"$OUT" && ok "OCR" "распознал «${OUT// / }»" || bad "OCR" "не распознал"
    else
        skip "OCR" "нет тестовой картинки"
    fi
    rm -rf "$TMP"
else
    skip "OCR" "утилита ocr не установлена"
fi

# --- Бэкап ------------------------------------------------------------------
if [[ -x "$HERMES_USER_HOME/bin/hermes-backup" ]]; then
    sudo -u "$HERMES_USER" -H env HOME="$HERMES_USER_HOME" \
        HERMES_BACKUP_REPO="$BACKUP_REPO" HERMES_BACKUP_WORKTREE="$BACKUP_WORKTREE" \
        "$HERMES_USER_HOME/bin/hermes-backup" >>"$LOG_FILE" 2>&1 || true
    LAST="$(sudo -u "$HERMES_USER" -H git -C "$BACKUP_WORKTREE" log -1 --pretty='%h %s' 2>/dev/null || true)"
    [[ -n "$LAST" ]] && ok "Бэкап" "$LAST" || bad "Бэкап" "нет коммитов"
else
    skip "Бэкап" "не установлен"
fi

# --- Gateway и мессенджеры --------------------------------------------------
if hermes_installed; then
    GW="$(hermes_run gateway status 2>&1 | head -n3 | tr '\n' ' ' || true)"
    grep -qiE 'running|active' <<<"$GW" && ok "Gateway" "запущен" || skip "Gateway" "не запущен"

    TOKEN="$(env_get TELEGRAM_BOT_TOKEN || true)"
    if [[ -n "${TOKEN:-}" ]]; then
        tg_ip="$(telegram_api_ip || true)"
        RESP="$(telegram_getme "$TOKEN" "$tg_ip")"
        if grep -q '"ok":true' <<<"$RESP"; then
            ok "Telegram (API)" "токен валиден${tg_ip:+ через $tg_ip}"
        elif [[ -n "$tg_ip" ]]; then
            bad "Telegram (API)" "нет ответа через $tg_ip"
        else
            bad "Telegram (API)" "443 до всех адресов Bot API закрыт"
        fi
        GW_PID="$(pgrep -u "$HERMES_USER" -f 'gateway (run|restart)' 2>/dev/null | head -n1 || true)"
        [[ -n "$GW_PID" ]] && GW_SINCE="$(stat -c %Y "/proc/$GW_PID" 2>/dev/null || echo "")"
        case "$(platform_state telegram)" in
            ok)     ok "Telegram (gateway)" "адаптер подключён" ;;
            failed) bad "Telegram (gateway)" "адаптер в ошибке — см. $HERMES_HOME/logs/gateway.log" ;;
            *)      skip "Telegram (gateway)" "вердикта в логе нет" ;;
        esac
    else
        skip "Telegram" "токен не задан"
    fi

    VK_TOKEN="$(env_get VK_GROUP_TOKEN || true)"
    if [[ -n "${VK_TOKEN:-}" ]]; then
        # VK отдаёт HTTP 200 даже на неверный токен — ошибка в JSON-теле, поэтому
        # проверяем тело ответа, а не код (в отличие от Telegram getMe).
        RESP="$(curl -fsS --max-time 10 \
            "https://api.vk.com/method/groups.getById?access_token=${VK_TOKEN}&v=5.199" 2>/dev/null || true)"
        if grep -q '"response"' <<<"$RESP" && ! grep -q '"error"' <<<"$RESP"; then
            ok "VK" "токен валиден"
        else
            bad "VK" "токен не принят"
        fi
        # Плагина VK нет в базовой поставке — проверяем, что шаг extra-messenger
        # доставил его файлы в дерево Hermes.
        [[ -f "$HERMES_HOME/hermes-agent/plugins/platforms/vk/adapter.py" ]] \
            && ok "VK-плагин" "установлен" \
            || bad "VK-плагин" "нет adapter.py (запусти шаг extra-messenger)"
    else
        skip "VK" "токен не задан"
    fi
fi

# --- Почта и календарь ------------------------------------------------------
EMAIL_ADDR="$(env_get EMAIL_ADDRESS || true)"
if [[ -n "${EMAIL_ADDR:-}" ]]; then
    info "проверяю IMAP/SMTP"
    if EMAIL_ADDRESS="$EMAIL_ADDR" EMAIL_PASSWORD="$(env_get EMAIL_PASSWORD || true)" \
       EMAIL_IMAP_HOST="$(env_get EMAIL_IMAP_HOST || true)" EMAIL_IMAP_PORT="$(env_get EMAIL_IMAP_PORT || echo 993)" \
       python3 - >>"$LOG_FILE" 2>&1 <<'PY'
import imaplib, os
c = imaplib.IMAP4_SSL(os.environ["EMAIL_IMAP_HOST"], int(os.environ["EMAIL_IMAP_PORT"]))
c.login(os.environ["EMAIL_ADDRESS"], os.environ["EMAIL_PASSWORD"]); c.logout()
PY
    then ok "Почта" "IMAP логин успешен"; else bad "Почта" "логин не прошёл"; fi
else
    skip "Почта" "не настроена"
fi

if [[ -f "$HERMES_USER_HOME/.config/khal/config" ]]; then
    sudo -u "$HERMES_USER" -H khal list today 7d >/dev/null 2>&1 \
        && ok "Календарь" "khal отвечает" || bad "Календарь" "khal не отвечает"
else
    skip "Календарь" "не настроен"
fi

# --- Инфраструктура ---------------------------------------------------------
if swapon --show=NAME --noheadings 2>/dev/null | grep -qx '/swapfile'; then
    ok "Swap" "активен"
elif [[ "${SWAP_ENABLED:-1}" != "1" ]]; then
    skip "Swap" "отключён в конфиге"
else
    bad "Swap" "не активен"
fi

DISK_PCT="$(df --output=pcent / | tail -n1 | tr -dc '0-9')"
if (( DISK_PCT >= 90 )); then
    bad "Диск" "${DISK_PCT}% занято — нужно расширять"
elif (( DISK_PCT >= 75 )); then
    ok "Диск" "${DISK_PCT}% занято"
else
    ok "Диск" "${DISK_PCT}% занято"
fi

# --- Итог -------------------------------------------------------------------
echo
printf '%-8s %-22s %s\n' "СТАТУС" "ТЕСТ" "РЕЗУЛЬТАТ"
printf '%s\n' "--------------------------------------------------------------------"
for row in "${ROWS[@]}"; do
    IFS='|' read -r st name val <<<"$row"
    case "$st" in
        ok)   printf '%-8s %-22s %s\n' "  ok" "$name" "$val" ;;
        FAIL) printf '%-8s %-22s %s\n' " FAIL" "$name" "$val" ;;
        *)    printf '%-8s %-22s %s\n' "  --" "$name" "$val" ;;
    esac
done
echo
if ((FAIL > 0)); then
    warn "провалено тестов: $FAIL (подробности в $LOG_FILE)"
    exit 1
fi
info "все тесты прошли"
