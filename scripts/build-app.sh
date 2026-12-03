#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
APP_NAME="Anything"
BUNDLE_ID="com.shenxian.Anything"
SIGN_IDENTITY_FILE="${PROJECT_ROOT}/.signing-identity"
SIGN_IDENTITY="${ANYTHING_SIGN_IDENTITY:-}"
if [[ -z "${SIGN_IDENTITY}" && -f "${SIGN_IDENTITY_FILE}" ]]; then
    SIGN_IDENTITY="$(grep -vE '^[[:space:]]*(#|$)' "${SIGN_IDENTITY_FILE}" | head -n 1 | xargs || true)"
fi
OUT_APP="${PROJECT_ROOT}/${APP_NAME}.app"
INSTALL_TO_APPLICATIONS=false

for arg in "$@"; do
    case "$arg" in
        --install)
            INSTALL_TO_APPLICATIONS=true
            ;;
        -h|--help)
            echo "用法: $0 [--install]"
            echo "  --install  构建完成后同步安装到 /Applications/${APP_NAME}.app 并刷新 LaunchServices"
            exit 0
            ;;
        *)
            echo "未知参数: $arg" >&2
            exit 1
            ;;
    esac
done

cd "${PROJECT_ROOT}"

echo "==> [1/6] 执行无 Spotlight 静态检查..."
"${SCRIPT_DIR}/check-no-spotlight.sh"

echo "==> [2/6] 生成 macOS 应用图标..."
swift "${PROJECT_ROOT}/Packaging/generate_icon.swift"

echo "==> [3/6] 构建 Release 二进制..."
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"
EXECUTABLE_PATH="${BIN_DIR}/${APP_NAME}"
if [[ ! -x "${EXECUTABLE_PATH}" ]]; then
    echo "错误：未找到构建产物 ${EXECUTABLE_PATH}" >&2
    exit 1
fi

echo "==> [4/6] 在临时暂存目录组装 ${APP_NAME}.app..."
STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "${STAGE_DIR}"' EXIT

STAGE_APP="${STAGE_DIR}/${APP_NAME}.app"
mkdir -p "${STAGE_APP}/Contents/MacOS" "${STAGE_APP}/Contents/Resources"

cp "${EXECUTABLE_PATH}" "${STAGE_APP}/Contents/MacOS/${APP_NAME}"
chmod +x "${STAGE_APP}/Contents/MacOS/${APP_NAME}"
cp "${PROJECT_ROOT}/Packaging/Info.plist" "${STAGE_APP}/Contents/Info.plist"
cp "${PROJECT_ROOT}/Packaging/Anything.icns" "${STAGE_APP}/Contents/Resources/Anything.icns"
printf 'APPL????' > "${STAGE_APP}/Contents/PkgInfo"

rm -rf "${OUT_APP}"
mv "${STAGE_APP}" "${OUT_APP}"

if [[ -n "${SIGN_IDENTITY}" ]]; then
    echo "==> [5/6] 执行固定本机证书签名（${SIGN_IDENTITY}）与 Designated Requirement 强校验..."
    CERT_LINE="$(security find-identity -v -p codesigning | grep -F "\"${SIGN_IDENTITY}\"" | head -n 1 || true)"
    if [[ -z "${CERT_LINE}" ]]; then
        echo "错误：未在钥匙串中找到固定签名证书 \"${SIGN_IDENTITY}\"，禁止回退 ad-hoc 签名。" >&2
        exit 1
    fi
    CERT_SHA1="$(echo "${CERT_LINE}" | awk '{print $2}')"
    if [[ ! "${CERT_SHA1}" =~ ^[0-9A-Fa-f]{40}$ ]]; then
        echo "错误：无法解析证书 \"${SIGN_IDENTITY}\" 的 SHA-1 指纹（输出：${CERT_LINE}）。" >&2
        exit 1
    fi

    DESIGNATED_REQ="=designated => identifier \"${BUNDLE_ID}\" and certificate leaf = H\"${CERT_SHA1}\""
    codesign --force --deep --sign "${SIGN_IDENTITY}" --requirements "${DESIGNATED_REQ}" "${OUT_APP}"
    plutil -lint "${OUT_APP}/Contents/Info.plist"
    codesign --verify --deep --strict "${OUT_APP}"

    SIGN_INFO="$(codesign -dv -r - "${OUT_APP}" 2>&1)"
    if ! echo "${SIGN_INFO}" | grep -q "designated => identifier \"${BUNDLE_ID}\" and certificate leaf = H\""; then
        echo "错误：Designated Requirement 校验未通过，未正确绑定 identifier + certificate leaf：" >&2
        echo "${SIGN_INFO}" >&2
        exit 1
    fi
    if echo "${SIGN_INFO}" | grep -q "cdhash"; then
        echo "错误：Designated Requirement 不得绑定 cdhash：" >&2
        echo "${SIGN_INFO}" >&2
        exit 1
    fi
else
    echo "==> [5/6] 未配置 ANYTHING_SIGN_IDENTITY 或 .signing-identity，执行 Ad-Hoc 签名..."
    echo "提示：如需在更新安装后保留本机授权身份，请通过 ANYTHING_SIGN_IDENTITY 或项目根目录 .signing-identity 指定固定代码签名证书。"
    codesign --force --deep --sign - "${OUT_APP}"
    plutil -lint "${OUT_APP}/Contents/Info.plist"
    codesign --verify --deep --strict "${OUT_APP}"
fi

echo "==> [6/6] 构建完成：${OUT_APP}"

if [[ "${INSTALL_TO_APPLICATIONS}" == "true" ]]; then
    TARGET_APP="/Applications/${APP_NAME}.app"
    echo "==> 安装到 ${TARGET_APP}..."
    rm -rf "${TARGET_APP}"
    ditto "${OUT_APP}" "${TARGET_APP}"
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "${TARGET_APP}"
    echo "==> 已完成安装并注册：${TARGET_APP}"
fi
