#!/usr/bin/env bash
# ==============================================================================
# 墨页（InkBridge）iPad 真机一键编译、安装与启动脚本
#
# 功能：
#   1. 通过 xcrun devicectl list devices 自动检测物理 iPad
#      （支持通过环境变量 INKBRIDGE_IPAD_UDID / INKBRIDGE_IPAD_NAME 指定首选设备，否则自动选首个可用物理 iPad）
#   2. 调用 xcodebuild 编译 ios-app/OwlLuna.xcodeproj（优先 Scheme InkBridge，兼容 OwlLuna）
#   3. 精确定位产出的 .app 包并使用 xcrun devicectl device install app 安装至真机
#   4. 可选通过 --launch 自动在 iPad 上启动「墨页」
#   5. 遇到未连接、锁屏、未开启开发者模式、签名/信任证书异常时输出分步中文排查指引
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
PROJECT_PATH="${ROOT_DIR}/ios-app/OwlLuna.xcodeproj"

PREFERRED_UDID="${INKBRIDGE_IPAD_UDID:-}"
PREFERRED_NAME="${INKBRIDGE_IPAD_NAME:-}"

TARGET_UDID=""
TARGET_SCHEME="InkBridge"
SCHEME_EXPLICIT=0
CONFIGURATION="Debug"
DERIVED_DATA="${ROOT_DIR}/.build/ipad-derived-data"
DO_LAUNCH=0
BUILD_ONLY=0
CHECK_DEVICE_ONLY=0
ALLOW_GENERIC_BUILD=0

print_usage() {
  cat <<'EOF'
墨页（InkBridge）iPad 真机部署脚本

用法：
  ./tools/deploy_to_ipad.sh [选项]

选项：
  --udid <UDID>            手动指定目标 iPad 的 UDID（默认读取 INKBRIDGE_IPAD_UDID 或自动选首个可用物理 iPad）
  --scheme <Scheme>        指定 Xcode Scheme（默认 InkBridge；若工程中尚未建该 Scheme 则自动回退 OwlLuna）
  --configuration <Cfg>    编译配置：Debug（默认）或 Release
  --derived-data <Dir>     自定义 DerivedData 目录（默认 .build/ipad-derived-data）
  --launch                 安装成功后立即在 iPad 上启动应用
  --build-only             仅编译真机安装包，不执行设备安装
  --generic-build          无真机连接时配合 --build-only 使用 generic/platform=iOS 校验编译
  --check-device           仅检测已连接的 iPad 状态并输出诊断信息
  -h, --help               显示本帮助信息

示例：
  ./tools/deploy_to_ipad.sh --check-device
  ./tools/deploy_to_ipad.sh --launch
  ./tools/deploy_to_ipad.sh --udid <YOUR_IPAD_UDID> --configuration Release --launch
EOF
}

log_info() {
  printf '[墨页部署] %s\n' "$1"
}

log_warn() {
  printf '[墨页部署][警告] %s\n' "$1" >&2
}

log_err() {
  printf '[墨页部署][错误] %s\n' "$1" >&2
}

print_connection_guide() {
  cat >&2 <<'EOF'

==================== iPad 连接排查指引 ====================
请按以下步骤逐项检查后重试：
  1. 物理连接：使用支持数据传输的 USB-C 数据线将 iPad 直接接入 Mac（避免仅充电线或供电不足的扩展坞）。
  2. 解锁与信任：点亮并解锁 iPad 屏幕；若弹出「要信任此电脑吗？」，点击「信任」并输入锁屏密码。
  3. 开发者模式：在 iPad 打开「设置 → 隐私与安全性 → 开发者模式」，确认已开启（开启需重启设备）。
  4. 无线调试（可选）：若曾通过 Xcode 配对，可将 Mac 与 iPad 接入同一 Wi-Fi 后重新打开 Xcode → Window → Devices and Simulators 唤醒通道。
  5. 再次检查：运行 `xcrun devicectl list devices` 确认目标 iPad 状态变为 connected / available。
===========================================================
EOF
}

