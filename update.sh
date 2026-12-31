#!/usr/bin/env bash
# cfst-dns-updater: daily Cloudflare preferred-IP selection -> DNS A record update.
# Core function has zero notification dependency; Bark push is an optional enhancement.
set -uo pipefail
cd "$(dirname "$0")" || exit 1
exec 9>/tmp/cfst-dns-updater.lock
flock -n 9 || { echo "$(date '+%F %T') previous run still going, skip"; exit 0; }

# --- config (config.env next to this script, chmod 600) ---
# Required: CF_API_TOKEN, ZONE_ID, RECORD_NAME
# Optional: BARK_KEY (empty = no push), TTL (default 300), PREFERRED_COLO (default HKG, empty = skip tier 1)
[ -f ./config.env ] || { echo "config.env missing, copy config.example.env first"; exit 1; }
# shellcheck disable=SC1091
. ./config.env
for v in CF_API_TOKEN ZONE_ID RECORD_NAME; do
  [ -n "${!v:-}" ] || { echo "config.env missing $v"; exit 1; }
done
TTL="${TTL:-300}"
PREFERRED_COLO="${PREFERRED_COLO-HKG}"
LOG="./cfst.log"
log(){ echo "$(date '+%F %T') $*" | tee -a "$LOG" >&2; }

bark(){ # $1=title $2=body ; queue only, bark-send.sh delivers at a civilized hour
  [ -n "${BARK_KEY:-}" ] || return 0
  printf '%s\t%s\n' "$1" "$2" > ./bark_pending
}
colo_name(){ case "$1" in HKG) echo 香港;; FRA) echo 法兰克福;; LHR) echo 伦敦;; NRT) echo 东京;; SIN) echo 新加坡;; ICN) echo 首尔;; LAX) echo 洛杉矶;; SJC) echo 圣何塞;; *) echo "$1";; esac; }

first_ip(){ # $1=csv -> "ip colo latency speed" of first valid row
  python3 - "$1" <<'PY'
import csv,sys,re,ipaddress
try:
    rows=list(csv.reader(open(sys.argv[1],encoding='utf-8-sig')))
except Exception:
    sys.exit(0)
for r in rows[1:]:
    if r and re.fullmatch(r'(\d{1,3}\.){3}\d{1,3}', r[0].strip()):
        try: ipaddress.IPv4Address(r[0].strip())
        except ValueError: continue
        print(r[0].strip(), (r[6].strip() if len(r)>6 else '?'),
              (r[4].strip() if len(r)>4 else '?'), (r[5].strip() if len(r)>5 else '?'),
              (r[3].strip() if len(r)>3 else '?'))
        break
PY
}

run_tier(){ # $1=label, rest=cfst args
  local label="$1"; shift
  rm -f result.csv
  log "测速开始 [$label]: cfst $*"
  timeout 1800 ./cfst "$@" -o result.csv >/dev/null 2>&1
  local got; got="$(first_ip result.csv)"
  if [ -n "$got" ]; then log "[$label] 选中: $got"; echo "$label $got"; return 0; fi
  log "[$label] 无合格 IP"
  return 1
}

