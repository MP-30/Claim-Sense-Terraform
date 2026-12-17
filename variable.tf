variable "aws_region" {
  description = "AWS region to deploy into (ap-south-1 = Mumbai)"
  type        = string
  default     = "ap-south-1"
}

variable "app_name" {
  description = "Prefix for every resource name"
  type        = string
  default     = "claimsense"
}

variable "image_tag" {
  description = "Release tag of the app image in the foundation ECR repository"
  type        = string
}

variable "allowed_cidr" {
  description = "IPv4 CIDR permitted to reach the HTTPS portal"
  type        = string
  default     = null
  validation {
    condition     = var.allowed_cidr == null || (can(cidrnetmask(var.allowed_cidr)) && try(tonumber(split("/", var.allowed_cidr)[1]) > 0, false))
    error_message = "Specify a restricted IPv4 CIDR for portal access."
  }
}

variable "public_portal" {
  description = "Allow public IPv4 HTTPS access to the Cognito-authenticated portal."
  type        = bool
  default     = false
  validation {
    condition     = !var.public_portal || var.allowed_cidr == null
    error_message = "Choose public_portal or a restricted allowed_cidr for HTTPS access."
  }
}

variable "create_staging_network" {
  type        = bool
  default     = false
  description = "Create a two-AZ staging VPC with a single public NAT Gateway in Mumbai."
  validation {
    condition     = !var.create_staging_network || var.aws_region == "ap-south-1"
    error_message = "The staging network is configured for ap-south-1."
  }
}

variable "openai_param_name" {
  description = "SSM Parameter Store name that holds the OpenAI key (provisioned separately using the default SSM encryption key)"
  type        = string
  default     = "/claimsense/openai_api_key"
}

variable "worker_image_tag" {
  type        = string
  description = "Release tag of the Lambda worker image in the same ECR repository."
}

variable "vpc_id" {
  type        = string
  description = "Existing VPC containing both sets of subnets."
  default     = null
  validation {
    condition     = var.create_staging_network || var.vpc_id != null
    error_message = "Provide an existing VPC or enable create_staging_network."
  }
}

variable "private_subnet_ids" {
  type        = set(string)
  description = "Private subnets in at least two AZs with outbound HTTPS through NAT."
  default     = []
  validation {
    condition     = var.create_staging_network || length(var.private_subnet_ids) >= 2
    error_message = "Provide private subnets in at least two availability zones."
  }
}

variable "public_subnet_ids" {
  type        = set(string)
  description = "Internet-routed ALB subnets in at least two AZs."
  default     = []
  validation {
    condition     = var.create_staging_network || length(var.public_subnet_ids) >= 2
    error_message = "Provide public subnets in at least two availability zones."
  }
}

variable "certificate_arn" {
  type        = string
  description = "Issued regional ACM certificate covering portal_hostname."
  default     = null
}

variable "portal_hostname" {
  type        = string
  description = "DNS name for the HTTPS portal."
  default     = null
}

variable "hosted_zone_id" {
  type        = string
  description = "Public Route 53 hosted zone that owns portal_hostname. Omit when managing the portal DNS record externally."
  default     = null
}

variable "runtime_permissions_boundary_arn" {
  type        = string
  description = "Optional IAM permissions boundary applied to the three ECS and Lambda runtime roles. Required with the supplied staging deployer policies."
  default     = null
}