print_signing_and_trust_guide() {
  cat >&2 <<'EOF'

==================== 签名与证书排查指引 ====================
如果编译或安装遇到签名/证书错误，请按顺序排查：
  1. 检查 Xcode 账号：打开 Xcode → Settings → Accounts，确认 Apple ID 已登录并在 ios-app/Config/Signing.local.xcconfig 中填好你的 DEVELOPMENT_TEAM。
  2. 信任开发者证书（个人免费账号必需）：
     在 iPad 打开「设置 → 通用 → VPN 与设备管理」，点击你的开发者账号并选择「信任」。
  3. 检查免费账号 3 个 App 上限：个人免费 Apple ID 同时只能激活 3 个侧载应用，请先卸载 iPad 上不再使用的旧测试 App。
  4. 检查 Bundle ID 冲突：若提示 Bundle ID 已被占用，请在 Xcode 中将 `com.inkbridge.ipad` 改为个人唯一前缀。
  5. 确认 iPad 保持解锁：安装期间请勿熄屏锁屏；若提示 DDI 挂载失败，请先打开一次 Xcode 等待开发者磁盘镜像加载完成。
============================================================
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --udid|--device)
      TARGET_UDID="${2:-}"
      shift 2
      ;;
    --scheme)
      TARGET_SCHEME="${2:-}"
      SCHEME_EXPLICIT=1
      shift 2
      ;;
    --configuration)
      CONFIGURATION="${2:-}"
      shift 2
      ;;
    --derived-data)
      DERIVED_DATA="${2:-}"
      shift 2
      ;;
    --launch)
      DO_LAUNCH=1
      shift
      ;;
    --build-only)
      BUILD_ONLY=1
      shift
      ;;
    --generic-build)
      ALLOW_GENERIC_BUILD=1
      shift
      ;;
    --check-device)
      CHECK_DEVICE_ONLY=1
      shift
      ;;
    -h|--help)
      print_usage
      exit 0
      ;;
    *)
      log_err "未知参数：${1}"
      print_usage
      exit 2
      ;;
  esac
done

# 1. 检查基础命令环境
for cmd in xcrun xcodebuild python3; do
  if ! command -v "${cmd}" >/dev/null 2>&1; then
    log_err "缺少必需命令：${cmd}。请先安装 Xcode 及 Command Line Tools（xcode-select --install）。"
    exit 1
  fi
done

