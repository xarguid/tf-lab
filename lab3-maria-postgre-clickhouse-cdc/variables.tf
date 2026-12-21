variable "aws_region" {
  description = "AWS regioon"
  type        = string
  default     = "eu-north-1"
}

variable "my_ip_cidr" {
  description = "My IP address in CIDR format (e.g., 146.255.181.133/32). If null, it will be automatically detected."
  type        = string
  default     = null
}

data "external" "ifconfig_ip" {
  count   = var.my_ip_cidr == null ? 1 : 0
  program = ["bash", "-c", "IP=$(curl -4 -fsS ifconfig.me | tr -d '[:space:]'); printf '{\"ip\":\"%s\"}\\n' \"$IP\""]
}

locals {
  my_ip_cidr = var.my_ip_cidr != null ? var.my_ip_cidr : "${data.external.ifconfig_ip[0].result.ip}/32"
}

output "my_ip_cidr" {
  value = local.my_ip_cidr
}

variable "public_key_path" {
  description = "Tee sinu SSH avaliku võtmeni"
  type        = string
  default     = "~/.ssh/id_ed25519.pub"
}

variable "db_root_password" {
  description = "db root password"
  type        = string
  sensitive   = true
}

variable "ch_password" {
  description = "ClickHouse password"
  type        = string
  sensitive   = true
}

variable "debezium_password" {
  description = "Debezium password"
  type        = string
  sensitive   = true
}