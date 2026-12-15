#!/usr/bin/env bash
set -euo pipefail

# Setup Clang toolchain into TOOLCHAIN_DIR (reuses cached toolchain when present)
# Expected env vars (sourced from device config):
#   TOOLCHAIN_TYPE   : tarball | git | none
#   TOOLCHAIN_URL    : download URL or git repo URL
#   TOOLCHAIN_BRANCH : git branch (only for TOOLCHAIN_TYPE=git)
#   TOOLCHAIN_DIR    : target directory

TOOLCHAIN_TYPE="${TOOLCHAIN_TYPE:-none}"
TOOLCHAIN_DIR="${TOOLCHAIN_DIR:-${RUNNER_TEMP:-/tmp}/toolchain}"

if [[ "${TOOLCHAIN_TYPE}" == "none" ]]; then
    echo "[Toolchain] Managed by manifest/build system, skipping external toolchain setup."
    exit 0
fi

if [[ -x "${TOOLCHAIN_DIR}/bin/clang" ]]; then
    echo "[Toolchain] Cached toolchain found at ${TOOLCHAIN_DIR}"
    "${TOOLCHAIN_DIR}/bin/clang" --version | head -n 1
    exit 0
fi

echo "[Toolchain] Setting up toolchain (${TOOLCHAIN_TYPE}) into ${TOOLCHAIN_DIR}..."
rm -rf "${TOOLCHAIN_DIR}"
mkdir -p "${TOOLCHAIN_DIR}"

case "${TOOLCHAIN_TYPE}" in
    tarball)
        local_archive="${RUNNER_TEMP:-/tmp}/toolchain_archive.tar"
        curl -fSL --retry 3 --retry-delay 2 -o "${local_archive}" "${TOOLCHAIN_URL}"
        tar -xf "${local_archive}" -C "${TOOLCHAIN_DIR}"
        rm -f "${local_archive}"
        ;;
    git)
        git_args=(clone --depth=1 --single-branch)
        if [[ -n "${TOOLCHAIN_BRANCH:-}" ]]; then
            git_args+=(-b "${TOOLCHAIN_BRANCH}")
        fi
        git "${git_args[@]}" "${TOOLCHAIN_URL}" "${TOOLCHAIN_DIR}"
        ;;
    *)
        echo "[Toolchain] Error: Unsupported TOOLCHAIN_TYPE='${TOOLCHAIN_TYPE}'" >&2
        exit 1
        ;;
esac

if [[ ! -x "${TOOLCHAIN_DIR}/bin/clang" ]]; then
    echo "[Toolchain] Error: clang binary not found at ${TOOLCHAIN_DIR}/bin/clang" >&2
    exit 1
fi

echo "[Toolchain] Ready:"
"${TOOLCHAIN_DIR}/bin/clang" --version | head -n 1
