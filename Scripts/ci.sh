#!/usr/bin/env bash
#
# 统一 CI 脚本：本地与 CI 同一入口。
#
# 用法：
#   Scripts/ci.sh                完整流水线（全部 UI 测试，需完整 Xcode 26.6）
#   Scripts/ci.sh --smoke        快速流水线（仅代表性 UI 测试，其余步骤不变）
#   Scripts/ci.sh --static-only  只跑不依赖 xcodebuild 的静态检查
#   Scripts/ci.sh --self-test    只跑脚本级自测（pbxproj 规范化组件）
#
# 步骤：
#   1. 版本硬断言（XcodeGen 2.45.4 恒查；Xcode 26.6 仅完整流水线）
#   2. 工程一致性：复制当前工作树输入后全新生成，整个 .xcodeproj 递归比对（Products 组规范化，其余字节严格，含文件增删）
#   3. Debug Simulator build          (完整)
#   4. 全部单元测试                    (完整)
#   5. 全部 UI 测试（--smoke 仅代表性用例）(完整/Smoke)
#   6. Release CODE_SIGNING_ALLOWED=NO build (完整)
#   7. PrivacyInfo.xcprivacy 语义校验（Python plistlib）
#   8. App Icon 检查
#   9. git diff --check（覆盖 PR 提交范围 + 工作树）
#
# 环境变量：
#   XCODEGEN     xcodegen 可执行文件（默认 PATH 上的 xcodegen）
#   SIM_UDID     指定测试模拟器 UDID（优先）
#   DERIVED_DATA DerivedData 路径（默认 .ci-derived-data）
#   SMOKE_UI_TESTS  --smoke 使用的 UI 测试标识（空格分隔）
#   DIFF_BASE    git diff --check 的基线 commit（PR: base.sha；push: before）
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

PROJECT="CreditCardManager.xcodeproj"
SCHEME="CreditCardManager"
SPEC="project.yml"
PBXPROJ="$PROJECT/project.pbxproj"
PRIVACY="CreditCardManager/Resources/PrivacyInfo.xcprivacy"
APPICON="CreditCardManager/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png"
TOOLS="$ROOT/Scripts/pbxproj_tools.py"
XCODEGEN="${XCODEGEN:-xcodegen}"
DERIVED_DATA="${DERIVED_DATA:-.ci-derived-data}"
EXPECT_XCODEGEN="2.45.4"
EXPECT_XCODE="${EXPECT_XCODE:-27.3}"
SMOKE_UI_TESTS="${SMOKE_UI_TESTS:-\
CreditCardManagerUITests/CreditCardManagerUITests/testDashboardShowsTotalsAndPendingAmountWithoutCategoryFilters \
CreditCardManagerUITests/CreditCardManagerUITests/testDashboardShowsMultipleOccurrencesOfSamePlan}"

step() { printf '\n\033[1;34m==== %s ====\033[0m\n' "$1"; }
ok()   { printf '\033[1;32m✓ %s\033[0m\n' "$1"; }
fail() { printf '\033[1;31m✗ %s\033[0m\n' "$1" >&2; exit 1; }

MODE="full"
UI_SHARD=""
case "${1:-}" in
  --smoke)       MODE="smoke" ;;
  --static-only) MODE="static" ;;
  --self-test)   MODE="selftest" ;;
  --no-ui)       MODE="no-ui" ;;
  --ui-only)     MODE="ui-only"; UI_SHARD="${2:-1/1}"
                 [[ "$UI_SHARD" =~ ^([1-9][0-9]*)/([1-9][0-9]*)$ ]] && (( BASH_REMATCH[1] <= BASH_REMATCH[2] )) \
                   || fail "UI 测试分组写法应为 1/4（当前 ${UI_SHARD}）" ;;
  "")            MODE="full" ;;
  *)             fail "未知参数：${1}（支持 --smoke / --static-only / --self-test / --no-ui / --ui-only 1/4）" ;;
esac

# ---------------------------------------------------------------------------
# 自测：验证 pbxproj 规范化只吸收 Products 组 locale 重排，其它重排/内容变更必被发现
if [[ "$MODE" == "selftest" ]]; then
  step "脚本级自测：pbxproj 规范化组件"
  python3 "$TOOLS" selftest "$PBXPROJ"
  ok "自测通过"
  exit 0
fi

