#!/usr/bin/env bash
# infrastructure's tofu.yml, locally: its PR checks (fmt, openbao-validate), then the applies in the order
# main runs them, glesys → openbao → dokploy. glesys is the stand-in in mock/glesys; gcp has no local side.
#   infrastructure.sh apply | plan
#   infrastructure.sh apply-dokploy [tofu args]   only core and OpenBao in terraform/dokploy (OpenBao's first deploy)
source "$(dirname "$0")/lib.sh"

cmd=${1:-apply}
shift || true

checkout infrastructure
infrastructure_env

root() {
  local dir=$1
  shift
  log "infrastructure · terraform/$dir · tofu $*"
  (cd "$WORK/infrastructure/terraform/$dir" && tofu_init && tofu "$@")
}

glesys() {
  log "glesys (local stand-in) · tofu $*"
  rm -rf "$WORK/glesys"
  cp -R "$LOCAL/mock/glesys" "$WORK/glesys"
  (cd "$WORK/glesys" && tofu_init && tofu "$@")
}

case $cmd in
  apply | plan)
    run_job_steps infrastructure tofu.yml fmt
    run_job_steps infrastructure tofu.yml openbao-validate
    add_overrides infrastructure
    if [ "$cmd" = apply ]; then
      glesys apply -auto-approve
      root openbao apply -auto-approve
      root dokploy apply -auto-approve
    else
      glesys apply -auto-approve # the stand-in's outputs, which openbao's and dokploy's plans read
      root openbao plan
      root dokploy plan
    fi
    ;;
  apply-dokploy)
    add_overrides infrastructure
    glesys apply -auto-approve # the stand-in's outputs, which dokploy reads (database backups)
    # Core and OpenBao only, as docs/plan.md's "Disaster recovery" applies a fresh host: the rest of
    # the root (MLflow's vault provider) needs terraform/openbao applied, which comes after.
    root dokploy apply -auto-approve -target=dokploy_destination.database_backups -target=dokploy_compose.openbao "$@"
    ;;
  *)
    echo "usage: infrastructure.sh apply | plan | apply-dokploy [tofu args]" >&2
    exit 2
    ;;
esac
