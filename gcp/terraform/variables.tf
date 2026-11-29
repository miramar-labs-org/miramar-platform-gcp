variable "project_id" {
  type = string
}

variable "region" {
  type = string
}

variable "zone" {
  type = string
}

variable "cluster_name" {
  type = string
}

variable "ar_repo" {
  type = string
}

variable "node_pool_count" {
  type = number
}

variable "machine_type" {
  type = string
}

# Dedicated, minimal node identity (created by gcp/bootstrap-miramar-platform.zsh).
# Never the default Compute SA: it holds roles/editor, and with the cloud-platform scope
# any pod on the node could mint an Editor token and launch GPU VMs (Nov 2026 hardening).
variable "node_service_account_id" {
  type    = string
  default = "gke-nodes"
}