# 2. 通过 xcrun devicectl list devices 探测物理 iPad
detect_ipad() {
  local tmp_json
  tmp_json="$(mktemp "${TMPDIR:-/tmp}/inkbridge_devices.XXXXXX.json")"
  trap 'rm -f "${tmp_json:-}"' RETURN

  if ! xcrun devicectl list devices --timeout 5 --json-output "${tmp_json}" >/dev/null 2>&1; then
    if ! xcrun devicectl list devices --json-output "${tmp_json}" >/dev/null 2>&1; then
      log_err "执行 xcrun devicectl list devices 失败，请检查 Xcode 命令行工具配置（xcode-select -p）。"
      return 1
    fi
  fi

  python3 - "${tmp_json}" "${PREFERRED_UDID}" "${PREFERRED_NAME}" "${TARGET_UDID}" <<'PY'
import json
import sys

json_path, pref_udid, pref_name, explicit_udid = sys.argv[1:5]
with open(json_path, "r", encoding="utf-8") as f:
    data = json.load(f)

devices = data.get("result", {}).get("devices", [])
records = []
for dev in devices:
    hw = dev.get("hardwareProperties") or dev.get("properties", {}).get("hardware") or {}
    dp = dev.get("deviceProperties") or {}
    cp = dev.get("connectionProperties") or {}
    props = dev.get("properties") or {}
    conn = props.get("connection") or {}
    state_props = props.get("state") or {}
    capabilities = {
        c.get("featureIdentifier", "")
        for c in (dev.get("capabilities") or [])
        if isinstance(c, dict)
    }

    name = (dp.get("name") or state_props.get("name") or "").strip()
    udid = (hw.get("udid") or "").strip()
    core_id = (dev.get("identifier") or "").strip()
    device_type = (hw.get("deviceType") or "").strip()
    marketing = (hw.get("marketingName") or hw.get("productType") or "").strip()
    reality = (hw.get("reality") or "").strip()
    conn_state = (conn.get("state") or cp.get("tunnelState") or "unknown").strip().lower()
    pairing = (conn.get("pairingState") or cp.get("pairingState") or "unknown").strip().lower()
    transport = (conn.get("transportType") or cp.get("transportType") or "").strip().lower()
    can_connect = "com.apple.coredevice.feature.connectdevice" in capabilities
    dev_mode = dp.get("developerModeStatus")
    if not dev_mode:
        dms = state_props.get("developerModeStatus")
        if isinstance(dms, dict) and "enabled" in dms:
            dev_mode = "enabled"
        elif isinstance(dms, str):
            dev_mode = dms
        else:
            dev_mode = "unknown"
    os_ver = dp.get("osVersionNumber") or (props.get("software", {}).get("osVersionNumber", {}) or {}).get("stringValue") or ""

    is_connected = conn_state in {"connected", "available"}
    # CoreDevice 在同局域网已配对设备上常报告 tunnelState=disconnected + transportType=localNetwork（CLI 显示 available (paired)），
    # 实际编译/安装时会自动拉起无线调试通道，因此不应误判为离线。
    is_paired_reachable = (
        pairing == "paired"
        and conn_state != "unavailable"
        and (transport in {"localnetwork", "wired"} or can_connect)
    )
    is_available = is_connected or is_paired_reachable

    transport_label = "局域网 Wi-Fi" if transport == "localnetwork" else ("有线 USB" if transport == "wired" else transport)
    if is_connected:
        display_state = f"{conn_state}（{transport_label}）" if transport_label else conn_state
    elif is_paired_reachable:
        display_state = f"available (paired, {transport_label})" if transport_label else "available (paired)"
    else:
        display_state = conn_state

    records.append({
        "name": name,
        "udid": udid,
        "core_id": core_id,
        "device_type": device_type,
        "marketing": marketing,
        "reality": reality,
        "state": display_state,
        "tunnel_state": conn_state,
        "transport": transport,
        "pairing": pairing,
        "dev_mode": str(dev_mode),
        "os_ver": str(os_ver),
        "is_connected": is_connected,
        "is_available": is_available,
    })

def is_physical_ipad(r):
    return r["reality"].lower() == "physical" and (
        r["device_type"].lower() == "ipad" or "ipad" in r["marketing"].lower()
    )

def pick_best_available_ipad(recs):
    # 优先选当前已建立隧道的物理 iPad，其次选局域网已配对可唤醒的物理 iPad
    for r in recs:
        if is_physical_ipad(r) and r["is_connected"]:
            return r
    for r in recs:
        if is_physical_ipad(r) and r["is_available"]:
            return r
    return None

selected = None
reason = ""

if explicit_udid:
    for r in records:
        if r["udid"].lower() == explicit_udid.lower() or r["core_id"].lower() == explicit_udid.lower() or r["name"] == explicit_udid:
            selected = r
            reason = "manual"
            break
else:
    # 优先级 1：若设置了 INKBRIDGE_IPAD_UDID，匹配指定 UDID
    if pref_udid:
        for r in records:
            if r["udid"].lower() == pref_udid.lower():
                selected = r
                reason = "preferred-udid"
                break
    # 优先级 2：若设置了 INKBRIDGE_IPAD_NAME，匹配设备名
    if selected is None and pref_name:
        for r in records:
            if pref_name in r["name"]:
                selected = r
                reason = "preferred-name"
                break
    # 如果首选设备不可用，检查是否存在其他可用的物理 iPad
    if selected is not None and not selected["is_available"]:
        alt = pick_best_available_ipad(records)
        if alt is not None:
            selected = alt
            reason = "fallback-available-ipad"
    # 优先级 3：首个可用物理 iPad
    if selected is None:
        alt = pick_best_available_ipad(records)
        if alt is not None:
            selected = alt
            reason = "first-available-ipad"
    # 若全部离线，至少找出首个已配对物理 iPad 用于状态报告
    if selected is None:
        for r in records:
            if is_physical_ipad(r):
                selected = r
                reason = "paired-offline-ipad"
                break

out = {
    "selected": selected,
    "reason": reason,
    "all_ipads": [r for r in records if is_physical_ipad(r)],
    "total_devices": len(records),
}
print(json.dumps(out, ensure_ascii=False))
PY
}

