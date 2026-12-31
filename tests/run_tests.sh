#!/usr/bin/env bash
set -uo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
UPDATE_SOURCE="${UPDATE_SH:-"$SCRIPT_DIR/../update.sh"}"

if [[ ! -f "$UPDATE_SOURCE" ]]; then
  printf 'FAIL: update.sh not found: %s\n' "$UPDATE_SOURCE"
  exit 1
fi

WORK_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/run-tests.XXXXXX")" || {
  printf 'FAIL: could not create temporary directory\n'
  exit 1
}
trap 'rm -rf -- "$WORK_ROOT"' EXIT

cat >"$WORK_ROOT/curl-bin-curl" <<'CURL_STUB'
#!/usr/bin/env bash
set -uo pipefail

method=GET
data=''
next=''
for arg in "$@"; do
  if [[ "$next" == method ]]; then
    method="${arg^^}"
    next=''
    continue
  elif [[ "$next" == data ]]; then
    data="$arg"
    next=''
    continue
  fi

  case "$arg" in
    -X|--request) next=method ;;
    -X?*) method="${arg#-X}"; method="${method^^}" ;;
    --request=*) method="${arg#*=}"; method="${method^^}" ;;
    -d|--data|--data-raw|--data-binary) next=data ;;
    --data=*|--data-raw=*|--data-binary=*) data="${arg#*=}" ;;
  esac
done

if [[ "$method" == PATCH ]]; then
  printf '%s\n' "$data" > .curl_patch_payload
  target="$(printf '%s' "$data" | sed -n 's/.*"content"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
  printf '%s\n' "$target" > .curl_patch_ip
  printf '{"success":true,"result":{"content":"%s"}}\n' "$target"
elif [[ "${TEST_TOKEN_INVALID:-0}" == 1 ]]; then
  printf '{"success":false,"errors":[{"code":10000,"message":"Invalid token"}],"result":[]}\n'
else
  printf '{"success":true,"result":[{"id":"test-rec-id","content":"%s","type":"A","name":"%s"}]}\n' \
    "${TEST_DNS_IP:-192.0.2.10}" "${RECORD_NAME:-example.com}"
fi
CURL_STUB
chmod +x "$WORK_ROOT/curl-bin-curl"
mkdir -p "$WORK_ROOT/bin"
mv "$WORK_ROOT/curl-bin-curl" "$WORK_ROOT/bin/curl"

cat >"$WORK_ROOT/cfst.stub" <<'CFST_STUB'
#!/usr/bin/env bash
set -uo pipefail

is_defender=0
out=''
prev=''
for arg in "$@"; do
  [[ "$prev" == -o ]] && out="$arg"
  case "$arg" in
    -ip|--ip) is_defender=1 ;;
  esac
  prev="$arg"
done
[[ -n "$out" ]] || out=/dev/stdout

{
  printf 'IP,已发送,已接收,丢包率,平均延迟,下载速度,地区码\n'
  if (( is_defender )); then
    if [[ "${TEST_DEFENDER_NO_RESULT:-0}" != 1 ]]; then
      printf '%s,20,20,%s,%s,%s,%s\n' \
        "${TEST_DNS_IP:-192.0.2.10}" \
        "${TEST_DEFENDER_LOSS:-0}" \
        "${TEST_DEFENDER_LATENCY:-100}" \
        "${TEST_DEFENDER_DOWNLOAD:-10}" \
        "${TEST_DEFENDER_REGION:-HKG}"
    fi
  elif [[ "${TEST_ALL_TIERS_NO_QUALIFIED:-0}" != 1 ]]; then
    printf '%s,20,20,%s,%s,%s,%s\n' \
      "${TEST_CHALLENGER_IP:-192.0.2.20}" \
      "${TEST_CHALLENGER_LOSS:-0}" \
      "${TEST_CHALLENGER_LATENCY:-100}" \
      "${TEST_CHALLENGER_DOWNLOAD:-10}" \
      "${TEST_CHALLENGER_REGION:-HKG}"
  fi
} > "$out"
CFST_STUB
chmod +x "$WORK_ROOT/cfst.stub"

