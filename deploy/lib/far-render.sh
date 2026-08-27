#!/usr/bin/env bash
# Render FenceAgentsRemediationTemplate for AWS (fence_aws) from node providerIDs.

render_far_aws_template() {
  local region="${AWS_DEFAULT_REGION:-}"
  if [[ -z "$region" ]]; then
    region="$("$OC" get infrastructure cluster -o jsonpath='{.status.platformStatus.aws.region}' 2>/dev/null || true)"
  fi
  region="${region:-us-east-2}"

  python3 - "$OC" "$region" <<'PY'
import json, subprocess, sys

oc, region = sys.argv[1], sys.argv[2]
nodes = json.loads(subprocess.check_output([oc, "get", "nodes", "-o", "json"], text=True))
plugs = {}
for item in nodes["items"]:
    name = item["metadata"]["name"]
    provider_id = item.get("spec", {}).get("providerID", "")
    instance_id = provider_id.rsplit("/", 1)[-1]
    if instance_id.startswith("i-"):
        plugs[name] = instance_id

if not plugs:
    sys.stderr.write("far-render: no AWS instance IDs found on nodes\n")
    sys.exit(1)

print("apiVersion: fence-agents-remediation.medik8s.io/v1alpha1")
print("kind: FenceAgentsRemediationTemplate")
print("metadata:")
print("  name: far-template-aws")
print("  namespace: openshift-workload-availability")
print("spec:")
print("  template:")
print("    spec:")
print("      agent: fence_aws")
print("      remediationStrategy: OutOfServiceTaint")
print("      retrycount: 5")
print("      retryinterval: 5s")
print("      timeout: 60s")
print("      sharedSecretName: aws-cloud-fencing-credentials-secret")
print("      sharedparameters:")
print(f"        --region: {region}")
print("        --action: reboot")
print("      nodeparameters:")
print("        --plug:")
for node, instance_id in sorted(plugs.items()):
    print(f"          {node}: {instance_id}")
PY
}
