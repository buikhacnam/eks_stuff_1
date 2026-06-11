#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TF_DIR="$ROOT_DIR/infra/terraform"
K8S_TEMPLATE="$ROOT_DIR/k8s/app.template.yaml"
K8S_RENDER_DIR="$ROOT_DIR/k8s/rendered"
K8S_NAMESPACE="k8s-one"
AWS_PROFILE="${AWS_PROFILE:-default}"
AWS_REGION="${AWS_REGION:-ap-southeast-1}"

log() {
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

require_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "missing required command: $1" >&2
    exit 1
  fi
}

terraform_cmd() {
  terraform -chdir="$TF_DIR" "$@"
}

terraform_output_raw() {
  terraform_cmd output -raw "$1"
}

update_kubeconfig() {
  local cluster_name
  cluster_name="$(terraform_output_raw cluster_name)"
  aws eks update-kubeconfig \
    --name "$cluster_name" \
    --region "$AWS_REGION" \
    --profile "$AWS_PROFILE" \
    >/dev/null
}

wait_for_ingress_hostname() {
  local hostname=""
  local attempts=60

  while [[ $attempts -gt 0 ]]; do
    hostname="$(kubectl -n "$K8S_NAMESPACE" get ingress service-a -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null || true)"
    if [[ -n "$hostname" ]]; then
      printf '%s' "$hostname"
      return 0
    fi
    attempts=$((attempts - 1))
    sleep 10
  done

  return 1
}

render_manifests() {
  local service_a_image="$1"
  local service_b_image="$2"
  local table_name="$3"
  local service_b_role_arn="$4"
  local rendered_file="$K8S_RENDER_DIR/app.yaml"

  mkdir -p "$K8S_RENDER_DIR"

  sed \
    -e "s|__SERVICE_A_IMAGE__|$service_a_image|g" \
    -e "s|__SERVICE_B_IMAGE__|$service_b_image|g" \
    -e "s|__AWS_REGION__|$AWS_REGION|g" \
    -e "s|__DDB_TABLE_NAME__|$table_name|g" \
    -e "s|__SERVICE_B_ROLE_ARN__|$service_b_role_arn|g" \
    "$K8S_TEMPLATE" >"$rendered_file"

  printf '%s' "$rendered_file"
}
