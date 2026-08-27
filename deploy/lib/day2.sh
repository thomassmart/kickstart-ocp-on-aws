#!/usr/bin/env bash
# Apply day-2 operators and operands in dependency order.

day2_apply_all() {
  require_cmd "$OC"
  export_kubeconfig || die "not logged in to cluster (kubeconfig missing or API unreachable)"
  env_cluster_safety_check

  : "${ROXCTL:=}"
  : "${ROXCTL_DIR:=$TOOLS_DIR}"
  : "${ACS_CRS_FILE:=$SECRETS_DIR/acs-crs.yaml}"
  : "${ACS_CRS_NAME:=${CLUSTER_NAME}-local}"
  : "${ACS_CONSOLE_PLUGIN:=advanced-cluster-security}"

  if [[ "${APPLY_DESCHEDULER:-1}" == "1" ]]; then
    apply_psi_machineconfig
  else
    log "Skipping descheduler (APPLY_DESCHEDULER=${APPLY_DESCHEDULER})"
  fi

  apply_workload_availability

  log "Phase: Kubernetes NMState Operator"
  "$OC" apply -f "$MANIFESTS_DIR/virt/nmstate/00-namespace.yaml"
  "$OC" apply -f "$MANIFESTS_DIR/virt/nmstate/01-operatorgroup.yaml"
  "$OC" apply -f "$MANIFESTS_DIR/virt/nmstate/02-subscription.yaml"
  wait_csv_package openshift-nmstate kubernetes-nmstate-operator
  "$OC" apply -f "$MANIFESTS_DIR/virt/nmstate/03-nmstate-cr.yaml"
  apply_node_network_configuration

  log "Phase: OpenShift Virtualization (CNV)"
  "$OC" apply -f "$MANIFESTS_DIR/virt/cnv/00-namespace.yaml"
  "$OC" apply -f "$MANIFESTS_DIR/virt/cnv/01-operatorgroup.yaml"
  "$OC" apply -f "$MANIFESTS_DIR/virt/cnv/02-subscription.yaml"
  wait_csv_package openshift-cnv kubevirt-hyperconverged
  "$OC" apply -f "$MANIFESTS_DIR/virt/cnv/03-hyperconverged.yaml"
  wait_hyperconverged

  log "Phase: Migration Toolkit for Virtualization (MTV)"
  "$OC" apply -f "$MANIFESTS_DIR/virt/mtv/00-namespace.yaml"
  "$OC" apply -f "$MANIFESTS_DIR/virt/mtv/01-operatorgroup.yaml"
  "$OC" apply -f "$MANIFESTS_DIR/virt/mtv/02-subscription.yaml"
  wait_csv_package openshift-mtv mtv-operator
  "$OC" apply -f "$MANIFESTS_DIR/virt/mtv/03-forkliftcontroller.yaml"

  if [[ "${APPLY_ACM:-1}" == "1" ]]; then
    apply_acm
  else
    log "Skipping ACM (APPLY_ACM=${APPLY_ACM})"
  fi

  log "Phase: Red Hat Advanced Cluster Security (ACS)"
  if [[ "${APPLY_ACS_SCAN_SCHEDULE:-1}" == "1" ]]; then
    log "Installing Compliance Operator (required for ACS scheduled compliance scans)"
    "$OC" apply -f "$MANIFESTS_DIR/compliance/00-namespace.yaml"
    "$OC" apply -f "$MANIFESTS_DIR/compliance/01-operatorgroup.yaml"
    "$OC" apply -f "$MANIFESTS_DIR/compliance/02-subscription.yaml"
    wait_csv_package openshift-compliance compliance-operator
  fi
  "$OC" apply -f "$MANIFESTS_DIR/acs/00-rhacs-operator-namespace.yaml"
  "$OC" apply -f "$MANIFESTS_DIR/acs/01-operatorgroup.yaml"
  "$OC" apply -f "$MANIFESTS_DIR/acs/02-subscription.yaml"
  wait_csv_package rhacs-operator rhacs-operator
  "$OC" apply -f "$MANIFESTS_DIR/acs/03-stackrox-namespace.yaml"
  "$OC" apply -f "$MANIFESTS_DIR/acs/04-central.yaml"
  wait_central
  apply_acs_crs
  apply_securedcluster
  wait_securedcluster
  wait_acs_console_plugin
  enable_acs_console_plugin
  if [[ "${APPLY_ACS_SCAN_SCHEDULE:-1}" == "1" ]]; then
    log "Configuring ACS daily compliance scan schedule"
    apply_acs_daily_scan
  else
    log "Skipping ACS scan schedule (APPLY_ACS_SCAN_SCHEDULE=${APPLY_ACS_SCAN_SCHEDULE})"
  fi

  if [[ "${APPLY_DESCHEDULER:-1}" == "1" ]]; then
    apply_descheduler
  fi

  if [[ "${DEPLOY_WEB_SERVERS:-1}" == "1" ]]; then
    log "Phase: web-servers Fedora VMs (folder version1)"
    deploy_web_servers_vms
  else
    log "Skipping web-servers VMs (DEPLOY_WEB_SERVERS=${DEPLOY_WEB_SERVERS})"
  fi

  log "Day-2 apply complete (ODF skipped)."
  log "ACS UI:"
  "$OC" get route central -n stackrox -o jsonpath='https://{.spec.host}{"\n"}' 2>/dev/null || true
  if [[ "${APPLY_ACM:-1}" == "1" ]]; then
    log "ACM console: https://multicluster-console.apps.${CLUSTER_NAME}.${BASE_DOMAIN}"
  fi
}

