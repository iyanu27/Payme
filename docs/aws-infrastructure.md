# Payme AWS infrastructure

Terraform for the Payme wallet/transfers demo lives in [`terraform/`](../terraform). It is
designed from publicly documented AWS and fintech practice: small blast radius, least
privilege, encryption everywhere, no long-lived credentials, and high availability in prod.

```
terraform/
  modules/
    network/            VPC, subnets, NAT, flow logs, log-encryption KMS key
    eks/                EKS cluster, managed node group, add-ons
    database/           RDS PostgreSQL 17
    messaging/          SQS transfer-events queue + DLQ
    workload-identity/  EKS Pod Identity roles + associations
  global/               ECR repos + GitHub OIDC CI role (one per organisation)
  envs/
    dev/                small, cheap, disposable
    prod/               HA, protected
```

Versions: Terraform `>= 1.9.0, < 2.0.0`; AWS provider `~> 6.59` (locked to 6.74.0);
`terraform-aws-modules/vpc/aws` 6.9.0, `terraform-aws-modules/eks/aws` 21.30.2,
`terraform-aws-modules/eks-pod-identity/aws` 2.11.0. RDS and SQS use plain provider resources.
`terraform-aws-modules/rds/aws` 7.x was not used because it needs Terraform >= 1.11.1.
Lock files cover `darwin_arm64`, `darwin_amd64` and `linux_amd64`.

---

## Accounts: single-account demo, multi-account design

In a real organisation each environment gets its **own AWS account** under AWS Organizations:

| Account         | Stack          | Why                                                                                          |
|-----------------|----------------|----------------------------------------------------------------------------------------------|
| shared-services | `global/`      | Images are built and pushed once, and every environment pulls them. CI credentials never touch prod. |
| dev             | `envs/dev/`    | Experiments can't reach prod data. IAM mistakes stop at the account boundary.                 |
| prod            | `envs/prod/`   | Separate SCPs, billing, CloudTrail and break-glass access.                                    |

An account boundary is the strongest isolation AWS offers. A wildcard IAM policy in dev still
can't read prod data. Every stack takes two optional variables, so the same code works both ways:

* `aws_profile`: a named CLI profile.
* `assume_role_arn`: a deploy role to assume in the target account.

Leave both unset to deploy everything into one account (fine for this demo). In a
multi-account setup, set `ecr_pull_account_ids` in `global/` to the dev and prod account IDs.
That adds an ECR repository policy allowing cross-account pulls. The default is none, which means
same-account only.

---

## What each piece creates and why

### `modules/network`
* A `/16` VPC across **3 AZs** with three subnet tiers:
  * **public** `/24` subnets hold only internet-facing ALBs and NAT gateways. They are tagged
    `kubernetes.io/role/elb=1`.
  * **private** `/20` subnets hold EKS nodes and pods. The VPC CNI gives pods real VPC IPs, so
    these subnets are large. They are tagged `kubernetes.io/role/internal-elb=1`.
  * **database** `/24` subnets hold only RDS. Their route table has **no** NAT or IGW route,
    so the database tier can't reach the internet and can't be reached from it, even if a
    security group is misconfigured.
* **NAT:** dev uses one shared NAT gateway (`single_nat_gateway = true`). Prod uses one per AZ,
  so losing an AZ doesn't break egress for the other two.
* **VPC flow logs** (ALL traffic, 60 s aggregation) go to CloudWatch Logs. This is the network
  audit trail that PCI-DSS-style controls expect.
* The default security group is adopted and stripped of all rules.
* A **KMS CMK for CloudWatch Logs** encrypts the flow logs and the EKS control-plane logs.

### `modules/eks`
* Cluster `payme-<env>` (Kubernetes 1.36 by default).
* **`authentication_mode = "API"`**: access is granted only through EKS access entries, which
  are IAM-native and auditable in CloudTrail. There is no `aws-auth` ConfigMap to drift. The
  identity that runs Terraform gets cluster-admin, and you can add more admins with
  `cluster_admin_principal_arns`.
* **API endpoint:** private access is always on. Public access is limited to
  `cluster_endpoint_public_access_cidrs` (your IP/32). `0.0.0.0/0` is rejected by validation,
  and an empty list disables the public endpoint.
* **Secrets envelope encryption** uses a dedicated KMS CMK with rotation enabled.
* **Control-plane logging:** api, audit, authenticator, controllerManager and scheduler logs go to
  the KMS-encrypted log group. Retention is 30 days in dev and 365 in prod.
