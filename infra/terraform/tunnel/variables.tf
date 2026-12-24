# The public domain. Everything public is built from it: api.<domain>, grafana.<domain>, ...
# The internal names are under aws.<domain>. Not a secret: it's in DNS and in the Gateway.
variable "domain" {
  type    = string
  default = "uberlite.xyz"
}

variable "cloudflare_account_id" { type = string }

variable "env" {
  type    = string
  default = "prod"
}


# ---- Cloudflare Access in front of Argo CD's UI ------------------------
# Emails and account IDs live only in terraform.tfvars (gitignored): they stay out of the public repo.
# What stays there: cloudflare_account_id, access_emails, google_idp_id.

# Zero Trust organization name: <team>.cloudflareaccess.com hosts the login page and
# the public keys cloudflared uses to check Access tokens (main.tf, origin_request.access).

variable "cloudflare_team_name" {
  type    = string
  default = "icy-smoke-f157" # not a secret: everyone who opens a UI sees it in the login page's address
}

# Who may open Argo CD's UI. Google proves who you are; this list decides whether you get in.

variable "access_emails" { type = list(string) }

# The Google identity provider, created by hand in Zero Trust → Integrations → Identity providers,
# so its client secret never lands in Git or in this layer's state.

variable "google_idp_id" { type = string }
