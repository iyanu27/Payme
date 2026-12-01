# 💸 Payme: Wallet & Transfers Platform on AWS EKS

A **fintech-style payments platform** on AWS: a wallet and transfer service with a real
double-entry ledger, delivered to **Amazon EKS** with **Terraform**, **GitHub Actions**,
**Helm** and **Argo CD**, using one AWS account per environment and **no long-lived credentials**.

![Payme architecture](docs/images/architecture.svg)

---

## 🚀 Why this project exists

Moving money is where correctness and security stop being optional. This project shows how a
payments service is built and run the way regulated fintechs do on AWS:

- 💰 **Money is never lost or double-spent**: double-entry ledger, idempotency keys, row locks
- 📨 **Events are never lost**: a transactional outbox to SQS, with a dead-letter queue
- 🏗️ **All infrastructure is code**: Terraform modules, one stack per environment
- 🔐 **No passwords between systems**: EKS Pod Identity, GitHub OIDC, Secrets Manager
- 🔄 **Git is the only way to deploy**: CI builds and scans; Argo CD deploys

> ⚠️ A personal portfolio project, designed from publicly documented AWS and fintech practices.

---

## 🧠 What this repository shows

| Capability | How it's done here |
|---|---|
| Ledger correctness | Double-entry ledger in minor units (kobo); every transfer writes a debit and a credit that sum to zero |
| No double payments | `Idempotency-Key` on every money movement; a retry returns the original result |
| No overdrafts under load | Both accounts locked in a fixed order (`SELECT … FOR UPDATE`); proven by a 25-way concurrency test |
| Reliable events | Transactional outbox → SQS → worker; at-least-once with dedupe; DLQ after 5 failures |
| Multi-account AWS | Shared services account (ECR, CI role) + one workload account per environment |
| Least privilege | One IAM role per Kubernetes service account (EKS Pod Identity) with only the actions it needs |
| Secrets | RDS-managed password in Secrets Manager → External Secrets Operator → Kubernetes Secret |
| GitOps | Argo CD in each cluster; dev updates on every push; prod through a reviewed PR |
| Supply chain | Tests on real PostgreSQL, Helm/Kubernetes/Terraform validation, Trivy scan before push |

---

## 🧱 Platform overview

### Services

| Service | What it does |
|---|---|
| **ledger-api** (.NET 10) | Accounts, deposits, transfers, balances and transaction history; writes `transfer.completed` events to an outbox and publishes them to SQS |
| **notifications-worker** (.NET 10) | Long-polls SQS, skips duplicates, sends a notification per transfer (logged in this demo) |

### API

| Method | Path | Notes |
|---|---|---|
| POST | `/api/accounts` | `{ "ownerName": "Ada Obi" }` |
| GET | `/api/accounts/{id}` | Balance is the sum of ledger entries |
| GET | `/api/accounts/{id}/transactions` | Last 50 entries |
| POST | `/api/accounts/{id}/deposits` | `{ "amountMinor": 5000000 }` + `Idempotency-Key` header |
| POST | `/api/transfers` | `{ fromAccountId, toAccountId, amountMinor, reference }` + `Idempotency-Key` |
| GET | `/api/transfers/{id}` | |
| GET | `/health/live`, `/health/ready`, `/metrics` | Probes and Prometheus metrics |

Responses: `201` created · `200` idempotent replay · `409` key reused with a different body ·
`422` insufficient funds · `400` invalid request or missing key.

### Platform and DevOps

