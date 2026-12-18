#!/usr/bin/env bash
# ============================================================
# amoTV —— 本地门禁（gate）
#
# 为什么有它：每次改完代码都手动敲 analyze + 一堆测试 + 构建，
# 命令长、容易漏、失败后还得自己找是哪一批挂的。这里把三步固定下来：
#
#   1. flutter analyze            （静态检查，一条错误即失败）
#   2. flutter test <分批>        （每批 <=45 个 *_test.dart，自动跳过辅助文件）
#   3. flutter build apk --debug  （确认能打包；--no-build 可跳过）
#
# 用法：
#   bash app/tools/gate.sh                      # 全量门禁（发版前跑）
#   bash app/tools/gate.sh --quick              # 只跑 analyze（开发中随手自查）
#   bash app/tools/gate.sh --quick test/foo_test.dart test/bar_test.dart
#   bash app/tools/gate.sh --quick foo          # 简写：在 test/ 下找 *foo*_test.dart
#   bash app/tools/gate.sh --no-build           # 全量测试但不构建 APK
#   bash app/tools/gate.sh --no-retry           # 全量测试但不做「失败文件单跑复核」
#
# 失败诊断 / 反抖（批模式）：
#   某批失败时先打印失败用例摘要（文件 + 用例名 + Expected/Actual 等），
#   再把该批失败的测试文件逐个单跑复核：
#     - 单跑通过 → 「⚠️ 疑似偶发（单跑通过）」，视为该批通过继续；
#     - 单跑仍失败 → 「❌ 稳定失败」，打印该文件摘要并 GATE FAILED；
#     - 日志里解析不出失败文件路径 → 直接按失败处理（不吞）。
#   --no-retry 关闭复核（失败即退出，只看摘要）。
#
# 退出码：0 = 全部通过（最后一行 GATE OK），非 0 = 某一步失败。
#
# 说明：
#   - 纯 POSIX bash（Git Bash 可跑），不依赖 GNU 专有选项（单跑复核有 timeout 就用）。
#   - 临时文件放 mktemp -d，退出时 trap 清理，不在仓库留垃圾。
#   - 永远不要用 `flutter test -d <设备>`：那会重装 App、清掉登录态与本地偏好。
# ============================================================
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"     # 仓库根
APP="$ROOT/app"
BATCH_SIZE=45
RETRY_FLAKY=1                # 批失败后单跑复核失败文件（--no-retry 关闭）
RETRY_TIMEOUT="${GATE_RETRY_TIMEOUT:-900}"   # 单跑复核超时（秒）
# 可选的并行度：GATE_TEST_JOBS=4 → flutter test -j 4（CI 上用；空 = 用 flutter 默认）
TEST_ARGS=()
if [ -n "${GATE_TEST_JOBS:-}" ]; then
  TEST_ARGS=(-j "$GATE_TEST_JOBS")
fi

MODE="full"
DO_BUILD=1
QUICK_TARGETS=()

usage() {
  # 打印文件头「用法：」到头部结束的说明块
  awk '/^# 用法：/{p=1} p && /^# ={10}/{exit} p{sub(/^# ?/,""); print}' "${BASH_SOURCE[0]}"
}

TOTAL_PASSED=0
TOTAL_FAILED=0
FAIL_STEP=""

say()  { echo "==> $*"; }
warn() { echo "!!  $*" >&2; }

