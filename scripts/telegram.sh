#!/usr/bin/env bash
# Telegram Bot helper functions (HTML parse mode)

TG_TOKEN="${TG_TOKEN:-${token:-}}"
TG_CHAT_ID="${TG_CHAT_ID:-${chat_id:-}}"
SEND_TELEGRAM="${SEND_TELEGRAM:-true}"
TG_API_BASE="https://api.telegram.org/bot${TG_TOKEN}"
TG_LAST_MSG_ID=""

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

tg_extract_msg_id() {
    local json="$1"
    if command -v python3 >/dev/null 2>&1; then
        python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("result",{}).get("message_id",""))' <<< "${json}" 2>/dev/null || true
    else
        printf '%s' "${json}" | sed -n 's/.*"message_id":\([0-9]*\).*/\1/p' | head -n 1
    fi
}

tg_send_msg() {
    local text="$1"
    TG_LAST_MSG_ID=""

    if ! tg_enabled; then
        echo "[Telegram] Skipped sending message (disabled or credentials not set)."
        return 0
    fi

    local response
    if response="$(curl -fsSL --retry 3 --retry-delay 2 \
        -X POST "${TG_API_BASE}/sendMessage" \
        -d "chat_id=${TG_CHAT_ID}" \
        -d "parse_mode=HTML" \
        -d "disable_web_page_preview=true" \
        --data-urlencode "text=${text}")"; then
        TG_LAST_MSG_ID="$(tg_extract_msg_id "${response}")"
    else
        echo "[Telegram] Warning: failed to send message."
    fi
}

tg_edit_msg() {
    local msg_id="$1"
    local text="$2"

    if ! tg_enabled; then
        echo "[Telegram] Skipped editing message (disabled or credentials not set)."
        return 0
    fi

    if [[ -z "${msg_id}" ]]; then
        tg_send_msg "${text}"
        return 0
    fi

    if ! curl -fsSL --retry 3 --retry-delay 2 \
        -X POST "${TG_API_BASE}/editMessageText" \
        -d "chat_id=${TG_CHAT_ID}" \
        -d "message_id=${msg_id}" \
        -d "parse_mode=HTML" \
        -d "disable_web_page_preview=true" \
        --data-urlencode "text=${text}" >/dev/null; then
        echo "[Telegram] Warning: failed to edit message ${msg_id}, sending new message instead."
        tg_send_msg "${text}"
    fi
}

tg_send_doc() {
    local file_path="$1"
    local caption="${2:-}"
    local reply_to="${3:-}"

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

⚠️ <b>File too large (${size_mb} MB &gt; 50 MB)</b> for Telegram Bot API. Please download it from <b>GitHub Actions Artifacts</b>."
        return 0
    fi

    local curl_args=(
        -fsSL --retry 3 --retry-delay 2
        -X POST "${TG_API_BASE}/sendDocument"
        -F "chat_id=${TG_CHAT_ID}"
        -F "parse_mode=HTML"
        -F "disable_web_page_preview=true"
        -F "caption=${caption}"
        -F "document=@${file_path}"
    )
    if [[ -n "${reply_to}" ]]; then
        curl_args+=(-F "reply_to_message_id=${reply_to}")
    fi

    curl "${curl_args[@]}" >/dev/null || {
        echo "[Telegram] Warning: failed to upload document: ${file_path}"
        return 0
    }
}