| Layer | Tools |
|---|---|
| Cloud | AWS (Organizations-ready, one account per environment) |
| Infrastructure as Code | Terraform: modules for network, EKS, database, messaging, workload identity |
| Compute | Amazon EKS, managed node groups across 3 AZs |
| Data | Amazon RDS for PostgreSQL 17 (private, encrypted, Multi-AZ in prod) |
| Messaging | Amazon SQS + dead-letter queue |
| Secrets | AWS Secrets Manager + External Secrets Operator |
| Identity | EKS Pod Identity (pods), GitHub OIDC (CI) |
| Ingress | AWS Load Balancer Controller → Application Load Balancer (optional ACM TLS + AWS WAF) |
| Packaging | Docker, Helm (one shared chart), ECR (immutable tags) |
| CI | GitHub Actions + Trivy |
| CD | Argo CD (GitOps) |
| Observability | Prometheus + Grafana, CloudWatch (control plane, containers, VPC flow logs) |

---

## 🔁 How a transfer flows

```mermaid
sequenceDiagram
    autonumber
    participant C as Client
    participant ALB as ALB
    participant L as ledger-api
    participant DB as RDS PostgreSQL
    participant Q as SQS
    participant W as notifications-worker

    C->>ALB: POST /api/transfers (Idempotency-Key)
    ALB->>L: forward
    L->>DB: key already used? → return the original result
    L->>DB: BEGIN · lock both accounts (FOR UPDATE, fixed order)
    L->>DB: check balance · insert transfer + debit + credit + outbox event
    L->>DB: COMMIT
    L-->>C: 201 Created
    loop every second
        L->>DB: unpublished outbox rows (FOR UPDATE SKIP LOCKED)
        L->>Q: SendMessage(transfer.completed)
        L->>DB: mark published
    end
    W->>Q: ReceiveMessage (long poll)
    W->>W: dedupe by transfer id · notify
    W->>Q: DeleteMessage (or retry → DLQ after 5)
```

---

## 🧰 Why each tool

| Tool | Why it's here |
|---|---|
| **Separate AWS accounts** | The strongest isolation AWS offers: a mistake or breach in dev can't touch prod, and costs and permissions are separate |
| **Terraform modules** | The same reviewed modules build dev and prod; environments differ only in variables (sizes, Multi-AZ, deletion protection) |
| **EKS** | Managed Kubernetes control plane; runs several services with one deployment model |
| **3 Availability Zones** | Losing one data centre doesn't take the service down; pods spread across zones |
| **RDS PostgreSQL** | Transactions and row locks for the ledger; AWS handles backups, patching and Multi-AZ failover |
| **SQS + DLQ** | Decouples notifications from payments; failures retry, then park in a DLQ instead of blocking |
| **Transactional outbox** | Writing the event in the same database transaction as the transfer means you never get one without the other |
| **Secrets Manager + External Secrets** | RDS creates and can rotate the DB password; it never appears in Git, Terraform state outputs or CI |
| **EKS Pod Identity** | Each service gets only its own permissions (e.g. the worker can read SQS but not send); no access keys exist |
| **GitHub OIDC** | CI assumes a role trusted only for `main` of this repo, and can only push two ECR repos |
| **Helm (one chart)** | Every service is deployed the same way; per-environment values files hold the differences |
| **Argo CD** | Pull-based delivery: CI has no cluster credentials; drift is reverted; every release is a commit |
| **AWS Load Balancer Controller** | Kubernetes Ingress → managed ALB with health checks; add TLS (ACM) and AWS WAF by setting two values |
| **Trivy** | Images with fixable HIGH/CRITICAL vulnerabilities never reach ECR |
| **Testcontainers** | Ledger tests run on real PostgreSQL, because locks and unique constraints are the correctness guarantees |

---

## 📂 Repository structure

