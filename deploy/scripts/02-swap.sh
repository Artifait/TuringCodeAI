#!/usr/bin/env bash
# Шаг 2: swap — по желанию. SWAP_ENABLED=1 включает, SWAP_ACTION=off выключает.
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$ROOT/lib/common.sh"

require_root
step_begin "swap"

: "${SWAP_ENABLED:=1}"      # 0 = шаг пропускается целиком
: "${SWAP_ACTION:=ensure}"  # ensure | off

# --- Выключение и удаление --------------------------------------------------
if [[ "$SWAP_ACTION" == "off" ]]; then
    if swapon --show=NAME --noheadings 2>/dev/null | tr -d ' ' | grep -qx "$SWAP_FILE"; then
        info "выключаю $SWAP_FILE"
        run swapoff "$SWAP_FILE"
    fi
    if grep -qsE "^[[:space:]]*${SWAP_FILE}[[:space:]]" /etc/fstab; then
        info "убираю $SWAP_FILE из /etc/fstab"
        run sed -i "\|^[[:space:]]*${SWAP_FILE}[[:space:]]|d" /etc/fstab
    fi
    if [[ -f "$SWAP_FILE" ]]; then
        info "удаляю $SWAP_FILE"
        run rm -f "$SWAP_FILE"
    fi
    info "swap выключен"
    exit 0
fi

if [[ "$SWAP_ENABLED" != "1" ]]; then
    info "swap отключён в конфиге (SWAP_ENABLED=0) — шаг пропущен"
    if swapon --show=NAME --noheadings 2>/dev/null | tr -d ' ' | grep -qx "$SWAP_FILE"; then
        warn "сейчас $SWAP_FILE всё ещё активен; убрать: SWAP_ACTION=off sudo ./install.sh swap"
    fi
    exit 0
fi

# 1. Уже включён?
if swapon --show=NAME --noheadings 2>/dev/null | tr -d ' ' | grep -qx "$SWAP_FILE"; then
    info "$SWAP_FILE уже активен:"
    swapon --show
    exit 0
fi

# 2. Файл есть, но не подключён — проверим, что это действительно swap.
if [[ -f "$SWAP_FILE" ]]; then
    if ! swaplabel "$SWAP_FILE" >/dev/null 2>&1; then
        warn "$SWAP_FILE существует, но не является swap-разделом — пересоздаю"
        run rm -f "$SWAP_FILE"
    fi
fi

# 3. Создание.
if [[ ! -f "$SWAP_FILE" ]]; then
    info "создаю $SWAP_FILE размером $SWAP_SIZE"
    if ! run fallocate -l "$SWAP_SIZE" "$SWAP_FILE" 2>/dev/null; then
        warn "fallocate не сработал, использую dd"
        # 2G → 2048 блоков по 1 МиБ
        blocks=$(( ${SWAP_SIZE%G} * 1024 ))
        run dd if=/dev/zero of="$SWAP_FILE" bs=1M count="$blocks" status=progress
    fi
    run chmod 600 "$SWAP_FILE"
    run mkswap "$SWAP_FILE"
fi

run swapon "$SWAP_FILE"

# 4. fstab — чтобы swap поднимался после перезагрузки.
if ! grep -qsE "^[[:space:]]*${SWAP_FILE}[[:space:]]" /etc/fstab; then
    info "добавляю $SWAP_FILE в /etc/fstab"
    run bash -c "printf '%s none swap sw 0 0\n' '$SWAP_FILE' >> /etc/fstab"
else
    info "запись в /etc/fstab уже есть"
fi

# 5. swappiness: swap — страховка от OOM, а не рабочий объём памяти.
SYSCTL_FILE=/etc/sysctl.d/99-hermes-swap.conf
if [[ ! -f "$SYSCTL_FILE" ]]; then
    info "настраиваю vm.swappiness=10"
    run bash -c "printf 'vm.swappiness=10\nvm.vfs_cache_pressure=50\n' > '$SYSCTL_FILE'"
    run sysctl --system >/dev/null
else
    info "$SYSCTL_FILE уже есть"
fi

info "итог:"
swapon --show
free -h
