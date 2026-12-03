variable "github_token" {
  description = "GitHub Personal Access Token for Jenkins CI/CD (pass via TF_VAR_github_token)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "db_password" {
  description = "Master password for the RDS/Aurora database (pass via TF_VAR_db_password)"
  type        = string
  sensitive   = true
}

variable "django_secret_key" {
  description = "Django SECRET_KEY (if empty, Terraform generates a random 50-char key)"
  type        = string
  sensitive   = true
  default     = ""
}
