#!/usr/bin/env bash
# Единая точка входа. Запускать от root:
#   sudo ./install.sh all
#   sudo ./install.sh base,swap,hermes
#   sudo ./install.sh voice --dry-run
set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# --help должен работать даже там, где нет служебного пользователя.
case " $* " in *" -h "*|*" --help "*) HELP=1 ;; esac
# shellcheck source=lib/common.sh
source "$ROOT/lib/common.sh"

usage() {
    cat <<'EOF'
Использование: sudo ./install.sh <шаги> [--dry-run] [--force] [--env FILE]

Шаги (через запятую или пробел, порядок соблюдается):
  base              базовые пакеты, локаль, часовой пояс
  swap              swap-файл (необязательно, по умолчанию 2 ГБ)
  hermes            установка Hermes Agent для $HERMES_USER
  model             провайдер модели (OpenAI-совместимый) + проверка запросом
  messengers        Telegram
  extra-messenger   запасной мессенджер — VK (VKontakte)
  hindsight         Hindsight в docker, с проверкой памяти
  voice             STT локально + TTS Edge (по умолчанию ВЫКЛ)
  ocr               OCR картинок и PDF, tesseract + русский
  email             почтовый шлюз Hermes, IMAP/SMTP
  calendar          календарь CalDAV через khal/vdirsyncer
  git               git-репозиторий и ежедневный бэкап
  memory            каркас файловой памяти на .md-файлах
  verify            проверка всего установленного
  smoke             дымовые тесты: модель, инструменты, память, OCR, бэкап
  repair            идемпотентный ремонт: сеть Telegram, extra, почта, gateway-сервис
  all               base,swap,hermes,model,messengers,hindsight,ocr,email,calendar,git,memory,verify

Голос (voice) в all НЕ входит: на 3.8 ГБ RAM локальный whisper несовместим
с Hindsight. Включить: VOICE_ENABLED=1 в hermes.env или шагом `voice`.

Секреты и параметры: /etc/hermes-deploy/hermes.env (chmod 600).
Пример: см. config/hermes.env.example
EOF
}

STEPS=()
while (($#)); do
    case "$1" in
        --dry-run) DRY_RUN=1 ;;
        --force)   FORCE=1 ;;
        --env)     shift; DEPLOY_ENV_FILE="${1:?--env требует путь}" ;;
        -h|--help) usage; exit 0 ;;
        -*) die "неизвестный флаг: $1" ;;
        *) STEPS+=("$1") ;;
    esac
    shift
done

[[ ${#STEPS[@]} -gt 0 ]] || { usage; exit 2; }

# Разворачиваем "a,b" и "all"
EXPANDED=()
for s in "${STEPS[@]}"; do
    IFS=',' read -r -a parts <<<"$s"
    for p in "${parts[@]}"; do
        [[ -n "$p" ]] || continue
        if [[ "$p" == "all" ]]; then
            EXPANDED+=(base swap hermes model messengers hindsight ocr email calendar git memory verify)
        else
            EXPANDED+=("$p")
        fi
    done
done

declare -A SCRIPT=(
    [base]=01-base.sh
    [swap]=02-swap.sh
    [hermes]=03-hermes.sh
    [model]=04-model.sh
    [messengers]=05-messengers.sh
    [extra-messenger]=05b-extra-messenger.sh
    [voice]=06-voice.sh
    [ocr]=07-ocr.sh
    [email]=08-email.sh
    [calendar]=09-calendar.sh
    [git]=10-git-backup.sh
    [memory]=11-memory.sh
    [verify]=12-verify.sh
    [hindsight]=13-hindsight.sh
    [smoke]=14-smoke.sh
    [repair]=15-repair.sh
)

export DRY_RUN FORCE DEPLOY_ENV_FILE ROOT

for step in "${EXPANDED[@]}"; do
    script="${SCRIPT[$step]:-}"
    [[ -n "$script" ]] || die "неизвестный шаг: $step (см. --help)"
    file="$ROOT/scripts/$script"
    [[ -f "$file" ]] || die "нет файла шага: $file"
    info ">>> запуск шага '$step' ($script)"
    if [[ "$DRY_RUN" != "1" ]]; then
        LOG_FILE="$LOG_DIR/$(basename "$script" .sh).log"
        export LOG_FILE
    fi
    bash "$file"
    info "<<< шаг '$step' завершён"
done

info "готово"
