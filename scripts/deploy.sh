#!/usr/bin/env bash

set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/common.sh"

require_cmd aws
require_cmd docker
require_cmd git
require_cmd kubectl
require_cmd sed
require_cmd terraform

log "Initializing Terraform"
terraform_cmd init

log "Applying infrastructure in ${AWS_REGION}"
terraform_cmd apply -auto-approve -var="aws_profile=${AWS_PROFILE}" -var="aws_region=${AWS_REGION}"

log "Updating kubeconfig"
update_kubeconfig

service_a_repo="$(terraform_output_raw service_a_repository_url)"
service_b_repo="$(terraform_output_raw service_b_repository_url)"
ddb_table_name="$(terraform_output_raw ddb_table_name)"
service_b_role_arn="$(terraform_output_raw service_b_irsa_role_arn)"

image_tag_base="$(git rev-parse --short HEAD 2>/dev/null || true)"
if [[ -z "$image_tag_base" ]]; then
  image_tag_base="manual"
fi
image_tag="${image_tag_base}-$(date '+%Y%m%d%H%M%S')"

registry_host="${service_a_repo%/*}"

log "Logging in to ECR ${registry_host}"
aws ecr get-login-password --region "$AWS_REGION" --profile "$AWS_PROFILE" \
  | docker login --username AWS --password-stdin "$registry_host"

log "Building and pushing service-a:${image_tag}"
docker build --platform linux/amd64 -t "${service_a_repo}:${image_tag}" "$ROOT_DIR/service-a"
docker push "${service_a_repo}:${image_tag}"

log "Building and pushing service-b:${image_tag}"
docker build --platform linux/amd64 -t "${service_b_repo}:${image_tag}" "$ROOT_DIR/service-b"
docker push "${service_b_repo}:${image_tag}"

log "Rendering Kubernetes manifests"
rendered_manifest="$(render_manifests "${service_a_repo}:${image_tag}" "${service_b_repo}:${image_tag}" "$ddb_table_name" "$service_b_role_arn")"

log "Applying Kubernetes resources"
kubectl apply -f "$rendered_manifest"

log "Waiting for service deployments"
kubectl -n "$K8S_NAMESPACE" rollout status deployment/service-a --timeout=10m
kubectl -n "$K8S_NAMESPACE" rollout status deployment/service-b --timeout=10m

log "Waiting for public ingress hostname"
ingress_hostname="$(wait_for_ingress_hostname)"
log "Deployment complete. Service A is available at http://${ingress_hostname}"
