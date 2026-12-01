#!/usr/bin/env bash
#
# 为当前仓库设置「匿名提交身份」（GitHub noreply 邮箱）。
#
# 为什么需要这个脚本：
#   本仓库是公开仓库，commit 的作者姓名 / 邮箱会永久公开。
#   换一台电脑（尤其是公司的电脑）开发时，全局 git 身份多半是工作邮箱，
#   clone 完直接 commit 就会把工作邮箱写进公开历史，事后只能重写历史。
#
# 用法：
#   bash scripts/setup-git-identity.sh            # 从 origin 自动推断 GitHub 用户名
#   bash scripts/setup-git-identity.sh <用户名>    # 手动指定
#
# 注意：只写 --local 配置，不会动你的全局身份。

set -euo pipefail

OWNER="${1:-}"

if [ -z "$OWNER" ]; then
    REMOTE_URL="$(git remote get-url origin 2>/dev/null || true)"

    case "$REMOTE_URL" in
        git@github.com:*)       OWNER="${REMOTE_URL#git@github.com:}" ;;
        ssh://git@github.com/*) OWNER="${REMOTE_URL#ssh://git@github.com/}" ;;
        https://github.com/*)   OWNER="${REMOTE_URL#https://github.com/}" ;;
        *)                      OWNER="" ;;
    esac

    OWNER="${OWNER%%/*}"
    OWNER="${OWNER%.git}"
fi

if [ -z "$OWNER" ]; then
    echo "无法从 origin 推断 GitHub 用户名。请手动指定：" >&2
    echo "  bash scripts/setup-git-identity.sh <你的GitHub用户名>" >&2
    exit 1
fi

# 尝试取 GitHub 数字 ID，拼成标准 noreply 地址（这种形式能关联账号与贡献计数）。
# 取不到就降级成 <用户名>@users.noreply.github.com，同样不暴露真实邮箱。
NUMERIC_ID=""
if command -v curl >/dev/null 2>&1; then
    NUMERIC_ID="$(
        curl -sS --max-time 8 "https://api.github.com/users/${OWNER}" 2>/dev/null \
            | tr ',' '\n' \
            | grep -E '^[[:space:]]*"id"' \
            | head -n 1 \
            | grep -o '[0-9]\+' \
            || true
    )"
fi

if [ -n "$NUMERIC_ID" ]; then
    EMAIL="${NUMERIC_ID}+${OWNER}@users.noreply.github.com"
else
    EMAIL="${OWNER}@users.noreply.github.com"
fi

git config --local user.name "$OWNER"
git config --local user.email "$EMAIL"

echo "已设置本仓库的提交身份（--local，不影响全局）："
echo "  user.name  = $OWNER"
echo "  user.email = $EMAIL"
echo
echo "提示："
echo "  1. 这是匿名邮箱，不会暴露真实姓名或公司邮箱。"
echo "  2. 如果邮箱是不带数字 ID 的形式，提交不会关联到你的 GitHub 头像；"
echo "     ID 可以在 GitHub → Settings → Emails 里查到。"
echo "  3. 已经提交但还没推送的历史，可以用："
echo "       git commit --amend --reset-author --no-edit"
echo "  4. 提交前自查："
echo "       git log --format='%an <%ae>' -5"
