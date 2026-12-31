#!/usr/bin/env bash
set -euo pipefail

# Lumo CodexDeck macOS 官方签名 & 公证构建脚本
# 自动检测本机钥匙串中的 Developer ID Application 证书，并按苹果规范由内而外签名：
#   1. 先以 Hardened Runtime + 时间戳签名内置 helper (`Contents/Helpers/codex-auth`)
#   2. 再以 Hardened Runtime + 时间戳签名主 `.app`（禁止粗暴 `--deep`）
#   3. 若配置了公证凭证（`NOTARY_PROFILE` 或 `APPLE_ID` + `APPLE_APP_SPECIFIC_PASSWORD` + `APPLE_TEAM_ID`），
#      自动提交 Apple Notary Service 公证、staple 装订票据至 `.app` 与 `.dmg`，并打包供自动更新使用的 `.zip`
#
# 用法：
#   bash scripts/sign-and-package-macos.sh --local-only                 # 仅构建、正式签名并热更新本机 /Applications/Codex 账号切换.app
#   bash scripts/sign-and-package-macos.sh --arch all --out /tmp/out    # 构建 arm64 + x64 双架构正式签名 .zip 与 .dmg
#   NOTARY_PROFILE="lumo-notary" bash scripts/sign-and-package-macos.sh --arch all --out /tmp/out

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' assets/Info.plist)"
OUT_ROOT="${ROOT_DIR}/build/signed-release"
ARCH_MODE="all"
LOCAL_ONLY=0
SIGN_IDENTITY="${MACOS_SIGN_IDENTITY:-}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --local-only) LOCAL_ONLY=1; shift ;;
    --arch) ARCH_MODE="$2"; shift 2 ;;
    --out) OUT_ROOT="$2"; shift 2 ;;
    --identity) SIGN_IDENTITY="$2"; shift 2 ;;
    --notary-profile) NOTARY_PROFILE="$2"; shift 2 ;;
    --version) VERSION="$2"; shift 2 ;;
    *) echo "未知参数: $1" >&2; exit 1 ;;
  esac
done

if [[ -z "$SIGN_IDENTITY" ]]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application:/ { print $2; exit }')"
fi
if [[ -z "$SIGN_IDENTITY" ]]; then
  echo "错误：未在本机钥匙串找到有效的 Developer ID Application 证书。请使用 --identity 或 MACOS_SIGN_IDENTITY 指定。" >&2
  exit 1
fi

echo "==> 版本: v${VERSION}"
echo "==> 签名证书: ${SIGN_IDENTITY}"

SDK="$(xcrun --show-sdk-path)"

can_notarize() {
  if [[ -n "$NOTARY_PROFILE" ]]; then
    return 0
  fi
  if [[ -n "${APPLE_ID:-}" && -n "${APPLE_APP_SPECIFIC_PASSWORD:-}" && -n "${APPLE_TEAM_ID:-}" ]]; then
    return 0
  fi
  return 1
}

notarize_file() {
  local FILE_PATH="$1"
  echo "  -> 提交 Apple 公证: $(basename "$FILE_PATH")"
  local OUT
  if [[ -n "$NOTARY_PROFILE" ]]; then
    OUT="$(xcrun notarytool submit "$FILE_PATH" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1)"
  else
    OUT="$(xcrun notarytool submit "$FILE_PATH" \
      --apple-id "$APPLE_ID" \
      --password "$APPLE_APP_SPECIFIC_PASSWORD" \
      --team-id "$APPLE_TEAM_ID" \
      --wait 2>&1)"
  fi
  echo "$OUT"
  if ! grep -q "status: Accepted" <<< "$OUT"; then
    local SUB_ID
    SUB_ID="$(awk '/id:/ { print $2; exit }' <<< "$OUT")"
    echo "错误：Apple 公证未通过（$(basename "$FILE_PATH")），拉取详细日志..." >&2
    if [[ -n "$SUB_ID" && -n "$NOTARY_PROFILE" ]]; then
      xcrun notarytool log "$SUB_ID" --keychain-profile "$NOTARY_PROFILE" >&2 || true
    fi
    exit 1
  fi
}