DEVICE_JSON="$(detect_ipad)"
eval "$(python3 - "${DEVICE_JSON}" <<'PY'
import json, shlex, sys
d = json.loads(sys.argv[1])
sel = d.get("selected") or {}
vals = {
    "DETECTED_UDID": sel.get("udid", ""),
    "DETECTED_CORE_ID": sel.get("core_id", ""),
    "DETECTED_NAME": sel.get("name", ""),
    "DETECTED_MODEL": sel.get("marketing", ""),
    "DETECTED_OS": sel.get("os_ver", ""),
    "DETECTED_STATE": sel.get("state", "none"),
    "DETECTED_DEV_MODE": sel.get("dev_mode", "unknown"),
    "DETECTED_AVAILABLE": "1" if sel.get("is_available") else "0",
    "DETECTED_REASON": d.get("reason", ""),
    "IPAD_COUNT": str(len(d.get("all_ipads", []))),
}
for k, v in vals.items():
    print(f"{k}={shlex.quote(v)}")
PY
)"

if [[ -n "${DETECTED_UDID}" ]]; then
  log_info "检测到 iPad：${DETECTED_NAME:-未命名} | 型号：${DETECTED_MODEL:-iPad} | 系统：iPadOS ${DETECTED_OS:-?} | UDID：${DETECTED_UDID} | 连接状态：${DETECTED_STATE} | 开发者模式：${DETECTED_DEV_MODE}"
else
  log_warn "当前系统未检测到任何已配对或已连接的物理 iPad（devicectl 共发现 ${IPAD_COUNT} 台 iPad）。"
fi

if [[ "${CHECK_DEVICE_ONLY}" -eq 1 ]]; then
  if [[ "${DETECTED_AVAILABLE}" -eq 1 ]]; then
    if [[ "${DETECTED_DEV_MODE}" != "enabled" ]]; then
      log_warn "设备已连接，但开发者模式当前状态为：${DETECTED_DEV_MODE}。请前往「设置 → 隐私与安全性 → 开发者模式」开启。"
      exit 1
    fi
    log_info "设备就绪，可执行真机编译与安装。"
    exit 0
  else
    log_warn "目标 iPad 当前不可用（状态：${DETECTED_STATE}）。"
    print_connection_guide
    exit 1
  fi
fi

# 3. 校验 Xcode 工程存在并自动解析 Scheme
if [[ ! -d "${PROJECT_PATH}" ]]; then
  log_err "未找到 Xcode 工程：${PROJECT_PATH}"
  log_err "请确认已在 InkBridge 根目录完成 ios-app 底座搭建。"
  exit 1
fi

AVAILABLE_SCHEMES="$(xcodebuild -list -project "${PROJECT_PATH}" 2>/dev/null | awk '/Schemes:/{flag=1;next}/^$/{flag=0}flag' | sed 's/^[[:space:]]*//')"
if [[ -n "${AVAILABLE_SCHEMES}" ]]; then
  if ! printf '%s\n' "${AVAILABLE_SCHEMES}" | grep -Fxq "${TARGET_SCHEME}"; then
    if [[ "${SCHEME_EXPLICIT}" -eq 0 ]] && printf '%s\n' "${AVAILABLE_SCHEMES}" | grep -Fxq "OwlLuna"; then
      log_warn "工程中暂未找到 Scheme「InkBridge」，自动回退使用现有 Scheme「OwlLuna」（可通过 --scheme 显式指定）。"
      TARGET_SCHEME="OwlLuna"
    else
      log_err "工程中不存在 Scheme「${TARGET_SCHEME}」。当前可用 Schemes："
      printf '%s\n' "${AVAILABLE_SCHEMES}" | sed 's/^/  - /' >&2
      exit 1
    fi
  fi
fi

# 4. 判断目标设备状态与构建目的地
BUILD_DEST=""
BUILD_EXTRA_ARGS=()
if [[ "${DETECTED_AVAILABLE}" -eq 1 ]]; then
  TARGET_UDID="${DETECTED_UDID}"
  BUILD_DEST="id=${TARGET_UDID}"
  BUILD_EXTRA_ARGS=(-allowProvisioningUpdates)
  if [[ "${DETECTED_DEV_MODE}" != "enabled" && "${DETECTED_DEV_MODE}" != "unknown" ]]; then
    log_warn "检测到 iPad 开发者模式未开启（${DETECTED_DEV_MODE}），安装后可能无法运行。"
  fi
