terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0"
    }
  }
}

variable "app_name" {
  type = string
}

variable "ecr_force_delete" {
  type    = bool
  default = true
}

variable "ecr_image_tag_mutability" {
  type    = string
  default = "MUTABLE"
}
