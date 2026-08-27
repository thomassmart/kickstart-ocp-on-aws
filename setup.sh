#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEPLOY_ROOT="$REPO_ROOT/deploy"

# shellcheck source=deploy/lib/common.sh
source "$DEPLOY_ROOT/lib/common.sh"
# shellcheck source=deploy/lib/aws.sh
source "$DEPLOY_ROOT/lib/aws.sh"
# shellcheck source=deploy/lib/env.sh
source "$DEPLOY_ROOT/lib/env.sh"
# shellcheck source=deploy/lib/install.sh
source "$DEPLOY_ROOT/lib/install.sh"
# shellcheck source=deploy/lib/far-render.sh
source "$DEPLOY_ROOT/lib/far-render.sh"
# shellcheck source=deploy/lib/acm.sh
source "$DEPLOY_ROOT/lib/acm.sh"
# shellcheck source=deploy/lib/acs-scan.sh
source "$DEPLOY_ROOT/lib/acs-scan.sh"
# shellcheck source=deploy/lib/web-servers.sh
source "$DEPLOY_ROOT/lib/web-servers.sh"
# shellcheck source=deploy/lib/day2.sh
source "$DEPLOY_ROOT/lib/day2.sh"

main() {
  require_cmd oc
  require_cmd python3

  env_load_or_wizard
  install_cluster_if_needed
  day2_apply_all

  log "Setup complete."
  log "OpenShift console: https://console-openshift-console.apps.${CLUSTER_NAME}.${BASE_DOMAIN}"
  env_prompt_scrub_secrets
}

main "$@"