wait_aws_fencing_secret() {
  log "Waiting for AWS fencing credentials secret..."
  local end=$((SECONDS + 600))
  while (( SECONDS < end )); do
    if "$OC" get secret aws-cloud-fencing-credentials-secret -n openshift-workload-availability >/dev/null 2>&1; then
      log "AWS fencing credentials secret is present"
      return 0
    fi
    sleep "$WAIT_INTERVAL"
  done
  log "AWS fencing secret not found yet; continuing (CCO may still be reconciling)"
}

wait_descheduler() {
  local ns=openshift-kube-descheduler-operator
  log "Waiting for KubeDescheduler workloads to be ready (up to ${WAIT_SECONDS}s)..."
  local end=$((SECONDS + WAIT_SECONDS))
  while (( SECONDS < end )); do
    local degraded reason descheduler_ready softtainter_ready needs_softtainter cr_ready
    degraded="$("$OC" get kubedescheduler cluster -n "$ns" -o jsonpath='{.status.conditions[?(@.type=="TargetConfigControllerDegraded")].status}' 2>/dev/null || true)"
    reason="$("$OC" get kubedescheduler cluster -n "$ns" -o jsonpath='{.status.conditions[?(@.type=="TargetConfigControllerDegraded")].message}' 2>/dev/null || true)"
    descheduler_ready="$("$OC" get deployment descheduler -n "$ns" -o jsonpath='{.status.readyReplicas}' 2>/dev/null || echo 0)"
    softtainter_ready="$("$OC" get deployment softtainter -n "$ns" -o jsonpath='{.status.readyReplicas}' 2>/dev/null || echo 0)"
    needs_softtainter="$("$OC" get kubedescheduler cluster -n "$ns" -o jsonpath='{.spec.profileCustomizations.devEnableSoftTainter}' 2>/dev/null || true)"
    cr_ready="$("$OC" get kubedescheduler cluster -n "$ns" -o jsonpath='{.status.readyReplicas}' 2>/dev/null || true)"
    if [[ "$degraded" == "True" ]]; then
      log "KubeDescheduler degraded: ${reason:-unknown}; retrying in ${WAIT_INTERVAL}s..."
    elif [[ "${descheduler_ready:-0}" -gt 0 ]]; then
      if [[ "$needs_softtainter" == "true" && "${softtainter_ready:-0}" -eq 0 ]]; then
        log "descheduler ready; waiting for softtainter (ready=${softtainter_ready:-0}); retrying in ${WAIT_INTERVAL}s..."
      else
        log "KubeDescheduler is ready (deployment=${descheduler_ready}, softtainter=${softtainter_ready:-n/a})"
        return 0
      fi
    else
      log "KubeDescheduler deployment readyReplicas=${descheduler_ready:-0} (CR status=${cr_ready:-0}); retrying in ${WAIT_INTERVAL}s..."
    fi
    sleep "$WAIT_INTERVAL"
  done
  die "Timed out waiting for KubeDescheduler"
}