case_ok=1
case_reason=''
case_dir=''

assert_true() {
  if [[ "$1" != true ]]; then
    case_ok=0
    case_reason="${case_reason:+$case_reason; }$2"
  fi
}

run_case() {
  local name="$1"
  local dns_ip="$2"
  local challenger_ip="$3"
  local challenger_region="$4"
  local challenger_latency="$5"
  local challenger_download="$6"
  local challenger_loss="$7"
  local defender_region="$8"
  local defender_latency="$9"
  local defender_download="${10}"
  local defender_loss="${11}"
  local defender_no_result="${12}"
  local no_qualified="${13}"
  local token_invalid="${14}"

  case_dir="$WORK_ROOT/$name"
  mkdir -p "$case_dir"
  cp -- "$UPDATE_SOURCE" "$case_dir/update.sh"
  cp -- "$WORK_ROOT/cfst.stub" "$case_dir/cfst"
  chmod +x "$case_dir/cfst"

  cat >"$case_dir/config.env" <<'CONFIG'
CF_API_TOKEN=test-token
ZONE_ID=test-zone
RECORD_NAME=example.com
BARK_KEY=test-bark-key
PREFERRED_COLO=HKG
PREFERRED_REGION=HKG
CFST_PREFERRED_COLO=HKG
CONFIG

  (
    cd -- "$case_dir" || exit 99
    if env \
      PATH="$WORK_ROOT/bin:$PATH" \
      TEST_DNS_IP="$dns_ip" \
      TEST_CHALLENGER_IP="$challenger_ip" \
      TEST_CHALLENGER_REGION="$challenger_region" \
      TEST_CHALLENGER_LATENCY="$challenger_latency" \
      TEST_CHALLENGER_DOWNLOAD="$challenger_download" \
      TEST_CHALLENGER_LOSS="$challenger_loss" \
      TEST_DEFENDER_REGION="$defender_region" \
      TEST_DEFENDER_LATENCY="$defender_latency" \
      TEST_DEFENDER_DOWNLOAD="$defender_download" \
      TEST_DEFENDER_LOSS="$defender_loss" \
      TEST_DEFENDER_NO_RESULT="$defender_no_result" \
      TEST_ALL_TIERS_NO_QUALIFIED="$no_qualified" \
      TEST_TOKEN_INVALID="$token_invalid" \
      ./update.sh >run.log 2>&1
    then
      printf '0\n' >.exit_code
    else
      printf '%s\n' "$?" >.exit_code
    fi
  )
}

failed_cases=0
finish_case() {
  local name="$1"
  if (( case_ok )); then
    printf 'PASS: %s\n' "$name"
  else
    printf 'FAIL: %s — %s\n' "$name" "$case_reason"
    failed_cases=$((failed_cases + 1))
  fi
}

has_patch() {
  [[ -f "$case_dir/.curl_patch_ip" ]]
}

patch_is() {
  [[ -f "$case_dir/.curl_patch_ip" ]] &&
    [[ "$(cat "$case_dir/.curl_patch_ip")" == "$1" ]]
}

has_bark_text() {
  local text="$1"
  find "$case_dir" -type f -name bark_pending -print0 2>/dev/null |
    xargs -0 -r grep -Fq -- "$text"
}

case_ok=1; case_reason=''
run_case 'defender-retained' '192.0.2.10' '192.0.2.20' 'HKG' 150 10 0 HKG 100 10 0 0 0 0
assert_true "$([[ "$(cat "$case_dir/.exit_code")" == 0 ]] && echo true || echo false)" 'update.sh exit code was not 0'
assert_true "$(! has_patch && echo true || echo false)" 'unexpected PATCH'
assert_true "$(has_bark_text '卫冕成功' && echo true || echo false)" 'bark_pending did not contain 卫冕成功'
finish_case '卫冕保留'