```text
Payme/
├── services/
│   ├── ledger-api/              # .NET 10 API: ledger, transfers, outbox publisher, EF Core migrations
│   ├── ledger-api-tests/        # integration tests on real PostgreSQL (Testcontainers)
│   └── notifications-worker/    # .NET 10 SQS consumer
├── charts/payme-service/        # one Helm chart for every service
├── deploy/
│   ├── dev/                     # values per service + platform objects for the dev cluster
│   └── prod/                    # same for prod (changed only by promotion PRs)
├── argocd/{dev,prod}/           # Argo CD project + applications per cluster
├── terraform/
│   ├── modules/                 # network · eks · database · messaging · workload-identity · office-hours
│   ├── global/                  # shared services: ECR + GitHub OIDC CI role
│   └── envs/{dev,prod}/         # one stack per environment/account
├── .github/workflows/           # ci.yml · promote.yml · terraform.yml
├── docker-compose.yml           # run everything locally (Postgres + SQS emulator)
└── docs/                        # architecture diagram, infrastructure notes
```

---

## 🌿 Environments and promotion

| | dev | prod |
|---|---|---|
| AWS account | workload account (dev) | workload account (prod) |
| EKS nodes | 2 | 3, across 3 AZs |
| RDS | single-AZ | Multi-AZ, deletion protection |
| NAT gateways | 1 | 1 per AZ |
| Autoscaling (HPA) | off | on |
| Deployed when | every push to `main` | a promotion PR is merged |

```text
push to main → CI: test · validate · build · scan · push to ECR → commit tag to deploy/dev
            → Argo CD (dev cluster) syncs
"Promote dev to prod" workflow → PR copying dev's tags to deploy/prod → review + merge
            → Argo CD (prod cluster) syncs the same images
```

---

## 🧪 Run it locally

Needs Docker.

```bash
git clone git@github.com:iyanu27/Payme.git && cd Payme
docker compose up --build
```

Try a transfer:

```bash
A=http://localhost:8080
ADA=$(curl -s -X POST $A/api/accounts -H 'Content-Type: application/json' -d '{"ownerName":"Ada"}' | jq -r .id)
BAYO=$(curl -s -X POST $A/api/accounts -H 'Content-Type: application/json' -d '{"ownerName":"Bayo"}' | jq -r .id)
curl -s -X POST $A/api/accounts/$ADA/deposits -H 'Content-Type: application/json' \
  -H 'Idempotency-Key: deposit-0001' -d '{"amountMinor":5000000}'
curl -s -X POST $A/api/transfers -H 'Content-Type: application/json' -H 'Idempotency-Key: transfer-0001' \
  -d "{\"fromAccountId\":\"$ADA\",\"toAccountId\":\"$BAYO\",\"amountMinor\":1250000,\"reference\":\"rent\"}"
curl -s $A/api/accounts/$ADA                       # balanceMinor: 3750000
docker compose logs notifications-worker | grep Notification
```

Run the tests (needs the .NET 10 SDK and Docker):

```bash
dotnet test services/ledger-api-tests
```

---

## ☁️ Deploy it to AWS yourself

Costs roughly **$240–260/month for dev** and **$600–650/month for prod** while running (EKS control plane ~$73 each,
NAT gateways, nodes, RDS, ALB); see [docs/aws-infrastructure.md](docs/aws-infrastructure.md). Destroy it when you're not using it.

**Tools:** AWS CLI v2, Terraform ≥ 1.9, kubectl, Helm, Docker with buildx.

### 1. State bucket and lock table (once)

```bash
BUCKET=payme-tfstate-<your-account-id>     # globally unique
aws s3api create-bucket --bucket $BUCKET --region us-east-1
aws s3api put-bucket-versioning --bucket $BUCKET --versioning-configuration Status=Enabled
aws s3api put-bucket-encryption --bucket $BUCKET --server-side-encryption-configuration \
  '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"aws:kms"},"BucketKeyEnabled":true}]}'
aws s3api put-public-access-block --bucket $BUCKET \
  --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
aws dynamodb create-table --table-name payme-tf-locks --billing-mode PAY_PER_REQUEST --region us-east-1 \
  --attribute-definitions AttributeName=LockID,AttributeType=S --key-schema AttributeName=LockID,KeyType=HASH
```

In each of `terraform/global`, `terraform/envs/dev` and `terraform/envs/prod`, create a git-ignored `backend.hcl`:

