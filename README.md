# Kickstart self-managed OpenShift on AWS

Single-script installer for a **compact 3-node** self-managed OpenShift cluster on AWS, then day-2 operators for Virtualization, MTV, ACM (self-adopted `local-cluster`), ACS, and optional demo VMs.

This is a lab / demo kickstart, not a production reference architecture. Three metal control-plane nodes are expensive; destroy the cluster when you are done.

## Quick start

```bash
cp quickstart.yaml.example quickstart.yaml
# Edit quickstart.yaml: AWS access key, region, cluster name, Route 53 base domain, pull-secret path, SSH key path
chmod +x setup.sh
./setup.sh
```

If `quickstart.yaml` is present, setup uses it and prompts only for missing values. Never put `AWS_SECRET_ACCESS_KEY` in that file; setup keeps it in `deploy/.env` across re-runs, then asks you to remove it after a successful finish. If `quickstart.yaml` is absent, setup falls back to `deploy/.env` or an interactive wizard.

The script will:

1. Load `quickstart.yaml` when present, otherwise collect settings into `deploy/.env` (gitignored)
2. Validate AWS credentials
3. Run `openshift-install` (skipped if kubeconfig exists, API is reachable, and apps domain matches `.env`). Leftover artifacts from a failed install are destroyed and cleaned first.
4. Apply day-2 operators: NHC/FAR, NMState, CNV, MTV, **ACM**, ACS, descheduler, web-server VMs

## Cost warning

The default profile is **3 × `m5zn.metal`** (compact control plane, no workers). That is a large AWS spend for the life of the cluster. Confirm EC2 metal quota and budget before you run `./setup.sh`. Tear down with `openshift-install destroy cluster` when finished.

## Prerequisites

- OpenShift installer **4.20** (`openshift-install`)
- `oc` CLI **4.20**
- `curl`, `python3`
- [Red Hat pull secret](https://console.redhat.com/openshift/install/pull-secret)
- SSH public key
- AWS IAM user access keys (`AKIA...`) with permission to install OpenShift on AWS
- A public **Route 53 hosted zone** you control (`BASE_DOMAIN`)
- EC2 quota for 3 × metal nodes (~144 vCPU for `m5zn.metal`)

Works with a regular AWS account or a Red Hat OpenTLC / RHPDS sandbox, as long as the hosted zone and quotas are in place.

## Cluster profile (defaults)

| Setting | Default |
|---------|---------|
| Cluster name | `ocp` |
| Base domain | *(required — your Route 53 zone)* |
| Region | `us-east-2` |
| Instance type | `m5zn.metal` (amd64) |
| Topology | Compact 3-node (`compute.replicas: 0`) |

Override via `quickstart.yaml`, `deploy/.env`, or the setup wizard.

## Domain safety

If a kubeconfig already exists, the script compares the connected cluster's apps domain (`oc get ingress.config cluster`) to `apps.${CLUSTER_NAME}.${BASE_DOMAIN}` from `.env`. On mismatch, you must confirm before any changes are made — this prevents applying day-2 config to the wrong cluster.

## Environment toggles

Set in `quickstart.yaml` (`optional:`) or `deploy/.env`:

| Variable | Default | Description |
|----------|---------|-------------|
| `APPLY_ACM` | `1` | Install ACM; hub adopts itself as `local-cluster` |
| `APPLY_DESCHEDULER` | `1` | Kube Descheduler + PSI kernel arg |
| `DEPLOY_WEB_SERVERS` | `1` | Fedora VMs in `web-servers` / folder `version1` |
| `WEB_SERVERS_VM_COUNT` | `12` | Number of demo VMs |
| `APPLY_ACS_SCAN_SCHEDULE` | `1` | Daily ACS compliance scan |
| `ACS_SCAN_HOUR` / `ACS_SCAN_MINUTE` | `17` / `0` | Local time for the ACS scan |
| `ACS_SCAN_TIMEZONE` | `UTC` | IANA timezone for that local time |
| `VIRT_PHYSICAL_NETWORK_NAME` | `localnet` | OVN localnet for VM networks |
| `VIRT_OVS_BRIDGE` | `br-ex` | OVS bridge on metal nodes |

## Repository layout

```
README.md
setup.sh                  # Run this
quickstart.yaml.example   # Copy to quickstart.yaml (gitignored)
deploy/
  .env.example            # Template (copy or use wizard)
  installer/              # install-config template
  manifests/              # Operators and operands
  lib/                    # Setup logic (sourced by setup.sh)
  cluster/                # openshift-install dir (gitignored)
  secrets/                # Generated ACS CRS etc. (gitignored)
```

## Optional: ODF

Not included in `setup.sh`. After the cluster is up:

```bash
oc label node --all cluster.ocs.openshift.io/openshift-storage="" --overwrite
oc apply -f deploy/manifests/odf/
```

## Destroy cluster

```bash
source deploy/.env
openshift-install destroy cluster --dir deploy/cluster
```

`./setup.sh` also does this automatically when `deploy/cluster` has leftover installer artifacts and the API is not reachable.

## Console URLs

- OpenShift: `https://console-openshift-console.apps.<cluster>.<baseDomain>`
- ACM: `https://multicluster-console.apps.<cluster>.<baseDomain>`
- ACS: `oc get route central -n stackrox`

## Notes

- **Never commit** `quickstart.yaml`, `deploy/.env`, pull secrets, or `deploy/cluster/`.
- **Never put** `AWS_SECRET_ACCESS_KEY` in `quickstart.yaml`; it is stored in `deploy/.env` until setup finishes, then you can remove it.
- **ACM** install can take 15–20 minutes on a compact metal cluster.
- **Apple Silicon**: install-config sets `architecture: amd64` for metal/KVM.
- If `m5zn.metal` is unavailable, set `CONTROL_PLANE_INSTANCE_TYPE=c5n.metal` in `.env`.

## License

Apache License 2.0. See [LICENSE](LICENSE).
