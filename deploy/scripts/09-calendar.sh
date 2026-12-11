#!/usr/bin/env bash
# Шаг 9: календарь через CalDAV (Яндекс, Google, Nextcloud, любой CalDAV).
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$ROOT/lib/common.sh"

require_root
load_deploy_env
step_begin "календарь (CalDAV)"

if [[ -z "${CALDAV_URL:-}" ]]; then
    if [[ -t 0 ]]; then
        info "CalDAV не настроен — введи данные (пароль не отображается)"
        read -r -p "Email календаря: " CALDAV_USER
        [[ -n "${CALDAV_USER:-}" ]] || die "без email дальше нельзя"
        local_default="https://apidata.googleusercontent.com/caldav/v2/${CALDAV_USER}/events/"
        read -r -p "URL CalDAV [${local_default}]: " CALDAV_URL
        [[ -n "${CALDAV_URL:-}" ]] || CALDAV_URL="$local_default"
        read -r -s -p "Пароль приложения: " CALDAV_PASSWORD
        echo
        [[ -n "${CALDAV_PASSWORD:-}" ]] || die "пустой пароль"
        deploy_env_set CALDAV_URL "$CALDAV_URL"
        deploy_env_set CALDAV_USER "$CALDAV_USER"
        deploy_env_set CALDAV_PASSWORD "$CALDAV_PASSWORD"
        export CALDAV_URL CALDAV_USER CALDAV_PASSWORD
    else
        warn "CALDAV_URL не задан — шаг пропущен."
        cat >&2 <<'EOF'
  Нужны переменные в /etc/hermes-deploy/hermes.env:
    CALDAV_URL=https://apidata.googleusercontent.com/caldav/v2/you@gmail.com/events/
    CALDAV_USER=you@gmail.com
    CALDAV_PASSWORD=...        # пароль приложения Google
  Интерактивно: sudo ./install.sh calendar (спросит email, URL и пароль).
  Для Яндекс.Календаря: CALDAV_URL=https://caldav.yandex.ru и пароль приложения.
EOF
        exit 0
    fi
fi

: "${CALDAV_USER:?CALDAV_USER не задан}"
: "${CALDAV_PASSWORD:?CALDAV_PASSWORD не задан}"

apt_install khal vdirsyncer

KCONF="$HERMES_USER_HOME/.config/khal"
VCONF="$HERMES_USER_HOME/.config/vdirsyncer"
CALDIR="$HERMES_USER_HOME/.calendars"

run install -d -m 700 -o "$HERMES_USER" -g "$HERMES_USER" "$KCONF" "$VCONF" "$CALDIR" \
    "$HERMES_USER_HOME/.vdirsyncer"

# Пароль — отдельным файлом 600, не в конфиге.
if [[ "$DRY_RUN" != "1" ]]; then
    printf '%s' "$CALDAV_PASSWORD" > "$VCONF/password"
    chown "$HERMES_USER:$HERMES_USER" "$VCONF/password"
    chmod 600 "$VCONF/password"
fi

# vdirsyncer: сервер ↔ локальные .ics
cat > /tmp/hermes-vdirsyncer.conf <<EOF
[general]
status_path = "$HERMES_USER_HOME/.vdirsyncer/status/"

[pair hermes]
a = "remote"
b = "local"
collections = ["from a", "from b"]
conflict_resolution = "b wins"

[storage remote]
type = "caldav"
url = "$CALDAV_URL"
username = "$CALDAV_USER"
password.fetch = ["command", "cat", "$VCONF/password"]

[storage local]
type = "filesystem"
path = "$CALDIR"
fileext = ".ics"
EOF

# khal: читает то, что синхронизировал vdirsyncer
cat > /tmp/hermes-khal.conf <<EOF
[calendars]
  [[main]]
    path = "$CALDIR/*/"
    type = "discover"

[locale]
timeformat = %H:%M
dateformat = %d.%m.%Y
longdateformat = %d.%m.%Y
datetimeformat = %d.%m.%Y %H:%M
longdatetimeformat = %d.%m.%Y %H:%M
firstweekday = 1

[default]
default_calendar = main
highlight_event_days = true
EOF

run install -m 600 -o "$HERMES_USER" -g "$HERMES_USER" /tmp/hermes-vdirsyncer.conf "$VCONF/config"
run install -m 600 -o "$HERMES_USER" -g "$HERMES_USER" /tmp/hermes-khal.conf "$KCONF/config"
run rm -f /tmp/hermes-vdirsyncer.conf /tmp/hermes-khal.conf

if [[ "$DRY_RUN" != "1" ]]; then
    info "синхронизирую календарь"
    if ! run_as_user_shell "$HERMES_USER" "yes | vdirsyncer -c '$VCONF/config' discover" >>"$LOG_FILE" 2>&1; then
        warn "discover не прошёл — проверь URL/логин/пароль приложения (см. $LOG_FILE)"
    fi
    run_as_user_shell "$HERMES_USER" "vdirsyncer -c '$VCONF/config' sync" >>"$LOG_FILE" 2>&1 || \
        warn "sync не прошёл"

    # Автосинхронизация каждые 15 минут (user-таймер).
    UNIT_DIR="$HERMES_USER_HOME/.config/systemd/user"
    run install -d -m 755 -o "$HERMES_USER" -g "$HERMES_USER" "$UNIT_DIR"
    cat > /tmp/vdirsyncer-sync.service <<EOF
[Unit]
Description=Hermes calendar sync (vdirsyncer)

[Service]
Type=oneshot
ExecStart=/usr/bin/vdirsyncer -c $VCONF/config sync
EOF
    cat > /tmp/vdirsyncer-sync.timer <<'EOF'
[Unit]
Description=Hermes calendar sync every 15 min

[Timer]
OnBootSec=2min
OnUnitActiveSec=15min
Persistent=true

[Install]
WantedBy=timers.target
EOF
    run install -m 644 -o "$HERMES_USER" -g "$HERMES_USER" /tmp/vdirsyncer-sync.service "$UNIT_DIR/"
    run install -m 644 -o "$HERMES_USER" -g "$HERMES_USER" /tmp/vdirsyncer-sync.timer "$UNIT_DIR/"
    run rm -f /tmp/vdirsyncer-sync.service /tmp/vdirsyncer-sync.timer
    run user_systemctl "$HERMES_USER" daemon-reload
    run user_systemctl "$HERMES_USER" enable --now vdirsyncer-sync.timer
fi

soul_block "<!-- hermes-deploy:calendar:begin -->" "<!-- hermes-deploy:calendar:end -->" "$HERMES_HOME/SOUL.md" "$(cat <<'EOF'
## Календарь

Календарь доступен через `khal` (данные синхронизирует vdirsyncer каждые 15 минут).

- `khal list today 7d` — события на неделю.
- `khal list 2026-12-10 2026-12-12` — диапазон дат.
- `khal new 2026-12-10 15:00 16:00 Встреча` — создать событие.
- Пароль CalDAV лежит в `~/.config/vdirsyncer/password`, в чат его не выводить.
EOF
)"

if [[ "$DRY_RUN" != "1" ]]; then
    info "события на неделю:"
    run_as_user_shell "$HERMES_USER" "khal list today 7d" 2>&1 | sed -n '1,15p' | tee -a "$LOG_FILE" || true
fi
