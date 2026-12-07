#!/usr/bin/env bash
# Шаг 11: каркас файловой памяти на .md-файлах (без внешних сервисов).
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$ROOT/lib/common.sh"

step_begin "каркас памяти ~/memory"

MEM="$HERMES_USER_HOME/memory"

run install -d -m 755 -o "$HERMES_USER" -g "$HERMES_USER" \
    "$MEM" "$MEM/facts" "$MEM/episodes" "$MEM/archive"

if [[ ! -f "$MEM/INDEX.md" || "$FORCE" == "1" ]]; then
    info "создаю INDEX.md"
    cat > /tmp/hermes-index.md <<'EOF'
# INDEX — оглавление памяти

| id | тема (key) | кратко | статус | файл |
|----|------------|--------|--------|------|
EOF
    run install -m 644 -o "$HERMES_USER" -g "$HERMES_USER" /tmp/hermes-index.md "$MEM/INDEX.md"
    run rm -f /tmp/hermes-index.md
else
    info "INDEX.md уже есть"
fi

if [[ ! -f "$MEM/profile.md" ]]; then
    cat > /tmp/hermes-profile.md <<'EOF'
# Профиль пользователя

- Имя:
- Часовой пояс: Europe/Moscow
- Язык общения: русский
- Предпочтения:
EOF
    run install -m 644 -o "$HERMES_USER" -g "$HERMES_USER" /tmp/hermes-profile.md "$MEM/profile.md"
    run rm -f /tmp/hermes-profile.md
fi

if [[ ! -f "$MEM/README.md" ]]; then
    cat > /tmp/hermes-mem-readme.md <<'EOF'
# Файловая память Hermes

Схема: один факт — один файл, в контекст попадает только найденное.

```
memory/
├── INDEX.md      оглавление: id | тема | кратко | статус | файл
├── profile.md    короткий профиль
├── facts/        один факт = один .md
├── episodes/     итог сессии: YYYY-MM-DD.md
└── archive/      заменённые и удалённые записи
```

Формат факта:

```markdown
---
id: 0002
key: user.drink.morning
type: preference
status: active        # active | superseded | merged | deleted
created: 2026-11-16
updated: 2026-11-16
last_used: 2026-11-16
source: диалог 2026-11-16, слова пользователя
tags: [напитки]
---
Пользователь пьёт кофе без сахара по утрам.
```

Правила:
- текст факта короткий, понятный без контекста («Пользователь…», а не «Он…»);
- новый факт с тем же `key` заменяет старый: старый `status: superseded` → `archive/`;
- `forget` — только по просьбе пользователя;
- пароли, ключи и токены в память не пишем.

Пока это ручной режим (шаг 1 плана). Скрипт `memory.py` с `remember/recall/forget`
(шаг 2) добавляется отдельно и подключается как инструмент.
EOF
    run install -m 644 -o "$HERMES_USER" -g "$HERMES_USER" /tmp/hermes-mem-readme.md "$MEM/README.md"
    run rm -f /tmp/hermes-mem-readme.md
fi

soul_block "<!-- hermes-deploy:memory:begin -->" "<!-- hermes-deploy:memory:end -->" "$HERMES_HOME/SOUL.md" "$(cat <<'EOF'
## Долговременная память (~/memory)

Встроенная память (MEMORY.md/USER.md) ограничена по размеру, поэтому важные факты
дублируй в файловую память `~/memory` по схеме из `~/memory/README.md`.

- Новый факт: создай `~/memory/facts/NNNN-<slug>.md` с frontmatter и добавь строку в `INDEX.md`.
- Перед записью проверь `INDEX.md` и `facts/`: если такой `key` уже есть — новый факт заменяет старый
  (у старого `status: superseded`, файл переносится в `archive/`).
- Когда пользователь спрашивает о прошлом — сначала посмотри `INDEX.md`/`facts/`, потом отвечай.
- Итог сессии с решениями — короткая запись в `episodes/YYYY-MM-DD.md`.
- Секреты в память не писать.
EOF
)"

info "память: $MEM (фактов: $(find "$MEM/facts" -name '*.md' 2>/dev/null | wc -l))"
