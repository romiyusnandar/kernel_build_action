#!/usr/bin/env bash
set -euo pipefail

# Unified Android Kernel Build Script
# Usage: DEVICE=<codename> REPO=<url> BRANCH=<branch> bash scripts/build.sh

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=scripts/telegram.sh
source "${SCRIPT_DIR}/telegram.sh"

# Runtime inputs & defaults
DEVICE="${DEVICE:?DEVICE env var is required}"
REPO="${REPO:-}"
BRANCH="${BRANCH:-}"
STATUS="${STATUS:-STABLE}"
ENABLE_KSU="${ENABLE_KSU:-false}"
USE_CCACHE="${USE_CCACHE:-true}"
SIGN_ZIP="${SIGN_ZIP:-false}"

WORK_DIR="${WORK_DIR:-${RUNNER_TEMP:-/tmp}/kernel-work}"
TOOLCHAIN_DIR="${TOOLCHAIN_DIR:-${RUNNER_TEMP:-/tmp}/toolchain}"
OUTPUT_DIR="${OUTPUT_DIR:-${ROOT_DIR}/output}"
CCACHE_DIR="${CCACHE_DIR:-${HOME}/.ccache}"
BUILD_LOG="${OUTPUT_DIR}/build.log"

CONFIG_FILE="${ROOT_DIR}/devices/${DEVICE}.conf"
if [[ ! -f "${CONFIG_FILE}" ]]; then
    echo "[Error] Device config not found: ${CONFIG_FILE}" >&2
    exit 1
fi

# Load device configuration
# shellcheck source=/dev/null
source "${CONFIG_FILE}"

# Apply defaults from device config (allow workflow env override)
BUILD_TYPE="${BUILD_TYPE:-kbuild}"
ARCH="${ARCH:-arm64}"
REPO="${REPO:-${DEFAULT_REPO:-}}"
if [[ -z "${BRANCH}" ]]; then
    BRANCH="${DEFAULT_BRANCH:-main}"
fi
DEVICE_NAME="${DEVICE_NAME:-${DEVICE}}"
CODENAME="${CODENAME:-${DEVICE}}"
ZIP_PREFIX="${ZIP_PREFIX:-Kernel}"
KBUILD_BUILD_USER="${KBUILD_BUILD_USER:-kernel-builder}"
KBUILD_BUILD_HOST="${KBUILD_BUILD_HOST:-github-actions}"
PROCS="$(nproc --all)"
DATE="$(date +"%Y%m%d-%H%M")"
START_TIME="$(date +%s)"

export ARCH KBUILD_BUILD_USER KBUILD_BUILD_HOST LC_ALL=C

mkdir -p "${WORK_DIR}" "${OUTPUT_DIR}"

RUN_URL=""
if [[ -n "${GITHUB_SERVER_URL:-}" && -n "${GITHUB_REPOSITORY:-}" && -n "${GITHUB_RUN_ID:-}" ]]; then
    RUN_URL="${GITHUB_SERVER_URL}/${GITHUB_REPOSITORY}/actions/runs/${GITHUB_RUN_ID}"
fi

TG_STATUS_MSG_ID=""
COMPILE_START_TIME="${START_TIME}"
COMMIT_HASH=""
COMMIT_MSG=""
ACTUAL_BRANCH="${BRANCH}"
KBUILD_COMPILER_STRING="${KBUILD_COMPILER_STRING:-}"

format_duration() {
    local total_secs="$1"
    printf '%02d:%02d' $((total_secs / 60)) $((total_secs % 60))
}