wait_machine_config_pool() {
  local pool="$1"
  local timeout="${2:-$WAIT_SECONDS}"
  log "Waiting for MachineConfigPool ${pool} to be Updated (up to ${timeout}s, nodes may reboot)..."
  local end=$((SECONDS + timeout))
  while (( SECONDS < end )); do
    local updated updating machine_count updated_count ready_count unavailable_count
    updated="$("$OC" get mcp "$pool" -o jsonpath='{.status.conditions[?(@.type=="Updated")].status}' 2>/dev/null || true)"
    updating="$("$OC" get mcp "$pool" -o jsonpath='{.status.conditions[?(@.type=="Updating")].status}' 2>/dev/null || true)"
    machine_count="$("$OC" get mcp "$pool" -o jsonpath='{.status.machineCount}' 2>/dev/null || true)"
    updated_count="$("$OC" get mcp "$pool" -o jsonpath='{.status.updatedMachineCount}' 2>/dev/null || true)"
    ready_count="$("$OC" get mcp "$pool" -o jsonpath='{.status.readyMachineCount}' 2>/dev/null || true)"
    unavailable_count="$("$OC" get mcp "$pool" -o jsonpath='{.status.unavailableMachineCount}' 2>/dev/null || true)"
    if [[ "${machine_count:-0}" -eq 0 ]]; then
      log "MachineConfigPool ${pool} has no nodes; skipping wait"
      return 0
    fi
    if [[ "$updated" == "True" && "$updating" != "True" ]]; then
      log "MachineConfigPool ${pool} is Updated (${machine_count} node(s))"
      return 0
    fi
    log "MCP ${pool}: ready=${ready_count:-?}/${machine_count:-?} updated=${updated_count:-?} unavailable=${unavailable_count:-?} updating=${updating:-Unknown}; retrying in ${WAIT_INTERVAL}s..."
    sleep "$WAIT_INTERVAL"
  done
  die "Timed out waiting for MachineConfigPool ${pool}"
}

wait_hyperconverged() {
  log "Waiting for HyperConverged kubevirt-hyperconverged (up to ${WAIT_SECONDS}s)..."
  local end=$((SECONDS + WAIT_SECONDS))
  while (( SECONDS < end )); do
    local avail
    avail="$("$OC" get hyperconverged kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.status.conditions[?(@.type=="Available")].status}' 2>/dev/null || true)"
    if [[ "$avail" == "True" ]]; then
      log "HyperConverged is Available"
      return 0
    fi
    log "HyperConverged available=${avail:-Unknown}; retrying in ${WAIT_INTERVAL}s..."
    sleep "$WAIT_INTERVAL"
  done
  die "Timed out waiting for HyperConverged"
}

wait_central() {
  log "Waiting for Central stackrox-central-services (up to ${WAIT_SECONDS}s)..."
  local end=$((SECONDS + WAIT_SECONDS))
  while (( SECONDS < end )); do
    local deployed
    deployed="$("$OC" get central stackrox-central-services -n stackrox -o jsonpath='{.status.conditions[?(@.type=="Deployed")].status}' 2>/dev/null || true)"
    if [[ "$deployed" == "True" ]]; then
      log "Central is Deployed"
      return 0
    fi
    log "Central deployed=${deployed:-Unknown}; retrying in ${WAIT_INTERVAL}s..."
    sleep "$WAIT_INTERVAL"
  done
  die "Timed out waiting for Central"
}

wait_securedcluster() {
  log "Waiting for SecuredCluster stackrox-secured-cluster-services to be Available (up to ${WAIT_SECONDS}s)..."
  local end=$((SECONDS + WAIT_SECONDS))
  while (( SECONDS < end )); do
    local available deployed irreconcilable message
    available="$("$OC" get securedcluster stackrox-secured-cluster-services -n stackrox -o jsonpath='{.status.conditions[?(@.type=="Available")].status}' 2>/dev/null || true)"
    deployed="$("$OC" get securedcluster stackrox-secured-cluster-services -n stackrox -o jsonpath='{.status.conditions[?(@.type=="Deployed")].status}' 2>/dev/null || true)"
    irreconcilable="$("$OC" get securedcluster stackrox-secured-cluster-services -n stackrox -o jsonpath='{.status.conditions[?(@.type=="Irreconcilable")].status}' 2>/dev/null || true)"
    if [[ "$available" == "True" && "$irreconcilable" != "True" ]]; then
      log "SecuredCluster is Available"
      return 0
    fi
    message="$("$OC" get securedcluster stackrox-secured-cluster-services -n stackrox -o jsonpath='{.status.conditions[?(@.type=="Available")].message}' 2>/dev/null || true)"
    log "SecuredCluster available=${available:-Unknown} deployed=${deployed:-Unknown} irreconcilable=${irreconcilable:-Unknown}; retrying in ${WAIT_INTERVAL}s..."
    [[ -n "$message" ]] && log "SecuredCluster note: ${message}"
    sleep "$WAIT_INTERVAL"
  done
  die "Timed out waiting for SecuredCluster"
}

