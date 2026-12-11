#!/usr/bin/env bash
# Шаг 12: проверка того, что реально настроено.
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$ROOT/lib/common.sh"

step_begin "проверка"

FAIL=0
declare -a ROWS=()

ok()   { ROWS+=("ok|$1|$2"); }
bad()  { ROWS+=("FAIL|$1|$2"); FAIL=$((FAIL+1)); }
skip() { ROWS+=("--|$1|$2"); }

# --- Система ---------------------------------------------------------------
ok "ОС" "$(. /etc/os-release; echo "$PRETTY_NAME")"
ok "CPU/RAM" "$(nproc) vCPU / $(free -h | awk '/^Mem:/{print $2}') RAM"
ok "Диск /" "$(df -h / | awk 'NR==2{print $3" из "$2" ("$5")"}')"

SWAP_LINE="$(swapon --show=NAME,SIZE --noheadings 2>/dev/null | tr -s ' ' | paste -sd', ' -)"
if [[ -n "$SWAP_LINE" ]]; then
    ok "Swap" "$SWAP_LINE"
elif [[ "${SWAP_ENABLED:-1}" != "1" ]]; then
    skip "Swap" "отключён в конфиге"
else
    bad "Swap" "не активен"
fi

# --- Hermes ----------------------------------------------------------------
if hermes_installed; then
    ok "Hermes" "$(hermes_run --version 2>/dev/null | head -n1)"
else
    bad "Hermes" "нет $HERMES_BIN"
fi

if hermes_installed; then
    PROVIDER="$(hermes_run config get model.provider 2>/dev/null | tail -n1)"
    MODEL="$(hermes_run config get model.default 2>/dev/null | tail -n1)"
    BASE_URL="$(hermes_run config get model.base_url 2>/dev/null | tail -n1)"
    ok "Модель" "$PROVIDER / $MODEL"
    ok "Endpoint" "${BASE_URL:-—}"
fi

GW="$(sudo -u "$HERMES_USER" -H env HOME="$HERMES_USER_HOME" HERMES_HOME="$HERMES_HOME" \
      PATH="$HERMES_USER_HOME/.local/bin:/usr/local/bin:/usr/bin:/bin" \
      "$HERMES_BIN" gateway status 2>/dev/null | head -n3 | tr '\n' ' ' || true)"
GW_SVC="$(gateway_service_state)"
if [[ "$GW_SVC" == "active" ]]; then
    ok "Gateway" "сервис hermes-gateway.service активен"
elif grep -qi 'running manually' <<<"$GW"; then
    bad "Gateway" "запущен вручную: не поднимется после перезагрузки, лечится install.sh repair"
elif grep -qiE 'running|active|up' <<<"$GW"; then
    ok "Gateway" "$GW"
else
    skip "Gateway" "${GW:-не запущен}"
fi

# --- Секреты в .env (только наличие имён) ----------------------------------
ENVFILE="$HERMES_HOME/.env"
has_key() { [[ -f "$ENVFILE" ]] && grep -qE "^$1=" "$ENVFILE"; }
for pair in "TELEGRAM_BOT_TOKEN:Telegram" "VK_GROUP_TOKEN:VK" "EMAIL_ADDRESS:Почта" "ROUTERAI_API_KEY:RouterAI"; do
    key="${pair%%:*}"; name="${pair##*:}"
    if has_key "$key"; then ok "$name" "настроен"; else skip "$name" "не настроен"; fi
done
if [[ -f "$HERMES_USER_HOME/.config/vdirsyncer/config" ]]; then ok "Календарь" "vdirsyncer настроен"; else skip "Календарь" "не настроен"; fi

# --- Живое состояние платформ: наличие ключа ещё не значит «работает» ------
# Смотрим только строки текущего процесса gateway, иначе легко увидеть старый «✓».
GW_PID="$(pgrep -u "$HERMES_USER" -f 'gateway (run|restart)' 2>/dev/null | head -n1 || true)"
[[ -n "$GW_PID" ]] && GW_SINCE="$(stat -c %Y "/proc/$GW_PID" 2>/dev/null || echo "")"
for pair in "TELEGRAM_BOT_TOKEN:telegram" "EMAIL_ADDRESS:email"; do
    key="${pair%%:*}"; plat="${pair##*:}"
    has_key "$key" || continue
    if [[ "$(hermes_run config get "platforms.${plat}.enabled" 2>/dev/null | tail -n1)" == "false" ]]; then
        skip "${plat^}" "выключена в конфиге"
        continue
    fi
    case "$(platform_state "$plat")" in
        ok)     ok "${plat^}" "подключён (по логу gateway)" ;;
        failed) bad "${plat^}" "ошибка подключения — см. $HERMES_HOME/logs/gateway.log" ;;
        *)      skip "${plat^}" "вердикта в логе нет — gateway мог не перезапускаться" ;;
    esac
