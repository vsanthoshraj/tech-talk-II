# ============================================================
# variables.tf — All configurable inputs for this project
# ============================================================
# Most values have sensible defaults.
# The only required value (no default) is: project_id
# ============================================================

variable "project_id" {
  description = "Your GCP Project ID — find it in the GCP Console top bar"
  type        = string
}

variable "region" {
  description = "GCP region where resources will be created"
  type        = string
  default     = "us-central1"
}

variable "zone" {
  description = "GCP zone for the backend VM (must be inside the region above)"
  type        = string
  default     = "us-central1-a"
}

variable "prefix" {
  description = "Short prefix added to every resource name (e.g. 'sk' or 'myapp')"
  type        = string
  default     = "sk-ssl"
}

variable "subnet_cidr" {
  description = "Private subnet IP range (no need to change unless it conflicts)"
  type        = string
  default     = "10.10.0.0/24"
}

variable "machine_type" {
  description = "VM size — e2-micro is free-tier eligible, e2-small for production"
  type        = string
  default     = "e2-micro"
}

variable "domain" {
  description = "Your domain name, used in output messages (e.g. santhosh.dpdns.org)"
  type        = string
  default     = ""
}
