#!/usr/bin/env bash
# Шаг 4: провайдер RouterAI (OpenAI-совместимый) и модель DeepSeek.
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$ROOT/lib/common.sh"

require_root
load_deploy_env
step_begin "модель: RouterAI / $HERMES_MODEL"

hermes_installed || die "сначала шаг hermes"
[[ -n "${ROUTERAI_API_KEY:-}" ]] || die "задай ROUTERAI_API_KEY в $DEPLOY_ENV_FILE"

# 1. Ключ — только в .env, не в config.yaml.
env_ensure ROUTERAI_API_KEY "$ROUTERAI_API_KEY"

# 2. Провайдер: custom endpoint + указатель на переменную с ключом.
cfg_set model.provider custom
cfg_set model.base_url "$ROUTERAI_BASE_URL"
cfg_set model.key_env ROUTERAI_API_KEY
cfg_set model.default "$HERMES_MODEL"

# 3. Проверка живого запроса.
if [[ "$DRY_RUN" == "1" ]]; then
    info "DRY-RUN: пропускаю проверку модели"
    exit 0
fi

info "проверяю модель реальным запросом (до 3 минут)"
set +e
OUT="$(timeout 240 sudo -u "$HERMES_USER" -H env \
    HOME="$HERMES_USER_HOME" HERMES_HOME="$HERMES_HOME" \
    PATH="$HERMES_USER_HOME/.local/bin:/usr/local/bin:/usr/bin:/bin" \
    "$HERMES_BIN" chat -q 'Ответь ровно одним словом: OK' 2>&1)"
RC=$?
set -e
printf '%s\n' "$OUT" | tail -n 20 >>"$LOG_FILE"

if [[ $RC -ne 0 ]]; then
    warn "проверка не прошла (код $RC). Смотри $LOG_FILE"
    exit 1
fi
if ! grep -qi 'OK' <<<"$OUT"; then
    warn "модель ответила, но без ожидаемого 'OK':"
    printf '%s\n' "$OUT" | tail -n 20 >&2
    exit 1
fi
info "модель отвечает: $HERMES_MODEL"