done
if has_key TELEGRAM_BOT_TOKEN; then
    tg_ip="$(telegram_api_ip || true)"
    if [[ -n "$tg_ip" ]]; then ok "Telegram API" "$tg_ip:443 доступен"; else bad "Telegram API" "ни один адрес Bot API не открывается (443)"; fi
fi

# --- Голос -----------------------------------------------------------------
if command -v ffmpeg >/dev/null 2>&1; then ok "ffmpeg" "$(ffmpeg -version 2>/dev/null | head -n1 | awk '{print $3}')"; else bad "ffmpeg" "нет"; fi
if hermes_installed; then
    STT="$(hermes_run config get stt.enabled 2>/dev/null | tail -n1)"
    TTSV="$(hermes_run config get tts.edge.voice 2>/dev/null | tail -n1)"
    VPY="$(hermes_venv_python 2>/dev/null || true)"
    has_module() {
        [[ -n "$VPY" ]] || return 1
        sudo -u "$HERMES_USER" -H "$VPY" -c "import $1" >/dev/null 2>&1
    }

    # Включённый STT без провайдера — это ровно то, что видит пользователь:
    # «No STT provider available. Install faster-whisper…». Проверяем не
    # конфиг, а наличие самого провайдера.
    cloud_stt=""
    for k in GROQ_API_KEY MISTRAL_API_KEY XAI_API_KEY ELEVENLABS_API_KEY VOICE_TOOLS_OPENAI_KEY OPENAI_API_KEY HERMES_LOCAL_STT_COMMAND; do
        has_key "$k" && { cloud_stt="$k"; break; }
    done
    if [[ "$STT" == "true" ]]; then
        if has_module faster_whisper; then
            ok "STT" "local/$(hermes_run config get stt.local.model 2>/dev/null | tail -n1), ru (провайдер на месте)"
        elif [[ -n "$cloud_stt" ]]; then
            ok "STT" "облачный провайдер: $cloud_stt"
        else
            bad "STT" "включён, но провайдера нет (нет faster-whisper и облачных ключей) — sudo ./install.sh voice"
        fi
    else
        skip "STT" "выключен"
    fi
    if [[ -n "$TTSV" ]]; then
        if has_module edge_tts; then ok "TTS" "edge / $TTSV"; else bad "TTS" "голос $TTSV, но edge-tts не установлен — sudo ./install.sh voice"; fi
    else
        skip "TTS" "не настроен"
    fi
fi

# --- OCR -------------------------------------------------------------------
if command -v tesseract >/dev/null 2>&1; then
    if tesseract --list-langs 2>/dev/null | grep -qx rus; then ok "OCR" "tesseract + rus"; else bad "OCR" "нет языка rus"; fi
else
    bad "OCR" "tesseract не установлен"
fi
[[ -x /usr/local/bin/ocr ]] && ok "Утилита ocr" "/usr/local/bin/ocr" || skip "Утилита ocr" "нет"

# --- Hindsight -------------------------------------------------------------
if command -v docker >/dev/null 2>&1 && docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx hindsight; then
    HSTATE="$(docker inspect -f '{{.State.Status}}' hindsight 2>/dev/null || echo unknown)"
    if [[ "$HSTATE" == "running" ]]; then
        ok "Hindsight" "running, 127.0.0.1:${HINDSIGHT_PORT:-8888}"
    else
        bad "Hindsight" "контейнер $HSTATE"
    fi
else
    skip "Hindsight" "не установлен (см. шаг hindsight)"
fi

# --- Бэкап -----------------------------------------------------------------
if [[ -d "$BACKUP_REPO" ]]; then
    LAST="$(sudo -u "$HERMES_USER" -H git -C "$BACKUP_WORKTREE" log -1 --pretty='%h %ad %s' --date=short 2>/dev/null || true)"
    ok "Git-бэкап" "${LAST:-репозиторий есть, коммитов нет}"
else
    bad "Git-бэкап" "нет $BACKUP_REPO"
fi
TIMER="$(user_systemctl "$HERMES_USER" is-enabled hermes-backup.timer 2>/dev/null || true)"
[[ "$TIMER" == "enabled" ]] && ok "Таймер бэкапа" "enabled" || skip "Таймер бэкапа" "${TIMER:-нет}"

# --- Память ----------------------------------------------------------------
[[ -f "$HERMES_USER_HOME/memory/INDEX.md" ]] && ok "Память" "~/memory (каркас)" || skip "Память" "каркас не создан"

# --- Вывод -----------------------------------------------------------------
echo
printf '%-8s %-22s %s\n' "СТАТУС" "ПРОВЕРКА" "ЗНАЧЕНИЕ"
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
    warn "провалено проверок: $FAIL"
    exit 1
fi
info "все обязательные проверки прошли"