elif [[ "${BUILD_ONLY}" -eq 1 && "${ALLOW_GENERIC_BUILD}" -eq 1 ]]; then
  log_warn "未检测到在线 iPad，使用 --generic-build 切换为 generic/platform=iOS 仅校验编译。"
  BUILD_DEST="generic/platform=iOS"
  BUILD_EXTRA_ARGS=(CODE_SIGNING_ALLOWED=NO)
else
  if [[ -n "${DETECTED_UDID}" ]]; then
    log_err "目标 iPad「${DETECTED_NAME}」（UDID: ${DETECTED_UDID}）当前离线（状态：${DETECTED_STATE}），无法直接安装。"
  else
    log_err "未找到可用的物理 iPad 设备。"
  fi
  print_connection_guide
  log_info "提示：如只想在无真机情况下验证项目编译，可运行：./tools/deploy_to_ipad.sh --build-only --generic-build"
  exit 1
fi

# 5. 执行 xcodebuild 编译
AUTHORING_DIR="${ROOT_DIR}/experiments/HTMLAgent"
if command -v npm >/dev/null && [[ -d "${AUTHORING_DIR}/node_modules/esbuild" ]]; then
  log_info "准备墨页内置课件编辑器"
  (cd "${AUTHORING_DIR}" && npm run build:embedded)
elif [[ ! -s "${AUTHORING_DIR}/native/Packed/editor.html" || ! -s "${AUTHORING_DIR}/native/Packed/THIRD_PARTY.txt" ]]; then
  log_err "缺少内置编辑器资源，请先在 experiments/HTMLAgent 运行 npm ci 和 npm run build:embedded"
  exit 1
else
  log_info "使用项目内已打包的课件编辑器"
fi
mkdir -p "${DERIVED_DATA}"
BUILD_LOG="$(mktemp "${TMPDIR:-/tmp}/inkbridge_xcodebuild.XXXXXX.log")"
INSTALL_LOG=""
trap 'rm -f "${BUILD_LOG:-}" "${INSTALL_LOG:-}"' EXIT

log_info "开始编译工程：ios-app/OwlLuna.xcodeproj（Scheme: ${TARGET_SCHEME} | 配置: ${CONFIGURATION} | 目标: ${BUILD_DEST}）"

set +e
xcodebuild \
  -project "${PROJECT_PATH}" \
  -scheme "${TARGET_SCHEME}" \
  -destination "${BUILD_DEST}" \
  -configuration "${CONFIGURATION}" \
  -derivedDataPath "${DERIVED_DATA}" \
  ${BUILD_EXTRA_ARGS[@]+"${BUILD_EXTRA_ARGS[@]}"} \
  build 2>&1 | tee "${BUILD_LOG}"
BUILD_RC="${PIPESTATUS[0]}"
set -e

if [[ "${BUILD_RC}" -ne 0 ]]; then
  log_err "xcodebuild 编译失败（退出码：${BUILD_RC}）。"
  if grep -Eqi "provisioning|signing|code sign|No profiles|development team|certificate|App ID" "${BUILD_LOG}"; then
    print_signing_and_trust_guide
  elif grep -Eqi "device is locked|Unable to find a destination|ineligible|unavailable" "${BUILD_LOG}"; then
    print_connection_guide
  fi
  exit "${BUILD_RC}"
fi

log_info "编译成功，正在定位产出的 .app 安装包..."

# 6. 定位产出的 iOS 真机 .app 包（显式带 -destination 防止在 macOS 上误落回 maccatalyst 目录）
APP_PATH=""
PRODUCTS_DIR="${DERIVED_DATA}/Build/Products/${CONFIGURATION}-iphoneos"
BUILD_SETTINGS="$(xcodebuild -project "${PROJECT_PATH}" -scheme "${TARGET_SCHEME}" -destination "${BUILD_DEST}" -configuration "${CONFIGURATION}" -derivedDataPath "${DERIVED_DATA}" -showBuildSettings 2>/dev/null || true)"
WRAPPER_NAME="$(printf '%s\n' "${BUILD_SETTINGS}" | awk -F' = ' '/^[[:space:]]*WRAPPER_NAME =/{print $2; exit}' | tr -d '\r')"
TARGET_BUILD_DIR="$(printf '%s\n' "${BUILD_SETTINGS}" | awk -F' = ' '/^[[:space:]]*TARGET_BUILD_DIR =/{print $2; exit}' | tr -d '\r')"