# Error handler: edit Telegram status & upload error.log if build fails
on_error() {
    local exit_code=$?
    local end_time diff duration
    end_time="$(date +%s)"
    diff=$((end_time - COMPILE_START_TIME))
    duration="$(format_duration "${diff}")"

    echo "[Error] Build failed with exit code ${exit_code} after ${duration}."

    local msg
    msg="❌ <b>Build Failed (${duration})</b>
• <b>Device:</b> <code>$(tg_escape_html "${DEVICE_NAME} (${CODENAME})")</code>
• <b>Branch:</b> <code>$(tg_escape_html "${ACTUAL_BRANCH:-${BRANCH}}")</code>"

    if [[ -n "${COMMIT_HASH}" ]]; then
        msg="${msg}
• <b>Commit:</b> <code>$(tg_escape_html "${COMMIT_HASH}")</code>"
    fi

    if [[ -n "${KBUILD_COMPILER_STRING}" ]]; then
        msg="${msg}
• <b>Compiler:</b> <code>$(tg_escape_html "${KBUILD_COMPILER_STRING}")</code>"
    fi

    if [[ -n "${RUN_URL}" ]]; then
        msg="${msg}
• <b>Workflow:</b> <a href=\"${RUN_URL}\">View Logs</a>"
    fi

    tg_edit_msg "${TG_STATUS_MSG_ID}" "${msg}"

    if [[ -s "${BUILD_LOG}" ]]; then
        local err_log="${OUTPUT_DIR}/error.log"
        cp -f "${BUILD_LOG}" "${err_log}"
        tg_send_doc "${err_log}" "❌ <b>Error log</b> for <code>$(tg_escape_html "${DEVICE_NAME} (${CODENAME})")</code> (<code>${duration}</code>)" "${TG_STATUS_MSG_ID}"
    fi

    exit "${exit_code}"
}
trap on_error ERR

setup_ccache() {
    if [[ "${USE_CCACHE}" == "true" ]] && command -v ccache >/dev/null 2>&1; then
        export CCACHE_DIR
        export USE_CCACHE=1
        export CCACHE_COMPRESS=1
        export CCACHE_COMPRESSLEVEL=6
        mkdir -p "${CCACHE_DIR}"
        ccache -M 4G >/dev/null 2>&1 || true
        ccache -z >/dev/null 2>&1 || true
        echo "[ccache] Enabled (dir: ${CCACHE_DIR})"
    else
        echo "[ccache] Disabled"
    fi
}

setup_source_kbuild() {
    if [[ -z "${REPO}" ]]; then
        echo "[Error] REPO input is required for kbuild device '${DEVICE}'." >&2
        exit 1
    fi

    KERNEL_DIR="${WORK_DIR}/kernel"
    rm -rf "${KERNEL_DIR}"
    local clone_args=(clone --depth=1 --single-branch -b "${BRANCH}")
    if [[ "${GIT_SUBMODULES:-false}" == "true" ]]; then
        clone_args+=(--recurse-submodules --shallow-submodules)
    fi
    echo "[Source] Shallow cloning ${REPO} (branch: ${BRANCH})..."
    git "${clone_args[@]}" "${REPO}" "${KERNEL_DIR}"
    cd "${KERNEL_DIR}"

    COMMIT_HASH="$(git rev-parse --short HEAD)"
    COMMIT_MSG="$(git log -1 --pretty=%s)"
    ACTUAL_BRANCH="$(git rev-parse --abbrev-ref HEAD)"
}

setup_source_gki() {
    local manifest_repo="${REPO:-${MANIFEST_REPO:-}}"
    local manifest_branch="${BRANCH:-${MANIFEST_BRANCH:-main}}"

    if [[ -z "${manifest_repo}" ]]; then
        echo "[Error] Neither REPO nor MANIFEST_REPO is set for gki-manifest device '${DEVICE}'." >&2
        exit 1
    fi

    mkdir -p "${HOME}/bin"
    export PATH="${HOME}/bin:${PATH}"
    if ! command -v repo >/dev/null 2>&1; then
        curl -fSL --retry 3 https://storage.googleapis.com/git-repo-downloads/repo -o "${HOME}/bin/repo"
        chmod +x "${HOME}/bin/repo"
    fi

    KERNEL_DIR="${WORK_DIR}/gki"
    mkdir -p "${KERNEL_DIR}"
    cd "${KERNEL_DIR}"

    echo "[Source] Initializing repo manifest ${manifest_repo} (${manifest_branch})..."
    repo init --depth=1 -u "${manifest_repo}" -b "${manifest_branch}"
    repo sync -c -j"${PROCS}" --force-sync --no-clone-bundle --no-tags

    local git_dir="${KERNEL_DIR}/${KERNEL_SUBDIR:-.}"
    if [[ -d "${git_dir}/.git" ]]; then
        COMMIT_HASH="$(git -C "${git_dir}" rev-parse --short HEAD)"
        COMMIT_MSG="$(git -C "${git_dir}" log -1 --pretty=%s)"
        ACTUAL_BRANCH="${manifest_branch}"
    else
        COMMIT_HASH="unknown"
        COMMIT_MSG="GKI Manifest Sync"
        ACTUAL_BRANCH="${manifest_branch}"
    fi
}