# 从 flutter test 日志里提取失败用例摘要：
# 每个 [E] 块 = 「文件: 用例名 [E]」+ 后面的 Expected/Actual/堆栈，最多约 40 行。
# 没有 [E] 块（编译失败 / 加载失败等）时退回挑错误行。$1=日志文件
print_failure_digest() {
  local log="$1"
  local digest
  digest=$(awk '
    function is_ts(l) { return l ~ /^[0-9][0-9]:[0-9][0-9] / }
    function flush() { if (inblk) { inblk = 0 } }
    is_ts($0) && /\[E\]/ {
      flush()
      inblk = 1; n = 0; shown++
      print "▶ " $0
      next
    }
    inblk && is_ts($0) { flush(); next }
    inblk {
      if (n < 38) { print "  " $0; n++ }
      next
    }
    END { }
  ' "$log")
  if [ -n "$digest" ]; then
    echo "$digest"
  else
    echo "(未找到 [E] 失败块，下面是可疑错误行)"
    grep -nE "Error:|error:|Failed to load|Exception|Expected:|Actual:|Compilation|\[E\]|Some tests failed" "$log" \
      | head -40 || true
  fi
  echo "---- 结果行 ----"
  grep -E "Some tests failed|All tests passed" "$log" | tail -1 || true
}

# 把日志里出现的测试文件路径归一成真实存在的绝对路径；找不到就输出空
normalize_test_path() {
  local p="$1"
  p="${p//\\//}"                    # 反斜杠转正斜杠（Windows 堆栈是 test\xxx_test.dart）
  p="${p%:}"                        # 去掉尾部冒号
  case "$p" in
    [A-Za-z]:/*|/*) ;;              # 已是绝对路径
    test/*)         p="$APP/$p" ;;
    *)              p="$APP/test/$p" ;;
  esac
  if [ ! -f "$p" ]; then
    local alt="$APP/test/$(basename "$p")"
    [ -f "$alt" ] && p="$alt"
  fi
  if [ -f "$p" ]; then printf '%s\n' "$p"; fi
}

# 从 flutter test 日志里解析失败的测试文件（绝对路径，去重）。
# 多文件批跑：[E] 行形如 "00:02 +7 -1: D:/..\/test/foo_test.dart: 用例名 [E]"；
# 单文件跑： [E] 行不带路径，只能从紧随其后的堆栈行 "test\foo_test.dart 8:5" 里取。
extract_failed_files() {
  local log="$1"
  local raw
  raw=$(awk '
    function is_ts(l) { return l ~ /^[0-9][0-9]:[0-9][0-9] / }
    is_ts($0) && /\[E\]/ {
      line = $0
      sub(/^[0-9][0-9]:[0-9][0-9] [+!~0-9 -]*: /, "", line)
      if (match(line, /_test\.dart:/)) {
        p = substr(line, 1, RSTART + RLENGTH - 2)
        if (p ~ /[\\\/]/) print p
        inblk = 0
      } else if (match(line, /[^ \t"]*_test\.dart/)) {
        print substr(line, RSTART, RLENGTH)
        inblk = 0
      } else {
        inblk = 1
      }
      next
    }
    inblk {
      if (is_ts($0)) { inblk = 0; next }
      if (match($0, /(test[\\\/][^ \t]*_test\.dart)/)) {
        print substr($0, RSTART, RLENGTH)
        inblk = 0
      }
      next
    }
    /Failed to load|Compilation failed|Error:/ {
      if (match($0, /[^ \t"]*_test\.dart/)) print substr($0, RSTART, RLENGTH)
    }
  ' "$log" | sort -u)

  local out=()
  local p norm
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    norm=$(normalize_test_path "$p")
    [ -n "$norm" ] && out+=("$norm")
  done <<EOF
$raw
EOF
  if [ ${#out[@]} -gt 0 ]; then
    printf '%s\n' "${out[@]}" | sort -u
  fi
}

# 打印失败摘要：步骤名 + 失败用例摘要 + 日志尾部。$1=步骤描述 $2=日志文件
dump_failure() {
  local label="$1"
  local log="$2"
  echo ""
  echo "------------------------------------------------------------"
  echo "!! 失败步骤：$label"
  echo "------------------------------------------------------------"
  print_failure_digest "$log"
  echo "---- 日志末尾 30 行 ----"
  tail -30 "$log" || true
  echo "------------------------------------------------------------"
}

# 从 flutter test 输出里取「通过的用例数」：形如 "00:12 +123 ~2 -0: All tests passed!"
extract_passed() {
  sed -n 's/.*+\([0-9][0-9]*\).*/\1/p' "$1" | tail -1
}

run_analyze() {
  local log="$TMPDIR_GATE/analyze.log"
  say "步骤 1/3：flutter analyze"
  local start
  start=$(date +%s)
  ( cd "$APP" && flutter analyze ) >"$log" 2>&1
  local rc=$?
  local spent=$(( $(date +%s) - start ))
  if [ $rc -ne 0 ]; then
    dump_failure "flutter analyze" "$log"
    FAIL_STEP="analyze"
    return 1
  fi
  echo "    analyze 通过（${spent}s）"
  return 0
}

# 把失败文件绝对路径转成相对 app 的路径（用于显示与单跑）
# 例：/d/x/app/test/foo_test.dart 或 D:/x/app/test/foo_test.dart → test/foo_test.dart
test_rel_path() {
  local fp="$1"
  if [ "${fp#"$APP"/}" != "$fp" ]; then
    printf '%s\n' "${fp#"$APP"/}"
  else
    case "$fp" in
      */test/*) printf 'test/%s\n' "${fp#*/test/}" ;;
      *)        printf '%s\n' "$fp" ;;
    esac
  fi
}

# 单跑一个测试文件（cd app 后用相对路径；有 timeout 就套超时）。$1=日志 $2=相对 app 的测试路径
# 返回：0 通过；124 超时；其它非 0 失败
run_single_test() {
  local log="$1" rel="$2"
  if command -v timeout >/dev/null 2>&1; then
    ( cd "$APP" && timeout "$RETRY_TIMEOUT" flutter test "$rel" ) >"$log" 2>&1
  else
    ( cd "$APP" && flutter test "$rel" ) >"$log" 2>&1
  fi
}

