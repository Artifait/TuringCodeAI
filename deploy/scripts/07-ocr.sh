#!/usr/bin/env bash
# Шаг 7: OCR для картинок и PDF-сканов (русский язык).
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$ROOT/lib/common.sh"

require_root
step_begin "OCR: картинки и PDF"

# tesseract-ocr-rus — модель русского; poppler-utils — pdftotext/pdftoppm.
apt_install tesseract-ocr tesseract-ocr-rus tesseract-ocr-eng \
    poppler-utils imagemagick fonts-dejavu-core

# Проверка языковых данных.
if ! tesseract --list-langs 2>/dev/null | grep -qx 'rus'; then
    die "tesseract не видит язык rus (пакет tesseract-ocr-rus не встал)"
fi

# Утилита ocr — чтобы агент и люди вызывали одну команду.
run install -m 755 "$ROOT/bin/ocr" /usr/local/bin/ocr

# Самопроверка: картинка с русским текстом → OCR → сверка.
if [[ "$DRY_RUN" != "1" ]]; then
    TMP="$(mktemp -d /tmp/hermes-ocr.XXXXXX)"
    # Только кириллица: латиница в русской модели tesseract путается с похожими буквами.
    convert -size 900x220 xc:white -font DejaVu-Sans -pointsize 56 \
        -fill black -annotate +40+130 'Проверка распознавания 123' "$TMP/test.png" 2>>"$LOG_FILE" || true
    if [[ -f "$TMP/test.png" ]]; then
        OUT="$(ocr "$TMP/test.png" | tr '\n' ' ')"
        info "распознано: «$OUT»"
        grep -q '123' <<<"$OUT" || warn "OCR прочитал неточно, проверь вручную"
    else
        warn "не удалось создать тестовую картинку, самопроверка пропущена"
    fi
    rm -rf "$TMP"
fi

# Инструкция агенту: когда применять OCR.
soul_block "<!-- hermes-deploy:ocr:begin -->" "<!-- hermes-deploy:ocr:end -->" "$HERMES_HOME/SOUL.md" "$(cat <<'EOF'
## Документы и OCR

- PDF и картинки читай через `read_file` — Hermes сам извлекает текстовый слой.
- Если в PDF мало текста (скан), используй `ocr <файл>` (tesseract, rus+eng), а для 1–3 страниц — `pdftoppm -jpeg -r 150 -f N -l N file.pdf /tmp/page` и `vision_analyze`.
- Присланные в Telegram фото и PDF уже доступны как файлы — не проси пользователя присылать текст.
EOF
)"

info "OCR готов: tesseract $(tesseract --version 2>&1 | head -n1 | awk '{print $2}'), языки: $(tesseract --list-langs 2>/dev/null | tail -n +2 | tr '\n' ' ')"
