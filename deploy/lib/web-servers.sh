#!/usr/bin/env bash
# Create web-servers project and deploy Fedora VMs into folder version1.

deploy_web_servers_vms() {
  local ns="${WEB_SERVERS_NAMESPACE:-web-servers}"
  local folder="${WEB_SERVERS_FOLDER:-version1}"
  local count="${WEB_SERVERS_VM_COUNT:-12}"
  local disk="${WEB_SERVERS_DISK_SIZE:-30Gi}"
  local instancetype="${WEB_SERVERS_INSTANCETYPE:-u1.small}"

  _web_servers_log() { printf '[web-servers] %s\n' "$*"; }
  _web_servers_die() { printf '[web-servers] ERROR: %s\n' "$*" >&2; exit 1; }

  random_vm_name() {
    local adj noun suffix
    adj=(amber azure brisk coral dusty emerald frosty golden indigo jade kinetic lunar misty neon olive plum rapid silver sunny teal violet windy)
    noun=(badger crane dolphin eagle falcon heron ibis jaguar koala lynx marten orca panda quail raven stoat tiger upland vole wren)
    suffix=$((RANDOM % 90 + 10))
    printf '%s-%s-%s' "${adj[RANDOM % ${#adj[@]}]}" "${noun[RANDOM % ${#noun[@]}]}" "$suffix"
  }

  render_vm() {
    local name="$1"
    cat <<EOF
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: ${name}
  namespace: ${ns}
  labels:
    app.kubernetes.io/part-of: web-servers
    vm.openshift.io/folder: ${folder}
spec:
  runStrategy: Always
  instancetype:
    kind: VirtualMachineClusterInstancetype
    name: ${instancetype}
  preference:
    kind: VirtualMachineClusterPreference
    name: fedora
  dataVolumeTemplates:
    - metadata:
        name: ${name}
      spec:
        sourceRef:
          kind: DataSource
          name: fedora
          namespace: openshift-virtualization-os-images
        storage:
          resources:
            requests:
              storage: ${disk}
  template:
    metadata:
      labels:
        kubevirt.io/domain: ${name}
    spec:
      domain:
        devices: {}
      volumes:
        - dataVolume:
            name: ${name}
          name: rootdisk
EOF
  }

  wait_web_server_vms() {
    _web_servers_log "Waiting for ${count} VMs in ${ns}/${folder} (up to ${WAIT_SECONDS}s)..."
    local end=$((SECONDS + WAIT_SECONDS))
    while (( SECONDS < end )); do
      local running total
      running="$("$OC" get vm -n "$ns" -l "vm.openshift.io/folder=${folder}" \
        -o jsonpath='{range .items[?(@.status.ready==true)]}{.metadata.name}{"\n"}{end}' 2>/dev/null \
        | grep -c . || true)"
      total="$("$OC" get vm -n "$ns" -l "vm.openshift.io/folder=${folder}" --no-headers 2>/dev/null \
        | wc -l | tr -d ' ')"
      if [[ "${running:-0}" -ge "$count" && "${total:-0}" -ge "$count" ]]; then
        _web_servers_log "${running}/${count} VMs are Ready"
        return 0
      fi
      _web_servers_log "VMs ready=${running:-0}/${count} total=${total:-0}; retrying in ${WAIT_INTERVAL}s..."
      sleep "$WAIT_INTERVAL"
    done
    _web_servers_die "Timed out waiting for web-server VMs"
  }

  _web_servers_log "Creating project ${ns}"
  "$OC" apply -f "$MANIFESTS_DIR/virt/web-servers/00-namespace.yaml"

  local existing to_create name
  existing="$("$OC" get vm -n "$ns" -l "vm.openshift.io/folder=${folder}" --no-headers 2>/dev/null \
    | wc -l | tr -d ' ')"
  if [[ "${existing:-0}" -ge "$count" ]]; then
    _web_servers_log "${existing} VM(s) already exist in folder ${folder}; skipping create"
  else
    to_create=$((count - existing))
    _web_servers_log "Creating ${to_create} Fedora VM(s) in folder ${folder}..."
    while (( to_create > 0 )); do
      name="$(random_vm_name)"
      while "$OC" get vm "$name" -n "$ns" >/dev/null 2>&1; do
        name="$(random_vm_name)"
      done
      _web_servers_log "Applying VM ${name}"
      render_vm "$name" | "$OC" apply -f -
      to_create=$((to_create - 1))
    done
  fi

  wait_web_server_vms
  _web_servers_log "web-servers deployment complete"
  "$OC" get vm -n "$ns" -l "vm.openshift.io/folder=${folder}"
}
