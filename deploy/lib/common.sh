#!/usr/bin/env bash
# Shared helpers for setup.sh and deploy/lib/*.sh

: "${REPO_ROOT:=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
: "${DEPLOY_ROOT:=$REPO_ROOT/deploy}"
: "${CLUSTER_DIR:=$DEPLOY_ROOT/cluster}"
: "${MANIFESTS_DIR:=$DEPLOY_ROOT/manifests}"
: "${SECRETS_DIR:=$DEPLOY_ROOT/secrets}"
: "${TOOLS_DIR:=$DEPLOY_ROOT/.tools}"
: "${ENV_FILE:=$DEPLOY_ROOT/.env}"
: "${QUICKSTART_FILE:=$REPO_ROOT/quickstart.yaml}"

# Legacy install dir from before restructure
if [[ ! -f "$CLUSTER_DIR/auth/kubeconfig" && -f "$REPO_ROOT/cluster/auth/kubeconfig" ]]; then
  CLUSTER_DIR="$REPO_ROOT/cluster"
fi

OC="${OC:-oc}"
WAIT_INTERVAL="${WAIT_INTERVAL:-15}"
WAIT_SECONDS="${WAIT_SECONDS:-2700}"

log() { printf '[setup] %s\n' "$*"; }
die() { printf '[setup] ERROR: %s\n' "$*" >&2; exit 1; }

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"
}

mask_secret() {
  local value="${1:-}"
  local len=${#value}
  if (( len <= 4 )); then
    printf '****'
  else
    printf '...%s' "${value: -4}"
  fi
}

expected_apps_domain() {
  printf 'apps.%s.%s' "${CLUSTER_NAME:?}" "${BASE_DOMAIN:?}"
}

cluster_kubeconfig() {
  if [[ -n "${KUBECONFIG:-}" && -f "$KUBECONFIG" ]]; then
    printf '%s\n' "$KUBECONFIG"
    return 0
  fi
  if [[ -f "$CLUSTER_DIR/auth/kubeconfig" ]]; then
    printf '%s\n' "$CLUSTER_DIR/auth/kubeconfig"
    return 0
  fi
  return 1
}

export_kubeconfig() {
  local kc
  if kc="$(cluster_kubeconfig)"; then
    export KUBECONFIG="$kc"
    return 0
  fi
  return 1
}

cluster_api_reachable() {
  export_kubeconfig || return 1
  "$OC" cluster-info >/dev/null 2>&1 && "$OC" whoami >/dev/null 2>&1
}

wait_csv_package() {
  local namespace="$1"
  local pattern="$2"
  log "Waiting for CSV matching '${pattern}' in ${namespace} (up to ${WAIT_SECONDS}s)..."
  local end=$((SECONDS + WAIT_SECONDS))
  while (( SECONDS < end )); do
    local csv phase
    csv="$("$OC" get csv -n "$namespace" --no-headers 2>/dev/null \
      | awk -v p="$pattern" '$1 ~ p {print $1; exit}')"
    if [[ -n "$csv" ]]; then
      phase="$("$OC" get csv "$csv" -n "$namespace" -o jsonpath='{.status.phase}' 2>/dev/null || true)"
      if [[ "$phase" == "Succeeded" ]]; then
        log "CSV ${csv} is Succeeded"
        return 0
      fi
      log "CSV ${csv} phase=${phase:-unknown}; retrying in ${WAIT_INTERVAL}s..."
    else
      local sub_err
      sub_err="$("$OC" get subscription -n "$namespace" -o jsonpath='{range .items[*].status.conditions[?(@.type=="ResolutionFailed")]}{.message}{"\n"}{end}' 2>/dev/null || true)"
      if [[ "$sub_err" == *"constraints not satisfiable"* ]]; then
        die "OLM cannot resolve '${pattern}' in ${namespace}: ${sub_err}"
      fi
      log "No CSV matching '${pattern}' yet; retrying in ${WAIT_INTERVAL}s..."
    fi
    sleep "$WAIT_INTERVAL"
  done
  die "Timed out waiting for CSV matching ${pattern} in ${namespace}"
}

wait_console_plugin() {
  local name="$1"
  log "Waiting for ConsolePlugin ${name} (up to ${WAIT_SECONDS}s)..."
  local end=$((SECONDS + WAIT_SECONDS))
  while (( SECONDS < end )); do
    if "$OC" get consoleplugin "$name" >/dev/null 2>&1; then
      log "ConsolePlugin ${name} is present"
      return 0
    fi
    sleep "$WAIT_INTERVAL"
  done
  die "Timed out waiting for ConsolePlugin ${name}"
}

enable_console_plugin() {
  local name="$1"
  if "$OC" get console.operator cluster -o jsonpath="{.spec.plugins}" | grep -qF "$name"; then
    log "Console plugin ${name} already enabled"
    return 0
  fi
  log "Enabling console plugin ${name}..."
  "$OC" patch console.operator cluster --type=json \
    -p="[{\"op\":\"add\",\"path\":\"/spec/plugins/-\",\"value\":\"${name}\"}]"
  log "Console plugin ${name} enabled"
}

wait_cluster_operators() {
  log "Waiting for cluster operators to be Available (up to ${WAIT_SECONDS}s)..."
  local end=$((SECONDS + WAIT_SECONDS))
  while (( SECONDS < end )); do
    local not_ready
    not_ready="$("$OC" get co --no-headers 2>/dev/null \
      | awk '$2 != "True" && $3 != "True" {print $1}' | wc -l | tr -d ' ')"
    if [[ "${not_ready:-0}" -eq 0 ]]; then
      log "All cluster operators are Available"
      return 0
    fi
    log "${not_ready} cluster operator(s) not fully available; retrying in ${WAIT_INTERVAL}s..."
    sleep "$WAIT_INTERVAL"
  done
  die "Timed out waiting for cluster operators"
}