# 三档策略，丢包优先：先比丢包，再比延迟，最后比下载。
# 严格档门槛: 丢包<=1% 延迟<=200ms 下载>=3MB/s; 放宽档: 丢包<=5% 延迟<=300ms 下载>=1MB/s
# --- current DNS record (champion) ---
API="https://api.cloudflare.com/client/v4/zones/${ZONE_ID}/dns_records"
RESP="$(curl -s --connect-timeout 10 --max-time 30 -H "Authorization: Bearer ${CF_API_TOKEN}" "${API}?type=A&name=${RECORD_NAME}")"
read -r REC_ID CUR_IP < <(printf '%s' "$RESP" | python3 -c '
import json,sys
d=json.load(sys.stdin)
r=(d.get("result") or [{}])[0]
print(r.get("id",""), r.get("content",""))')
if [ -z "$REC_ID" ]; then
  log "查不到 A 记录或 token 无效"
  bark "今日优选告警" "查不到 A 记录或 token 无效"
  exit 1
fi
log "当前 DNS: ${CUR_IP:-无}（卫冕者）"

SEL=""
if [ -n "$PREFERRED_COLO" ]; then
  SEL="$(run_tier "${PREFERRED_COLO}严格" -httping -cfcolo "$PREFERRED_COLO" -n 80 -t 20 -tl 200 -tlr 0.01 -sl 3 -dn 10 -dt 10)" || SEL=""
fi
[ -n "$SEL" ] || SEL="$(run_tier '全球严格' -httping -n 80 -t 20 -tl 200 -tlr 0.01 -sl 3 -dn 10 -dt 10)" || SEL=""
[ -n "$SEL" ] || SEL="$(run_tier '全球放宽' -httping -n 80 -t 20 -tl 300 -tlr 0.05 -sl 1 -dn 10 -dt 10)" || SEL=""
if [ -z "$SEL" ]; then
  log "三档均无合格 IP，保留现有 DNS 不动"
  bark "今日优选告警" "三档均无合格 IP，DNS 保留不变"
  exit 0
fi
TIER="${SEL%% *}"; REST="${SEL#* }"; NEW_IP="${REST%% *}"; DETAIL="${REST#* }"
read -r COLO LAT SPD LOSS <<<"$DETAIL"

# --- champion challenge ---
# cfst samples one random IP per /24 each run, so today's winner is only the
# best of today's sample and can be worse than yesterday's pick (negative
# optimization). Re-test the incumbent under identical conditions; it keeps
# the seat unless it fails the strict bar, loses the preferred-colo tier, or
# the challenger is >20% lower latency.
KEEP=""
if [ -n "$CUR_IP" ] && [ "$CUR_IP" != "$NEW_IP" ]; then
  rm -f champ.csv
  log "卫冕测速: $CUR_IP"
  timeout 600 ./cfst -httping -ip "${CUR_IP}/32" -n 1 -t 20 -dn 1 -dt 10 -o champ.csv >/dev/null 2>&1
  CHAMP="$(first_ip champ.csv)"
  if [ -n "$CHAMP" ]; then
    read -r _ C_COLO C_LAT C_SPD C_LOSS <<<"$CHAMP"
    log "卫冕者成绩: $CUR_IP $C_COLO 延迟${C_LAT}ms 下载${C_SPD}MB/s 丢包${C_LOSS}"
    KEEP="$(python3 - "$TIER" "$PREFERRED_COLO" "$COLO" "$LAT" "$C_COLO" "$C_LAT" "$C_SPD" "$C_LOSS" <<'PYEOF'
import sys,math
tier,pref,colo,lat,c_colo,c_lat,c_spd,c_loss=sys.argv[1:9]
try:
    lat,c_lat,c_spd=float(lat),float(c_lat),float(c_spd)
    c_loss=float(c_loss.strip('%'))/100 if '%' in c_loss else float(c_loss)
except ValueError:
    print(""); sys.exit(0)
strict = all(math.isfinite(x) for x in (lat,c_lat,c_spd,c_loss)) and c_loss>=0 and c_lat>0 and c_spd>=0 and c_loss<=0.01 and c_lat<=200 and c_spd>=3
colo_ok = not (pref and tier==pref+"严格" and c_colo!=pref)
clearly_better = lat < c_lat*0.8
print("keep" if (strict and colo_ok and not clearly_better) else "")
PYEOF
)"
  else
    log "卫冕者测速无结果（可能已失效），换新"
  fi
fi
if [ "$KEEP" = "keep" ]; then
  log "卫冕成功: 保留 $CUR_IP，挑战者 $NEW_IP 未明显胜出"
  bark "今日优选 · $(colo_name "$C_COLO")" "$CUR_IP · 延迟${C_LAT}ms · 下载${C_SPD}MB/s · 卫冕成功"
  exit 0
fi
TITLE="今日优选 · $(colo_name "$COLO")"
BODY="$NEW_IP · 延迟${LAT}ms · 下载${SPD}MB/s · ${TIER}档"
if [ "$CUR_IP" = "$NEW_IP" ]; then
  log "已是最新 $NEW_IP，无需更新"
  bark "$TITLE" "$BODY · 已是最新"
  exit 0
fi

# --- Cloudflare DNS update ---
RESP="$(curl -s --connect-timeout 10 --max-time 30 -X PATCH -H "Authorization: Bearer ${CF_API_TOKEN}" -H 'Content-Type: application/json' \
  "${API}/${REC_ID}" \
  -d "{\"type\":\"A\",\"name\":\"${RECORD_NAME}\",\"content\":\"${NEW_IP}\",\"ttl\":${TTL},\"proxied\":false}")"
if printf '%s' "$RESP" | python3 -c 'import json,sys; sys.exit(0 if json.load(sys.stdin).get("success") else 1)'; then
  log "DNS 已更新: ${CUR_IP} -> ${NEW_IP} (TTL ${TTL})"
  bark "$TITLE" "$BODY"
else
  log "DNS 更新失败"
  bark "今日优选告警" "DNS 更新失败，选中 $NEW_IP"
  exit 1
fi
