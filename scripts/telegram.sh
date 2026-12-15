#!/usr/bin/env bash
# Telegram Bot helper functions (HTML parse mode)

TG_TOKEN="${TG_TOKEN:-${token:-}}"
TG_CHAT_ID="${TG_CHAT_ID:-${chat_id:-}}"
SEND_TELEGRAM="${SEND_TELEGRAM:-true}"
TG_API_BASE="https://api.telegram.org/bot${TG_TOKEN}"

tg_enabled() {
    [[ "${SEND_TELEGRAM}" == "true" && -n "${TG_TOKEN}" && -n "${TG_CHAT_ID}" ]]
}

tg_escape_html() {
    local text="$1"
    text="${text//&/&amp;}"
    text="${text//</&lt;}"
    text="${text//>/&gt;}"
    printf '%s' "$text"
}

tg_send_msg() {
    local text="$1"
    if ! tg_enabled; then
        echo "[Telegram] Skipped sending message (disabled or credentials not set)."
        return 0
    fi

    curl -fsSL --retry 3 --retry-delay 2 \
        -X POST "${TG_API_BASE}/sendMessage" \
        -d "chat_id=${TG_CHAT_ID}" \
        -d "parse_mode=HTML" \
        -d "disable_web_page_preview=true" \
        --data-urlencode "text=${text}" >/dev/null || {
        echo "[Telegram] Warning: failed to send message."
        return 0
    }
}

tg_send_doc() {
    local file_path="$1"
    local caption="${2:-}"

    if ! tg_enabled; then
        echo "[Telegram] Skipped uploading document (disabled or credentials not set)."
        return 0
    fi

    if [[ ! -f "${file_path}" ]]; then
        echo "[Telegram] Warning: file not found: ${file_path}"
        return 0
    fi

    # Telegram Bot API standard limit is 50 MB
    local file_size
    file_size=$(stat -c%s "${file_path}")
    local max_bytes=$((50 * 1024 * 1024))

    if (( file_size > max_bytes )); then
        local size_mb=$((file_size / 1024 / 1024))
        tg_send_msg "${caption}

⚠️ <b>File terlalu besar (${size_mb} MB &gt; 50 MB)</b> untuk dikirim via Bot Telegram. Silakan unduh dari <b>GitHub Actions Artifacts</b>."
        return 0
    fi

    curl -fsSL --retry 3 --retry-delay 2 \
        -X POST "${TG_API_BASE}/sendDocument" \
        -F "chat_id=${TG_CHAT_ID}" \
        -F "parse_mode=HTML" \
        -F "disable_web_page_preview=true" \
        -F "caption=${caption}" \
        -F "document=@${file_path}" >/dev/null || {
        echo "[Telegram] Warning: failed to upload document: ${file_path}"
        return 0
    }
}