apply_securedcluster() {
  local name="stackrox-secured-cluster-services"
  if "$OC" get securedcluster "$name" -n stackrox >/dev/null 2>&1; then
    local irreconcilable
    irreconcilable="$("$OC" get securedcluster "$name" -n stackrox -o jsonpath='{.status.conditions[?(@.type=="Irreconcilable")].status}' 2>/dev/null || true)"
    if [[ "$irreconcilable" == "True" ]]; then
      if "$OC" get secret cluster-registration-secret -n stackrox >/dev/null 2>&1; then
        log "SecuredCluster is irreconcilable but CRS is present; recreating SecuredCluster CR..."
        "$OC" delete securedcluster "$name" -n stackrox --wait=true
      else
        die "SecuredCluster is irreconcilable and cluster-registration-secret is missing; run CRS step first"
      fi
    fi
  fi
  "$OC" apply -f "$MANIFESTS_DIR/acs/05-securedcluster.yaml"
}

apply_acs_crs() {
  local available
  available="$("$OC" get securedcluster stackrox-secured-cluster-services -n stackrox -o jsonpath='{.status.conditions[?(@.type=="Available")].status}' 2>/dev/null || true)"
  if [[ "$available" == "True" ]]; then
    log "SecuredCluster already Available; keeping existing ACS CRS"
    return 0
  fi

  local roxctl_bin central_host admin_pass
  roxctl_bin="$(ensure_roxctl)"
  central_host="$("$OC" get route central -n stackrox -o jsonpath='{.spec.host}')"
  admin_pass="$("$OC" get secret central-htpasswd -n stackrox -o jsonpath='{.data.password}' | base64 -d)"
  mkdir -p "$(dirname "$ACS_CRS_FILE")"
  log "Generating ACS CRS (${ACS_CRS_NAME}) from the current Central..."
  rm -f "$ACS_CRS_FILE"
  "$roxctl_bin" -e "${central_host}:443" -p "$admin_pass" --insecure-skip-tls-verify \
    central crs generate "$ACS_CRS_NAME" --output "$ACS_CRS_FILE"
  "$OC" delete secret cluster-registration-secret -n stackrox --ignore-not-found >/dev/null
  "$OC" apply -f "$ACS_CRS_FILE" -n stackrox
  "$OC" delete pod -n stackrox -l app=sensor --ignore-not-found >/dev/null || true
}

ensure_roxctl() {
  if [[ -n "$ROXCTL" && -x "$ROXCTL" ]]; then
    printf '%s\n' "$ROXCTL"
    return 0
  fi
  if command -v roxctl >/dev/null 2>&1; then
    printf '%s\n' "$(command -v roxctl)"
    return 0
  fi
  local rhacs_version arch_suffix os_name roxctl_path url
  rhacs_version="$("$OC" get csv -n rhacs-operator --no-headers 2>/dev/null \
    | awk '/rhacs-operator/{sub(/.*\.v/, "", $1); print $1; exit}')"
  rhacs_version="${rhacs_version:-4.11.2}"
  arch_suffix="$(uname -m | sed 's/x86_64//')"
  arch_suffix="${arch_suffix:+-$arch_suffix}"
  case "$(uname -s)" in
    Darwin) os_name=Darwin ;;
    Linux) os_name=Linux ;;
    *) die "unsupported OS for automatic roxctl download: $(uname -s); install roxctl or set ROXCTL" ;;
  esac
  roxctl_path="${ROXCTL_DIR}/roxctl"
  url="https://mirror.openshift.com/pub/rhacs/assets/${rhacs_version}/bin/${os_name}/roxctl${arch_suffix}"
  mkdir -p "$ROXCTL_DIR"
  log "Downloading roxctl ${rhacs_version} from mirror.openshift.com..."
  curl -fsSL -o "$roxctl_path" "$url"
  chmod +x "$roxctl_path"
  if [[ "$(uname -s)" == "Darwin" ]]; then
    xattr -c "$roxctl_path" 2>/dev/null || true
  fi
  printf '%s\n' "$roxctl_path"
}

