# Claim-Sense infrastructure

Claim-Sense has a FastAPI claims API, a Streamlit adjuster portal and PostgreSQL. This repository runs the application in a LocalStack ECS service and contains a separate Terraform configuration for AWS. The shared foundation provisions the ECR repository, ECS cluster, CloudWatch log group and private, versioned S3 bucket.

## Run Claim-Sense in LocalStack ECS

Use Docker, the authenticated LocalStack CLI (`localstack`), Terraform 1.5 or newer, the AWS CLI, curl and Make. The local environment uses test credentials, region `ap-south-1`, and a gateway at `127.0.0.1:4566`. Its Terraform state lives under `environments/localstack/`. From a fresh checkout, build the application image from the sibling repository:

```bash
docker build -t claim-sense-api:latest ~/PycharmProjects/Claim-Sense
```

```bash
cd ~/PycharmProjects/Claim-Sense-Terraform
make local-up
make local-init
make local-apply   # Create the foundation on the first run.
make local-image   # Push the existing Docker image and record its tag.
make local-worker-image  # Build the Lambda image and push it to LocalStack ECR.
make local-apply   # Deploy ECS, Lambda and the SQS queues.
make local-check
make local-seed    # Populate the ECS database and generate 20 sample claims.
make local-user USERNAME=adjuster
```