detect_compiler() {
    if [[ "${TOOLCHAIN_TYPE:-none}" != "none" && -x "${TOOLCHAIN_DIR}/bin/clang" ]]; then
        export PATH="${TOOLCHAIN_DIR}/bin:${PATH}"
        KBUILD_COMPILER_STRING="$("${TOOLCHAIN_DIR}/bin/clang" --version | head -n 1)"
    else
        KBUILD_COMPILER_STRING="${COMPILER_NAME:-GKI Prebuilt Toolchain}"
    fi
    export KBUILD_COMPILER_STRING
    echo "[Compiler] ${KBUILD_COMPILER_STRING}"
}

send_start_notification() {
    COMPILE_START_TIME="$(date +%s)"

    local commit_line="<code>$(tg_escape_html "${COMMIT_HASH}")</code>"
    if [[ -n "${REPO}" && "${COMMIT_HASH}" != "unknown" ]]; then
        local clean_repo="${REPO%.git}"
        commit_line="<a href=\"${clean_repo}/commit/${COMMIT_HASH}\">${COMMIT_HASH}</a>"
    fi

    COMMIT_LINK_HTML="${commit_line}"

    local msg
    msg="🔨 <b>Kernel Build Started</b>
• <b>Device:</b> <code>$(tg_escape_html "${DEVICE_NAME} (${CODENAME})")</code>
• <b>Branch:</b> <code>$(tg_escape_html "${ACTUAL_BRANCH}")</code>
• <b>Commit:</b> ${commit_line} — <i>$(tg_escape_html "${COMMIT_MSG}")</i>
• <b>Compiler:</b> <code>$(tg_escape_html "${KBUILD_COMPILER_STRING}")</code>
• <b>Status:</b> <code>$(tg_escape_html "${STATUS}")</code>
• <b>KernelSU:</b> <code>${ENABLE_KSU}</code>"

    if [[ -n "${RUN_URL}" ]]; then
        msg="${msg}
• <b>Workflow:</b> <a href=\"${RUN_URL}\">Live Progress</a>"
    fi

    tg_send_msg "${msg}"
    TG_STATUS_MSG_ID="${TG_LAST_MSG_ID}"
}

apply_ksu_if_enabled() {
    if [[ "${ENABLE_KSU}" != "true" ]]; then
        return 0
    fi

    if [[ -x "./update_ksu.sh" ]]; then
        echo "[KernelSU] Running ./update_ksu.sh..."
        ./update_ksu.sh
    elif [[ -f "./update_ksu.sh" ]]; then
        echo "[KernelSU] Running bash ./update_ksu.sh..."
        bash ./update_ksu.sh
    else
        echo "[KernelSU] Warning: ENABLE_KSU=true but update_ksu.sh not found in $(pwd), skipping."
    fi
}

compile_kbuild() {
    cd "${KERNEL_DIR}"
    rm -rf out
    mkdir -p out

    apply_ksu_if_enabled

    local cc_cmd="clang"
    if [[ "${USE_CCACHE}" == "true" ]] && command -v ccache >/dev/null 2>&1; then
        cc_cmd="ccache clang"
    fi

    # Split DEFCONFIG and MAKE_FLAGS intentionally for multiple configs/flags
    # shellcheck disable=SC2206
    local defconfig_args=(${DEFCONFIG})
    # shellcheck disable=SC2206
    local extra_flags=(${MAKE_FLAGS:-LLVM=1})

    echo "[Build] Applying defconfig: ${defconfig_args[*]}"
    make O=out ARCH="${ARCH}" CC="${cc_cmd}" "${extra_flags[@]}" "${defconfig_args[@]}" 2>&1 | tee "${BUILD_LOG}"

    echo "[Build] Compiling kernel with -j${PROCS}..."
    make -j"${PROCS}" \
        O=out \
        ARCH="${ARCH}" \
        CC="${cc_cmd}" \
        "${extra_flags[@]}" 2>&1 | tee -a "${BUILD_LOG}"

    if [[ -f "out/include/config/kernel.release" ]]; then
        KERNEL_VERSION="$(cat out/include/config/kernel.release)"
    else
        KERNEL_VERSION="unknown"
    fi
}