* **Add-ons:** `vpc-cni` with **`enableNetworkPolicy=true`** so Kubernetes `NetworkPolicy` is
  enforced, `eks-pod-identity-agent`, `coredns` and `kube-proxy`. `amazon-cloudwatch-observability`
  is optional (`enable_cloudwatch_observability`).
* **Managed node group** (AL2023) runs in the private subnets of all 3 AZs. **IMDSv2 is required
  with hop limit 1**, so pods can't borrow the node's IAM role. Root volumes are encrypted gp3.
* IRSA's OIDC provider is not created because Pod Identity is used instead.

### `modules/database`
* RDS **PostgreSQL 17** (`payme-<env>`), database `payme`, master user `payme_admin`.
* **Not public.** It sits in the database subnets, and its security group allows **5432 only from
  the EKS node SG and the cluster primary SG**. It has no egress rules.
* **`manage_master_user_password = true`**: RDS generates the password, stores it in **Secrets
  Manager** and rotates it. Terraform never sees it, so it isn't in state, plans or outputs.
* One **KMS CMK** encrypts storage, the master secret and Performance Insights.
* **TLS enforced** with `rds.force_ssl=1`. DDL, connections and slow queries are logged and
  exported to CloudWatch. Enhanced Monitoring runs at 60 s and IAM DB auth is enabled.
* Settings per environment:

  | | dev | prod |
  |---|---|---|
  | class | db.t4g.micro | db.t4g.medium |
  | Multi-AZ | no | **yes** (synchronous standby, automatic failover) |
  | backups | 7 days | 30 days |
  | deletion protection | off | **on**, plus a final snapshot on delete |
  | Performance Insights | off | on (KMS-encrypted) |

### `modules/messaging`
* `payme-<env>-transfer-events` with long polling, a 60 s visibility timeout and 4-day retention.
* `payme-<env>-transfer-events-dlq` receives messages after **5** failed receives (`maxReceiveCount`).
  It keeps them for 14 days for investigation or redrive, and a redrive-allow policy limits it to the
  main queue.
* **SSE-SQS** encryption is on for both queues, and their queue policies **deny any non-TLS request**.
  SSE-SQS was chosen so producers and consumers need no KMS permissions. Switching to a CMK only
  means setting `kms_master_key_id` and granting `kms:GenerateDataKey`/`kms:Decrypt` to the two
  roles.

### `modules/workload-identity` (EKS Pod Identity)
Each Kubernetes service account gets **one IAM role**, scoped to exact resource ARNs. The roles
trust only `pods.eks.amazonaws.com` and are bound through a Pod Identity association
(cluster + namespace + service account). Pods get short-lived credentials, and no AWS keys are
stored anywhere.

| namespace / service account | role | permissions |
|---|---|---|
| `payme/ledger-api` | `payme-<env>-ledger-api` | `sqs:SendMessage`, `GetQueueUrl`, `GetQueueAttributes` on the transfer-events queue |
| `payme/notifications-worker` | `payme-<env>-notifications-worker` | `sqs:ReceiveMessage`, `DeleteMessage`, `ChangeMessageVisibility`, `GetQueueUrl`, `GetQueueAttributes` on the queue |
| `external-secrets/external-secrets` | `payme-<env>-external-secrets` | `secretsmanager:GetSecretValue`, `DescribeSecret` on **the RDS master secret only**, plus `kms:Decrypt` on the RDS CMK via Secrets Manager |
| `kube-system/aws-load-balancer-controller` | `payme-<env>-aws-lb-controller` | the upstream AWS Load Balancer Controller policy |
| `amazon-cloudwatch/cloudwatch-agent` (optional) | `payme-<env>-cloudwatch-agent` | CloudWatch agent policy |

The upstream module's built-in External Secrets policy was **not** used. It grants
`secretsmanager:ListSecrets` and `BatchGetSecretValue` on `*`, which is more than this workload needs.

### `global/`
* ECR repos `payme/ledger-api` and `payme/notifications-worker`:
  * **IMMUTABLE tags**, so a released tag always points to the same image. This matters for audit
    and rollback.
  * **Scan on push** and **KMS** encryption (the AWS-managed `aws/ecr` key by default, or a CMK via
    `ecr_kms_key_arn`).
  * A lifecycle rule **keeps the last 30 images**.
  * An optional cross-account pull policy (`ecr_pull_account_ids`).
