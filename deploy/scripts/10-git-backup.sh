#!/usr/bin/env bash
# Шаг 10: git-репозиторий и ежедневный бэкап конфигурации/артефактов.
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$ROOT/lib/common.sh"

require_root
step_begin "git + бэкап"

need_cmd git
apt_install rsync

# 1. Bare-репозиторий на сервере (позже можно добавить remote на GitHub/GitLab).
if [[ ! -d "$BACKUP_REPO" ]]; then
    info "создаю bare-репозиторий $BACKUP_REPO"
    run install -d -m 755 -o "$HERMES_USER" -g "$HERMES_USER" "$(dirname "$BACKUP_REPO")"
    run sudo -u "$HERMES_USER" -H git init --bare --initial-branch=main "$BACKUP_REPO"
else
    info "репозиторий $BACKUP_REPO уже есть"
fi
run chown -R "$HERMES_USER:$HERMES_USER" "$BACKUP_REPO"

# 2. Рабочая копия и скрипт бэкапа.
run install -d -m 755 -o "$HERMES_USER" -g "$HERMES_USER" "$HERMES_USER_HOME/bin"
run install -m 755 -o "$HERMES_USER" -g "$HERMES_USER" "$ROOT/bin/hermes-backup" "$HERMES_USER_HOME/bin/hermes-backup"

if [[ ! -d "$BACKUP_WORKTREE/.git" ]]; then
    info "клонирую $BACKUP_REPO → $BACKUP_WORKTREE"
    run sudo -u "$HERMES_USER" -H git clone "$BACKUP_REPO" "$BACKUP_WORKTREE"
fi
run sudo -u "$HERMES_USER" -H git -C "$BACKUP_WORKTREE" config user.email "hermes@$(hostname)"
run sudo -u "$HERMES_USER" -H git -C "$BACKUP_WORKTREE" config user.name "Hermes Backup"

# 3. Ежедневный таймер (03:30, Persistent — догоняет пропущенный запуск).
UNIT_DIR="$HERMES_USER_HOME/.config/systemd/user"
run install -d -m 755 -o "$HERMES_USER" -g "$HERMES_USER" "$UNIT_DIR"

cat > /tmp/hermes-backup.service <<EOF
[Unit]
Description=Hermes config/artifacts backup to git

[Service]
Type=oneshot
Environment=HERMES_BACKUP_REPO=$BACKUP_REPO
Environment=HERMES_BACKUP_WORKTREE=$BACKUP_WORKTREE
ExecStart=$HERMES_USER_HOME/bin/hermes-backup
Nice=10
IOSchedulingClass=idle
EOF

cat > /tmp/hermes-backup.timer <<'EOF'
[Unit]
Description=Daily Hermes backup

[Timer]
OnCalendar=*-*-* 03:30:00
Persistent=true
RandomizedDelaySec=15m

[Install]
WantedBy=timers.target
EOF

run install -m 644 -o "$HERMES_USER" -g "$HERMES_USER" /tmp/hermes-backup.service "$UNIT_DIR/"
run install -m 644 -o "$HERMES_USER" -g "$HERMES_USER" /tmp/hermes-backup.timer "$UNIT_DIR/"
run rm -f /tmp/hermes-backup.service /tmp/hermes-backup.timer

run sudo -u "$HERMES_USER" -H systemctl --user daemon-reload
run sudo -u "$HERMES_USER" -H systemctl --user enable --now hermes-backup.timer

# 4. Первый бэкап и проверка.
if [[ "$DRY_RUN" != "1" ]]; then
    info "запускаю первый бэкап"
    sudo -u "$HERMES_USER" -H env HOME="$HERMES_USER_HOME" \
        HERMES_BACKUP_REPO="$BACKUP_REPO" HERMES_BACKUP_WORKTREE="$BACKUP_WORKTREE" \
        "$HERMES_USER_HOME/bin/hermes-backup" 2>&1 | tee -a "$LOG_FILE"

    COMMITS="$(sudo -u "$HERMES_USER" -H git -C "$BACKUP_WORKTREE" rev-list --count HEAD 2>/dev/null || echo 0)"
    info "коммитов в истории: $COMMITS"
    run sudo -u "$HERMES_USER" -H systemctl --user list-timers --no-pager 2>/dev/null | grep -E 'hermes-backup|vdirsyncer' | tee -a "$LOG_FILE" || true
fi

info "бэкап настроен: $BACKUP_REPO (рабочая копия $BACKUP_WORKTREE, ежедневно 03:30)"