# ---------------------------------------------------------------------------
# 1. 版本硬断言
step "1/9 版本断言"
XG_VER="$("$XCODEGEN" --version 2>&1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)"
[[ "$XG_VER" == "$EXPECT_XCODEGEN" ]] || fail "XcodeGen 版本必须 ${EXPECT_XCODEGEN}（当前 ${XG_VER:-未知}）"
ok "XcodeGen $XG_VER"
if [[ "$MODE" != "static" ]]; then
  XC_VER="$(xcodebuild -version 2>/dev/null | awk 'NR==1{print $2}' || true)"
  [[ "$XC_VER" == "$EXPECT_XCODE" ]] || fail "Xcode 版本必须 ${EXPECT_XCODE}（当前 ${XC_VER:-未安装}）"
  ok "Xcode $XC_VER"
fi

# 2. 工程一致性（复制当前工作树输入后全新生成，不动工作树；整个 .xcodeproj 递归比对）
step "2/9 工程一致性（当前工作树输入，全新生成并整目录比对）"
[[ -x "$(command -v git)" ]] || fail "需要 git"
[[ -x "$(command -v rsync)" ]] || fail "需要 rsync"
TMP_GEN="$(mktemp -d)"
# 当前存在的 tracked + 未忽略 untracked 文件；排除 .git、旧工程和 .gitignore 中的构建产物。
if ! git ls-files -z --cached --others --exclude-standard -- \
    . ":(exclude)$PROJECT/**" \
    | python3 -c 'import os, sys
for path in sys.stdin.buffer.read().split(b"\0"):
    if path and os.path.lexists(os.fsdecode(path)):
        sys.stdout.buffer.write(path + b"\0")' \
    | rsync -a --from0 --files-from=- ./ "$TMP_GEN/"; then
  rm -rf "$TMP_GEN"; fail "复制当前工作树的工程生成输入失败"
fi
if ! ( cd "$TMP_GEN" && "$XCODEGEN" generate --spec "$SPEC" >/dev/null 2>&1 ); then
  rm -rf "$TMP_GEN"; fail "临时目录内 xcodegen 生成失败"
fi
# 递归比对整个 .xcodeproj：pbxproj 只规范化 Products 组，其余字节严格；文件增删也报错
CONSISTENCY="$(python3 "$TOOLS" compare "$PROJECT" "$TMP_GEN/$PROJECT" 2>&1 || true)"
rm -rf "$TMP_GEN"
if [[ -n "$CONSISTENCY" ]]; then
  printf '%s\n' "$CONSISTENCY" >&2
  fail "CreditCardManager.xcodeproj 与 project.yml 不一致（Products 组按 locale 规范化，其余字节比对，含文件增删）：请 xcodegen generate 后提交"
fi
ok "整个 .xcodeproj 目录与 project.yml 一致（Products 组规范化，其余严格，含文件增删）"

# ---------------------------------------------------------------------------
# 完整流水线：需要完整 Xcode
if [[ "$MODE" != "static" ]]; then
  if [[ -n "${SIM_UDID:-}" ]]; then
    SIM_LINE="$(xcrun simctl list -j devices available | SIM_UDID="$SIM_UDID" python3 -c '
import json, os, sys
udid = os.environ["SIM_UDID"]
devices = json.load(sys.stdin)["devices"]
for rt, ds in devices.items():
    for d in ds:
        if d["udid"] == udid:
            print(udid, d["name"]); sys.exit(0)
sys.exit(1)' || true)"
    [[ -n "$SIM_LINE" ]] || { xcrun simctl list devices available >&2; fail "SIM_UDID=$SIM_UDID 不在可用设备中"; }
  else
    # 默认：最新可用 iOS Runtime 上的 iPhone
    SIM_LINE="$(xcrun simctl list -j devices available | python3 -c '
import json, re, sys
devices = json.load(sys.stdin)["devices"]
def ver(rt):
    m = re.search(r"iOS-(\d+)-(\d+)", rt)
    return (int(m.group(1)), int(m.group(2))) if m else (-1, -1)
best, best_v = None, (-2, -2)
for rt, ds in devices.items():
    if "iOS" not in rt:
        continue
    v = ver(rt)
    for d in ds:
        if not d.get("isAvailable", True) or not d["name"].startswith("iPhone"):
            continue
        if v > best_v:
            best_v, best = v, (d["udid"], d["name"])
if best:
    print(best[0], best[1])