* The **GitHub Actions OIDC provider** and the IAM role **`payme-github-ci`**:
  * The trust policy requires `aud = sts.amazonaws.com` and
    `sub = repo:iyanu27/Payme:ref:refs/heads/main` (**StringEquals**, so pull requests, other
    branches, tags, forks and `environment:` jobs are all rejected).
  * The permissions are `ecr:GetAuthorizationToken` plus push actions (and the `BatchGetImage` and
    `GetDownloadUrlForLayer` calls that buildx needs) on **those two repositories only**. The role
    can't touch EKS, RDS or anything else.
  * No AWS access keys are stored in GitHub.

---

## Contract outputs (`envs/<env>`)

| output | example |
|---|---|
| `cluster_name` | `payme-dev` |
| `region` | `us-east-1` |
| `kubeconfig_command` | `aws eks update-kubeconfig --region us-east-1 --name payme-dev` |
| `vpc_id` | `vpc-…` |
| `rds_endpoint` | `payme-dev.xxxx.us-east-1.rds.amazonaws.com` (host only) |
| `rds_port` | `5432` |
| `rds_database_name` | `payme` |
| `rds_master_secret_arn` / `rds_master_secret_name` | `arn:aws:secretsmanager:…:secret:rds!db-…` / `rds!db-…` |
| `sqs_queue_url` / `sqs_queue_name` | `https://sqs.…/payme-dev-transfer-events` / `payme-dev-transfer-events` |
| `sqs_dlq_url` | `https://sqs.…/payme-dev-transfer-events-dlq` |

There are also informational outputs: `app_namespace`, `workload_role_arns` and `nat_public_ips`.
`global/` outputs `ecr_registry`, `ecr_repository_urls`, `ecr_ledger_api_url`,
`ecr_notifications_worker_url`, `ci_role_arn` and `github_oidc_provider_arn`.

### Notes for the app, Helm and CI side
* **Pod Identity:** service accounts need **no** `eks.amazonaws.com/role-arn` annotation. The
  associations already exist for the exact namespace and service-account names above. Use a recent
  AWS SDK that supports the container credential provider (Pod Identity).
* **IMDS hop limit is 1**, so pods can't discover the region or VPC from instance metadata. Set
  `AWS_REGION` in the pods. Give the AWS Load Balancer Controller chart `region` and
  `vpcId` (from the outputs) explicitly.
* **Database:** the secret contains only `{"username","password"}`. Take host, port and dbname from
  the outputs. TLS is **required** (`sslmode=require`, or `verify-full` with the RDS CA bundle).
  RDS rotates the password, so the app should re-read the secret or the External Secrets refresh
  should be short (for example 1h).
* **External Secrets:** use a `SecretStore`/`ClusterSecretStore` with `provider.aws.service:
  SecretsManager` and no `auth` block (Pod Identity supplies credentials). Reference the secret by
  `rds_master_secret_name` or ARN.
* **NetworkPolicy is enforced.** A default-deny policy must still allow DNS (kube-dns 53/UDP+TCP),
  egress to RDS on 5432 and egress on 443 to AWS APIs (SQS, Secrets Manager, STS) through NAT.
* **CI:** the workflow needs `permissions: id-token: write`, must run on a push to `main`, and
  **must not** use a job-level `environment:` because that changes the OIDC `sub` claim. Tags are
  immutable, so push unique tags such as the git SHA. Re-pushing `latest` will fail.
* **Kubernetes deploys aren't covered by the CI role** (it can only push images). Deploy with
  kubectl/helm from an allow-listed IP, or with GitOps.

---

## Bootstrap (first-time setup)

Terraform 1.9 doesn't support S3-native state locking (`use_lockfile` needs >= 1.10, GA in 1.11),
so locking uses a **DynamoDB table**. Lock settings are passed through `-backend-config`. After
upgrading Terraform, switch to `-backend-config="use_lockfile=true"` and drop the table. No code
change is needed.

### 0. State bucket and lock table (by hand, once per account that holds state)
```bash
export AWS_REGION=us-east-1
export TF_STATE_BUCKET=payme-tfstate-<account-id>   # globally unique
export TF_LOCK_TABLE=payme-tf-locks

aws s3api create-bucket --bucket "$TF_STATE_BUCKET" --region "$AWS_REGION"
# (outside us-east-1 add: --create-bucket-configuration LocationConstraint=$AWS_REGION)
aws s3api put-bucket-versioning --bucket "$TF_STATE_BUCKET" \
  --versioning-configuration Status=Enabled
aws s3api put-bucket-encryption --bucket "$TF_STATE_BUCKET" \
  --server-side-encryption-configuration \
  '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"aws:kms"},"BucketKeyEnabled":true}]}'
aws s3api put-public-access-block --bucket "$TF_STATE_BUCKET" \
  --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
aws dynamodb create-table --table-name "$TF_LOCK_TABLE" \
  --attribute-definitions AttributeName=LockID,AttributeType=S \
  --key-schema AttributeName=LockID,KeyType=HASH \
  --billing-mode PAY_PER_REQUEST --region "$AWS_REGION"
```
Optionally, add a bucket policy that denies `aws:SecureTransport = false`.

