#!/usr/bin/env bash
# Шаг 6: русская речь — распознавание (STT) и ответ голосом (TTS).
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$ROOT/lib/common.sh"

require_root
load_deploy_env
step_begin "голос: STT ru + TTS ru"

# Голос выключен по умолчанию: локальный whisper + Hindsight не помещаются
# в 3.8 ГБ RAM этой машины (пик распознавания ~1.2 ГБ сверху).
if [[ "${VOICE_ENABLED:-0}" != "1" ]]; then
    warn "шаг voice пропущен: VOICE_ENABLED=0"
    TOTAL_MB="$(mem_total_mb)"
    if (( TOTAL_MB < 6000 )); then
        REASON="на сервере ${TOTAL_MB} МБ RAM: локальный whisper (~1.2 ГБ в пике) вместе с Hindsight (~2.5 ГБ) не помещается в 4 ГБ"
    else
        REASON="голос отключён вручную (VOICE_ENABLED=0)"
    fi
    cat >&2 <<EOF
  Голос сейчас не настраивается — приоритет у памяти (Hindsight).

  Причина: ${REASON}.

  Если голос всё-таки нужен:
    VOICE_ENABLED=1 в /etc/hermes-deploy/hermes.env
  и либо RAM ≥ 6 ГБ, либо STT через внешний API (Groq/OpenAI) вместо local.
EOF
    exit 0
fi

hermes_installed || die "сначала шаг hermes"

# 1. Системные зависимости: ffmpeg нужен для конвертации голосовых Telegram,
#    portaudio/opus — для CLI-микрофона.
apt_install ffmpeg portaudio19-dev libopus0 libsndfile1

# 2. Python-зависимости голоса (официальный путь через pm, не pip).
info "ставлю extras 'voice' и 'edge-tts' (faster-whisper, sounddevice, edge-tts) — это долго"
if [[ "$DRY_RUN" != "1" ]]; then
    if ! hermes_run pm install --extra voice --extra edge-tts >>"$LOG_FILE" 2>&1; then
        warn "pm install --extra voice --extra edge-tts завершился ошибкой, смотри $LOG_FILE"
    fi
else
    info "DRY-RUN: hermes pm install --extra voice --extra edge-tts"
fi

# 3. Настройки. Локальный whisper — без ключей и без отправки аудио наружу.
cfg_set stt.enabled true
cfg_set stt.provider local
cfg_set stt.local.model "$STT_MODEL"
cfg_set stt.language ru
cfg_set tts.provider edge
cfg_set tts.edge.voice "$TTS_VOICE"
cfg_set voice.auto_tts true
cfg_set voice.auto_tts_mode voice_only
cfg_set voice.stop_phrases '["стоп","отбой"]'

# TTS нужен включённый toolset.
hermes_run tools enable tts >/dev/null 2>&1 || warn "не удалось включить toolset tts"

# 4. Самопроверка: синтезируем русскую фразу Edge TTS и распознаём локальным whisper.
if [[ "${VOICE_SELFTEST:-1}" == "1" && "$DRY_RUN" != "1" ]]; then
    VENV_PY="$(find "$HERMES_HOME/installs" -maxdepth 8 -path '*/venv/bin/python' -printf '%T@ %p\n' 2>/dev/null \
        | sort -rn | head -n1 | cut -d' ' -f2- || true)"
    if [[ -n "$VENV_PY" ]] && "$VENV_PY" -c 'import faster_whisper, edge_tts' >/dev/null 2>&1; then
        TMP="$(mktemp -d /tmp/hermes-voice.XXXXXX)"
        chown "$HERMES_USER:$HERMES_USER" "$TMP"
        info "самопроверка голоса (синтез → распознавание, ~1–2 мин)"
        if sudo -u "$HERMES_USER" -H "$VENV_PY" - "$TMP" <<'PY' >>"$LOG_FILE" 2>&1
import asyncio, sys, edge_tts
async def main():
    c = edge_tts.Communicate("Привет, это проверка русского голоса.", "ru-RU-SvetlanaNeural")
    await c.save(sys.argv[1] + "/sample.mp3")
asyncio.run(main())
PY
        then
            RESULT="$(sudo -u "$HERMES_USER" -H "$VENV_PY" - "$TMP" <<'PY' 2>>"$LOG_FILE"
import sys
from faster_whisper import WhisperModel
m = WhisperModel("small", device="cpu", compute_type="int8")
segments, _ = m.transcribe(sys.argv[1] + "/sample.mp3", language="ru")
print(" ".join(s.text.strip() for s in segments).strip())
PY
)"
            info "распознано: «$RESULT»"
            if grep -qi 'проверка русского голоса' <<<"$RESULT"; then
                info "STT+TTS работают"
            else
                warn "фраза распознана неточно — проверь STT_MODEL (сейчас $STT_MODEL)"
            fi
        else
            warn "не удалось синтезировать тестовую фразу (edge-tts), самопроверка пропущена"
        fi
        rm -rf "$TMP"
    else
        warn "faster-whisper/edge-tts не найдены в venv — самопроверка пропущена"
    fi
fi

info "голос настроен: STT=local/$STT_MODEL (ru), TTS=edge/$TTS_VOICE"
