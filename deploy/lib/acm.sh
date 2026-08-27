#!/usr/bin/env bash
# Install ACM and wait for local-cluster adoption.

apply_acm() {
  log "Phase: Red Hat Advanced Cluster Management (ACM)"
  "$OC" apply -f "$MANIFESTS_DIR/acm/00-namespace.yaml"
  "$OC" apply -f "$MANIFESTS_DIR/acm/01-operatorgroup.yaml"
  "$OC" apply -f "$MANIFESTS_DIR/acm/02-subscription.yaml"
  wait_csv_package open-cluster-management advanced-cluster-management
  "$OC" apply -f "$MANIFESTS_DIR/acm/03-multiclusterhub.yaml"
  wait_multiclusterhub
  wait_console_plugin acm
  enable_console_plugin acm
  wait_local_cluster
  log "ACM console: https://multicluster-console.apps.${CLUSTER_NAME}.${BASE_DOMAIN}"
}

wait_multiclusterhub() {
  log "Waiting for MultiClusterHub to be Running (up to 1200s)..."
  local end=$((SECONDS + 1200))
  while (( SECONDS < end )); do
    local phase
    phase="$("$OC" get multiclusterhub multiclusterhub -n open-cluster-management \
      -o jsonpath='{.status.phase}' 2>/dev/null || true)"
    if [[ "$phase" == "Running" ]]; then
      log "MultiClusterHub is Running"
      return 0
    fi
    log "MultiClusterHub phase=${phase:-unknown}; retrying in ${WAIT_INTERVAL}s..."
    sleep "$WAIT_INTERVAL"
  done
  die "Timed out waiting for MultiClusterHub"
}

wait_local_cluster() {
  log "Waiting for ManagedCluster local-cluster to be available (up to 1200s)..."
  local end=$((SECONDS + 1200))
  while (( SECONDS < end )); do
    if "$OC" get managedcluster local-cluster >/dev/null 2>&1; then
      local avail
      avail="$("$OC" get managedcluster local-cluster \
        -o jsonpath='{.status.conditions[?(@.type=="ManagedClusterConditionAvailable")].status}' 2>/dev/null || true)"
      if [[ "$avail" == "True" ]]; then
        log "ManagedCluster local-cluster is Available"
        return 0
      fi
      log "local-cluster available=${avail:-Unknown}; retrying in ${WAIT_INTERVAL}s..."
    else
      log "ManagedCluster local-cluster not created yet; retrying in ${WAIT_INTERVAL}s..."
    fi
    sleep "$WAIT_INTERVAL"
  done
  die "Timed out waiting for local-cluster adoption"
}
