#!/usr/bin/env bash
# 开发环境：读取某个手机号最新一条未使用的短信验证码（make devstack-up 起的 mistake-pg）。
# 用法：先在登录页点「获取验证码」，再运行 scripts/dev-sms-code.sh 13800001212
# macOS App 的 DEBUG 构建里「填入开发验证码」按钮也调用这个脚本。
set -euo pipefail

PATH="/usr/local/bin:/opt/homebrew/bin:/Applications/Docker.app/Contents/Resources/bin:$PATH"
phone="${1:-}"
if [[ ! "$phone" =~ ^[0-9]{11}$ ]]; then
  echo "用法：$0 <11 位手机号>" >&2
  exit 2
fi

docker exec -i mistake-pg psql -U postgres -d mistakes_dev -tAc \
  "SELECT code FROM sms_codes WHERE phone='${phone}' AND consumed_at IS NULL AND expires_at>now() ORDER BY id DESC LIMIT 1"