if [[ -n "${WRAPPER_NAME}" && -d "${PRODUCTS_DIR}/${WRAPPER_NAME}" && -f "${PRODUCTS_DIR}/${WRAPPER_NAME}/Info.plist" ]]; then
  APP_PATH="${PRODUCTS_DIR}/${WRAPPER_NAME}"
elif [[ -n "${TARGET_BUILD_DIR}" && "${TARGET_BUILD_DIR}" == *"-iphoneos"* && -n "${WRAPPER_NAME}" && -d "${TARGET_BUILD_DIR}/${WRAPPER_NAME}" && -f "${TARGET_BUILD_DIR}/${WRAPPER_NAME}/Info.plist" ]]; then
  APP_PATH="${TARGET_BUILD_DIR}/${WRAPPER_NAME}"
else
  APP_PATH="$(find "${PRODUCTS_DIR}" -maxdepth 1 -name "*.app" -type d 2>/dev/null | head -n 1 || true)"
fi

if [[ -z "${APP_PATH}" || ! -d "${APP_PATH}" || ! -f "${APP_PATH}/Info.plist" ]]; then
  log_err "编译完成但未能定位到 iOS 真机 .app 产物目录（已检查 ${PRODUCTS_DIR}）。"
  exit 1
fi

BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${APP_PATH}/Info.plist" 2>/dev/null | tail -n 1 | tr -d '\r' || true)"
if [[ -z "${BUNDLE_ID}" ]]; then
  BUNDLE_ID="com.inkbridge.ipad"
fi
log_info "定位成功：${APP_PATH}（Bundle ID: ${BUNDLE_ID}）"

if [[ "${BUILD_ONLY}" -eq 1 ]]; then
  log_info "已按 --build-only 参数完成编译，跳过真机安装。"
  exit 0
fi

# 7. 通过 xcrun devicectl 安装到真机 iPad
INSTALL_LOG="$(mktemp "${TMPDIR:-/tmp}/inkbridge_install.XXXXXX.log")"

log_info "正在安装到 iPad「${DETECTED_NAME}」（UDID: ${TARGET_UDID}）..."
set +e
xcrun devicectl device install app --device "${TARGET_UDID}" "${APP_PATH}" 2>&1 | tee "${INSTALL_LOG}"
INSTALL_RC="${PIPESTATUS[0]}"
set -e

if [[ "${INSTALL_RC}" -ne 0 ]]; then
  log_err "真机安装失败（退出码：${INSTALL_RC}）。"
  if grep -Eqi "locked|passcode|unavailable|disconnect|timed out|DDI" "${INSTALL_LOG}"; then
    print_connection_guide
  fi
  print_signing_and_trust_guide
  exit "${INSTALL_RC}"
fi

log_info "安装成功！「墨页」已部署至 iPad「${DETECTED_NAME}」。"

# 8. 可选启动应用
if [[ "${DO_LAUNCH}" -eq 1 ]]; then
  log_info "正在尝试在 iPad 上启动应用（${BUNDLE_ID}）..."
  set +e
  LAUNCH_OUT="$(xcrun devicectl device process launch -e '{"MTL_HUD_ENABLED":"0","MTL_HUD_LOG_ENABLED":"0"}' --device "${TARGET_UDID}" "${BUNDLE_ID}" 2>&1)"
  LAUNCH_RC=$?
  set -e
  if [[ "${LAUNCH_RC}" -ne 0 ]]; then
    printf '%s\n' "${LAUNCH_OUT}" >&2
    log_warn "应用已安装成功，但自动启动未通过（常见原因：首次安装需在 iPad 手动信任开发者证书，或屏幕处于锁屏状态）。"
    print_signing_and_trust_guide
    exit "${LAUNCH_RC}"
  fi
  log_info "应用启动指令已下发完成！"
else
  log_info "提示：下次添加 --launch 可在安装后自动启动应用。"
fi
