#!/usr/bin/env bash
# Шаг 13: Hindsight (память) на этом же сервере — с проверкой памяти.
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$ROOT/lib/common.sh"

require_root
load_deploy_env
step_begin "Hindsight (память)"

: "${HINDSIGHT_ENABLED:=1}"
: "${HINDSIGHT_VARIANT:=full}"          # full | slim
: "${HINDSIGHT_DIR:=/opt/hindsight}"
: "${HINDSIGHT_PORT:=8888}"
: "${HINDSIGHT_IMAGE_FULL:=images.hindsight.ai/hindsight:latest}"
: "${HINDSIGHT_IMAGE_SLIM:=images.hindsight.ai/hindsight:latest-slim}"
: "${HINDSIGHT_LLM_MODEL:=${HERMES_MODEL}}"
: "${HINDSIGHT_LLM_BASE_URL:=${ROUTERAI_BASE_URL}}"

if [[ "$HINDSIGHT_ENABLED" != "1" ]]; then
    warn "Hindsight отключён (HINDSIGHT_ENABLED=0) — шаг пропущен"
    exit 0
fi

# --- Сколько памяти нужно ---------------------------------------------------
case "$HINDSIGHT_VARIANT" in
    full) NEED_MB=2600; IMAGE="$HINDSIGHT_IMAGE_FULL" ;;   # API 2 ГБ + PG 0.5 ГБ + запас
    slim) NEED_MB=1500; IMAGE="$HINDSIGHT_IMAGE_SLIM" ;;   # API 1 ГБ + PG 0.5 ГБ
    *) die "HINDSIGHT_VARIANT должен быть full или slim (сейчас: $HINDSIGHT_VARIANT)" ;;
esac

AVAIL_MB="$(mem_available_mb)"
TOTAL_MB="$(mem_total_mb)"
SWAP_MB="$(swap_free_mb)"

info "память: всего ${TOTAL_MB} МБ, доступно ${AVAIL_MB} МБ, swap свободно ${SWAP_MB} МБ"
info "нужно для Hindsight ${HINDSIGHT_VARIANT}: ~${NEED_MB} МБ RAM"

if (( AVAIL_MB < NEED_MB )) && [[ "${HINDSIGHT_FORCE:-0}" != "1" ]]; then
    warn "НЕ ХВАТАЕТ ПАМЯТИ НА ЭТОЙ МАШИНЕ — Hindsight не устанавливаю"
    cat >&2 <<EOF

  ------------------------------------------------------------------
  Свободно сейчас:  ${AVAIL_MB} МБ RAM + ${SWAP_MB} МБ swap
  Нужно для варианта ${HINDSIGHT_VARIANT}:  ~${NEED_MB} МБ RAM
  Не хватает:       $(( NEED_MB - AVAIL_MB )) МБ
  ------------------------------------------------------------------

  Варианты:
    1) HINDSIGHT_VARIANT=slim — образ 1.4 ГБ вместо 4.5 ГБ, памяти нужно
       ~1.5 ГБ. Но эмбеддинги и реранкер придётся вынести наружу
       (HINDSIGHT_EMBEDDINGS_PROVIDER / HINDSIGHT_RERANKER_PROVIDER).
    2) Отдельный VPS на 8 ГБ: HINDSIGHT_API_URL=http://<ip>:8888,
       на этом сервере ставить нечего.
    3) Освободить память: VOICE_ENABLED=0 уже стоит, но если запущены
       whisper/браузер/сборки — остановить их и повторить шаг.
    4) HINDSIGHT_FORCE=1 — поставить вопреки расчёту (риск OOM).

  Шаг завершён БЕЗ установки. Основной стек продолжает работать.
EOF
    exit 0
fi

# --- Диск -------------------------------------------------------------------
DISK_FREE_GB="$(df -BG --output=avail / | tail -n1 | tr -dc '0-9')"
# Образ занимает 6.8 ГБ (full) или 1.4 ГБ (slim) плюс место под Postgres.
if [[ "$HINDSIGHT_VARIANT" == "full" ]]; then NEED_DISK_GB=9; else NEED_DISK_GB=4; fi
if (( DISK_FREE_GB < NEED_DISK_GB )); then
    warn "свободно ${DISK_FREE_GB} ГБ на / — для Hindsight ${HINDSIGHT_VARIANT} нужно ≥ ${NEED_DISK_GB} ГБ, шаг пропущен"
    warn "освободи место или используй HINDSIGHT_VARIANT=slim"
    exit 0
fi

need_cmd docker
if ! docker compose version >/dev/null 2>&1; then
    apt_install docker-compose-v2 2>/dev/null || apt_install docker-compose-plugin || \
        die "нет docker compose plugin"
fi

# --- Каталог и compose ------------------------------------------------------
run install -d -m 755 "$HINDSIGHT_DIR"

if [[ ! -f "$HINDSIGHT_DIR/.env" || "$FORCE" == "1" ]]; then
    : "${ROUTERAI_API_KEY:?для Hindsight нужен ROUTERAI_API_KEY (LLM для извлечения фактов)}"
    cat > /tmp/hindsight.env <<EOF