sign_app_bundle() {
  local APP_DIR="$1"
  xattr -cr "$APP_DIR"

  # 1. 先签名内置可执行助手（Hardened Runtime + 权威时间戳）
  if [[ -f "${APP_DIR}/Contents/Helpers/codex-auth" ]]; then
    codesign --force --options runtime --timestamp \
      --sign "$SIGN_IDENTITY" \
      "${APP_DIR}/Contents/Helpers/codex-auth"
  fi

  # 2. 再签名主应用包（Hardened Runtime + 权威时间戳）
  codesign --force --options runtime --timestamp \
    --sign "$SIGN_IDENTITY" \
    "$APP_DIR"

  # 3. 严格校验签名完整性
  codesign --verify --deep --strict --verbose=2 "$APP_DIR"
}

if [[ "$LOCAL_ONLY" -eq 1 ]]; then
  APP_BUNDLE="/Applications/Codex 账号切换.app"
  if [[ ! -d "$APP_BUNDLE" ]]; then
    APP_BUNDLE="/Applications/Lumo CodexDeck.app"
  fi
  echo "==> 本机编译与正式签名部署目标: ${APP_BUNDLE}"

  TMP_BIN="$(mktemp /tmp/CodexSwitch-signed.XXXXXX)"
  xcrun swiftc -O -swift-version 5 -sdk "$SDK" -target "arm64-apple-macosx13.0" Sources/*.swift \
    -framework AppKit -framework SwiftUI -framework Combine -framework UserNotifications -framework CryptoKit -framework Carbon \
    -o "$TMP_BIN"

  # 仅重启本菜单栏应用，绝不打断用户正在运行的 Codex 桌面端或托管 WS 服务
  pkill -x CodexSwitch 2>/dev/null || true
  sleep 1

  mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Helpers" "${APP_BUNDLE}/Contents/Resources"
  cp "$TMP_BIN" "${APP_BUNDLE}/Contents/MacOS/CodexSwitch"
  chmod 755 "${APP_BUNDLE}/Contents/MacOS/CodexSwitch"
  rm -f "$TMP_BIN"

  cp assets/Info.plist "${APP_BUNDLE}/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "${APP_BUNDLE}/Contents/Info.plist"
  cp assets/Assets.car "${APP_BUNDLE}/Contents/Resources/" 2>/dev/null || true
  cp assets/AppIcon.icns "${APP_BUNDLE}/Contents/Resources/" 2>/dev/null || true
  cp assets/redesign/MenuBarIcon*.png "${APP_BUNDLE}/Contents/Resources/" 2>/dev/null || true

  if [[ ! -x "${APP_BUNDLE}/Contents/Helpers/codex-auth" ]]; then
    TMP_NPM="$(mktemp -d)"
    (cd "$TMP_NPM" && npm pack --silent "@loongphy/codex-auth-darwin-arm64@0.4.1" && tar -xzf *.tgz)
    cp "${TMP_NPM}/package/bin/codex-auth" "${APP_BUNDLE}/Contents/Helpers/codex-auth"
    chmod 755 "${APP_BUNDLE}/Contents/Helpers/codex-auth"
    cp "${TMP_NPM}/package/LICENSE" "${APP_BUNDLE}/Contents/Resources/codex-auth-LICENSE"
    rm -rf "$TMP_NPM"
  fi

  sign_app_bundle "$APP_BUNDLE"
  # 刷新 LaunchServices 与 Finder/Dock 图标缓存，确保 macOS 立即加载新 Assets.car 液态玻璃图标
  touch "$APP_BUNDLE"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP_BUNDLE" >/dev/null 2>&1 || true
  codesign -dv --verbose=2 "$APP_BUNDLE" 2>&1 | grep -E "Authority|TeamIdentifier|Timestamp|flags=|Identifier" || true
  open "$APP_BUNDLE"
  sleep 2
  pgrep -fl CodexSwitch || true
  echo "LOCAL_DEVELOPER_ID_SIGN_OK"
  exit 0
fi

mkdir -p "$OUT_ROOT"

build_arch() {
  local ARCH="$1"
  local TARGET="$2"
  local NPM_PKG="$3"
  # 始终在本地 APFS /tmp 中暂存签名，规避 iCloud Documents 的 fpfs 扩展属性导致 codesign detritus 报错
  local WORK_DIR
  WORK_DIR="$(mktemp -d "/tmp/lumo-codexdeck-${ARCH}.XXXXXX")"
  local APP_DIR="${WORK_DIR}/Lumo CodexDeck.app"

  echo "==> 开始构建并签名 macOS (${ARCH}) ..."
  mkdir -p "${APP_DIR}/Contents/MacOS" "${APP_DIR}/Contents/Helpers" "${APP_DIR}/Contents/Resources"

  local TMP_NPM
  TMP_NPM="$(mktemp -d)"
  (cd "$TMP_NPM" && npm pack --silent "${NPM_PKG}@0.4.1" && tar -xzf *.tgz)
  cp "${TMP_NPM}/package/bin/codex-auth" "${APP_DIR}/Contents/Helpers/codex-auth"
  chmod 755 "${APP_DIR}/Contents/Helpers/codex-auth"
  cp "${TMP_NPM}/package/LICENSE" "${APP_DIR}/Contents/Resources/codex-auth-LICENSE"
  rm -rf "$TMP_NPM"

  cp assets/Info.plist "${APP_DIR}/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "${APP_DIR}/Contents/Info.plist"
  cp assets/Assets.car "${APP_DIR}/Contents/Resources/" 2>/dev/null || true
  cp assets/AppIcon.icns "${APP_DIR}/Contents/Resources/" 2>/dev/null || true
  cp assets/redesign/MenuBarIcon*.png "${APP_DIR}/Contents/Resources/" 2>/dev/null || true

  xcrun swiftc -O -swift-version 5 -sdk "$SDK" -target "$TARGET" Sources/*.swift \
    -framework AppKit -framework SwiftUI -framework Combine -framework UserNotifications -framework CryptoKit -framework Carbon \
    -o "${APP_DIR}/Contents/MacOS/CodexSwitch"

  sign_app_bundle "$APP_DIR"

  echo "  [${ARCH}] 架构与签名摘要:"
  file "${APP_DIR}/Contents/MacOS/CodexSwitch"
  file "${APP_DIR}/Contents/Helpers/codex-auth"
  codesign -dv --verbose=2 "$APP_DIR" 2>&1 | grep -E "Authority|TeamIdentifier|Timestamp|flags=" || true

  local DMG_STAGE
  DMG_STAGE="$(mktemp -d)"
  cp -R "$APP_DIR" "${DMG_STAGE}/"
  ln -s /Applications "${DMG_STAGE}/Applications"

  local DMG_PATH="${OUT_ROOT}/Lumo-CodexDeck-macOS-${ARCH}.dmg"
  rm -f "$DMG_PATH"
  hdiutil create -volname "Lumo CodexDeck" -srcfolder "$DMG_STAGE" -ov -format UDZO "$DMG_PATH"
  rm -rf "$DMG_STAGE"

  # 对 DMG 本身也加上 Developer ID 签名与时间戳
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG_PATH"
  codesign --verify --verbose=2 "$DMG_PATH"

  if can_notarize; then
    # 公证 .dmg 会自动递归公证镜像内全部 Mach-O（.app 与 codex-auth），一次过审即可双双装订离线票据
    notarize_file "$DMG_PATH"
    xcrun stapler staple "$DMG_PATH"
    xcrun stapler validate "$DMG_PATH"
    xcrun stapler staple "$APP_DIR"
    xcrun stapler validate "$APP_DIR"
  fi

  local ZIP_PATH="${OUT_ROOT}/Lumo-CodexDeck-${VERSION}-macOS-${ARCH}.zip"
  rm -f "$ZIP_PATH"
  ditto -c -k --keepParent "$APP_DIR" "$ZIP_PATH"

  rm -rf "$WORK_DIR"
}

case "$ARCH_MODE" in
  arm64)
    build_arch "arm64" "arm64-apple-macosx13.0" "@loongphy/codex-auth-darwin-arm64"
    ;;
  x64)
    build_arch "x64" "x86_64-apple-macosx13.0" "@loongphy/codex-auth-darwin-x64"
    ;;
  all)
    build_arch "arm64" "arm64-apple-macosx13.0" "@loongphy/codex-auth-darwin-arm64"
    build_arch "x64" "x86_64-apple-macosx13.0" "@loongphy/codex-auth-darwin-x64"
    ;;
  *)
    echo "无效架构参数: $ARCH_MODE (仅支持 arm64 / x64 / all)" >&2
    exit 1
    ;;
esac

echo "==> 签名产物汇总:"
ls -lh "$OUT_ROOT"
if can_notarize; then
  echo "ALL_SIGNED_AND_NOTARIZED_OK"
else
  echo "ALL_SIGNED_OK (提示：未提供 Apple 公证凭证，如需免 Gatekeeper 弹窗公证请配置 NOTARY_PROFILE)"
fi