wait_acs_console_plugin() {
  wait_console_plugin "${ACS_CONSOLE_PLUGIN}"
}

enable_acs_console_plugin() {
  enable_console_plugin "${ACS_CONSOLE_PLUGIN}"
}

wait_nncp() {
  local name="$1"
  log "Waiting for NNCP ${name} (up to ${WAIT_SECONDS}s)..."
  local end=$((SECONDS + WAIT_SECONDS))
  while (( SECONDS < end )); do
    local avail
    avail="$("$OC" get nncp "$name" -o jsonpath='{.status.conditions[?(@.type=="Available")].status}' 2>/dev/null || true)"
    if [[ "$avail" == "True" ]]; then
      log "NNCP ${name} is Available"
      return 0
    fi
    log "NNCP ${name} available=${avail:-Unknown}; retrying in ${WAIT_INTERVAL}s..."
    sleep "$WAIT_INTERVAL"
  done
  die "Timed out waiting for NNCP ${name}"
}

apply_node_network_configuration() {
  log "Applying node network configuration (localnet ${VIRT_PHYSICAL_NETWORK_NAME} -> ${VIRT_OVS_BRIDGE})"
  "$OC" apply -f - <<EOF
apiVersion: nmstate.io/v1
kind: NodeNetworkConfigurationPolicy
metadata:
  name: virt-localnet-br-ex
spec:
  nodeSelector:
    node-role.kubernetes.io/worker: ""
  desiredState:
    ovn:
      bridge-mappings:
        - localnet: ${VIRT_PHYSICAL_NETWORK_NAME}
          bridge: ${VIRT_OVS_BRIDGE}
          state: present
EOF
  wait_nncp virt-localnet-br-ex
}

apply_workload_availability() {
  log "Phase: Node Health Check + Fence Agents Remediation (AWS)"
  "$OC" apply -f "$MANIFESTS_DIR/workload-availability/00-namespace.yaml"
  "$OC" apply -f "$MANIFESTS_DIR/workload-availability/01-operatorgroup.yaml"
  "$OC" apply -f "$MANIFESTS_DIR/workload-availability/04-credentialsrequest-aws.yaml"
  "$OC" apply -f "$MANIFESTS_DIR/workload-availability/02-subscription-far.yaml"
  wait_csv_package openshift-workload-availability fence-agents-remediation
  "$OC" apply -f "$MANIFESTS_DIR/workload-availability/03-subscription-nhc.yaml"
  wait_csv_package openshift-workload-availability node-healthcheck
  wait_aws_fencing_secret
  render_far_aws_template | "$OC" apply -f -
  "$OC" apply -f "$MANIFESTS_DIR/workload-availability/06-nodehealthcheck.yaml"
}

apply_psi_machineconfig() {
  log "Applying PSI MachineConfig for descheduler (nodes reboot rolling in background)"
  "$OC" apply -f "$MANIFESTS_DIR/descheduler/psi-machineconfig.yaml"
}

apply_descheduler() {
  log "Phase: Kube Descheduler (Virt load balance)"
  "$OC" apply -f "$MANIFESTS_DIR/descheduler/00-namespace.yaml"
  log "Waiting for PSI rollout before enabling KubeVirtRelieveAndMigrate..."
  wait_machine_config_pool master
  wait_machine_config_pool worker
  "$OC" apply -f "$MANIFESTS_DIR/descheduler/01-operatorgroup.yaml"
  "$OC" apply -f "$MANIFESTS_DIR/descheduler/02-subscription.yaml"
  wait_csv_package openshift-kube-descheduler-operator clusterkubedescheduleroperator
  "$OC" apply -f "$MANIFESTS_DIR/descheduler/03-kubedescheduler.yaml"
  wait_descheduler
}