HINDSIGHT_API_LLM_API_KEY=$ROUTERAI_API_KEY
HINDSIGHT_API_LLM_BASE_URL=$HINDSIGHT_LLM_BASE_URL
HINDSIGHT_API_LLM_MODEL=$HINDSIGHT_LLM_MODEL
EOF
    run install -m 600 /tmp/hindsight.env "$HINDSIGHT_DIR/.env"
    run rm -f /tmp/hindsight.env
else
    info "$HINDSIGHT_DIR/.env уже есть"
fi

cat > /tmp/hindsight-compose.yaml <<EOF
services:
  hindsight:
    image: $IMAGE
    container_name: hindsight
    restart: unless-stopped
    shm_size: 1g
    stop_grace_period: 75s
    ports:
      - "127.0.0.1:${HINDSIGHT_PORT}:8888"
      - "127.0.0.1:9999:9999"
    env_file:
      - .env
    environment:
      HINDSIGHT_API_WORKER_ID: hindsight-prod
    volumes:
      - hindsight-data:/home/hindsight/.pg0
    mem_limit: ${NEED_MB}m

volumes:
  hindsight-data:
EOF
run install -m 644 /tmp/hindsight-compose.yaml "$HINDSIGHT_DIR/compose.yaml"
run rm -f /tmp/hindsight-compose.yaml

# slim требует внешних эмбеддингов/реранкера — прокидываем, если заданы.
if [[ "$HINDSIGHT_VARIANT" == "slim" ]]; then
    [[ -n "${HINDSIGHT_EMBEDDINGS_PROVIDER:-}" ]] || \
        warn "slim без HINDSIGHT_EMBEDDINGS_PROVIDER не заработает: задай провайдера эмбеддингов"
fi

# --- Запуск -----------------------------------------------------------------
if [[ "$DRY_RUN" == "1" ]]; then
    info "DRY-RUN: docker compose up -d в $HINDSIGHT_DIR"
    exit 0
fi

info "скачиваю и запускаю контейнер (образ ${IMAGE##*:})"
docker compose -f "$HINDSIGHT_DIR/compose.yaml" up -d 2>&1 | tee -a "$LOG_FILE"

# Первый старт скачивает модели эмбеддингов и реранкера — это до 10 минут.
info "жду готовности API (до 10 минут, первый старт качает модели)"
READY=0
for i in $(seq 1 120); do
    if curl -fsS --max-time 3 "http://127.0.0.1:${HINDSIGHT_PORT}/health" >/dev/null 2>&1 \
       || curl -fsS --max-time 3 "http://127.0.0.1:${HINDSIGHT_PORT}/v1/health" >/dev/null 2>&1; then
        READY=1; break
    fi
    (( i % 24 == 0 )) && info "всё ещё жду (${i}/120), это нормально на первом старте"
    sleep 5
done

if (( READY == 0 )); then
    warn "API не ответил за 10 минут. Последние строки лога:"
    docker compose -f "$HINDSIGHT_DIR/compose.yaml" logs --tail 30 2>&1 | tee -a "$LOG_FILE"
    warn "проверь память: free -m; docker stats --no-stream"
    exit 1
fi

info "Hindsight отвечает на http://127.0.0.1:${HINDSIGHT_PORT}"

# --- Подключение к Hermes ---------------------------------------------------
if hermes_installed; then
    # --yes-deps обязателен: без него неинтерактивная установка оставит
    # плагин без Python-зависимостей (hindsight-client, hindsight-embed).
    if hermes_run plugins list 2>/dev/null | grep -qi 'hindsight'; then
        info "плагин hindsight уже установлен"
    elif hermes_run plugins install hindsight --yes-deps --enable >>"$LOG_FILE" 2>&1; then
        info "плагин hindsight установлен с зависимостями"
    elif hermes_run plugins install hindsight --yes-deps --enable --force >>"$LOG_FILE" 2>&1; then
        info "плагин hindsight переустановлен"
    else
        warn "плагин hindsight не установился — выполни: hermes plugins install hindsight --yes-deps"
    fi
    cfg_set memory.provider hindsight
    env_ensure HINDSIGHT_API_URL "http://127.0.0.1:${HINDSIGHT_PORT}"
    # Плагин требует HINDSIGHT_API_KEY даже для локального сервера.
    env_ensure HINDSIGHT_API_KEY "${HINDSIGHT_API_KEY:-local}"
    # По умолчанию Hindsight шлёт в чат статус-строки «💭 recalled N memories»
    # и асинхронно впрыскивает воспоминания посреди хода — бот отвечает дважды.
    # Для бота, которым пользуются другие люди, это выключаем.
    env_ensure HINDSIGHT_RECALL_SYNC "true"
    env_ensure HINDSIGHT_RECALL_INDICATOR "false"
    env_ensure HINDSIGHT_RETAIN_INDICATOR "false"
    gateway_ensure || true

    info "статус памяти:"
    hermes_run memory status 2>&1 | sed -n '1,15p' | tee -a "$LOG_FILE" || true
    if hermes_run memory status 2>&1 | grep -q 'available ✓'; then
        info "Hindsight подключён к Hermes"
    else
        warn "провайдер не активен — проверь: hermes memory status"
    fi
fi

info "Hindsight установлен: ${HINDSIGHT_DIR}, только localhost:${HINDSIGHT_PORT}"
info "Проверка: curl http://127.0.0.1:${HINDSIGHT_PORT}/health && docker stats --no-stream"