Open [the ECS portal](http://127.0.0.1:18501/) or [the ECS API docs](http://127.0.0.1:18000/docs). On a fresh environment, the first apply creates the foundation. The second adds RDS, ECS, the Lambda worker and the SQS mappings. Run `make local-plan` again to check for drift. Terraform outputs include the application URLs, RDS endpoint, registry URL, bucket name, worker name and processing queue URL.

`make local-user` prompts for a Cognito password. Use at least 12 characters with uppercase and lowercase letters, a number and a symbol. The Cognito pool uses administrator-created accounts. Sign in with that username and password in Streamlit. Sessions use a 30-minute access token. Swagger claim requests also require a Cognito access token in the **Authorize** dialog.

The local task runs the API and portal. LocalStack RDS runs PostgreSQL 18 separately. ECS injects the database password from the Secrets Manager secret managed by RDS. The first deployment may take several minutes while LocalStack installs the PostgreSQL packages. `make local-check` verifies the actual server version through the API container's database connection.

Claim records, audit events and LangGraph checkpoints live in RDS. Streamlit uploads new PDFs to private S3 using five-minute presigned PUT URLs. FastAPI verifies the objects and submits the claim ID to SQS. Lambda reads the documents from S3, uses the RDS password from Secrets Manager and runs the workflow. The portal refreshes the claim status during processing. The host mount at `~/.cache/claimsense-ecs/data` still holds samples and earlier uploads.

For an existing sidecar deployment, provision the RDS instance, take a PostgreSQL dump of the sidecar database, and restore it to RDS before switching ECS. The previous database volume is at `~/.cache/claimsense-ecs/postgres`. Fresh deployments can use `make local-seed`.

The portal and database can start without a model key. For claim processing, create the LocalStack SSM `SecureString` at `/claimsense/openai_api_key` and put the parameter name in the ignored `environments/localstack/local-model.auto.tfvars.json` file. Use `openai_model` to select the same model as the backend `.env`.

```json
{
  "openai_parameter_name": "/claimsense/openai_api_key",
  "openai_model": "gpt-5.4-nano"
}
```

Run `make local-apply` so the replacement task receives the key from SSM. If a claim failed with `OpenAIError: Missing credentials`, submit it again after the new task starts.

`local-up` starts LocalStack with the direct ECR endpoint and a Docker network that publishes task ports on loopback. It reuses a running gateway. If your existing emulator uses different settings, stop it and start it with `make local-up`. Keep `~/.cache/claimsense-localstack`, the ECS data directory and the local Terraform state across restarts.

## Teardown

Run `make local-destroy` while LocalStack is running and confirm its plan. An S3 bucket containing PDFs must be emptied, including all versions and delete markers, before it can be destroyed. The demo ECR repository allows deletion with images. If this project started the emulator, run `localstack stop` after teardown.

## AWS deployment

The root configuration serves the Streamlit portal through a CIDR-restricted HTTPS load balancer. FastAPI listens inside the same private Fargate task. Both containers require Cognito sign-in. The API signs uploads to private S3 and sends claim IDs to SQS. The Lambda worker uses private RDS PostgreSQL 18 for claims and workflow checkpoints. RDS manages its password in Secrets Manager.

### Account inputs

Use a VPC with DNS enabled, two public ALB subnets in distinct availability zones with an internet gateway, and two private subnets spanning those zones with outbound HTTPS through NAT. The private tasks need to reach ECR, S3, Cognito, SQS, Secrets Manager, SSM, CloudWatch Logs and OpenAI. Supply the public Route 53 zone ID, a portal hostname in that zone, and an issued ACM certificate for the hostname in the ALB region. Create the OpenAI key as an SSM SecureString using the default SSM encryption key. The configured default parameter name is `/claimsense/openai_api_key`.

Supply the following values in a private `terraform.tfvars` or via `TF_VAR_*`:

```hcl
aws_region         = "ap-south-1"
vpc_id             = "vpc-..."
public_subnet_ids  = ["subnet-public-a", "subnet-public-b"]
private_subnet_ids = ["subnet-private-a", "subnet-private-b"]
allowed_cidr       = "192.0.2.10/32" # replace with your actual egress address
certificate_arn    = "arn:aws:acm:ap-south-1:ACCOUNT:certificate/ID"
hosted_zone_id     = "YOUR_PUBLIC_ZONE_ID"
portal_hostname    = "claims.example.org"
image_tag          = "app-RELEASE"
worker_image_tag   = "worker-RELEASE"
```

### Release sequence

1. Validate with `terraform init`, `terraform validate` and, with Terraform 1.7 or newer, `terraform test`. The test uses a mocked AWS provider and runs only a plan.
2. On the first authorized deployment, bootstrap the registry with `terraform apply -target=module.foundation.aws_ecr_repository.app`. Use distinct release tags for the two images. Build both Dockerfile targets for `linux/amd64` with `--provenance=false --sbom=false`, authenticate to ECR and publish them to that repository. The full plan resolves the tags to image digests.
3. Review a full account-specific plan before applying it. Check the RDS instance class and PostgreSQL version are offered in the selected region. Create an administrator-provisioned Cognito user and set a permanent password before signing into the portal.
4. Load authorized policy, garage and prior-claim reference data into RDS. For a synthetic staging run, use the application repository’s existing demo generator against the staging database from a host with private connectivity. Upload the resulting PDFs through the portal. ECS tasks do not need a shared samples directory for uploads.
5. Verify a queued submission reaches adjuster review. Replace the ECS task, sign in again and approve the saved claim. Check its final decision, S3 objects and audit history. For a credential rotation, refresh running ECS tasks and recycle warm Lambda environments so both receive the new password.

### GitHub Actions

Pull requests and pushes to main run formatting, validation and a mocked Terraform plan. To run an account-specific plan, manually dispatch **Terraform checks and AWS plan** on main.

In IAM, configure the GitHub OIDC provider with issuer `https://token.actions.githubusercontent.com` and audience `sts.amazonaws.com`. Create a read-only planning role with the project inventory and ECR image lookup permissions. Its trust policy must allow `sts:AssumeRoleWithWebIdentity` for that provider and require both the audience and the exact subject for this repository's main branch. For repositories using the standard name-based subject, it is `repo:MP-30/Claim-Sense-Terraform:ref:refs/heads/main`. For repositories using immutable subject IDs, use the repository's exact ID-based main-branch subject. [GitHub OIDC setup](https://docs.github.com/en/actions/how-tos/secure-your-work/security-harden-deployments/oidc-in-aws)

Under **Settings → Secrets and variables → Actions → Variables**, set `AWS_PLAN_ROLE_ARN` to the role ARN and `CLAIMSENSE_TFVARS_JSON` to a JSON object containing the nine deployment inputs listed above. Store only nonsecret deployment inputs there. The application reads its OpenAI key from AWS at runtime.

The Terraform root currently uses local state. Each hosted runner starts with empty state, so the AWS job provides a first-deployment preview. Configure a shared Terraform backend and migrate any existing AWS deployment state before using hosted runners to plan changes to managed infrastructure.