```hcl
bucket         = "payme-tfstate-<your-account-id>"
region         = "us-east-1"
dynamodb_table = "payme-tf-locks"   # state locking (Terraform 1.9; on ≥1.11 use use_lockfile = true instead)
```

Each stack's `backend.tf` already sets its own state key (`payme/global/…`, `payme/dev/…`, `payme/prod/…`).

### 2. Bootstrap the shared stack once, by hand

This is the only `terraform apply` you run yourself. It creates ECR, the CI role, and the two
roles the Terraform pipeline uses. From then on the pipeline manages everything, including itself.

```bash
cd terraform/global
cp terraform.tfvars.example terraform.tfvars          # set terraform_state_bucket = "payme-tfstate-<account-id>"
terraform init -backend-config=backend.hcl
terraform apply
terraform output                                      # role ARNs and ECR URLs for the next step
```

### 3. Connect the Terraform pipeline and let it build dev

In GitHub → **Settings → Secrets and variables → Actions → Variables**, add:

| Variable | Value |
|---|---|
| `AWS_REGION` | `us-east-1` |
| `TF_STATE_BUCKET` | your state bucket |
| `TF_LOCK_TABLE` | `payme-tf-locks` |
| `AWS_TF_PLAN_ROLE_ARN` | `global` → `terraform_plan_role_arn` |
| `AWS_TF_APPLY_ROLE_ARN` | `global` → `terraform_apply_role_arn` |
| `DEV_EKS_API_CIDRS` | `["<your-ip>/32"]` (who may reach the dev EKS API) |
| `PROD_EKS_API_CIDRS` | `["<your-ip>/32"]` |

In **Settings → Environments**, create `global`, `dev` and `prod`. For `prod` (and ideally `global`),
add **Required reviewers** and limit deployments to the `main` branch.

Then **Actions → Terraform → Run workflow** with stack `dev` and action `apply` (about 20 minutes),
or merge any change under `terraform/`. When it finishes, connect kubectl:

```bash
aws eks update-kubeconfig --name payme-dev --region us-east-1
kubectl get nodes
```

To read outputs on your laptop (read-only), run `terraform init -backend-config=backend.hcl` and then `terraform output` in `terraform/envs/dev`.

### 4. Cluster add-ons

```bash
helm repo add eks https://aws.github.io/eks-charts
helm repo add external-secrets https://charts.external-secrets.io
helm repo add metrics-server https://kubernetes-sigs.github.io/metrics-server/
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo add argo https://argoproj.github.io/argo-helm
helm repo update

helm install aws-load-balancer-controller eks/aws-load-balancer-controller --version 3.7.0 -n kube-system \
  --set clusterName=payme-dev --set serviceAccount.name=aws-load-balancer-controller \
  --set region=$(terraform output -raw region) --set vpcId=$(terraform output -raw vpc_id)
helm install external-secrets external-secrets/external-secrets --version 2.15.0 -n external-secrets --create-namespace
helm install metrics-server metrics-server/metrics-server --version 3.14.0 -n kube-system
helm install monitoring prometheus-community/kube-prometheus-stack --version 94.3.0 -n monitoring --create-namespace \
  --set alertmanager.enabled=false --set prometheus.prometheusSpec.serviceMonitorSelectorNilUsesHelmValues=false
helm install argocd argo/argo-cd --version 10.20.2 -n argocd --create-namespace
```

The load balancer controller and External Secrets get their AWS permissions from the Pod Identity
associations Terraform already created, matched by namespace and service account name.

### 5. Point the values at your AWS

Fill the CAPITALISED placeholders in `deploy/dev/*.yaml` and `deploy/dev/platform/cluster-secret-store.yaml`:

| Placeholder | Terraform output |
|---|---|
| `ECR_LEDGER_API_URL` | `global` → `ecr_ledger_api_url` |
| `ECR_NOTIFICATIONS_WORKER_URL` | `global` → `ecr_notifications_worker_url` |
| `AWS_REGION_VALUE` | `envs/dev` → `region` |
| `SQS_QUEUE_URL` | `envs/dev` → `sqs_queue_url` |
| `RDS_ENDPOINT` | `envs/dev` → `rds_endpoint` |
| `RDS_MASTER_SECRET_NAME` | `envs/dev` → `rds_master_secret_name` |

Commit and push: Argo CD deploys what is in GitHub.

### 6. Connect GitHub Actions

Repo → **Settings → Secrets and variables → Actions → Variables**:
- `AWS_CI_ROLE_ARN` (`global` → `ci_role_arn`)
- `AWS_REGION`
- `ECR_REGISTRY` (`global` → `ecr_registry`)

Then **Settings → Actions → General**: *Read and write* permissions, and allow GitHub Actions to create pull requests.

### 7. First images, then hand over to Argo CD

```bash
REG=$(terraform -chdir=terraform/global output -raw ecr_registry)
aws ecr get-login-password | docker login --username AWS --password-stdin $REG
docker buildx build --platform linux/amd64 -t $REG/payme/ledger-api:v0.1.0 --push services/ledger-api
docker buildx build --platform linux/amd64 -t $REG/payme/notifications-worker:v0.1.0 --push services/notifications-worker

kubectl apply -f argocd/dev/
kubectl get ingress -n payme          # the ALB address, ready after ~2 minutes
```

From now on: push to `main` → dev updates by itself. **Actions → Promote dev to prod** opens the release PR.
For prod: run the Terraform workflow for `prod` (it waits for your approval), then repeat steps 4–5 and 7 with `deploy/prod` and `argocd/prod`.

---

## 📊 Observability

| Panel | PromQL |
|---|---|
| Transfers per minute by result | `sum by (result) (rate(payme_transfers_total[5m])) * 60` |
| Money moved (₦/min) | `sum(rate(payme_transfer_amount_minor_total{kind="transfer"}[5m])) * 60 / 100` |
| Outbox backlog | `max(payme_outbox_pending)` |
| Notifications sent / duplicates skipped | `rate(payme_notifications_sent_total[5m])`, `rate(payme_notifications_duplicates_total[5m])` |
| API p95 latency | `histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket[5m])))` |

Alert ideas: `payme_outbox_pending > 100` for 5 minutes (SQS publishing stuck); messages in the DLQ (CloudWatch `ApproximateNumberOfMessagesVisible` on the DLQ).

---

## 🏗️ Infrastructure pipeline

Nobody runs `terraform apply` by hand after the one-time bootstrap. `.github/workflows/terraform.yml` does it:

| Event | What happens | AWS role used |
|---|---|---|
| Pull request touching `terraform/` | `fmt` · `validate` · Checkov · **plan for global, dev and prod**, each posted as a PR comment (updated on every push) | `payme-terraform-plan` (read-only) |
| Merge to `main` | Applies in order: **global → dev → prod**. Each job re-plans, then applies exactly that plan | `payme-terraform-apply` |
| prod apply | Waits for a **required reviewer** in the `prod` GitHub environment | `payme-terraform-apply` |
| Manual run | Plan, apply or destroy one stack (destroy needs the stack name typed again) | plan or apply role |

**Why it's safe:**
- **No AWS keys in GitHub.** Both roles are assumed with OIDC.
- **Pull requests can only read.** The apply role trusts *only* jobs running in the `global`, `dev` or `prod` environments, so a pull request (even from a fork) can never change infrastructure.
- **Approvals happen in GitHub.** Environment protection rules decide who may apply to prod.
- **No overlapping applies.** One stack runs at a time, and state is locked in DynamoDB.
- **Office hours respected.** The dev apply refuses to run while dev is shut down (17:00–08:00 and weekends), and asks you to re-run it in working hours.