Create a git-ignored `backend.hcl` in each stack directory, or pass the same values inline:
```hcl
bucket         = "payme-tfstate-<account-id>"
region         = "us-east-1"
dynamodb_table = "payme-tf-locks"
```

### 1. global
```bash
cd terraform/global
cp terraform.tfvars.example terraform.tfvars   # edit
terraform init -backend-config=backend.hcl
terraform plan -out tfplan && terraform apply tfplan
terraform output   # ecr_registry, ecr_repository_urls, ci_role_arn -> GitHub repo variables
```

### 2. dev
```bash
cd terraform/envs/dev
cp terraform.tfvars.example terraform.tfvars
# set cluster_endpoint_public_access_cidrs = ["$(curl -s https://checkip.amazonaws.com)/32"]
terraform init -backend-config=backend.hcl
terraform plan -out tfplan && terraform apply tfplan     # ~20-25 min (EKS + RDS)
$(terraform output -raw kubeconfig_command)
kubectl get nodes
```

### 3. prod
The steps are the same in `terraform/envs/prod`, using a separate account or `assume_role_arn` if
you have one.

State keys: `payme/global/terraform.tfstate`, `payme/dev/terraform.tfstate`,
`payme/prod/terraform.tfstate`.

---

## Approximate monthly cost (us-east-1, on-demand list prices; **approximate**, so check the AWS Pricing Calculator)

| item | dev | prod |
|---|---|---|
| EKS control plane ($0.10/h) | $73 | $73 |
| NAT gateway (~$33/mo each) + data processing | 1 x $33 + ~$5 | 3 x $33 + ~$15 |
| Nodes | 2 x t3.medium ≈ $61 | 3 x m6i.large ≈ $210 |
| Node EBS (gp3 50 GiB each) | ≈ $8 | ≈ $12 |
| RDS | db.t4g.micro single-AZ ≈ $12 + 20 GiB ≈ $3 | db.t4g.medium Multi-AZ ≈ $95 + 50 GiB x2 ≈ $12 |
| ALB (1, created by the LB controller) | ≈ $20 | ≈ $25-30 |
| CloudWatch Logs (flow + control-plane + RDS) | ≈ $10-20 | ≈ $30-60 |
| Public IPv4 (NAT EIPs, ALB) at $3.65 each | ≈ $10 | ≈ $20 |
| KMS keys (3 x $1), Secrets Manager ($0.40), SQS, ECR storage | ≈ $5 | ≈ $5 |
| **Total (rough)** | **≈ $240-260 / month** | **≈ $600-650 / month** |

The biggest dev savings come from destroying the stack when you aren't using it, because EKS,
NAT and RDS bill hourly. The optional CloudWatch observability add-on adds Container Insights
charges.

---

## Teardown order

Load balancers created by the AWS Load Balancer Controller **aren't in Terraform state**. If you
destroy the VPC first, the destroy hangs on ENIs and security groups the controller still owns.

1. **Remove what creates AWS resources from inside the cluster:**
   ```bash
   kubectl delete ingress --all -A
   kubectl get svc -A | grep LoadBalancer   # delete any type=LoadBalancer Services
   # wait until the ALBs/NLBs and target groups disappear:
   aws elbv2 describe-load-balancers --query 'LoadBalancers[].LoadBalancerName'
   helm uninstall -n payme <releases>; helm uninstall -n kube-system aws-load-balancer-controller
   ```
2. **prod:** set `deletion_protection = false` in `envs/prod/main.tf` (both EKS and RDS),
   then `terraform apply`. Then run `terraform destroy`. RDS takes a final snapshot named
   `payme-prod-final`. Delete it by hand if you don't need it.
3. **dev:** `terraform destroy`.
4. **global:** delete the images first, because the repos have no `force_delete`:
   ```bash
   for r in payme/ledger-api payme/notifications-worker; do
     aws ecr list-images --repository-name $r --query 'imageIds[]' --output json > /tmp/ids.json
     aws ecr batch-delete-image --repository-name $r --image-ids file:///tmp/ids.json
   done
   terraform destroy
   ```
