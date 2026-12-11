# hermes-deploy

Bash-скрипты, которые разворачивают Hermes Agent на чистом Ubuntu 24.04:
модель, мессенджеры, документы, календарь, бэкап и память. Проверено на
2 vCPU / 4 ГБ RAM / 20 ГБ диска.

Всё идемпотентно: повторный запуск ничего не ломает и не дублирует.
Каждый шаг можно запускать отдельно и предпросматривать через `--dry-run`.

## Быстрый старт

```bash
# 1. Скопировать каталог на сервер
scp -r deploy <user>@<server>:~/

# 2. Заполнить параметры и секреты
ssh <user>@<server>
sudo install -d -m 700 /etc/hermes-deploy
sudo cp ~/deploy/config/hermes.env.example /etc/hermes-deploy/hermes.env
sudo chmod 600 /etc/hermes-deploy/hermes.env
sudo nano /etc/hermes-deploy/hermes.env

# 3. Запустить всё (или отдельные шаги)
cd ~/deploy
sudo ./install.sh all

# Отдельные шаги и предпросмотр
sudo ./install.sh swap,hermes,model
sudo ./install.sh hindsight --dry-run
```

Логи: `/var/log/hermes-deploy/<шаг>.log`.

## Шаги

| Шаг | Что делает |
|-----|------------|
| `base` | пакеты, локаль ru_RU.UTF-8, часовой пояс, каталоги |
| `swap` | swap-файл (2 ГБ по умолчанию), можно отключить через `SWAP_ENABLED=0` |
| `hermes` | установка Hermes для `HERMES_USER`, PATH, linger |
| `model` | OpenAI-совместимый провайдер и модель, проверка живым запросом |
| `messengers` | Telegram (проверка `getMe`) |
| `extra-messenger` | VK (VKontakte): токен, плагин, allowlist, включение платформы |
| `hindsight` | Hindsight в docker на localhost, с проверкой памяти |
| `voice` | STT локальный faster-whisper (ru) + TTS Edge, по умолчанию выключен |
| `ocr` | tesseract + rus, poppler, утилита `ocr`, правила агенту |
| `email` | IMAP/SMTP-шлюз Hermes + проверка логина |
| `calendar` | CalDAV через khal/vdirsyncer + синхронизация каждые 15 мин |
| `git` | bare-репозиторий, рабочая копия, ежедневный бэкап в 03:30 |
| `memory` | каркас файловой памяти на `.md`-файлах |
| `verify` | таблица фактического состояния |
| `smoke` | дымовые тесты: модель, вызов инструментов, память, OCR, бэкап, gateway |

`all` запускает всё, кроме `voice` и `extra-messenger` (VK включается отдельно).

## Что нужно заполнить

Минимум для базовой работы: `ROUTERAI_API_KEY` (или свой OpenAI-совместимый
endpoint), `TELEGRAM_BOT_TOKEN`, `TELEGRAM_ALLOWED_USERS`.

Для VK (шаг `extra-messenger`): `VK_GROUP_TOKEN`, `VK_ALLOWED_USERS` и
`VK_ENABLED=1`.

Для почты: `EMAIL_*` (отдельный ящик + пароль приложения). Для календаря:
`CALDAV_*`. Без них шаги `email`/`calendar`/`messengers` аккуратно
пропускаются, остальное настраивается.

## Что именно делает каждый шаг

- **base** — `apt`-пакеты (git, jq, ripgrep, python3-venv, build-essential,
  fail2ban), генерация локали, timezone, каталоги `~/artifacts`,
  `/etc/hermes-deploy`.
- **swap** — необязательный шаг: `fallocate`, `mkswap`, `swapon`, запись в
  `/etc/fstab`, `vm.swappiness=10`. `SWAP_ENABLED=0` пропускает шаг,
  `SWAP_ACTION=off` выключает и удаляет уже созданный файл. Нужен как
  страховка от OOM на машинах с 4 ГБ RAM; при 8 ГБ и выше можно не включать.
- **hermes** — официальный установщик (GitHub, с фолбэком на сайт проекта)
  от имени `HERMES_USER`, `loginctl enable-linger`, инициализация
  `~/.hermes/config.yaml`.
- **model** — `model.provider=custom`, `model.base_url`, `model.key_env`,
  `model.default`. Ключ лежит только в `~/.hermes/.env`. В конце — реальный
  запрос к модели и проверка ответа.
- **voice** — системные `ffmpeg/portaudio/opus`,
  `hermes pm install --extra voice --extra edge-tts`, настройки
  `stt.*`/`tts.*`/`voice.*`. Самопроверка синтезирует русскую фразу Edge TTS
  и распознаёт её локальным whisper.
- **ocr** — `tesseract-ocr-rus`, `poppler-utils`, `/usr/local/bin/ocr`
  (PDF с текстовым слоем отдаёт текст, сканы рендерит и распознаёт),
  самопроверка на сгенерированной картинке.
- **email** — переменные в `.env`, `platforms.email.enabled=true`, проверка
  IMAP+SMTP логина, перезапуск gateway. `EMAIL_AUTHSERV_ID` обязателен:
  без него Hermes отбрасывает письма (защита от подделки `From:`).
- **calendar** — `khal` + `vdirsyncer`, пароль отдельным файлом 600,
  user-таймер синхронизации, инструкции агенту в `SOUL.md`.
- **git** — bare-репозиторий `/srv/git/hermes-backup.git`, рабочая копия
  `~/hermes-backup`, скрипт `~/bin/hermes-backup`, user-таймер 03:30.
  Бэкапятся `config.yaml`, `SOUL.md`, `skills/`, `memories/`, `cron/`,
  `~/memory`, `~/artifacts`; **не** бэкапятся `.env`, `auth.json`, сессии,
  кэши и `state.db`. Список ключей `.env` пишется без значений.
