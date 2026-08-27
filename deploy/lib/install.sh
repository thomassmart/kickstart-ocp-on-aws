#!/usr/bin/env bash
# Render install-config and run openshift-install.

install_dir_has_artifacts() {
  local f
  [[ -d "$CLUSTER_DIR" ]] || return 1
  for f in metadata.json .openshift_install_state.json terraform.tfvars.json \
    terraform.tfvars terraform.platform.auto.tfvars.json
  do
    [[ -e "$CLUSTER_DIR/$f" ]] && return 0
  done
  [[ -d "$CLUSTER_DIR/auth" ]] && return 0
  [[ -d "$CLUSTER_DIR/.clusterapi_output" ]] && return 0
  [[ -d "$CLUSTER_DIR/terraform" ]] && return 0
  [[ -d "$CLUSTER_DIR/tls" ]] && return 0
  return 1
}

install_metadata_field() {
  local field="$1"
  local meta="$CLUSTER_DIR/metadata.json"
  [[ -f "$meta" ]] || return 0
  python3 - "$meta" "$field" <<'PY'
import json, sys
meta = json.load(open(sys.argv[1], encoding="utf-8"))
field = sys.argv[2]
aws = meta.get("aws") or {}
values = {
    "clusterName": meta.get("clusterName") or "",
    "infraID": meta.get("infraID") or "",
    "region": aws.get("region") or "",
    "clusterDomain": aws.get("clusterDomain") or "",
}
sys.stdout.write(str(values.get(field, "")))
PY
}

install_leftover_matches_env() {
  local name domain region expected_domain
  [[ -f "$CLUSTER_DIR/metadata.json" ]] || return 1
  name="$(install_metadata_field clusterName)"
  domain="$(install_metadata_field clusterDomain)"
  region="$(install_metadata_field region)"
  expected_domain="${CLUSTER_NAME}.${BASE_DOMAIN}"
  [[ "$name" == "$CLUSTER_NAME" ]] || return 1
  [[ "$domain" == "$expected_domain" ]] || return 1
  [[ -z "$region" || "$region" == "$AWS_DEFAULT_REGION" ]] || return 1
  return 0
}

install_wipe_dir() {
  case "$CLUSTER_DIR" in
    */cluster) ;;
    *) die "refusing to wipe unexpected CLUSTER_DIR=${CLUSTER_DIR}" ;;
  esac
  [[ -n "$CLUSTER_DIR" && "$CLUSTER_DIR" != "/" && "$CLUSTER_DIR" != "$REPO_ROOT" ]] \
    || die "refusing to wipe CLUSTER_DIR=${CLUSTER_DIR}"
  rm -rf "$CLUSTER_DIR"
  mkdir -p "$CLUSTER_DIR"
  rm -f "$SECRETS_DIR/acs-crs.yaml"
  log "Cleaned ${CLUSTER_DIR}"
}

install_destroy_and_clean() {
  require_cmd openshift-install
  if [[ -f "$CLUSTER_DIR/metadata.json" ]]; then
    log "Destroying leftover AWS resources from ${CLUSTER_DIR} (infra $(install_metadata_field infraID))..."
    if ! openshift-install destroy cluster --dir "$CLUSTER_DIR" --log-level=info; then
      die "openshift-install destroy failed; leftover cloud resources may still exist. Fix that before reinstalling."
    fi
  else
    log "No metadata.json; skipping cloud destroy and removing local artifacts only"
  fi
  install_wipe_dir
}

install_prepare_dir() {
  mkdir -p "$CLUSTER_DIR"
  install_dir_has_artifacts || return 0

  local leftover_name leftover_domain leftover_infra leftover_region
  leftover_name="$(install_metadata_field clusterName)"
  leftover_domain="$(install_metadata_field clusterDomain)"
  leftover_infra="$(install_metadata_field infraID)"
  leftover_region="$(install_metadata_field region)"

  log "Found leftover installer artifacts in ${CLUSTER_DIR}"
  if [[ -n "$leftover_domain" || -n "$leftover_infra" ]]; then
    log "Leftover cluster: name=${leftover_name:-unknown} domain=${leftover_domain:-unknown} infra=${leftover_infra:-unknown} region=${leftover_region:-unknown}"
  fi
  log "Cluster API is not reachable from this directory (incomplete or failed previous install)"

  if install_leftover_matches_env || [[ ! -f "$CLUSTER_DIR/metadata.json" ]]; then
    log "Cleaning leftover artifacts for ${CLUSTER_NAME}.${BASE_DOMAIN} before a fresh install"
    install_destroy_and_clean
    return 0
  fi

  log "Leftover artifacts do not match current settings (expected ${CLUSTER_NAME}.${BASE_DOMAIN} in ${AWS_DEFAULT_REGION})"
  read -rp "Destroy leftover AWS resources, clean ${CLUSTER_DIR}, and reinstall? [y/N] " confirm
  if [[ "$confirm" =~ ^[Yy]$ ]]; then
    install_destroy_and_clean
    return 0
  fi
  die "Refusing to install over existing artifacts. To clean up: openshift-install destroy cluster --dir ${CLUSTER_DIR}"
}

install_render_config() {
  local template="$DEPLOY_ROOT/installer/install-config.yaml.template"
  local output="$CLUSTER_DIR/install-config.yaml"
  [[ -f "$template" ]] || die "install config template not found: $template"
  mkdir -p "$CLUSTER_DIR"

  python3 - "$template" "$output" <<'PY'
import os, sys

template_path, output_path = sys.argv[1], sys.argv[2]
required = ["BASE_DOMAIN", "CLUSTER_NAME", "AWS_DEFAULT_REGION", "PULL_SECRET", "SSH_PUBLIC_KEY"]
missing = [key for key in required if not os.environ.get(key)]
if missing:
    raise SystemExit("missing required environment variables: " + ", ".join(missing))
replacements = {
    "{{BASE_DOMAIN}}": os.environ["BASE_DOMAIN"],
    "{{CLUSTER_NAME}}": os.environ["CLUSTER_NAME"],
    "{{CONTROL_PLANE_INSTANCE_TYPE}}": os.environ.get("CONTROL_PLANE_INSTANCE_TYPE", "m5zn.metal"),
    "{{AWS_DEFAULT_REGION}}": os.environ["AWS_DEFAULT_REGION"],
    "{{PULL_SECRET}}": os.environ["PULL_SECRET"],
    "{{SSH_PUBLIC_KEY}}": os.environ["SSH_PUBLIC_KEY"],
}
with open(template_path, encoding="utf-8") as fh:
    content = fh.read()
for key, value in replacements.items():
    content = content.replace(key, value)
with open(output_path, "w", encoding="utf-8") as fh:
    fh.write(content)
PY
  log "Rendered ${output}"
}

install_cluster() {
  require_cmd openshift-install
  # shellcheck disable=SC1090
  set -a && source "$ENV_FILE" && set +a
  env_defaults

  aws_verify_credentials
  install_prepare_dir
  install_render_config

  log "Starting openshift-install (this takes ~60-90 minutes on metal)..."
  openshift-install create cluster --dir "$CLUSTER_DIR" --log-level=info

  export_kubeconfig || die "kubeconfig not found after install"
  wait_cluster_operators
}

install_cluster_if_needed() {
  if should_skip_install; then
    log "Existing cluster detected; skipping openshift-install"
    export_kubeconfig
    return 0
  fi

  install_cluster
}