run_quick_tests() {
  local log="$TMPDIR_GATE/quick.log"
  say "步骤 2/3：定向测试（${#QUICK_TARGETS[@]} 个目标）"
  ( cd "$APP" && flutter test "${TEST_ARGS[@]+"${TEST_ARGS[@]}"}" "${QUICK_TARGETS[@]}" ) >"$log" 2>&1
  local rc=$?
  local passed
  passed=$(extract_passed "$log")
  [ -n "$passed" ] || passed=0
  if [ $rc -ne 0 ]; then
    TOTAL_FAILED=$((TOTAL_FAILED + 1))
    dump_failure "flutter test ${QUICK_TARGETS[*]}" "$log"
    FAIL_STEP="quick test"
    return 1
  fi
  TOTAL_PASSED=$((TOTAL_PASSED + passed))
  echo "    通过 $passed 个用例"
  return 0
}

run_full_tests() {
  local list="$TMPDIR_GATE/test_files.txt"

  : >"$list"
  for f in "$APP"/test/*_test.dart; do
    [ -f "$f" ] || continue
    # 跳过没有 main() 的辅助文件（如 live_danmaku_fakes.dart）
    if ! grep -q "void main(" "$f"; then
      warn "跳过无 main() 的辅助文件：$(basename "$f")"
      continue
    fi
    echo "$f" >>"$list"
  done

  local total_files
  total_files=$(wc -l <"$list" | tr -d ' ')
  local total_batches=$(( (total_files + BATCH_SIZE - 1) / BATCH_SIZE ))
  say "步骤 2/3：全量测试（$total_files 个文件，分 $total_batches 批，每批 ≤ $BATCH_SIZE）"

  local offset=0
  local batch=0
  while [ "$offset" -lt "$total_files" ]; do
    batch=$((batch + 1))
    local log="$TMPDIR_GATE/batch-$batch.log"
    # 取 [offset+1 .. offset+BATCH_SIZE] 行
    local end=$((offset + BATCH_SIZE))
    local files=()
    local n=0
    while IFS= read -r line; do
      n=$((n + 1))
      if [ "$n" -gt "$offset" ] && [ "$n" -le "$end" ]; then
        files+=("$line")
      fi
    done <"$list"

    local start
    start=$(date +%s)
    ( cd "$APP" && flutter test "${TEST_ARGS[@]+"${TEST_ARGS[@]}"}" "${files[@]}" ) >"$log" 2>&1
    local rc=$?
    local spent=$(( $(date +%s) - start ))
    local passed
    passed=$(extract_passed "$log")
    [ -n "$passed" ] || passed=0

    if [ $rc -ne 0 ]; then
      echo "    第 $batch/$total_batches 批：失败（${spent}s）" >&2
      echo ""
      echo "------------------------------------------------------------"
      echo "!! 失败批次：第 $batch/$total_batches 批（${files[0]} 等）"
      echo "------------------------------------------------------------"
      print_failure_digest "$log"

      if [ "$RETRY_FLAKY" -eq 1 ]; then
        # 解析失败的测试文件，逐个单跑复核（区分偶发 vs 稳定失败）
        local failed_files=()
        local fp
        while IFS= read -r fp; do
          [ -n "$fp" ] && failed_files+=("$fp")
        done < <(extract_failed_files "$log")

        if [ ${#failed_files[@]} -eq 0 ]; then
          echo "❌ 无法从日志解析出失败测试文件路径，按失败处理（未单跑复核）"
          echo "------------------------------------------------------------"
          TOTAL_FAILED=$((TOTAL_FAILED + 1))
          FAIL_STEP="test batch $batch"
          return 1
        fi

        echo "---- 单跑复核失败文件（${#failed_files[@]} 个；--no-retry 可关闭）----"
        local stable=0 flaky=0 idx=0 rel rlog rrc rstart rspent
        for fp in "${failed_files[@]}"; do
          idx=$((idx + 1))
          rel=$(test_rel_path "$fp")
          rlog="$TMPDIR_GATE/retry-$batch-$idx.log"
          echo "  → 单跑：$rel"
          rstart=$(date +%s)
          run_single_test "$rlog" "$rel"
          rrc=$?
          rspent=$(( $(date +%s) - rstart ))
          if [ $rrc -eq 0 ]; then
            echo "  ⚠️ 疑似偶发（单跑通过）：$rel（${rspent}s）"
            flaky=$((flaky + 1))
          else
            echo "  ❌ 稳定失败：$rel（${rspent}s）"
            if [ $rrc -eq 124 ]; then
              echo "     （单跑超时 ${RETRY_TIMEOUT}s）"
            fi
            echo "  ---- 单跑摘要 ----"
            print_failure_digest "$rlog"
            stable=$((stable + 1))
          fi
        done

        if [ $stable -eq 0 ]; then
          # 全部单跑通过 → 判为偶发，视为该批通过继续
          TOTAL_PASSED=$((TOTAL_PASSED + passed + flaky))
          echo "    ⚠️ 第 $batch/$total_batches 批：$flaky 个疑似偶发文件单跑通过，视为该批通过（计入 $((passed + flaky)) 个用例，本批耗时 ${spent}s + 复核）"
          echo "------------------------------------------------------------"
          offset=$end
          continue
        fi
        echo "------------------------------------------------------------"
        TOTAL_FAILED=$((TOTAL_FAILED + 1))
        FAIL_STEP="test batch $batch"
        return 1
      fi

      # --no-retry：失败即退出
      echo "（--no-retry：跳过单跑复核）"
      echo "------------------------------------------------------------"
      TOTAL_FAILED=$((TOTAL_FAILED + 1))
      FAIL_STEP="test batch $batch"
      return 1
    fi

    TOTAL_PASSED=$((TOTAL_PASSED + passed))
    echo "    第 $batch/$total_batches 批：通过 $passed 个用例（${spent}s）"
    offset=$end
  done

  echo "    全量测试合计通过 $TOTAL_PASSED 个用例"
  return 0
}

run_build() {
  local log="$TMPDIR_GATE/build.log"
  say "步骤 3/3：flutter build apk --debug"
  local start
  start=$(date +%s)
  ( cd "$APP" && flutter build apk --debug ) >"$log" 2>&1
  local rc=$?
  local spent=$(( $(date +%s) - start ))
  if [ $rc -ne 0 ]; then
    dump_failure "flutter build apk --debug" "$log"
    FAIL_STEP="build"
    return 1
  fi
  echo "    构建通过（${spent}s）"
  return 0
}

main() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --quick)
        MODE="quick"
        shift
        ;;
      --no-build)
        DO_BUILD=0
        shift
        ;;
      --no-retry)
        RETRY_FLAKY=0
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      --*)
        echo "!! 未知选项：$1（--help 查看用法）" >&2
        exit 2
        ;;
      *)
        QUICK_TARGETS+=("$1")
        shift
        ;;
    esac
  done

  TMPDIR_GATE="$(mktemp -d "${TMPDIR:-/tmp}/amotv-gate.XXXXXX")"
  cleanup() { rm -rf "$TMPDIR_GATE"; }
  trap cleanup EXIT INT TERM

  echo "============================================================"
  echo " amoTV 本地门禁（gate）  模式：$MODE"
  echo " 仓库：$ROOT"
  echo "============================================================"

  run_analyze || { echo "GATE FAILED"; exit 1; }

  if [ "$MODE" = "quick" ]; then
    if [ ${#QUICK_TARGETS[@]} -gt 0 ]; then
      # 简化写法：不是已有路径时，去 test/ 下按 *<关键字>*_test.dart 找
      resolved=()
      for t in "${QUICK_TARGETS[@]}"; do
        if [ -f "$APP/$t" ]; then
          resolved+=("$t")
        elif [ -f "$APP/test/$t" ]; then
          resolved+=("test/$t")
        else
          found=0
          for f in "$APP"/test/*"$t"*_test.dart; do
            [ -f "$f" ] || continue
            resolved+=("test/$(basename "$f")")
            found=1
          done
          if [ $found -eq 0 ]; then
            warn "找不到测试文件：$t"
            FAIL_STEP="quick target"
            echo "GATE FAILED"
            exit 1
          fi
        fi
      done
      QUICK_TARGETS=("${resolved[@]}")
      run_quick_tests || { echo "GATE FAILED"; exit 1; }
    else
      echo "==> 步骤 2/3：跳过测试（--quick 未指定测试文件，只做 analyze）"
    fi
  else
    run_full_tests || { echo "GATE FAILED"; exit 1; }
    if [ $DO_BUILD -eq 1 ]; then
      run_build || { echo "GATE FAILED"; exit 1; }
    else
      echo "==> 步骤 3/3：跳过 APK 构建（--no-build）"
    fi
  fi

  echo "============================================================"
  if [ "$MODE" = "full" ]; then
    echo " 通过用例总计：$TOTAL_PASSED（失败批次：$TOTAL_FAILED）"
  else
    echo " 通过用例总计：$TOTAL_PASSED"
  fi
  echo "GATE OK"
  echo "============================================================"
  exit 0
}

# 只有直接执行时才跑 main；被 source（自测用）时只加载函数
if [ "${BASH_SOURCE[0]:-$0}" = "$0" ]; then
  main "$@"
fi