compile_gki() {
    cd "${KERNEL_DIR}"
    rm -rf out

    apply_ksu_if_enabled

    echo "[Build] Running GKI build (BUILD_CONFIG=${GKI_BUILD_CONFIG})..."
    LTO="${GKI_LTO:-thin}" \
        BUILD_CONFIG="${GKI_BUILD_CONFIG}" \
        build/build.sh 2>&1 | tee "${BUILD_LOG}"

    KERNEL_VERSION="GKI"
}

package_anykernel() {
    cd "${KERNEL_DIR}"

    # Verify all expected boot images exist
    local img
    for img in "${BOOT_IMAGES[@]}"; do
        if [[ ! -f "${img%%:*}" ]]; then
            echo "[Error] Expected boot image missing: ${img%%:*}" >&2
            return 1
        fi
    done

    local ak_dir="${WORK_DIR}/AnyKernel3"
    rm -rf "${ak_dir}"
    local ak_args=(clone --depth=1 --single-branch)
    if [[ -n "${ANYKERNEL_BRANCH:-}" ]]; then
        ak_args+=(-b "${ANYKERNEL_BRANCH}")
    fi
    echo "[Package] Cloning AnyKernel3 (${ANYKERNEL_REPO}${ANYKERNEL_BRANCH:+ -b ${ANYKERNEL_BRANCH}})..."
    git "${ak_args[@]}" "${ANYKERNEL_REPO}" "${ak_dir}"

    if [[ -n "${ANYKERNEL_CLEAN_DIRS[*]:-}" ]]; then
        local clean_dir
        for clean_dir in "${ANYKERNEL_CLEAN_DIRS[@]}"; do
            rm -rf "${ak_dir:?}/${clean_dir}"
        done
    fi

    if [[ -n "${ANYKERNEL_SCRIPT:-}" ]]; then
        cp -f "${ROOT_DIR}/${ANYKERNEL_SCRIPT}" "${ak_dir}/anykernel.sh"
    fi

    for img in "${BOOT_IMAGES[@]}"; do
        if [[ "${img}" == *:* ]]; then
            cp -f "${img%%:*}" "${ak_dir}/${img#*:}"
        else
            cp -f "${img}" "${ak_dir}/"
        fi
    done

    if [[ -n "${OPTIONAL_BOOT_IMAGES[*]:-}" ]]; then
        local opt_img src_path dst_name
        for opt_img in "${OPTIONAL_BOOT_IMAGES[@]}"; do
            src_path="${opt_img%%:*}"
            dst_name="${opt_img#*:}"
            if [[ -f "${src_path}" ]]; then
                if [[ "${opt_img}" == *:* ]]; then
                    cp -f "${src_path}" "${ak_dir}/${dst_name}"
                else
                    cp -f "${src_path}" "${ak_dir}/"
                fi
            fi
        done
    fi

    local safe_branch="${ACTUAL_BRANCH//\//-}"
    local zip_name="${ZIP_PREFIX}-${CODENAME}-${safe_branch}-${DATE}.zip"
    local zip_path="${OUTPUT_DIR}/${zip_name}"

    echo "[Package] Creating ${zip_name}..."
    (
        cd "${ak_dir}"
        zip -r9 "${zip_path}" . -x ".git*" "README.md" "LICENSE" "*placeholder" >/dev/null
    )

    if [[ "${SIGN_ZIP}" == "true" ]]; then
        echo "[Package] Signing zip..."
        local signer_jar="${WORK_DIR}/zipsigner.jar"
        curl -fSL --retry 3 -o "${signer_jar}" \
            "https://gitlab.com/itsshashanksp/zipsigner/-/raw/master/bin/zipsigner-3.0-dexed.jar"
        local signed_path="${zip_path%.zip}-signed.zip"
        java -jar "${signer_jar}" "${zip_path}" "${signed_path}"
        rm -f "${zip_path}" "${signer_jar}"
        zip_path="${signed_path}"
    fi

    FINAL_ZIP="${zip_path}"
    echo "[Package] Output ready: ${FINAL_ZIP}"
}

