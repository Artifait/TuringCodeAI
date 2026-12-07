#!/usr/bin/env bash
# Шаг: запасной мессенджер — ЗАГЛУШКА.
#
# Сервис ещё не выбран: реализацию делает другой участник команды. Здесь
# описан контракт, чтобы шаг можно было включить, не переделывая остальные
# скрипты и переменные окружения.
#
# Что должен делать готовый шаг:
#   1. Проверить EXTRA_MESSENGER_TOKEN у выбранного сервиса лёгким запросом
#      «кто я» и упасть, если токен не принят.
#   2. Записать EXTRA_MESSENGER_TOKEN и EXTRA_MESSENGER_ALLOWED_USERS
#      в ~/.hermes/.env через env_ensure (см. lib/common.sh).
#   3. Включить платформу: hermes config set platforms.<EXTRA_MESSENGER_PLATFORM>.enabled true;
#      если плагина платформы нет в базовой поставке — hermes plugins install <platform>.
#   4. Перезапустить gateway: gateway_ensure.
#   5. Проверить результат: hermes gateway status показывает платформу,
#      тестовое сообщение доходит до разрешённого пользователя.
#
# Переменные в hermes.env:
#   EXTRA_MESSENGER_ENABLED=0
#   EXTRA_MESSENGER_PLATFORM=        # имя платформы в Hermes
#   EXTRA_MESSENGER_TOKEN=
#   EXTRA_MESSENGER_ALLOWED_USERS=
#
# До реализации шаг безопасен: он ничего не меняет и выходит с кодом 0.
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$ROOT/lib/common.sh"

require_root
load_deploy_env
step_begin "Запасной мессенджер (заглушка)"

cat >&2 <<'EOF'
  Запасной мессенджер не настраивается автоматически.

  Сервис ещё не выбран, шаг оставлен заготовкой для другого участника.
  Контракт и порядок действий описаны в шапке scripts/05b-extra-messenger.sh.

  Чтобы включить после реализации: EXTRA_MESSENGER_ENABLED=1 в hermes.env.
EOF

if [[ "${EXTRA_MESSENGER_ENABLED:-0}" != "1" ]]; then
    info "шаг extra-messenger пропущен (заглушка)"
    exit 0
fi

die "шаг extra-messenger ещё не реализован: допиши scripts/05b-extra-messenger.sh по контракту в шапке"
