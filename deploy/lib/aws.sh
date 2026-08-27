#!/usr/bin/env bash
# Validate AWS credential format and call STS.

aws_verify_credentials() {
  local id="${AWS_ACCESS_KEY_ID:-}"
  local secret="${AWS_SECRET_ACCESS_KEY:-}"
  local region="${AWS_DEFAULT_REGION:-}"

  [[ -n "$id" ]] || die "AWS_ACCESS_KEY_ID is not set"
  [[ -n "$secret" ]] || die "AWS_SECRET_ACCESS_KEY is not set"
  [[ -n "$region" ]] || die "AWS_DEFAULT_REGION is not set"

  [[ "$id" == "${id//[[:space:]]/}" ]] || die "AWS_ACCESS_KEY_ID contains whitespace"
  [[ "$secret" == "${secret//[[:space:]]/}" ]] || die "AWS_SECRET_ACCESS_KEY contains whitespace"
  [[ ${#id} -eq 20 ]] || die "AWS_ACCESS_KEY_ID length is ${#id} (expected 20)"
  [[ ${#secret} -eq 40 ]] || die "AWS_SECRET_ACCESS_KEY length is ${#secret} (expected 40)"
  [[ "$id" == AKIA* ]] || die "AWS_ACCESS_KEY_ID should start with AKIA"

  log "AWS credential format OK (region=${region})"

  if command -v aws >/dev/null 2>&1; then
    aws sts get-caller-identity >/dev/null \
      && log "STS get-caller-identity succeeded" \
      || die "STS rejected credentials"
    return 0
  fi

  python3 - <<'PY' || die "STS rejected credentials"
import os, sys, json, urllib.request, hashlib, hmac
from datetime import datetime, timezone

access_key = os.environ["AWS_ACCESS_KEY_ID"]
secret_key = os.environ["AWS_SECRET_ACCESS_KEY"]
region = os.environ.get("AWS_DEFAULT_REGION", "us-east-2")
service = "sts"
host = f"sts.{region}.amazonaws.com"
endpoint = f"https://{host}/"
method = "POST"
amz_date = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
date_stamp = amz_date[:8]
payload = "Action=GetCallerIdentity&Version=2011-06-15"
canonical_headers = f"host:{host}\nx-amz-date:{amz_date}\n"
signed_headers = "host;x-amz-date"
canonical_request = "\n".join([method, "/", "", canonical_headers, signed_headers, hashlib.sha256(payload.encode()).hexdigest()])
credential_scope = f"{date_stamp}/{region}/{service}/aws4_request"
string_to_sign = "\n".join(["AWS4-HMAC-SHA256", amz_date, credential_scope, hashlib.sha256(canonical_request.encode()).hexdigest()])

def sign(key, msg):
    return hmac.new(key, msg.encode(), hashlib.sha256).digest()

k_date = sign(("AWS4" + secret_key).encode(), date_stamp)
k_region = sign(k_date, region)
k_service = sign(k_region, service)
k_signing = sign(k_service, "aws4_request")
signature = hmac.new(k_signing, string_to_sign.encode(), hashlib.sha256).hexdigest()
authorization = (
    f"AWS4-HMAC-SHA256 Credential={access_key}/{credential_scope}, "
    f"SignedHeaders={signed_headers}, Signature={signature}"
)
req = urllib.request.Request(
    endpoint,
    data=payload.encode(),
    headers={
        "Content-Type": "application/x-www-form-urlencoded; charset=utf-8",
        "Host": host,
        "X-Amz-Date": amz_date,
        "Authorization": authorization,
    },
    method="POST",
)
with urllib.request.urlopen(req, timeout=15) as resp:
    body = resp.read().decode()
if "Arn" not in body:
    sys.exit(1)
PY
  log "STS get-caller-identity succeeded (via python)"
}
