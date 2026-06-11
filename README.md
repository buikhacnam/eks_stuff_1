# eks-stuff-1

```mermaid
flowchart TB
    subgraph AWS["AWS Account"]
        subgraph EKSCP["EKS Control Plane (AWS-managed)"]
            APISERVER["Kubernetes API server"]
            ETCD["Cluster state store"]
            SCHED["Scheduler"]
            CM["Controller manager"]
            APISERVER --> ETCD
            APISERVER --> SCHED
            APISERVER --> CM
        end

        subgraph NODES["EKS Managed Node Group (your EC2 worker nodes)"]
            subgraph NODE1["Worker node"]
                K1["kubelet / kube-proxy"]
                P1["aws-load-balancer-controller pod"]
                P2["service-a pod"]
                P3["service-b pod"]
                K1 --> P1
                K1 --> P2
                K1 --> P3
            end

            subgraph NODE2["Worker node"]
                K2["kubelet / kube-proxy"]
                P4["aws-load-balancer-controller pod"]
                P5["service-a pod"]
                P6["service-b pod"]
                K2 --> P4
                K2 --> P5
                K2 --> P6
            end
        end

        ALB["AWS Application Load Balancer"]
    end

    APISERVER <--> P1
    APISERVER <--> P4
    APISERVER <--> P2
    APISERVER <--> P3
    APISERVER <--> P5
    APISERVER <--> P6

    P1 -. watches Ingress and calls AWS APIs .-> ALB
    P4 -. standby replica / webhook traffic .-> ALB
    ALB --> P2
    ALB --> P5
```


## Layout
- `infra/terraform`: AWS and EKS infrastructure.
- `k8s/app.template.yaml`: templated Kubernetes resources applied after image build/push.
- `scripts/deploy.sh`: provisions infra, builds images, pushes to ECR, and deploys manifests.
- `scripts/test.sh`: validates the public flow and IRSA/DynamoDB access boundaries.
- `scripts/destroy.sh`: removes Kubernetes resources first, then destroys Terraform resources.

## Prerequisites
- AWS CLI configured with the `default` profile.
- Terraform `>= 1.8`.
- Docker.
- `kubectl`.
- Access to build and push images to ECR.

## Usage
```bash
./scripts/deploy.sh
./scripts/test.sh
./scripts/destroy.sh
```