- **memory** — `~/memory` со схемой `INDEX.md`/`facts/`/`episodes/`/`archive/`
  и правила в `SOUL.md`.
- **hindsight** — проверяет свободную RAM и диск, и только потом поднимает
  контейнер: `127.0.0.1:8888` (API) и `:9999` (UI), встроенный Postgres,
  `mem_limit`, `restart: unless-stopped`, `stop_grace_period: 75s`, стабильный
  `HINDSIGHT_API_WORKER_ID`. При нехватке памяти **ничего не ставит**, печатает
  расчёт и варианты, завершается с кодом 0. Требует ≥ 9 ГБ свободного диска
  (образ 6.8 ГБ) и до 10 минут на первый старт — скачиваются модели эмбеддингов
  и реранкера. Затем `hermes plugins install hindsight --yes-deps`,
  `memory.provider=hindsight`, `HINDSIGHT_API_URL` в `.env`.

## Запасной мессенджер (VK)

Шаг `extra-messenger` подключает сообщество ВКонтакте вторым каналом (после
Telegram). Адаптера VK нет в базовой поставке Hermes, поэтому файлы плагина
лежат в `deploy/plugins/vk-platform/`, и шаг сам доставляет их в дерево Hermes
(`plugins/platforms/vk/`), пишет `VK_GROUP_TOKEN`/`VK_ALLOWED_USERS` в `.env`,
включает платформу и перезапускает gateway. Включение — `VK_ENABLED=1` в
`hermes.env` плюс `sudo ./install.sh extra-messenger`. По умолчанию
(`VK_ENABLED=0`) шаг ничего не меняет.

Токен сообщества берётся в VK: группа → Управление → Работа с API → создать
ключ, scope «Сообщения сообщества». Платформа шлёт только обычный текст
(разметка срезается), бот отвечает в личке сообщества.

## Память и голос

| Что | RAM |
|---|---|
| Hindsight full (API 2 ГБ + Postgres 0.5 ГБ) | ~2.5 ГБ |
| Локальный whisper `small` в пике | ~1.2 ГБ |
| Hermes + ОС | ~0.5 ГБ |

На машине с 4 ГБ это ~4.2 ГБ — swap и риск OOM. Поэтому `voice` по умолчанию
`VOICE_ENABLED=0`, а `all` его не запускает. Включение — осознанно:
`VOICE_ENABLED=1` плюс либо RAM ≥ 6 ГБ, либо STT через внешний API.

Проверка шага `hindsight` без установки:

```bash
sudo ./install.sh hindsight --dry-run

MEM_AVAILABLE_MB=1800 ALLOW_NONROOT=1 HERMES_USER=$USER \
  DRY_RUN=1 bash scripts/13-hindsight.sh
```

## Требования

- root (или пользователь с passwordless sudo);
- исходящий HTTPS к провайдеру модели, `api.telegram.org`,
  `raw.githubusercontent.com`, `huggingface.co`, `pypi.org`;
- ~5 ГБ свободного диска (Hermes + whisper small + образы).

## Проверка

```bash
sudo ./install.sh verify          # состояние: что установлено и запущено
sudo ./install.sh smoke           # живые тесты: модель, инструменты, память, OCR, бэкап
SMOKE_QUICK=1 sudo ./install.sh smoke   # без обращений к платной модели
```

`verify` ничего не меняет и не тратит токены. `smoke` делает два запроса к
модели (ответ + вызов терминала), проверяет API Hindsight, гоняет OCR на
сгенерированной картинке и запускает бэкап. Оба скрипта возвращают код ≠ 0,
если что-то сломано.

Развёртывание — это десятки SSH-сессий подряд: запускай шаги из одной сессии
(`tmux`/`screen` на сервере), а не отдельными подключениями. Если SSH внезапно
перестал пускать после серии запусков (`Connection timed out during banner
exchange`), это почти наверняка fail2ban; разблокировать можно из консоли
провайдера:

```bash
fail2ban-client set sshd unbanip <твой-IP>
```

Скрипт `base` пишет мягкий `/etc/fail2ban/jail.local` (`maxretry=8`,
`bantime=600`), а свой адрес можно внести в whitelist через
`DEPLOY_SSH_IGNORE_IP` в конфиге.

Если verify показывает, что платформа настроена, но не работает, есть
идемпотентный ремонт:

```bash
sudo ./install.sh repair
```

Он проверяет и при необходимости чинит: доступность Bot API (`/etc/hosts` +
короткий connect timeout при блокировке части адресов Telegram), python-extra
платформы, резолв хостов IMAP/SMTP и опечатки в домене, а также переводит
ручной gateway в user-сервис. Что именно изменено — печатает списком, ничего
не делает в `--dry-run`.

Показывает ОС, swap, версию Hermes, провайдера/модель, gateway, наличие ключей,
ffmpeg, STT/TTS, OCR, Hindsight, git-бэкап и таймеры. Код возврата ≠ 0, если
что-то обязательное не настроено.

## Ограничения

- Если хостинг может останавливать ВМ без предупреждения, для долгоживущих
  процессов нужен внешний мониторинг и автоподъём.
- `EMAIL_AUTHSERV_ID` зависит от почтового провайдера — значение берётся из
  исходника реального письма (верхний заголовок `Authentication-Results`).
- Календарь через CalDAV покрывает Яндекс/Google/Nextcloud; для Google
  Workspace с OAuth есть отдельный скилл `google-workspace`, он настраивается
  интерактивно.
