#!/usr/bin/env bash
# Preflight check: run before install.sh. Read-only, changes nothing.
# Exit 0 = ready to install; exit 1 = blockers listed.
set -uo pipefail
FAIL=0
ok(){ echo "  [OK] $*"; }
bad(){ echo "  [缺] $*"; FAIL=1; }
warn(){ echo "  [注意] $*"; }

echo "== 系统 =="
case "$(uname -m)" in
  aarch64|arm64|x86_64|armv7l|armv6l) ok "架构 $(uname -m) 受支持" ;;
  *) bad "架构 $(uname -m) 不受支持（需 arm64/amd64/armv7/armv6）" ;;
esac
[ "$(uname -s)" = "Linux" ] && ok "Linux" || bad "不是 Linux（本项目面向常开 Linux 设备）"

echo "== 依赖命令 =="
for c in bash curl python3 flock crontab tar; do
  command -v "$c" >/dev/null 2>&1 && ok "$c" || bad "$c 未安装（Debian/Ubuntu: sudo apt install curl cron util-linux python3）"
done

echo "== 网络 =="
[ "$(curl -s -m 10 -o /dev/null -w '%{http_code}' https://api.cloudflare.com/client/v4/ 2>/dev/null)" != "000" ] \
  && ok "可达 Cloudflare API" || bad "连不上 api.cloudflare.com（检查网络/代理）"
curl -fsS -m 10 -o /dev/null https://github.com 2>/dev/null \
  && ok "可达 GitHub（install.sh 要下载测速工具）" || bad "连不上 github.com（可手动下载 cfst 放到安装目录）"

echo "== 常开条件 =="
warn "本项目假设设备 7x24 常开且凌晨 4 点有网；设备关机/休眠则当天不更新（不影响已有 DNS）"
UP=$(awk '{print int($1/3600)}' /proc/uptime 2>/dev/null || echo "?")
echo "  当前已运行 ${UP} 小时（参考）"

echo "== 配置（若已存在）=="
CFG="$HOME/cfst-dns-updater/config.env"
if [ -f "$CFG" ]; then
  # shellcheck disable=SC1090
  . "$CFG"
  [ -n "${CF_API_TOKEN:-}" ] && ok "CF_API_TOKEN 已填" || bad "CF_API_TOKEN 为空"
  [ -n "${ZONE_ID:-}" ] && ok "ZONE_ID 已填" || bad "ZONE_ID 为空"
  [ -n "${RECORD_NAME:-}" ] && ok "RECORD_NAME=$RECORD_NAME" || bad "RECORD_NAME 为空"
  [ -n "${BARK_KEY:-}" ] && ok "BARK_KEY 已填（推送开启）" || warn "BARK_KEY 为空（无推送，核心功能不受影响）"
  if [ -n "${CF_API_TOKEN:-}" ] && [ -n "${ZONE_ID:-}" ] && [ -n "${RECORD_NAME:-}" ]; then
    RESP=$(curl -s -m 15 -H "Authorization: Bearer ${CF_API_TOKEN}" \
      "https://api.cloudflare.com/client/v4/zones/${ZONE_ID}/dns_records?type=A&name=${RECORD_NAME}")
    if printf '%s' "$RESP" | python3 -c 'import json,sys; d=json.load(sys.stdin); r=d.get("result") or []; sys.exit(0 if r else 1)' 2>/dev/null; then
      ok "Cloudflare API 验证通过，A 记录 $RECORD_NAME 存在"
    else
      bad "API 验证失败：token 权限/Zone ID/记录名有一项不对，或 A 记录尚未创建"
    fi
  fi
else
  warn "尚无 config.env（install.sh 会生成模板，填好后再跑一次本脚本验证）"
fi

echo
if [ "$FAIL" = 0 ]; then echo "预检通过，可以 ./install.sh"; else echo "有缺项，先解决上面 [缺] 的再装"; fi
exit "$FAIL"