' || true)"
    [[ -n "$SIM_LINE" ]] || { echo "可用设备：" >&2; xcrun simctl list devices available >&2; fail "找不到可用 iPhone 模拟器（可用 SIM_UDID 指定）"; }
  fi
  SIM_ID="${SIM_LINE%% *}"
  SIM_LABEL="${SIM_LINE#* }"
  DEST_SIM="platform=iOS Simulator,id=$SIM_ID"   # 用设备 id，避免同名歧义
  printf '使用模拟器：%s（%s）\n' "$SIM_LABEL" "$SIM_ID"
  rm -rf "$DERIVED_DATA"
  RESULTS_DIR="$DERIVED_DATA/results"
  mkdir -p "$RESULTS_DIR"

  if [[ "$MODE" != "ui-only" ]]; then
    step "3/9 Release 无签名构建"
    xcodebuild build -quiet -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
      -destination "generic/platform=iOS" -derivedDataPath "$DERIVED_DATA" \
      -resultBundlePath "$RESULTS_DIR/release.xcresult" \
      CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO
    ok "Release 无签名构建成功"

    step "4/9 Debug Simulator build"
    xcodebuild build -project "$PROJECT" -scheme "$SCHEME" \
      -destination "generic/platform=iOS Simulator" \
      -derivedDataPath "$DERIVED_DATA" | tail -2
    ok "Debug 构建成功"
  fi

  # 测试实时输出每个用例结果，单个用例超时即失败，结果包留给 CI 上传；
  # 否则卡住的用例只会表现为整个 job 超时取消，看不到是哪一项。
  run_tests() {
    local name="$1"; shift
    xcodebuild test -project "$PROJECT" -scheme "$SCHEME" \
      -destination "$DEST_SIM" -derivedDataPath "$DERIVED_DATA" \
      -resultBundlePath "$RESULTS_DIR/$name.xcresult" \
      -test-timeouts-enabled YES -default-test-execution-time-allowance 300 \
      "$@" | awk '/Test Case .* (passed|failed|skipped)|error:|Failing tests|TEST (SUCCEEDED|FAILED)|Executed [0-9]+ test/ { print; fflush() }'
  }

  if [[ "$MODE" != "ui-only" ]]; then
    step "5/9 全部单元测试"
    run_tests unit -only-testing:CreditCardManagerTests
    ok "单元测试通过"
  fi

  if [[ "$MODE" == "smoke" ]]; then
    step "6/9 UI Smoke 测试"
    UI_ARGS=()
    for t in $SMOKE_UI_TESTS; do UI_ARGS+=("-only-testing:$t"); done
    run_tests ui-smoke "${UI_ARGS[@]}"
    ok "UI Smoke 测试通过"
  elif [[ "$MODE" == "ui-only" ]]; then
    step "6/9 UI 测试（第 $UI_SHARD 组）"
    UI_FILES=()
    UI_SOURCES="$(find CreditCardManagerUITests -type f -name '*.swift' | LC_ALL=C sort)" || fail "无法读取界面测试目录"
    while IFS= read -r file; do UI_FILES+=("$file"); done <<< "$UI_SOURCES"
    UI_LIST="$(awk -v shard="$UI_SHARD" '
      BEGIN { split(shard, part, "/") }
      FNR == 1 { name = "" }
      match($0, /class [A-Za-z0-9_]+ *: *XCTestCase/) { name = substr($0, RSTART + 6, RLENGTH - 6); sub(/ *:.*/, "", name) }
      /^extension[[:space:]]+/ { name = $2 }
      /^[[:space:]]*([a-z]+[[:space:]]+)*func[[:space:]]+test/ {
        if (!name || !match($0, /test[A-Za-z0-9_]+[[:space:]]*\(/)) exit 1
        method = substr($0, RSTART, RLENGTH - 1)
        sub(/[[:space:]]+$/, "", method)
        if (count++ % part[2] == part[1] - 1) print name "/" method
      }' "${UI_FILES[@]}")" || fail "无法生成界面测试清单"
    [[ -n "$UI_LIST" ]] || fail "第 $UI_SHARD 组没有 UI 测试"
    UI_ARGS=()
    while IFS= read -r t; do UI_ARGS+=("-only-testing:CreditCardManagerUITests/$t"); done <<< "$UI_LIST"
    printf '本组 %d 项\n' "${#UI_ARGS[@]}"
    run_tests ui \
      -retry-tests-on-failure -test-iterations 3 -test-repetition-relaunch-enabled YES \
      "${UI_ARGS[@]}"
    ok "UI 测试第 $UI_SHARD 组通过"
  elif [[ "$MODE" == "no-ui" ]]; then
    step "6/9 跳过 UI 测试（--no-ui）"
  else
    step "6/9 全部 UI 测试"
    run_tests ui \
      -retry-tests-on-failure -test-iterations 3 -test-repetition-relaunch-enabled YES \
      -only-testing:CreditCardManagerUITests
    ok "全部 UI 测试通过"
  fi
else
  step "3-6/9 跳过 xcodebuild 步骤（--static-only）"
fi

# ---------------------------------------------------------------------------
# 7. PrivacyInfo.xcprivacy 语义校验（Python plistlib）
step "7/9 PrivacyInfo.xcprivacy 语义校验"
[[ -f "$PRIVACY" ]] || fail "缺少 $PRIVACY"
python3 - "$PRIVACY" <<'PY'
import plistlib
import sys

with open(sys.argv[1], "rb") as f:
    d = plistlib.load(f)

errs = []
if d.get("NSPrivacyTracking") is not False:
    errs.append("NSPrivacyTracking 必须为 false，实际 %r" % d.get("NSPrivacyTracking"))

collected = d.get("NSPrivacyCollectedDataTypes", "__missing__")
if collected != []:
    errs.append("NSPrivacyCollectedDataTypes 必须为空数组，实际 %r" % (collected,))

apis = d.get("NSPrivacyAccessedAPITypes", "__missing__")
if not isinstance(apis, list):
    errs.append("NSPrivacyAccessedAPITypes 必须是数组，实际 %r" % (apis,))
else:
    for i, e in enumerate(apis):
        if (not isinstance(e, dict)
                or "NSPrivacyAccessedAPIType" not in e
                or not isinstance(e.get("NSPrivacyAccessedAPITypeReasons"), list)
                or not e.get("NSPrivacyAccessedAPITypeReasons")):
            errs.append("NSPrivacyAccessedAPITypes[%d] 结构非法：%r" % (i, e))

if errs:
    sys.stderr.write("\n".join(errs) + "\n")
    sys.exit(1)
print("语义合法：NSPrivacyTracking=false、NSPrivacyCollectedDataTypes 为空、AccessedAPITypes 结构合法")
PY
ok "隐私清单语义合法（已核实不采集数据）"

# 8. App Icon 检查
step "8/9 App Icon 检查"
[[ -f "$APPICON" ]] || fail "缺少 $APPICON"
ICON_W="$(sips -g pixelWidth  "$APPICON" | awk '/pixelWidth/{print $2}')"
ICON_H="$(sips -g pixelHeight "$APPICON" | awk '/pixelHeight/{print $2}')"
ICON_A="$(sips -g hasAlpha    "$APPICON" | awk '/hasAlpha/{print $2}')"
[[ "$ICON_W" == "1024" && "$ICON_H" == "1024" ]] || fail "App Icon 必须 1024×1024（当前 ${ICON_W}×${ICON_H}）"
[[ "$ICON_A" == "no" ]] || fail "App Icon 不能含 alpha 通道（当前 hasAlpha=$ICON_A）"
ok "App Icon 1024×1024、无 alpha"

# 9. git diff --check（覆盖 PR 提交范围 + 工作树）
step "9/9 git diff --check"
if [[ -n "${DIFF_BASE:-}" ]]; then
  printf 'diff 范围：%s...HEAD\n' "$DIFF_BASE"
  if ! git diff --check "${DIFF_BASE}...HEAD"; then
    fail "提交范围 ${DIFF_BASE}...HEAD 存在行尾空白或冲突标记"
  fi
else
  echo "未设置 DIFF_BASE：跳过提交范围检查，仅查工作树"
fi
if ! git diff --check; then
  fail "工作树存在行尾空白或冲突标记"
fi
ok "无空白/冲突标记问题"

case "$MODE" in
  static) SUFFIX="（静态子集）" ;;
  smoke)  SUFFIX="（Smoke 快速模式）" ;;
  no-ui)  SUFFIX="（不含 UI 测试）" ;;
  ui-only) SUFFIX="（UI 测试第 $UI_SHARD 组）" ;;
  *)      SUFFIX="" ;;
esac
printf '\n\033[1;32m全部 CI 检查通过%s\033[0m\n' "$SUFFIX"
