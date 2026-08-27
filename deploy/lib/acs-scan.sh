#!/usr/bin/env bash
# Create or update an ACS compliance scan schedule (daily at a configured time).

apply_acs_daily_scan() {
  local scan_name="${ACS_SCAN_NAME:-daily-compliance}"
  local scan_hour="${ACS_SCAN_HOUR:-17}"
  local scan_minute="${ACS_SCAN_MINUTE:-0}"
  local scan_tz="${ACS_SCAN_TIMEZONE:-UTC}"
  local cluster_name="${ACS_CLUSTER_NAME:-$CLUSTER_NAME}"
  local scan_profiles="${ACS_SCAN_PROFILES:-}"
  local wait_interval="${WAIT_INTERVAL:-30}"
  local wait_seconds="${WAIT_SECONDS:-1800}"

  _acs_log() { printf '[acs-daily-scan] %s\n' "$*" >&2; }
  _acs_die() { printf '[acs-daily-scan] ERROR: %s\n' "$*" >&2; exit 1; }

  scan_time_to_utc() {
    local hour="$1" minute="$2" tz="$3"
    python3 - "$hour" "$minute" "${tz:-}" <<'PY'
import sys
from datetime import datetime, timezone

hour, minute, tzname = sys.argv[1], sys.argv[2], sys.argv[3]
if not tzname:
    print(int(hour), int(minute))
    raise SystemExit(0)
try:
    from zoneinfo import ZoneInfo
except ImportError:
    sys.stderr.write("python zoneinfo is required to convert %s to UTC\n" % tzname)
    raise SystemExit(1)
local = datetime.now(ZoneInfo(tzname)).replace(
    hour=int(hour), minute=int(minute), second=0, microsecond=0
)
utc = local.astimezone(timezone.utc)
print(utc.hour, utc.minute)
PY
  }

  central_api() {
    local method="$1" path="$2"
    shift 2
    curl -sk -X "$method" \
      -H "Authorization: Bearer ${ACS_API_TOKEN}" \
      -H "Content-Type: application/json" \
      "$@" \
      "https://${CENTRAL_HOST}${path}"
  }

  get_api_token() {
    local pass token_name
    pass="$("$OC" get secret central-htpasswd -n stackrox -o jsonpath='{.data.password}' | base64 -d)"
    token_name="day2-${scan_name}-$(date +%s)"
    ACS_API_TOKEN="$(curl -sk -u "admin:${pass}" \
      "https://${CENTRAL_HOST}/v1/apitokens/generate" \
      -H 'Content-Type: application/json' \
      -d "{\"name\":\"${token_name}\",\"roles\":[\"Admin\"]}" \
      | python3 -c 'import sys,json; print(json.load(sys.stdin)["token"])')"
  }

  get_cluster_id() {
    central_api GET /v1/clusters | ACS_CLUSTER_NAME="$cluster_name" python3 -c "
import json, os, sys
name = os.environ['ACS_CLUSTER_NAME']
clusters = json.load(sys.stdin).get('clusters', [])
for cluster in clusters:
    if cluster.get('name') == name:
        print(cluster.get('id', ''))
        raise SystemExit(0)
if len(clusters) == 1:
    print(clusters[0].get('id', ''))
"
  }

  wait_for_cluster() {
    _acs_log "Waiting for cluster '${cluster_name}' to register in ACS (up to ${wait_seconds}s)..."
    local end=$((SECONDS + wait_seconds)) id
    while (( SECONDS < end )); do
      id="$(get_cluster_id || true)"
      if [[ -n "$id" ]]; then
        _acs_log "Found ACS cluster id ${id}"
        printf '%s' "$id"
        return 0
      fi
      _acs_log "Cluster '${cluster_name}' not in ACS yet; retrying in ${wait_interval}s..."
      sleep "$wait_interval"
    done
    _acs_die "cluster '${cluster_name}' not found in ACS"
  }

  select_profiles() {
    local cluster_id="$1"
    if [[ -n "$scan_profiles" ]]; then
      printf '%s' "$scan_profiles" | tr ',' '\n' | sed '/^$/d' | python3 -c 'import json,sys; print(json.dumps([l.strip() for l in sys.stdin if l.strip()]))'
      return 0
    fi

    local path body
    for path in \
      "/v2/compliance/profiles/summary?cluster_ids=${cluster_id}&query.pagination.limit=200" \
      "/v2/compliance/profiles/cluster?cluster_id=${cluster_id}&query.pagination.limit=200"
    do
      body="$(central_api GET "$path" || true)"
      if printf '%s' "$body" | python3 -c '
import json, sys
raw = sys.stdin.read()
try:
    data = json.loads(raw)
except Exception:
    print("non-json response", raw[:300], file=sys.stderr)
    raise SystemExit(1)
if not isinstance(data, dict):
    print("unexpected response type", file=sys.stderr)
    raise SystemExit(1)
if data.get("message") and "profiles" not in data:
    print(data.get("message"), file=sys.stderr)
    raise SystemExit(1)
names = []
for item in data.get("profiles") or []:
    if isinstance(item, str) and item:
        names.append(item)
    elif isinstance(item, dict):
        name = item.get("name") or item.get("profileName")
        if name:
            names.append(name)
preferred = [n for n in names if n == "ocp4-cis"]
chosen = preferred or names[:1]
if not chosen:
    extra = data.get("totalCount")
    print("0 profiles (keys=%s totalCount=%s)" % (list(data.keys()), extra), file=sys.stderr)
    raise SystemExit(1)
print(json.dumps(chosen))
'
      then
        return 0
      fi
    done
    return 1
  }

  wait_for_profiles() {
    local cluster_id="$1"
    _acs_log "Waiting for compliance profiles on cluster ${cluster_name} (up to ${wait_seconds}s)..."
    local end=$((SECONDS + wait_seconds)) profiles err
    while (( SECONDS < end )); do
      err="$(mktemp)"
      if profiles="$(select_profiles "$cluster_id" 2>"$err")" && [[ -n "$profiles" && "$profiles" != "[]" ]]; then
        rm -f "$err"
        _acs_log "Using compliance profiles: ${profiles}"
        SELECTED_PROFILES="$profiles"
        return 0
      fi
      _acs_log "Compliance profiles not ready yet; retrying in ${wait_interval}s..."
      if [[ -s "$err" ]]; then
        _acs_log "Profile API: $(tr '\n' ' ' <"$err")"
      fi
      rm -f "$err"
      sleep "$wait_interval"
    done
    _acs_die "Timed out waiting for compliance profiles on cluster ${cluster_name}"
  }

  find_existing_config_id() {
    central_api GET '/v2/compliance/scan/configurations' | ACS_SCAN_NAME="$scan_name" python3 -c "
import json, os, sys
name = os.environ['ACS_SCAN_NAME']
for cfg in json.load(sys.stdin).get('configurations', []):
    if cfg.get('scanName') == name:
        print(cfg.get('id', ''))
        break
"
  }

  create_or_update_scan_config() {
    local cluster_id="$1" utc_hour="$2" utc_minute="$3"
    local payload existing_id
    payload="$(ACS_SCAN_NAME="$scan_name" \
      ACS_SCAN_HOUR="$scan_hour" \
      ACS_SCAN_MINUTE="$scan_minute" \
      ACS_SCAN_TIMEZONE="$scan_tz" \
      UTC_HOUR="$utc_hour" \
      UTC_MINUTE="$utc_minute" \
      CLUSTER_ID="$cluster_id" \
      PROFILES_JSON="$SELECTED_PROFILES" \
      python3 -c '
import json, os
payload = {
    "scanName": os.environ["ACS_SCAN_NAME"],
    "scanConfig": {
        "oneTimeScan": False,
        "profiles": json.loads(os.environ["PROFILES_JSON"]),
        "scanSchedule": {
            "intervalType": "DAILY",
            "hour": int(os.environ["UTC_HOUR"]),
            "minute": int(os.environ["UTC_MINUTE"]),
        },
        "description": "Daily compliance scan at {}:{} ({})".format(
            os.environ["ACS_SCAN_HOUR"].zfill(2),
            os.environ["ACS_SCAN_MINUTE"].zfill(2),
            os.environ["ACS_SCAN_TIMEZONE"] or "UTC",
        ),
    },
    "clusters": [os.environ["CLUSTER_ID"]],
}
print(json.dumps(payload))
')"
    existing_id="$(find_existing_config_id || true)"
    if [[ -n "$existing_id" ]]; then
      _acs_log "Updating existing scan configuration ${scan_name} (${existing_id})..."
      central_api PUT "/v2/compliance/scan/configurations/${existing_id}" -d "$payload" >/dev/null
    else
      _acs_log "Creating scan configuration ${scan_name}..."
      central_api POST /v2/compliance/scan/configurations -d "$payload" >/dev/null
    fi
  }

  require_cmd curl
  require_cmd python3
  "$OC" get route central -n stackrox >/dev/null 2>&1 || _acs_die "Central route not found in stackrox namespace"

  CENTRAL_HOST="$("$OC" get route central -n stackrox -o jsonpath='{.spec.host}')"
  _acs_log "Central endpoint: https://${CENTRAL_HOST}"
  get_api_token

  local cluster_id utc_hour utc_minute
  cluster_id="$(wait_for_cluster)"
  wait_for_profiles "$cluster_id"
  read -r utc_hour utc_minute < <(scan_time_to_utc "$scan_hour" "$scan_minute" "$scan_tz")
  _acs_log "Schedule: daily at ${scan_hour}:$(printf '%02d' "$scan_minute") ${scan_tz} (UTC ${utc_hour}:$(printf '%02d' "$utc_minute"))"
  create_or_update_scan_config "$cluster_id" "$utc_hour" "$utc_minute"
  _acs_log "ACS compliance scan schedule configured: ${scan_name}"
}
