#!/usr/bin/env bash
# Шаг 3: установка Hermes Agent для пользователя $HERMES_USER.
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$ROOT/lib/common.sh"

require_root
step_begin "Hermes Agent"

id "$HERMES_USER" >/dev/null 2>&1 || die "пользователь $HERMES_USER не существует"

# 1. Уже стоит?
if hermes_installed && [[ "$FORCE" != "1" ]]; then
    info "Hermes уже установлен: $("$HERMES_BIN" --version 2>/dev/null | head -n1)"
else
    if [[ "$FORCE" == "1" && -x "$HERMES_BIN" ]]; then
        warn "FORCE=1: переустанавливаю поверх существующей установки"
    fi
    need_cmd curl
    info "ставлю Hermes для $HERMES_USER (обычно 3–10 минут)"
    INSTALLER="$HERMES_USER_HOME/.hermes-deploy/install-hermes.sh"
    URLS=(
        "https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.sh"
        "https://hermes-agent.nousresearch.com/install.sh"
    )
    fetched=0
    for url in "${URLS[@]}"; do
        if curl -fsSL --max-time 60 "$url" -o "$INSTALLER"; then
            info "установщик скачан: $url"
            fetched=1
            break
        fi
        warn "не удалось скачать $url"
    done
    ((fetched == 1)) || die "не удалось скачать установщик Hermes"
    chmod 755 "$INSTALLER"
    chown "$HERMES_USER:$HERMES_USER" "$INSTALLER"
    run_as_user_shell "$HERMES_USER" "bash '$INSTALLER' --non-interactive"
fi

[[ -x "$HERMES_BIN" ]] || die "после установки нет $HERMES_BIN"

# 2. PATH в .bashrc (установщик обычно добавляет сам — проверяем).
BASHRC="$HERMES_USER_HOME/.bashrc"
if ! grep -qs '\.local/bin' "$BASHRC"; then
    info "добавляю ~/.local/bin в PATH ($BASHRC)"
    run bash -c "printf '\n# Hermes CLI\nexport PATH=\"\$HOME/.local/bin:\$PATH\"\n' >> '$BASHRC'"
    run chown "$HERMES_USER:$HERMES_USER" "$BASHRC"
fi

# 3. linger: user-сервисы (gateway, таймеры) должны жить без логина.
if command -v loginctl >/dev/null 2>&1; then
    if [[ "$(loginctl show-user "$HERMES_USER" -p Linger --value 2>/dev/null)" != "yes" ]]; then
        info "включаю linger для $HERMES_USER"
        run loginctl enable-linger "$HERMES_USER"
    else
        info "linger уже включён"
    fi
fi

# 4. Первый запуск создаёт ~/.hermes и config.yaml.
if [[ ! -f "$HERMES_HOME/config.yaml" ]]; then
    info "инициализирую $HERMES_HOME"
    run_as_user_shell "$HERMES_USER" "hermes config get model.provider >/dev/null 2>&1 || true"
fi
if [[ -d "$HERMES_HOME" ]]; then
    run chown -R "$HERMES_USER:$HERMES_USER" "$HERMES_HOME"
fi

info "версия: $(hermes_run --version 2>/dev/null | head -n1)"
info "Hermes установлен"
