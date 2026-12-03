#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
SOURCES_DIR="${PROJECT_ROOT}/Sources"

if [[ ! -d "${SOURCES_DIR}" ]]; then
    echo "错误：未找到源码目录 ${SOURCES_DIR}" >&2
    exit 1
fi

PATTERN='\b(mdfind|NSMetadataQuery|CoreSpotlight|CSearchableIndex|MDItem|MDQuery)\b'

if command -v rg >/dev/null 2>&1; then
    if rg -n -e "${PATTERN}" "${SOURCES_DIR}"; then
        echo "错误：在 Sources/ 中检测到禁止使用的 Spotlight API 或 CLI 工具。" >&2
        exit 1
    fi
else
    if grep -rnE "${PATTERN}" "${SOURCES_DIR}"; then
        echo "错误：在 Sources/ 中检测到禁止使用的 Spotlight API 或 CLI 工具。" >&2
        exit 1
    fi
fi

echo "Spotlight-free check passed: 0 matches in Sources/"
