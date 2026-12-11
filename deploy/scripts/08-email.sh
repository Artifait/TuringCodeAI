#!/usr/bin/env bash
# Шаг 8: почта — Hermes отвечает на письма через IMAP/SMTP.
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$ROOT/lib/common.sh"

require_root
load_deploy_env
step_begin "почта (IMAP/SMTP)"

if [[ -z "${EMAIL_ADDRESS:-}" ]]; then
    warn "EMAIL_ADDRESS не задан — шаг пропущен."
    cat >&2 <<'EOF'
  Нужны переменные в /etc/hermes-deploy/hermes.env:
    EMAIL_ADDRESS=hermes@example.ru      # отдельный ящик, не личный
    EMAIL_PASSWORD=...                   # пароль приложения (Яндекс/Gmail/…)
    EMAIL_IMAP_HOST=imap.example.ru
    EMAIL_SMTP_HOST=smtp.example.ru
    EMAIL_ALLOWED_USERS=you@example.ru   # кому разрешено писать боту
    EMAIL_AUTHSERV_ID=mx.yandex.ru       # токен до ';' в заголовке Authentication-Results
EOF
    exit 0
fi

: "${EMAIL_AUTHSERV_ID:=}"
: "${EMAIL_ALLOWED_USERS:=}"

[[ -n "$EMAIL_ALLOWED_USERS" ]] || die "EMAIL_ALLOWED_USERS пуст: без allowlist бот не будет отвечать никому"
if [[ -z "$EMAIL_AUTHSERV_ID" && "${EMAIL_REQUIRE_AUTH:-1}" == "1" ]]; then
    die "EMAIL_AUTHSERV_ID не задан. Открой письмо в ящике → «показать оригинал» и скопируй токен до первой ';' в верхнем Authentication-Results (например mx.yandex.ru). Либо EMAIL_REQUIRE_AUTH=0 (менее безопасно)."
fi

# Хосты копируют руками и ошибаются в домене — проверяем резолв и правим опечатки.
email_host_sanity "$EMAIL_ADDRESS" EMAIL_IMAP_HOST EMAIL_SMTP_HOST

env_ensure EMAIL_ADDRESS "$EMAIL_ADDRESS"
env_ensure EMAIL_PASSWORD "$EMAIL_PASSWORD"
env_ensure EMAIL_IMAP_HOST "$EMAIL_IMAP_HOST"
env_ensure EMAIL_SMTP_HOST "$EMAIL_SMTP_HOST"
[[ -n "${EMAIL_IMAP_PORT:-}"  ]] && env_ensure EMAIL_IMAP_PORT "$EMAIL_IMAP_PORT"
[[ -n "${EMAIL_SMTP_PORT:-}"  ]] && env_ensure EMAIL_SMTP_PORT "$EMAIL_SMTP_PORT"
env_ensure EMAIL_ALLOWED_USERS "$EMAIL_ALLOWED_USERS"
if [[ -n "$EMAIL_AUTHSERV_ID" ]]; then
    env_ensure EMAIL_AUTHSERV_ID "$EMAIL_AUTHSERV_ID"
else
    env_ensure EMAIL_TRUST_FROM_HEADER "true"
fi

cfg_set platforms.email.enabled true
[[ "${EMAIL_REQUIRE_AUTH:-1}" == "1" ]] || cfg_set platforms.email.require_authenticated_sender false

# Проверка логина до перезапуска gateway.
if [[ "$DRY_RUN" != "1" ]]; then
    info "проверяю IMAP/SMTP логин"
    if ! EMAIL_ADDRESS="$EMAIL_ADDRESS" EMAIL_PASSWORD="$EMAIL_PASSWORD" \
         EMAIL_IMAP_HOST="$EMAIL_IMAP_HOST" EMAIL_IMAP_PORT="${EMAIL_IMAP_PORT:-993}" \
         EMAIL_SMTP_HOST="$EMAIL_SMTP_HOST" EMAIL_SMTP_PORT="${EMAIL_SMTP_PORT:-587}" \
         python3 - >>"$LOG_FILE" 2>&1 <<'PY'
import imaplib, os, smtplib, ssl
addr = os.environ["EMAIL_ADDRESS"]; pw = os.environ["EMAIL_PASSWORD"]
imap = imaplib.IMAP4_SSL(os.environ["EMAIL_IMAP_HOST"], int(os.environ["EMAIL_IMAP_PORT"]))
imap.login(addr, pw); imap.logout()
ctx = ssl.create_default_context()
smtp = smtplib.SMTP(os.environ["EMAIL_SMTP_HOST"], int(os.environ["EMAIL_SMTP_PORT"]), timeout=20)
smtp.starttls(context=ctx); smtp.login(addr, pw); smtp.quit()
print("imap+smtp ok")
PY
    then
        # Оставлять включённую, но нерабочую платформу нельзя: gateway будет
        # переподключаться каждую минуту и засорять журнал.
        cfg_set platforms.email.enabled false
        die "логин в почту не прошёл — платформа email выключена. Проверь пароль приложения и что IMAP включён (детали в $LOG_FILE)"
    fi
    info "IMAP и SMTP отвечают, логин успешен"
fi

gateway_ensure
info "почта настроена: $EMAIL_ADDRESS"
