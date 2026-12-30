#!/usr/bin/env bash
# Optional enhancement: deliver the queued Bark push (queued by update.sh at 04:00,
# delivered by cron at 08:00 so nobody gets woken up). No BARK_KEY = silent no-op.
set -uo pipefail
cd "$(dirname "$0")" || exit 1
[ -f ./bark_pending ] || exit 0
[ -f ./config.env ] || exit 0
# shellcheck disable=SC1091
. ./config.env
[ -n "${BARK_KEY:-}" ] || { rm -f ./bark_pending; exit 0; }
IFS=$'\t' read -r TITLE BODY < ./bark_pending
BARK_TITLE="$TITLE" BARK_BODY="$BODY" BARK_KEY="$BARK_KEY" python3 - <<'PY' && rm -f ./bark_pending
import json,os,urllib.request
data=json.dumps({"device_key":os.environ["BARK_KEY"],"title":os.environ["BARK_TITLE"],
                 "body":os.environ["BARK_BODY"],"group":"cfst"}).encode()
req=urllib.request.Request("https://api.day.app/push",data=data,
                           headers={"Content-Type":"application/json"})
urllib.request.urlopen(req,timeout=15).read()
PY
