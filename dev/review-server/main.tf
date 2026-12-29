# A throwaway Mumble server on the internet, for App Review. See README.md.

terraform {
  required_providers {
    digitalocean = {
      source  = "digitalocean/digitalocean"
      version = "~> 2.0"
    }
  }
}

# Reads your API token from DIGITALOCEAN_TOKEN.
provider "digitalocean" {}

# Asks, unless you set TF_VAR_password.
variable "password" {
  description = "What people type to join. Letters, numbers and dashes."
  type        = string
  sensitive   = true

  validation {
    # It goes in the sed command below. Without one, anyone could join.
    condition     = can(regex("^[A-Za-z0-9-]+$", var.password))
    error_message = "Use only letters, numbers and dashes, and at least one."
  }
}

# The cheapest size, which only some regions have.
data "digitalocean_sizes" "cheapest" {
  filter {
    key    = "slug"
    values = ["s-1vcpu-512mb-10gb"]
  }
}

locals {
  regions    = sort(data.digitalocean_sizes.cheapest.sizes[0].regions)
  us_regions = [for region in local.regions : region if can(regex("^(nyc|sfo|atl|ric)", region))]
}

resource "digitalocean_droplet" "mumble" {
  name   = "mumbo-review"
  region = concat(local.us_regions, local.regions)[0] # in the US if we can
  size   = data.digitalocean_sizes.cheapest.sizes[0].slug
  image  = "ubuntu-24-04-x64"

  # Runs once, when the server is created. Changing it replaces the server.
  user_data = <<-EOT
    #cloud-config
    package_update: true
    packages: [mumble-server]
    runcmd:
      - sed -i 's/^serverpassword=.*/serverpassword=${var.password}/' /etc/mumble/mumble-server.ini
      - systemctl restart mumble-server
  EOT

  lifecycle {
    # Or it'd be replaced if the available regions change.
    ignore_changes = [region]
  }
}

# Only lets Mumble in, so not SSH either. To change something, make a new server.
resource "digitalocean_firewall" "mumble" {
  name        = "mumbo-review"
  droplet_ids = [digitalocean_droplet.mumble.id]

  dynamic "inbound_rule" {
    for_each = ["tcp", "udp"]
    content {
      protocol         = inbound_rule.value
      port_range       = "64738"
      source_addresses = ["0.0.0.0/0", "::/0"]
    }
  }

  # To install Mumble.
  dynamic "outbound_rule" {
    for_each = ["tcp", "udp"]
    content {
      protocol              = outbound_rule.value
      port_range            = "all"
      destination_addresses = ["0.0.0.0/0", "::/0"]
    }
  }
}

# sslip.io is a free service that turns a name like 192-0-2-7.sslip.io into 192.0.2.7.
output "hostname" {
  value = "${replace(digitalocean_droplet.mumble.ipv4_address, ".", "-")}.sslip.io"
}

output "address" {
  value = digitalocean_droplet.mumble.ipv4_address
}