5. Finally, empty and delete the state bucket (including all object versions) and the lock table.

KMS keys enter a 30-day pending-deletion window. Customer-managed keys keep billing until they're
deleted.

---

## Static analysis

* `terraform fmt -recursive` and `terraform validate` pass for `global`, `envs/dev` and `envs/prod`.
* Checkov runs on every root with external modules downloaded
  (`--download-external-modules true`). Remaining findings are suppressed inline with
  `# checkov:skip=<ID>:<reason>`:
  * `CKV_TF_1`: registry modules are pinned to exact versions instead of commit hashes.
  * `CKV_AWS_157` and `CKV_AWS_293`: RDS Multi-AZ and deletion protection are deliberately
    variables (off in dev, on in prod).
  * `CKV_AWS_338`: flow-log retention is 30 days in dev for cost and 365 days in prod.
  * `CKV_AWS_109`, `CKV_AWS_111` and `CKV_AWS_356` on KMS key policies: key policies must use
    `Resource "*"`.
  * The same IDs on the pod-identity module calls: Checkov evaluates the policy documents of
    integrations that are disabled (`count = 0`). The only real hit is the AWS-published Load
    Balancer Controller policy.
  * `CKV_AWS_37`, `CKV_AWS_58`, `CKV2_AWS_5` and `CKV2_AWS_12`: false positives where Checkov
    can't resolve values passed into the upstream EKS/VPC modules.

## Office hours (`modules/office-hours`)

EventBridge Scheduler stops non-production outside working hours, Monday to Friday, in `office_hours_timezone` (default Africa/Lagos):

| Time | Schedule | API called |
|---|---|---|
| 07:50 | `payme-dev-db-start` | `rds:startDBInstance` |
| 08:00 | `payme-dev-nodes-start` | `eks:updateNodegroupConfig` (min/desired back to 2) |
| 17:00 | `payme-dev-nodes-stop` | `eks:updateNodegroupConfig` (min/desired 0) |
| 17:05 | `payme-dev-db-stop` | `rds:stopDBInstance` |

**Why universal targets instead of Lambda:** there is no function code to build, patch, version or monitor. The scheduler role is scoped to one node group ARN, one DB instance ARN and its own DLQ.

**Why this order:** the database must be available before pods start (their readiness probes check it), and pods should be gone before it stops.

**What keeps billing overnight:** EKS control plane (~$0.10/h), NAT gateway, ALB, EBS/RDS storage. Only EC2 nodes and the RDS instance hours stop.

**Interaction with Terraform:** the EKS module ignores `desired_size` drift but not `min_size`. In the daytime the schedule has put min/desired back to the Terraform values, so plans are clean. Avoid applying at night.

**Enabled:** dev (`enable_office_hours = true`); prod defaults to `false`.

## Terraform pipeline (`.github/workflows/terraform.yml`)

After the one-time bootstrap of `global`, GitHub Actions runs all plans and applies.

| Role (created in `global/terraform-pipeline.tf`) | Trusted OIDC subjects | Permissions |
|---|---|---|
| `payme-terraform-plan` | `repo:iyanu27/Payme:pull_request`, `…:ref:refs/heads/main` | `ReadOnlyAccess` + read state + take/release the DynamoDB lock |
| `payme-terraform-apply` | `…:environment:global`, `…:environment:dev`, `…:environment:prod` | `AdministratorAccess` (see below) |

- **Pull requests** plan every stack with the read-only role and post each plan as a PR comment.
- **Merges to main** apply global → dev → prod. Each job runs in its GitHub environment, so environment protection rules (required reviewers, main-only) gate every apply. The apply role can't be assumed outside those environments.
- **Why the apply role is broad.** Terraform here creates IAM roles, KMS keys, VPCs, EKS and RDS, so a narrow policy breaks with every new resource type. The control is *who* can assume it. In an AWS Organization, add a permissions boundary to the role and SCPs that block the riskiest actions (for example leaving the organization, or disabling CloudTrail), and give each workload account its own apply role: override `AWS_TF_APPLY_ROLE_ARN` per GitHub environment.
- **Dev office hours.** The dev apply job refuses to run 17:00–08:00 and at weekends, when the node group is at zero.
- **Bootstrap and final teardown of `global` stay manual**, because `global` contains the pipeline's own roles.
