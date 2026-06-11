#!/usr/bin/env bash

set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/common.sh"

require_cmd aws
require_cmd curl
require_cmd kubectl
require_cmd python3
require_cmd terraform

log "Updating kubeconfig"
update_kubeconfig

log "Waiting for application rollouts"
kubectl -n "$K8S_NAMESPACE" rollout status deployment/service-a --timeout=10m
kubectl -n "$K8S_NAMESPACE" rollout status deployment/service-b --timeout=10m

log "Resolving public ingress hostname"
ingress_hostname="$(wait_for_ingress_hostname)"
base_url="http://${ingress_hostname}"

log "Checking service-a health endpoint"
curl --fail --silent --show-error "${base_url}/healthz" >/dev/null

log "Creating a request through service-a"
create_response="$(curl --fail --silent --show-error \
  -X POST "${base_url}/requests" \
  -H 'Content-Type: application/json' \
  -d '{"payload":{"message":"hello from test","source":"scripts/test.sh"}}')"

request_id="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["upstream"]["request_id"])' <<<"$create_response")"
if [[ -z "$request_id" ]]; then
  echo "failed to parse request_id from service-a response" >&2
  exit 1
fi

log "Reading the stored request back through service-a"
get_response="$(curl --fail --silent --show-error "${base_url}/requests/${request_id}")"
python3 -c 'import json,sys; data=json.load(sys.stdin); assert data["upstream"]["request_id"]; assert data["upstream"]["payload"]["message"] == "hello from test"' <<<"$get_response"

ddb_table_name="$(terraform_output_raw ddb_table_name)"
service_b_probe_id="service-b-$(date '+%Y%m%d%H%M%S')"
service_a_probe_id="service-a-$(date '+%Y%m%d%H%M%S')"
tmp_manifest="$(mktemp)"

cleanup() {
  rm -f "$tmp_manifest"
}
trap cleanup EXIT

cat >"$tmp_manifest" <<EOF
apiVersion: batch/v1
kind: Job
metadata:
  name: service-a-ddb-check
  namespace: ${K8S_NAMESPACE}
spec:
  ttlSecondsAfterFinished: 300
  template:
    spec:
      restartPolicy: Never
      serviceAccountName: service-a
      containers:
        - name: aws-cli
          image: public.ecr.aws/aws-cli/aws-cli:2.17.42
          command: ["sh", "-c"]
          args:
            - >
              set -eu;
              if aws dynamodb put-item --region ${AWS_REGION} --table-name ${ddb_table_name}
              --item '{"request_id":{"S":"${service_a_probe_id}"},"payload":{"M":{"message":{"S":"service-a-should-fail"}}},"stored_at":{"S":"probe"},"updated_at":{"S":"probe"},"source":{"S":"job"}}'
              >/tmp/out 2>/tmp/err; then
                echo "service-a unexpectedly wrote to DynamoDB" >&2;
                exit 1;
              fi;
              grep -Eq 'AccessDenied|Unauthorized' /tmp/err;
---
apiVersion: batch/v1
kind: Job
metadata:
  name: service-b-ddb-check
  namespace: ${K8S_NAMESPACE}
spec:
  ttlSecondsAfterFinished: 300
  template:
    spec:
      restartPolicy: Never
      serviceAccountName: service-b
      containers:
        - name: aws-cli
          image: public.ecr.aws/aws-cli/aws-cli:2.17.42
          command: ["sh", "-c"]
          args:
            - >
              set -eu;
              aws dynamodb put-item --region ${AWS_REGION} --table-name ${ddb_table_name}
              --item '{"request_id":{"S":"${service_b_probe_id}"},"payload":{"M":{"message":{"S":"service-b-can-write"}}},"stored_at":{"S":"probe"},"updated_at":{"S":"probe"},"source":{"S":"job"}}';
              aws dynamodb get-item --region ${AWS_REGION} --table-name ${ddb_table_name}
              --key '{"request_id":{"S":"${service_b_probe_id}"}}'
              --query 'Item.request_id.S' --output text | grep -q '${service_b_probe_id}';
EOF

log "Applying IAM verification jobs"
kubectl -n "$K8S_NAMESPACE" delete job service-a-ddb-check service-b-ddb-check --ignore-not-found >/dev/null 2>&1 || true
kubectl apply -f "$tmp_manifest"

log "Waiting for IAM verification jobs to finish"
kubectl -n "$K8S_NAMESPACE" wait --for=condition=complete job/service-a-ddb-check --timeout=5m
kubectl -n "$K8S_NAMESPACE" wait --for=condition=complete job/service-b-ddb-check --timeout=5m

log "All infrastructure checks passed"
