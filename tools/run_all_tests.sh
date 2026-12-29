#!/usr/bin/env bash
# ==============================================================================
# 墨页（InkBridge）一键全量回归测试脚本
#
# 顺序执行：
#   1. 工具链与本地 Studio 服务自动化测试（tools/test_toolchain.py）
#   2. Shell 脚本语法检查及 Studio 存储与图形编辑测试
#   3. 真实课件 HTML 桥接 + 离线 KaTeX / function-plot 渲染测试（tools/test_html_bridge.mjs）
#   4. Swift Package 核心引擎单元测试（Packages/InkBridgeKit，如已就绪）
# ==============================================================================

set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

SKIP_SWIFT=0
SKIP_BROWSER=0

for arg in "$@"; do
  case "${arg}" in
    --skip-swift) SKIP_SWIFT=1 ;;
    --skip-browser) SKIP_BROWSER=1 ;;
    -h|--help)
      echo "用法：./tools/run_all_tests.sh [--skip-swift] [--skip-browser]"
      exit 0
      ;;
    *)
      echo "未知参数：${arg}" >&2
      exit 2
      ;;
  esac
done

PASSED=0
FAILED=0
SKIPPED=0
SUMMARY_LINES=()

run_step() {
  local title="${1}"
  shift
  printf '\n============================================================\n'
  printf '[回归测试] %s\n' "${title}"
  printf '============================================================\n'
  local t0
  t0="$(date +%s)"
  set +e
  "$@"
  local rc=$?
  set -e
  local dt=$(( $(date +%s) - t0 ))
  if [[ "${rc}" -eq 0 ]]; then
    PASSED=$((PASSED + 1))
    SUMMARY_LINES+=("  [PASS] ${title} (${dt}s)")
  else
    FAILED=$((FAILED + 1))
    SUMMARY_LINES+=("  [FAIL] ${title} (exit=${rc}, ${dt}s)")
  fi
}

# 1. Python 语法与工具链端到端测试
run_step "Python 工具链与 Browser Studio 服务端全接口自测" \
  python3 "${SCRIPT_DIR}/test_toolchain.py"

# 2. Shell 脚本语法检查
run_step "部署脚本与回归脚本 bash 语法检查" \
  /bin/bash -c '/bin/bash -n "${1}/deploy_to_ipad.sh" && /bin/bash -n "${1}/run_all_tests.sh"' _ "${SCRIPT_DIR}"

run_step "Studio 存储与刷新恢复" node "${SCRIPT_DIR}/test_studio_storage.mjs"
run_step "Studio 旧笔迹与图形控制点编辑" node "${SCRIPT_DIR}/test_shape_edit.mjs"

# 3. 真实教学课件 HTML 桥接 + 离线 KaTeX/function-plot 渲染验证
if [[ "${SKIP_BROWSER}" -eq 1 ]]; then
  SKIPPED=$((SKIPPED + 1))
  SUMMARY_LINES+=("  [SKIP] HTML 桥接与离线公式绘图测试（--skip-browser）")
else
  run_step "真实课件 InkHTMLBridge 注入 + 离线 KaTeX/function-plot 渲染测试" \
    node "${SCRIPT_DIR}/test_html_bridge.mjs"
fi

# 4. Swift Package 单元测试（若 Packages/InkBridgeKit 已存在 Package.swift 且 Tests 目录非空）
if [[ "${SKIP_SWIFT}" -eq 1 ]]; then
  SKIPPED=$((SKIPPED + 1))
  SUMMARY_LINES+=("  [SKIP] Swift Package 单元测试（--skip-swift）")
elif [[ -f "${ROOT_DIR}/Packages/InkBridgeKit/Package.swift" ]] && [[ -d "${ROOT_DIR}/Packages/InkBridgeKit/Tests" ]]; then
  run_step "Swift Package (InkBridgeKit) 单元测试" \
    /bin/bash -c 'cd "${1}" && swift test' _ "${ROOT_DIR}/Packages/InkBridgeKit"
else
  SKIPPED=$((SKIPPED + 1))
  SUMMARY_LINES+=("  [SKIP] Swift Package 单元测试（Tests 尚未就绪）")
fi

printf '\n============================================================\n'
printf '墨页（InkBridge）回归测试汇总\n'
printf '============================================================\n'
for line in ${SUMMARY_LINES[@]+"${SUMMARY_LINES[@]}"}; do
  printf '%s\n' "${line}"
done
printf '\n总计：通过 %d 项，失败 %d 项，跳过 %d 项。\n' "${PASSED}" "${FAILED}" "${SKIPPED}"

if [[ "${FAILED}" -gt 0 ]]; then
  exit 1
fi
exit 0
