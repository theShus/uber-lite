# Cloudflare Access in front of the admin UIs (local.uis in main.tf).
# Before a request to argocd.<domain>, grafana.<domain>, ... enters the tunnel, Cloudflare's edge sends you to Google,
# then checks the policy. Only then does the request reach cloudflared, which checks the token again (main.tf).
#
# Two resources, two questions:
#   policy      → WHO may enter (these emails)
#   application → WHAT is protected (the hostname) and HOW you prove who you are (Google)
# Both are free on the Zero Trust free plan. They stay when prod is down: the tunnel then has no
# connectors, and the hostname shows Cloudflare error 1033 instead of Argo CD.

# Reusable, account-level policy: allow exactly the listed emails. Google lets any Gmail account
# authenticate (the OAuth app's audience is External), so THIS is what keeps everyone else out.
resource "cloudflare_zero_trust_access_policy" "argocd_admins" {
  account_id = var.cloudflare_account_id
  name       = "argocd-admins-${var.env}"
  decision   = "allow"
  include    = [for e in var.access_emails : { email = { email = e } }] # one rule per email
}

# One application per UI. Its aud (audience tag) is unique: the tunnel rule accepts only tokens issued for it.
# KubeView and Kafka UI have no login of their own, so this is their only door.
resource "cloudflare_zero_trust_access_application" "ui" {
  for_each         = local.uis
  account_id       = var.cloudflare_account_id
  name             = "${each.key}-${var.env}"
  type             = "self_hosted" # an app behind our own origin, not a SaaS app
  domain           = "${each.key}.${var.domain}"
  destinations     = [{ type = "public", uri = "${each.key}.${var.domain}" }] # replaces the deprecated self_hosted_domains
  session_duration = "8h"                                                     # log in once per working day

  allowed_idps              = [var.google_idp_id] # Google only, no one-time PIN
  auto_redirect_to_identity = true                # straight to Google: needs exactly one IdP above

  policies = [{ id = cloudflare_zero_trust_access_policy.argocd_admins.id, precedence = 1 }]
}
