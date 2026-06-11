#!/usr/bin/env bash

set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/common.sh"

require_cmd aws
require_cmd kubectl
require_cmd terraform

PROJECT_TAG="k8s_one"

find_project_vpc_ids() {
  aws ec2 describe-vpcs \
    --region "$AWS_REGION" \
    --profile "$AWS_PROFILE" \
    --filters Name=tag:Project,Values="$PROJECT_TAG" \
    --query 'Vpcs[].VpcId' \
    --output text 2>/dev/null || true
}

cleanup_orphan_alb_resources() {
  local vpc_ids
  local vpc_id
  local lb_arns
  local lb_arn
  local tg_arns
  local tg_arn
  local sg_ids
  local sg_id

  vpc_ids="$(find_project_vpc_ids)"
  if [[ -z "$vpc_ids" ]]; then
    return 0
  fi

  for vpc_id in $vpc_ids; do
    lb_arns="$(aws elbv2 describe-load-balancers \
      --region "$AWS_REGION" \
      --profile "$AWS_PROFILE" \
      --query "LoadBalancers[?VpcId=='${vpc_id}'].LoadBalancerArn" \
      --output text 2>/dev/null || true)"

    for lb_arn in $lb_arns; do
      if [[ -n "$lb_arn" && "$lb_arn" != "None" ]]; then
        log "Deleting leftover ALB ${lb_arn}"
        aws elbv2 delete-load-balancer \
          --region "$AWS_REGION" \
          --profile "$AWS_PROFILE" \
          --load-balancer-arn "$lb_arn" \
          >/dev/null 2>&1 || true
      fi
    done

    if [[ -n "$lb_arns" ]]; then
      log "Waiting for leftover ALBs in ${vpc_id} to disappear"
      for _ in $(seq 1 60); do
        lb_arns="$(aws elbv2 describe-load-balancers \
          --region "$AWS_REGION" \
          --profile "$AWS_PROFILE" \
          --query "LoadBalancers[?VpcId=='${vpc_id}'].LoadBalancerArn" \
          --output text 2>/dev/null || true)"
        if [[ -z "$lb_arns" || "$lb_arns" == "None" ]]; then
          break
        fi
        sleep 10
      done
    fi

    tg_arns="$(aws elbv2 describe-target-groups \
      --region "$AWS_REGION" \
      --profile "$AWS_PROFILE" \
      --query "TargetGroups[?VpcId=='${vpc_id}'].TargetGroupArn" \
      --output text 2>/dev/null || true)"

    for tg_arn in $tg_arns; do
      if [[ -n "$tg_arn" && "$tg_arn" != "None" ]]; then
        log "Deleting leftover target group ${tg_arn}"
        aws elbv2 delete-target-group \
          --region "$AWS_REGION" \
          --profile "$AWS_PROFILE" \
          --target-group-arn "$tg_arn" \
          >/dev/null 2>&1 || true
      fi
    done

    sg_ids="$(aws ec2 describe-security-groups \
      --region "$AWS_REGION" \
      --profile "$AWS_PROFILE" \
      --filters Name=vpc-id,Values="$vpc_id" Name=tag:elbv2.k8s.aws/cluster,Values="$PROJECT_TAG" \
      --query 'SecurityGroups[].GroupId' \
      --output text 2>/dev/null || true)"

    for sg_id in $sg_ids; do
      if [[ -n "$sg_id" && "$sg_id" != "None" ]]; then
        log "Deleting leftover ALB security group ${sg_id}"
        aws ec2 delete-security-group \
          --region "$AWS_REGION" \
          --profile "$AWS_PROFILE" \
          --group-id "$sg_id" \
          >/dev/null 2>&1 || true
      fi
    done
  done
}

log "Initializing Terraform"
terraform_cmd init

ingress_hostname=""
lb_arn=""

if terraform_cmd output cluster_name >/dev/null 2>&1; then
  log "Updating kubeconfig"
  if update_kubeconfig; then
    ingress_hostname="$(kubectl -n "$K8S_NAMESPACE" get ingress service-a -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null || true)"
    if [[ -n "$ingress_hostname" ]]; then
      lb_arn="$(aws elbv2 describe-load-balancers \
        --region "$AWS_REGION" \
        --profile "$AWS_PROFILE" \
        --query "LoadBalancers[?DNSName=='${ingress_hostname}'].LoadBalancerArn | [0]" \
        --output text 2>/dev/null || true)"
    fi

    log "Deleting Kubernetes applications"
    kubectl -n "$K8S_NAMESPACE" delete ingress service-a --ignore-not-found --wait=false || true
    kubectl delete namespace "$K8S_NAMESPACE" --ignore-not-found --wait=false || true

    if [[ -n "$lb_arn" && "$lb_arn" != "None" ]]; then
      log "Waiting for ALB cleanup"
      for _ in $(seq 1 60); do
        if ! aws elbv2 describe-load-balancers \
          --region "$AWS_REGION" \
          --profile "$AWS_PROFILE" \
          --load-balancer-arns "$lb_arn" \
          >/dev/null 2>&1; then
          break
        fi
        sleep 10
      done
    fi
  else
    log "Skipping Kubernetes cleanup because kubeconfig update failed"
  fi
fi

log "Cleaning up orphaned ALB resources"
cleanup_orphan_alb_resources

log "Destroying Terraform-managed infrastructure"
terraform_cmd destroy -auto-approve -var="aws_profile=${AWS_PROFILE}" -var="aws_region=${AWS_REGION}"
