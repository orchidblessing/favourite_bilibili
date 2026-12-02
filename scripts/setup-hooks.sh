#!/usr/bin/env bash
#
# 启用仓库自带的 git hook（提交前静态自查）。
#
# 用法：
#   bash scripts/setup-hooks.sh
#
# 做的事：
#   chmod +x scripts/git-hooks/pre-commit
#   git config --local core.hooksPath scripts/git-hooks
#
# 注意：
#   - 只写 --local 配置，不影响其它仓库；但 core.hooksPath 会接管整个 hooks 目录，
#     如果你自己在 .git/hooks 里放了别的钩子，需要把那个文件挪到 scripts/git-hooks/ 下。
#   - 取消：git config --local --unset core.hooksPath
#   - 临时跳过某次提交：git commit --no-verify 或 PREFLIGHT_SKIP=1 git commit ...

set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
HOOK="$ROOT/scripts/git-hooks/pre-commit"

if [ ! -f "$HOOK" ]; then
  echo "找不到 $HOOK" >&2
  exit 1
fi

chmod +x "$HOOK" 2>/dev/null || true
git -C "$ROOT" config --local core.hooksPath scripts/git-hooks

echo "已启用 pre-commit 钩子：core.hooksPath = $(git -C "$ROOT" config --local core.hooksPath)"
echo "提交时会对暂存的 swift 文件跑 scripts/preflight.sh；跳过用 --no-verify。"
