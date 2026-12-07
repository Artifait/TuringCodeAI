# TuringCodeAI

Самостоятельный Hermes-агент на своём сервере: модель, мессенджеры, документы,
календарь, бэкап и память. Всё разворачивается bash-скриптами на чистом
Ubuntu 24.04 — без ручной настройки по документации.

## Структура

- `deploy/` — скрипты развёртывания и подробная инструкция
  ([`deploy/README.md`](deploy/README.md)).

## Быстрый старт

```bash
git clone https://github.com/Artifait/TuringCodeAI.git
cd TuringCodeAI/deploy
sudo install -d -m 700 /etc/hermes-deploy
sudo cp config/hermes.env.example /etc/hermes-deploy/hermes.env
sudo chmod 600 /etc/hermes-deploy/hermes.env
$EDITOR /etc/hermes-deploy/hermes.env      # HERMES_USER, ключи, креды
sudo ./install.sh all
```

`./install.sh --help` — список шагов; `sudo ./install.sh verify` — проверка
фактического состояния.

## Что настраивается

- Hermes Agent с моделью через OpenAI-совместимый API;
- Telegram; запасной мессенджер — заготовка (`deploy/scripts/05b-extra-messenger.sh`);
- распознавание документов и сканов (OCR, русский + английский);
- почта через IMAP/SMTP и календарь через CalDAV;
- память (Hindsight в docker или файловая) с проверкой ресурсов;
- ежедневный git-бэкап конфигурации и артефактов.

## Лицензия

MIT, см. [LICENSE](LICENSE).
