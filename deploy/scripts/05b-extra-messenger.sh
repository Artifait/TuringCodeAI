#!/usr/bin/env bash
# Шаг: запасной мессенджер — VK (VKontakte).
#
# Подключает сообщество ВКонтакте к Hermes как второй (после Telegram)
# канал. В отличие от Telegram, адаптера VK НЕТ в базовой поставке Hermes —
# это плагин, который лежит в deploy/plugins/vk-platform/. Шаг доставляет его
# файлы в дерево Hermes, пишет токен в ~/.hermes/.env, включает платформу и
# перезапускает gateway.
#
# Что делает:
#   1. Проверяет токен сообщества лёгким запросом groups.getById («кто я»)
#      и падает, если VK его не принял.
#   2. Копирует плагин deploy/plugins/vk-platform/ -> <hermes>/plugins/platforms/vk/.
#   3. Пишет VK_GROUP_TOKEN и VK_ALLOWED_USERS в ~/.hermes/.env (env_ensure).
#   4. Включает платформу: hermes config set platforms.vk.enabled true.
#   5. Перезапускает gateway (gateway_ensure).
#   6. Проверяет статус gateway.
#
# Переменные в hermes.env:
#   VK_ENABLED=0            # 1 = подключить VK
#   VK_GROUP_TOKEN=         # токен сообщества (scope: messages), в VK «Работа с API»
#   VK_ALLOWED_USERS=       # numeric VK id через запятую, кому разрешено писать боту
#   VK_ALLOW_ALL_USERS=     # 1 = разрешить всем (только для отладки)
#   VK_GROUP_ID=            # необязательно: numeric id сообщества (авто по токену)
#   VK_HOME_CHANNEL=        # необязательно: peer id для cron/уведомлений
#
# Включить: VK_ENABLED=1 в hermes.env, затем `sudo ./install.sh extra-messenger`.
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$ROOT/lib/common.sh"

require_root
load_deploy_env
step_begin "запасной мессенджер — VK"

if [[ "${VK_ENABLED:-0}" != "1" ]]; then
    info "шаг extra-messenger пропущен (VK_ENABLED=0)"
    exit 0
fi

hermes_installed || die "сначала шаг hermes"

[[ -n "${VK_GROUP_TOKEN:-}" ]] || die "VK_GROUP_TOKEN не задан — нечего подключать"

# Без allowlist бот отвечает всем, кто напишет сообществу. Требуем список,
# если только явно не включён VK_ALLOW_ALL_USERS (отладка).
if [[ -z "${VK_ALLOWED_USERS:-}" && "${VK_ALLOW_ALL_USERS:-}" != "1" ]]; then
    die "задай VK_ALLOWED_USERS (numeric VK id через запятую) — иначе бот будет открыт всем"
fi

# --- 1. Проверка токена («кто я») -------------------------------------------
if [[ "$DRY_RUN" != "1" ]]; then
    # Токен в URL — тот же компромисс, что уже принят для Telegram в 05-messengers.sh.
    resp="$(curl -fsS --max-time 20 \
        "https://api.vk.com/method/groups.getById?access_token=${VK_GROUP_TOKEN}&v=5.199" 2>/dev/null || true)"
    if grep -q '"error"' <<<"$resp"; then
        errmsg="$(sed -E 's/.*"error_msg":"([^"]+)".*/\1/' <<<"$resp")"
        die "VK отверг токен (groups.getById): ${errmsg:-неизвестная ошибка}"
    fi
    if ! grep -q '"response"' <<<"$resp"; then
        die "VK не ответил ожидаемым образом (groups.getById). Проверь VK_GROUP_TOKEN"
    fi
    vk_group_name="$(sed -E 's/.*"name":"([^"]+)".*/\1/' <<<"$resp")"
    vk_group_id="$(sed -E 's/.*"id":([0-9]+).*/\1/' <<<"$resp")"
    info "VK: сообщество ${vk_group_name:-?} (id ${vk_group_id:-?})"
fi

# --- 2. Доставка плагина (нет в базовой поставке) ----------------------------
PLUGIN_SRC="$ROOT/plugins/vk-platform"
PLUGINS_ROOT="$HERMES_HOME/hermes-agent/plugins/platforms"
VK_DIR="$PLUGINS_ROOT/vk"

[[ -d "$PLUGIN_SRC" ]] || die "нет каталога плагина $PLUGIN_SRC (нужен deploy/plugins/vk-platform/)"
[[ -d "$PLUGINS_ROOT" ]] || die "нет $PLUGINS_ROOT — Hermes установлен не туда? (HERMES_HOME=$HERMES_HOME)"
# Санация: в каталоге платформ должна быть базовая telegram, иначе путь неверный.
[[ -d "$PLUGINS_ROOT/telegram" ]] || die "$PLUGINS_ROOT не похож на каталог платформ Hermes (нет telegram/)"

if [[ "$DRY_RUN" == "1" ]]; then
    info "DRY-RUN: скопировал бы $PLUGIN_SRC -> $VK_DIR"
else
    run install -d -m 755 "$VK_DIR"
    for f in plugin.yaml __init__.py gateway_env.py adapter.py standalone.py; do
        [[ -f "$PLUGIN_SRC/$f" ]] || die "в плагине нет файла $f (deploy/plugins/vk-platform/)"
        run install -m 644 "$PLUGIN_SRC/$f" "$VK_DIR/$f"
    done
    run chown -R "$HERMES_USER:$HERMES_USER" "$VK_DIR"
    info "плагин VK установлен в $VK_DIR"
fi

# --- 3. Переменные в ~/.hermes/.env ------------------------------------------
env_ensure VK_GROUP_TOKEN "$VK_GROUP_TOKEN"
[[ -n "${VK_ALLOWED_USERS:-}" ]]     && env_ensure VK_ALLOWED_USERS "$VK_ALLOWED_USERS"
[[ -n "${VK_ALLOW_ALL_USERS:-}" ]]   && env_ensure VK_ALLOW_ALL_USERS "$VK_ALLOW_ALL_USERS"
[[ -n "${VK_GROUP_ID:-}" ]]          && env_ensure VK_GROUP_ID "$VK_GROUP_ID"
[[ -n "${VK_HOME_CHANNEL:-}" ]]      && env_ensure VK_HOME_CHANNEL "$VK_HOME_CHANNEL"

# --- 4. Включить платформу ---------------------------------------------------
cfg_set platforms.vk.enabled true

# --- 5. Перезапуск gateway ----------------------------------------------------
gateway_ensure

# --- 6. Проверка -------------------------------------------------------------
if [[ "$DRY_RUN" != "1" ]]; then
    info "статус gateway:"
    hermes_run gateway status 2>&1 | sed -n '1,25p' | tee -a "$LOG_FILE"
    info "проверка подключения: в логе gateway должно быть «✓ vk connected»;"
    info "напиши сообществу сообщение с разрешённого аккаунта и дождись ответа."
fi