send_success_notification() {
    local end_time diff duration md5 sha256 size_mb ccache_info=""
    end_time="$(date +%s)"
    diff=$((end_time - COMPILE_START_TIME))
    duration="$(format_duration "${diff}")"

    md5="$(md5sum "${FINAL_ZIP}" | awk '{print $1}')"
    sha256="$(sha256sum "${FINAL_ZIP}" | awk '{print $1}')"
    size_mb="$(du -h "${FINAL_ZIP}" | awk '{print $1}')"

    if [[ "${USE_CCACHE}" == "true" ]] && command -v ccache >/dev/null 2>&1; then
        echo "[ccache] Statistics:"
        ccache -s || true
        local hit_rate
        hit_rate="$(ccache -s 2>/dev/null | grep -iE 'Hits:|cache hit rate' | head -n 1 | xargs || true)"
        if [[ -n "${hit_rate}" ]]; then
            ccache_info="
• <b>ccache:</b> <code>$(tg_escape_html "${hit_rate}")</code>"
        fi
    fi

    # Edit initial "Build Started" message into "Finished Build"
    local status_msg
    status_msg="✅ <b>Finished Build in ${duration}</b>
• <b>Device:</b> <code>$(tg_escape_html "${DEVICE_NAME} (${CODENAME})")</code>
• <b>Kernel:</b> <code>$(tg_escape_html "${KERNEL_VERSION}")</code>
• <b>Branch:</b> <code>$(tg_escape_html "${ACTUAL_BRANCH}")</code>
• <b>Commit:</b> ${COMMIT_LINK_HTML:-<code>${COMMIT_HASH}</code>} — <i>$(tg_escape_html "${COMMIT_MSG}")</i>
• <b>Compiler:</b> <code>$(tg_escape_html "${KBUILD_COMPILER_STRING}")</code>
• <b>Status:</b> <code>$(tg_escape_html "${STATUS}")</code>
• <b>KernelSU:</b> <code>${ENABLE_KSU}</code>${ccache_info}"

    if [[ -n "${RUN_URL}" ]]; then
        status_msg="${status_msg}
• <b>Workflow:</b> <a href=\"${RUN_URL}\">View Run</a>"
    fi

    tg_edit_msg "${TG_STATUS_MSG_ID}" "${status_msg}"

    # Upload compiled kernel zip replying to the status message
    local caption
    caption="📦 <b>$(tg_escape_html "$(basename "${FINAL_ZIP}")")</b>
• <b>Device:</b> <code>$(tg_escape_html "${DEVICE_NAME} (${CODENAME})")</code>
• <b>Duration:</b> <code>${duration}</code> | <b>Size:</b> <code>${size_mb}</code>
• <b>MD5:</b> <code>${md5}</code>
• <b>SHA256:</b> <code>${sha256:0:16}...</code>"

    tg_send_doc "${FINAL_ZIP}" "${caption}" "${TG_STATUS_MSG_ID}"
}

main() {
    echo "========================================"
    echo "  Kernel Build Action — ${DEVICE_NAME} (${CODENAME})"
    echo "========================================"

    setup_ccache

    if [[ "${BUILD_TYPE}" == "gki-manifest" ]]; then
        setup_source_gki
    else
        setup_source_kbuild
    fi

    detect_compiler
    send_start_notification

    if [[ "${BUILD_TYPE}" == "gki-manifest" ]]; then
        compile_gki
    else
        compile_kbuild
    fi

    package_anykernel
    send_success_notification

    echo "[Done] Build completed successfully: ${FINAL_ZIP}"
}

main "$@"
