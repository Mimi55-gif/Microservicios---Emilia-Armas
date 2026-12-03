variable "aws_region" {
  description = "AWS region used for the stack."
  type        = string
}

variable "allowed_cidr" {
  description = "CIDR allowed to reach the APIs. Restrict this instead of using 0.0.0.0/0."
  type        = string
  default     = "0.0.0.0/0"
}

variable "image_tag" {
  description = "Docker image tag already pushed to each ECR repository."
  type        = string
  default     = "latest"
}

variable "auth_secret_arn" {
  description = "ARN for a Secrets Manager JSON secret with AUTH_USERNAME and AUTH_PASSWORD keys."
  type        = string
}
