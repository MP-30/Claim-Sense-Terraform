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

The root configuration serves the Streamlit portal through an HTTPS load balancer. FastAPI listens inside the same private Fargate task. Both containers require Cognito sign-in. The API signs uploads to private S3 and sends claim IDs to SQS. The Lambda worker uses private RDS PostgreSQL 18 for claims and workflow checkpoints. RDS manages its password in Secrets Manager.

The 17 December 2026 deployment in Mumbai verified public HTTPS, the signed-out Cognito form, ECS health, private encrypted PostgreSQL 18.3, and both SQS event mappings. The authenticated synthetic claim acceptance test remains open for AWS. [Application staging record](https://github.com/MP-30/Claim-Sense/blob/main/infra.md#3-aws-deployment)

The portal went offline on 17 December 2026. Teardown deleted the ECS service, load balancer, Lambda worker, queues, Cognito pool, document bucket, RDS instance, NAT Gateway, Elastic IP, and VPC. The database was deleted without a final snapshot, and no automated backups or managed staging resources remained. The existing `claimsense` ECR repository and release tags remain available for another deployment.

### IAM for the claim-project profile

The policies under [`iam/staging`](iam/staging) use account `405101250590`, region `ap-south-1`, and the default `claimsense` resource names. Use the existing `claim-project` IAM user for the deployment. An IAM administrator must create the customer-managed policies first.

1. In **IAM → Policies → Create policy → JSON**, paste `ClaimSenseRuntimeBoundary.json` and name the policy `ClaimSenseRuntimeBoundary`. Terraform uses it as the permissions boundary on the three ECS and Lambda runtime roles. If those roles already exist, have the administrator verify their trust and attach the boundary to them before granting deployment access.
2. Repeat **Create policy** for `ClaimSenseStagingBootstrap.json`, `ClaimSenseStagingServices.json`, and `ClaimSenseStagingRoleManagement.json`. Name each policy after its filename without the `.json` suffix. Under **IAM → Users → claim-project → Permissions → Add permissions → Attach policies directly**, select those three staging policies and save. [AWS IAM user permissions](https://docs.aws.amazon.com/IAM/latest/UserGuide/id_users_change-permissions.html)
3. In the Terraform root, select the profile and supply the runtime boundary before provisioning. The profile should resolve to `arn:aws:iam::405101250590:user/claim-project`.

   ```bash
   export AWS_PROFILE=claim-project
   export TF_VAR_runtime_permissions_boundary_arn=arn:aws:iam::405101250590:policy/ClaimSenseRuntimeBoundary
   aws sts get-caller-identity
   ```

4. Use the state bucket named `claimsense-tfstate-405101250590-ap-south-1`. The bootstrap policy covers creating it and enabling versioning and public access blocking. It also covers provisioning the staging network and storing the model key. Proceed with the account inputs and release sequence below.

### Account inputs

Use a VPC with DNS enabled, two public ALB subnets in distinct availability zones with an internet gateway, and two private subnets spanning those zones with outbound HTTPS through NAT. The private tasks need to reach ECR, S3, Cognito, SQS, Secrets Manager, SSM, CloudWatch Logs and OpenAI. Supply a portal hostname and an issued ACM certificate for that hostname in the ALB region. Create the OpenAI key as an SSM SecureString using the default SSM encryption key. The configured default parameter name is `/claimsense/openai_api_key`.

If Route 53 manages the hostname, supply its public `hosted_zone_id`. For an external DNS provider, omit `hosted_zone_id`. Add the ACM validation CNAME at the DNS provider and wait for ACM to issue the certificate. After applying Terraform, point the portal hostname's CNAME at `terraform output -raw portal_dns_target` before running the HTTPS smoke check. [ACM DNS validation](https://docs.aws.amazon.com/acm/latest/userguide/dns-validation.html)

Set `public_portal = true` and omit `allowed_cidr` to let anyone on the public IPv4 internet reach the HTTPS sign-in page. Use `allowed_cidr` for a portal restricted to an approved network. Cognito requires administrator-provisioned accounts in either configuration.

For dedicated Mumbai staging, set `create_staging_network = true` in place of the existing VPC and subnet inputs. This creates private and public subnets in two Availability Zones and shares a single NAT Gateway. You can first plan and apply `-target=module.staging_network` while the portal hostname and certificate are pending. Use the same Terraform state and keep this option enabled on subsequent plans.

Supply the following values in a private `terraform.tfvars` or via `TF_VAR_*`:

```hcl
aws_region         = "ap-south-1"
vpc_id             = "vpc-..."
public_subnet_ids  = ["subnet-public-a", "subnet-public-b"]
private_subnet_ids = ["subnet-private-a", "subnet-private-b"]
allowed_cidr       = "192.0.2.10/32" # replace with your actual egress address
certificate_arn    = "arn:aws:acm:ap-south-1:ACCOUNT:certificate/ID"
hosted_zone_id     = "YOUR_PUBLIC_ZONE_ID" # omit for external DNS
portal_hostname    = "claims.example.org"
image_tag          = "app-RELEASE"
worker_image_tag   = "worker-RELEASE"
```

### Release sequence

Use Terraform 1.10 or newer for AWS staging. In a fresh checkout, run `terraform init -backend=false -lockfile=readonly`, `terraform validate`, and `terraform test -filter=aws_readiness.tftest.hcl` for offline checks against a locally cached provider. Initialization can download the provider if it is absent. The test uses a mocked AWS provider.

1. Use a dedicated private, versioned S3 bucket in `ap-south-1` for Terraform state. Enable bucket-level public access blocking. With the staging AWS account selected, initialize against the bucket. The backend uses the `claimsense/staging/terraform.tfstate` key and a separate S3 lock object.

   ```bash
   aws sts get-caller-identity
   terraform init -lockfile=readonly -backend-config="bucket=YOUR_STATE_BUCKET"
   ```

   If this deployment already has local Terraform state, back it up and add `-migrate-state` to the init command from that checkout. If a resource exists outside Terraform state, import it before applying its configuration. In particular, the historical `claimsense` ECR repository may already exist. [S3 backend setup and permissions](https://developer.hashicorp.com/terraform/language/backend/s3)

2. Before publishing the first staging release, review a targeted plan for `module.foundation.aws_ecr_repository.app` and apply it to create the registry or enforce immutable tags on the imported registry. Publish the `app` and `worker` images from the same application release using the [release workflow](https://github.com/MP-30/Claim-Sense/blob/main/.github/workflows/build.yml). Put the two release tags in `terraform.tfvars`. Terraform resolves them to digests.
3. Check the RDS instance class and PostgreSQL version are offered in the selected region. Save and review the complete staging plan, then apply it with the staging deploy identity.

   ```bash
   terraform plan -input=false -lock-timeout=2m -out=staging.tfplan
   terraform show -no-color staging.tfplan
   terraform apply staging.tfplan
   ```

4. Run `make aws-smoke` with the AWS CLI, `jq`, and `curl` installed. For a restricted portal, run it from the approved CIDR. The command checks that ECS reached the Terraform task revision, Lambda uses the intended image digest, and the HTTPS portal answers its health check. The AWS identity needs `ecs:DescribeServices` and `lambda:GetFunction` for the staging resources. ECS can roll back a failed rolling deployment when a previous completed revision exists. To roll back the full application and worker together, use the previous image tag pair in a new plan and rerun the smoke check. [ECS deployment circuit breaker](https://docs.aws.amazon.com/AmazonECS/latest/developerguide/deployment-circuit-breaker.html)
5. Create an administrator-provisioned Cognito user and set a permanent password. Against the synthetic staging database, run the application repository’s `python -m scripts.generate_data` from a trusted host with private database connectivity. Upload the resulting claim form and survey report PDFs through the portal. Verify a queued submission reaches adjuster review, replace the ECS task, sign in again and approve that same claim. Confirm the final decision, S3 objects, and audit history. The smoke check covers release health. This step covers login, upload, queue processing, and review.

### AWS staging teardown

Use the same AWS profile, backend bucket, and Terraform inputs as the deployment. Verify the AWS identity and drain ECS and the two Lambda queue mappings before destroying the runtime. Remove the worker’s VPC configuration and wait for its Hyperplane network interfaces to disappear before deleting the function and its execution role. Lambda uses that role during network interface cleanup, which can take up to 20 minutes. Review the document bucket and the database retention choice. A versioned S3 bucket must be empty of object versions and delete markers before Terraform can remove it. [Lambda VPC network interface lifecycle](https://docs.aws.amazon.com/lambda/latest/dg/configuration-vpc.html#vpc-enis)

The `claimsense` ECR repository existed before this staging environment. If it is present in staging state, remove its Terraform state entry before planning teardown so the repository and release images survive. The RDS configuration creates a final snapshot by default. For an ephemeral run where data can be discarded, an authorized operator can delete the database with `--skip-final-snapshot --delete-automated-backups`, wait for `DBInstanceNotFound`, and let Terraform refresh the state before planning the remaining teardown.

```bash
export AWS_PROFILE=claim-project AWS_REGION=ap-south-1
aws sts get-caller-identity
terraform state list
# Run this only if the list contains the shared ECR repository.
terraform state rm module.foundation.aws_ecr_repository.app
terraform plan -destroy -input=false -lock-timeout=2m -out=staging-destroy.tfplan
terraform show -no-color staging-destroy.tfplan
terraform apply staging-destroy.tfplan
terraform state list
```

Verify that the ECS service, Lambda worker, RDS instance, load balancer, NAT Gateway, and Elastic IP are gone. The external portal CNAME, ACM certificate, SSM parameter, and Terraform state bucket are managed outside the runtime configuration. Review them separately after teardown. If retiring the environment permanently, remove the portal CNAME from the current DNS provider. Keep the ACM validation record for certificate renewal if retaining the certificate. Empty the state bucket’s versions only after the runtime teardown and any required state retention are complete.

An IAM administrator can remove the external AWS resources or delegate cleanup on the staging resources. The additional actions are `acm:DeleteCertificate` for the portal certificate, `ssm:DeleteParameter` for `/claimsense/openai_api_key`, `s3:ListBucketVersions` and `s3:DeleteBucket` for the state bucket, and `s3:DeleteObjectVersion` on its staging state and lock objects.

After the 17 December 2026 teardown, `claim-project` lacked permission to delete the certificate, delete the SSM parameter, or list the state bucket’s object versions. The external `claims` CNAME still resolved to the deleted load balancer. These items remain for administrator or DNS-owner cleanup.

If Lambda leaves a network interface behind, inspect it with `aws ec2 describe-network-interfaces`. After AWS changes its type from `lambda` to `interface`, an administrator can remove the orphan by granting `ec2:DeleteNetworkInterface` for that interface or deleting it directly. Retry the Terraform destroy plan after the interface is gone. [Lambda VPC network interface lifecycle](https://docs.aws.amazon.com/lambda/latest/dg/configuration-vpc.html#vpc-enis)

### GitHub Actions

Pull requests and pushes to main run formatting, validation and a mocked Terraform plan. To run an account-specific plan, manually dispatch **Terraform checks and AWS plan** on main.

In IAM, configure the GitHub OIDC provider with issuer `https://token.actions.githubusercontent.com` and audience `sts.amazonaws.com`. Create a read-only planning role with the project inventory and ECR image lookup permissions. Its trust policy must allow `sts:AssumeRoleWithWebIdentity` for that provider and require both the audience and the exact subject for this repository's main branch. For repositories using the standard name-based subject, it is `repo:MP-30/Claim-Sense-Terraform:ref:refs/heads/main`. For repositories using immutable subject IDs, use the repository's exact ID-based main-branch subject. [GitHub OIDC setup](https://docs.github.com/en/actions/how-tos/secure-your-work/security-harden-deployments/oidc-in-aws)

Under **Settings → Secrets and variables → Actions → Variables**, set `AWS_PLAN_ROLE_ARN` to the role ARN, `AWS_STATE_BUCKET` to the staging state bucket name, and `CLAIMSENSE_TFVARS_JSON` to a JSON object with the deployment inputs listed above. Store only nonsecret deployment inputs there. The application reads its OpenAI key from AWS at runtime.

The plan role needs to list the relevant state bucket prefix, read `claimsense/staging/terraform.tfstate`, and read, create, and delete the corresponding `terraform.tfstate.tflock` object. Give state write access to the deploy identity. LocalStack still uses its own local state under `environments/localstack/`. [S3 backend IAM permissions](https://developer.hashicorp.com/terraform/language/backend/s3#permissions-required)
