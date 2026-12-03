#!/usr/bin/env bash
#
# 推送前自查（Swift 静态检查，不需要 Xcode）。
#
# 为什么需要这个脚本：
#   维护者本机没有 Xcode，编译只发生在 GitHub Actions。一次构建要排队 + 跑几分钟，
#   而「实例里裸用 static 成员」「形参遮蔽同名 static func」这类纯笔误，编译器一眼就能看出来，
#   却要白扔一整轮构建。这个脚本用 awk 做一遍作用域检查，把这类错误挡在推送前。
#
# 用法：
#   bash scripts/preflight.sh                        # 检查 FavouriteBilibili/ 下全部 swift
#   bash scripts/preflight.sh A.swift B.swift         # 只检查指定文件
#
# 检查项：
#   1. 每个 .swift 是否在 project.pbxproj 里登记（正常应出现 4 次：BuildFile / FileReference / group / Sources）
#   2. 花括号 / 圆括号 / 方括号是否配平（正确跳过普通字符串、raw string #"…"#、多行字符串、注释）
#   3. 实例上下文裸用 static 成员（Swift 会报 static member cannot be used on instance）
#   4. 形参遮蔽同名 static func 却按裸名调用（Swift 会报 cannot call value of non-function type）
#
# 3/4 是启发式：靠「类型名 → 成员」的静态表 + 作用域栈判断，跨文件 extension 或复杂泛型可能漏报，
# 但不会把「已经写了 Self.」的代码误报。确实需要放过某一行时，在行尾加注释 `// preflight-ignore`。

set -uo pipefail

# 固定成 C locale（按字节处理），不要删：
#   macOS 自带的 awk（one-true-awk）在 UTF-8 locale 下会把每条记录转成宽字符，
#   substr / length 一旦切到某个多字节序列（中文注释、中文提示语）的中间，
#   它就 FATAL「towc: multibyte conversion failure」，于是 preflight 在 CI 上
#   因为解释器自身的问题报失败——和 Swift 代码毫无关系。
#   本脚本只关心 ASCII 结构字符（{ } ( ) " # /），按字节扫描与按字符扫描等价，
#   固定 locale 之后 macOS / Linux / Windows Git Bash 三处行为完全一致。
export LC_ALL=C LANG=C

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
PBX="$ROOT/FavouriteBilibili.xcodeproj/project.pbxproj"

FILES=()
if [ $# -gt 0 ]; then
  FILES=("$@")
else
  while IFS= read -r f; do FILES+=("$f"); done < <(find "$ROOT/FavouriteBilibili" -name '*.swift' | sort)
fi

if [ ${#FILES[@]} -eq 0 ]; then
  echo "没有找到 swift 文件。" >&2
  exit 1
fi

status=0

# ---------------------------------------------------------------- 1. pbxproj 登记
# PREFLIGHT_PBX_FROM_INDEX=1 时用「暂存区里的 pbxproj」判断，供 pre-commit 使用：
# 这样「加了 swift 却忘了把 pbxproj 一起 add」也能拦住，而不是看完工作区就说没事。
PBX_FROM_INDEX=0
if [ "${PREFLIGHT_PBX_FROM_INDEX:-0}" = "1" ] && git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
  PBX_FROM_INDEX=1
  PBX_TEXT=$(git -C "$ROOT" show ":FavouriteBilibili.xcodeproj/project.pbxproj" 2>/dev/null || true)
fi

count_refs() {
  if [ "$PBX_FROM_INDEX" = "1" ]; then
    printf '%s\n' "$PBX_TEXT" | grep -c -F "$1" || true
  else
    grep -c -F "$1" "$PBX" || true
  fi
}

if [ "$PBX_FROM_INDEX" = "1" ] || [ -f "$PBX" ]; then
  for f in "${FILES[@]}"; do
    base=$(basename "$f")
    n=$(count_refs "$base")
    if [ "$n" -eq 0 ]; then
      printf '%s: 未登记到 project.pbxproj —— PBXBuildFile / PBXFileReference / group children / PBXSourcesBuildPhase 四处都要补，否则 CI 报找不到符号\n' "$base"
      status=1
    elif [ "$n" -lt 4 ]; then
      printf '%s: project.pbxproj 里只出现 %s 次（正常 4 次），可能漏了某一处\n' "$base" "$n"
      status=1
    fi
  done
fi

# ---------------------------------------------------------------- 2~4. 作用域与配平
# 整个检查是单个 awk 程序：先扫一遍收集「类型 → 静态/实例成员」，再逐行做作用域分析。
# 不用临时文件，也不用 -v 传路径（Windows 路径里的反斜杠会被 awk 当转义）。
awk -f "$ROOT/scripts/preflight.awk" "${FILES[@]}"
rc=$?
# 区分「查出问题」（awk 退出 1）和「awk 自己崩了」（退出 >1）：
# 后者多半是解释器/locale 的问题，报错里会带 awk: 前缀，别当成代码问题去改 Swift。
if [ $rc -eq 1 ]; then
  status=1
elif [ $rc -gt 1 ]; then
  echo "preflight: awk 解释器自身报错（退出码 $rc），以上面 'awk:' 开头的行才是原因。" >&2
  awk_crashed=1
  status=1
fi

echo
if [ $status -eq 0 ]; then
  echo "可以推送（启发式检查仍不能替代编译；重命名类型、跨文件 extension 时建议人眼再扫一遍）。"
elif [ "${awk_crashed:-0}" = "1" ]; then
  echo "preflight 没能跑完：awk 解释器自身出错，不是 Swift 代码的问题（详见上方 awk: 行）。" >&2
else
  echo "preflight 未通过，修完再推，别白扔一次 Actions 构建。" >&2
fi
exit $status
