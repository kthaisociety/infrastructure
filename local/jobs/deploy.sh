#!/usr/bin/env bash
# deployments' deploy.yml, locally: one run is one deploy.
#  1. Its "Validate the request" step, as is: project and environment exist, the tag's digest from GHCR,
#     and for production, the GitHub Release and the commit it was built from.
#  2. Instead of committing the line to main: the local release overlay.
#  3. Apply, redeploy if the app's last deployment failed (below), and report what Dokploy says.
#   deploy.sh <project> <environment> <tag>
source "$(dirname "$0")/lib.sh"

[ $# -eq 3 ] || { echo "usage: deploy.sh <project> <environment> <tag>" >&2; exit 2; }
export PROJECT=$1 ENVIRONMENT=$2 TAG=$3 REQUEST_ID=manual GH_TOKEN=unused

checkout deployments
use_local_releases

log "deployments · deploy.yml · Validate the request"
validate=$(yq -r '.jobs.deploy.steps[] | select(.name == "Validate the request") | .run' \
  "$WORK/deployments/.github/workflows/deploy.yml")
[ -n "$validate" ] || { echo "deploy.yml has no step 'Validate the request'" >&2; exit 1; }
(cd "$WORK/deployments" && bash --noprofile --norc -eo pipefail -c "$validate")

line=$(sed -n 's/^line=//p' "$GITHUB_OUTPUT")
unchanged=$(sed -n 's/^unchanged=//p' "$GITHUB_OUTPUT")

overlay=$STATE/releases/$PROJECT.yaml
if [ "$unchanged" = true ]; then
  echo "Already the local line: $PROJECT $ENVIRONMENT → $line"
else
  mkdir -p "$STATE/releases"
  [ -s "$overlay" ] || echo '{}' >"$overlay"
  E=$ENVIRONMENT L=$line yq -i -P '.[strenv(E)] = strenv(L)' "$overlay"
  echo "Local release overlay: $PROJECT $ENVIRONMENT → $line"
fi

"$(dirname "$0")/deployments.sh" apply-only

# The apply deploys the app only when its image changes, and fails if that deploy fails. But the Dokploy
# provider keeps the new image in its state even then, so deploying the same tag again after fixing the
# cause (a missing secret, say) has nothing to apply. So: if the app's last deployment failed, this
# apply didn't deploy it, and it's redeployed here, as Dokploy's Redeploy does. Production's deploy.yml
# doesn't do this yet.
dokploy() {
  curl -sSf -H "x-api-key: $(cat "$STATE/dokploy-api-key")" -H 'Content-Type: application/json' "$@"
}
app=$(dokploy http://dokploy:3000/api/project.all | P=$PROJECT E=$ENVIRONMENT jq -r '
  .[] | select(.name == env.P) | .environments[] | select(.name == env.E)
  | .applications[] | select(.name == env.P) | .applicationId')
[ -n "$app" ] || { echo "no Dokploy application $PROJECT in $ENVIRONMENT" >&2; exit 1; }
last_deployment() {
  dokploy "http://dokploy:3000/api/deployment.all?applicationId=$app" |
    jq -c 'sort_by(.createdAt) | last // {} | {deploymentId, status}'
}

last=$(last_deployment)
if [ "$(jq -r .status <<<"$last")" = error ]; then
  log "The last deployment failed and nothing changed for the apply: redeploying"
  dokploy -o /dev/null -d "$(jq -cn --arg a "$app" '{applicationId: $a, title: "kthais-local deploy (retry)"}')" \
    http://dokploy:3000/api/application.redeploy
  before=$(jq -r .deploymentId <<<"$last")
  for i in $(seq 300); do
    last=$(last_deployment)
    if [ "$(jq -r .deploymentId <<<"$last")" != "$before" ]; then
      case $(jq -r .status <<<"$last") in done | error) break ;; esac
    fi
    [ "$i" = 300 ] && { echo "the redeploy didn't finish within 15 minutes: see Dokploy" >&2; exit 1; }
    sleep 3
  done
fi
if [ "$(jq -r .status <<<"$last")" != "done" ]; then
  echo "::error::$PROJECT $ENVIRONMENT: its last deployment is '$(jq -r .status <<<"$last")', not done. Its log is in Dokploy (the app → Deployments)." >&2
  exit 1
fi

echo
echo "Deployed: $PROJECT $ENVIRONMENT runs $line"