case_ok=1; case_reason=''
run_case 'challenger-wins-latency' '192.0.2.10' '192.0.2.21' 'HKG' 100 10 0 HKG 150 10 0 0 0 0
assert_true "$([[ "$(cat "$case_dir/.exit_code")" == 0 ]] && echo true || echo false)" 'update.sh exit code was not 0'
assert_true "$(patch_is '192.0.2.21' && echo true || echo false)" 'PATCH did not target the challenger IP'
finish_case '挑战者延迟明显胜出'

case_ok=1; case_reason=''
run_case 'defender-packet-loss' '192.0.2.10' '192.0.2.22' 'HKG' 150 10 0 HKG 100 10 2 0 0 0
assert_true "$([[ "$(cat "$case_dir/.exit_code")" == 0 ]] && echo true || echo false)" 'update.sh exit code was not 0'
assert_true "$(patch_is '192.0.2.22' && echo true || echo false)" 'PATCH did not target the challenger IP'
finish_case '卫冕者丢包超标'

case_ok=1; case_reason=''
run_case 'defender-loses-region' '192.0.2.10' '192.0.2.23' 'HKG' 100 10 0 FRA 100 10 0 0 0 0
assert_true "$([[ "$(cat "$case_dir/.exit_code")" == 0 ]] && echo true || echo false)" 'update.sh exit code was not 0'
assert_true "$(patch_is '192.0.2.23' && echo true || echo false)" 'PATCH did not target the challenger IP'
finish_case '卫冕者输偏好地区'

case_ok=1; case_reason=''
run_case 'defender-no-result' '192.0.2.10' '192.0.2.24' 'HKG' 100 10 0 HKG 100 10 0 1 0 0
assert_true "$([[ "$(cat "$case_dir/.exit_code")" == 0 ]] && echo true || echo false)" 'update.sh exit code was not 0'
assert_true "$(patch_is '192.0.2.24' && echo true || echo false)" 'PATCH did not target the challenger IP'
finish_case '卫冕测速无结果'

case_ok=1; case_reason=''
run_case 'already-current' '192.0.2.25' '192.0.2.25' 'HKG' 100 10 0 HKG 100 10 0 0 0 0
assert_true "$([[ "$(cat "$case_dir/.exit_code")" == 0 ]] && echo true || echo false)" 'update.sh exit code was not 0'
assert_true "$(! has_patch && echo true || echo false)" 'unexpected PATCH for already-current IP'
finish_case '同IP已最新'

case_ok=1; case_reason=''
run_case 'no-qualified-candidates' '192.0.2.10' '192.0.2.26' 'HKG' 100 10 0 HKG 100 10 0 0 1 0
assert_true "$([[ "$(cat "$case_dir/.exit_code")" == 0 ]] && echo true || echo false)" 'update.sh exit code was not 0'
assert_true "$(! has_patch && echo true || echo false)" 'unexpected PATCH when no tier qualified'
alert_found=false
if grep -Eiq '告警|警告|无合格|没有合格|未找到|保留DNS|candidate|qualified' "$case_dir/run.log"; then
  alert_found=true
fi
if find "$case_dir" -type f -name bark_pending -print0 2>/dev/null |
  xargs -0 -r grep -Eiq '告警|警告|无合格|没有合格|未找到|保留DNS|candidate|qualified'; then
  alert_found=true
fi
assert_true "$alert_found" 'no alert found in output or bark_pending'
finish_case '三档无合格保留DNS并告警'

case_ok=1; case_reason=''
run_case 'invalid-token' '192.0.2.10' '192.0.2.27' 'HKG' 100 10 0 HKG 100 10 0 0 0 1
assert_true "$([[ "$(cat "$case_dir/.exit_code")" != 0 ]] && echo true || echo false)" 'expected a non-zero exit code'
assert_true "$(! has_patch && echo true || echo false)" 'unexpected PATCH for invalid token'
finish_case 'token无效'

printf '结果: %d 通过, %d 失败\n' "$((8 - failed_cases))" "$failed_cases"
(( failed_cases == 0 ))