Composite action: `.github/actions/terraform` (OIDC login → init → plan → apply the saved plan).

## ⏰ Office hours: off at 17:00, on at 08:00

Non-production doesn't need to run at night. **EventBridge Scheduler** (`terraform/modules/office-hours`)
turns dev off after work and back on before work, Monday to Friday (Africa/Lagos time), so it's also off all weekend:

| Time (Mon–Fri) | Action |
|---|---|
| 07:50 | Start the RDS instance |
| 08:00 | Scale the EKS node group back to 2 nodes |
| 17:00 | Scale the EKS node group to 0 |
| 17:05 | Stop the RDS instance |

- **Order matters.** The database starts before the apps and stops after them, so pods never come up without it.
- **No Lambda.** The schedules call the EKS and RDS APIs directly; nothing to build, patch or monitor.
- **Least privilege.** The scheduler role can resize one node group and start or stop one database, and nothing else.
- **Failures are visible.** Each run retries 3 times, then lands in a dead-letter queue (`terraform output office_hours_dlq_url`).
- **On for dev, off for prod** (`enable_office_hours`). Change the timezone with `office_hours_timezone`, or the times with the module's cron variables.

**What it saves:** dev is off for 123 of 168 hours a week (73%), which stops about **$50/month** of EC2 and RDS cost.
The EKS control plane, NAT gateway and ALB keep running (an EKS cluster can't be paused), so to cut those too, `terraform destroy` when you're away for longer.

**Check it on the first evening** (17:10), then the next morning (08:10):

```bash
aws eks describe-nodegroup --cluster-name payme-dev \
  --nodegroup-name $(aws eks list-nodegroups --cluster-name payme-dev --query 'nodegroups[0]' --output text) \
  --query 'nodegroup.scalingConfig'                                   # evening: 0/0, morning: 2/2
aws rds describe-db-instances --query 'DBInstances[].DBInstanceStatus' # evening: stopped, morning: available
aws sqs get-queue-attributes --queue-url $(terraform -chdir=terraform/envs/dev output -raw office_hours_dlq_url) \
  --attribute-names ApproximateNumberOfMessages                       # should be 0
```

If a message appears in the dead-letter queue, read it with `aws sqs receive-message` to see the API error.

**Apply during working hours.** At night the node group sits at 0, below Terraform's minimum of 2, so an apply would fail.
The pipeline's dev job checks the time and stops with a clear message instead.

## 💰 Cost and teardown

Delete in this order, so AWS load balancers don't block VPC deletion:

1. `kubectl delete -f argocd/dev/`: removes the Ingress and with it the ALB.
2. **Actions → Terraform → Run workflow**: stack `dev`, action `destroy`, and type `dev` in the confirm box. Repeat for `prod`.
3. Last, after every environment is gone: run `terraform destroy` in `terraform/global` from your laptop. It holds the pipeline's own roles, so the pipeline can't remove it.

## 🧠 Design principles

- **Correctness first.** Integer minor units, double-entry, idempotency, explicit locking, tested against a real database.
- **Blast radius.** One account per environment; one IAM role per workload.
- **No standing credentials.** Pod Identity and OIDC everywhere; the only password is RDS's, generated and held by AWS.
- **Build once, deploy many.** The image tested in dev is the image promoted to prod.
- **Git is the control plane.** Every change to what runs is a reviewed commit.

### Known limitations / next steps

- Notifications are logged, not sent (plug in SES/SNS or an SMS provider)
- In-memory dedupe in the worker: move to Redis or a table for multi-replica exactly-once handling
- Single currency (NGN); no FX
- No customer authentication on the API (add Cognito or an OIDC provider + API Gateway)
- Canary releases with Argo Rollouts: see [order-management-platform](https://github.com/iyanu27/order-management-platform)

---

## 👤 Author

**Iyanu Solomon**, DevOps Engineer · [github.com/iyanu27](https://github.com/iyanu27)
