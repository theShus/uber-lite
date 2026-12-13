# One tunnel per environment. It costs nothing, so it lives "forever":
# make up/down only start and stop the connectors (cloudflared pods) that use it.

resource "cloudflare_zero_trust_tunnel_cloudflared" "api" {
  account_id = var.cloudflare_account_id
  name       = "ul-${var.env}"
  config_src = "cloudflare" # routes are managed here, not in a file inside the pods
}

resource "cloudflare_zero_trust_tunnel_cloudflared_config" "api" {
  account_id = var.cloudflare_account_id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.api.id
  config = {
    ingress = [
      {
        hostname = "api.${var.domain}"
        service  = "https://kong-gateway-proxy.kong.svc.cluster.local:443" #dns name of the auto created service of our Kong proxy pods
        origin_request = {                                                 # adjusts the request for the destination, where to redirect and in what form
          origin_server_name = "api.aws.${var.domain}"                     # SNI: this tells kong what Cert to give, he knows to give one that is on the api.aws.* route (gatway can hold many certs)
          http_host_header   = "api.aws.${var.domain}"                     # Kong's routes match api.aws.<domain>, tells kong from what route it came
        }
      },
      {
        # Argo CD's UI. Straight to argocd-server, not through Kong: Argo CD has its own login and
        # runs with server.insecure (plain HTTP), because TLS already ended at Cloudflare's edge.
        hostname = "argocd.${var.domain}"
        service  = "http://argocd-server.argocd.svc.cluster.local:80" # the Service's 80 → the pod's 8080
        origin_request = {
          # origin_request = how cloudflared talks to the origin for THIS rule (the last hop only).
          # access: cloudflared checks the Cf-Access-Jwt-Assertion header the edge adds after a login.
          # Defense in depth: if the Access application is ever deleted or misconfigured, the edge would
          # let requests in without a login, but cloudflared still refuses them here.
          access = {
            required  = true                                                  # no valid token, no request
            team_name = var.cloudflare_team_name                              # where the signing keys come from
            aud_tag   = [cloudflare_zero_trust_access_application.argocd.aud] # tokens for THIS app only
          }
        }
      },
      {
        hostname = "grafana.${var.domain}"
        service  = "http://kube-prometheus-stack-grafana.monitoring.svc.cluster.local:80"
        origin_request = {
          access = {
            required  = true
            team_name = var.cloudflare_team_name
            aud_tag   = [cloudflare_zero_trust_access_application.grafana.aud] # THIS connect the tunnel entry point to the cloudflare_zero_trust_access_application.grafana (infra\terraform\tunnel\access.tf)
          }
        }
      },
      {
        # KubeView's UI. It has no login of its own, so Access (and this token check) is all that guards it.
        hostname = "kubeview.${var.domain}"
        service  = "http://kubeview.kubeview.svc.cluster.local:8000"
        origin_request = {
          access = {
            required  = true
            team_name = var.cloudflare_team_name
            aud_tag   = [cloudflare_zero_trust_access_application.kubeview.aud]
          }
        }
      },
      {
        # Kafbat UI (read-only). No login of its own either: Access and this token check guard it.
        hostname = "kafka-ui.${var.domain}"
        service  = "http://kafka-ui.kafka-ui.svc.cluster.local:8080"
        origin_request = {
          access = {
            required  = true
            team_name = var.cloudflare_team_name
            aud_tag   = [cloudflare_zero_trust_access_application.kafka_ui.aud]
          }
        }
      },
      { service = "http_status:404" }, # required catch-all, last
    ]
  }
}

resource "cloudflare_dns_record" "api" {
  zone_id = var.cloudflare_zone_id
  name    = "api"
  type    = "CNAME"
  content = "${cloudflare_zero_trust_tunnel_cloudflared.api.id}.cfargotunnel.com"
  ttl     = 1 # "automatic", required for proxied records
  proxied = true
}

resource "cloudflare_dns_record" "argocd" {
  zone_id = var.cloudflare_zone_id
  name    = "argocd"
  type    = "CNAME"
  content = "${cloudflare_zero_trust_tunnel_cloudflared.api.id}.cfargotunnel.com"
  ttl     = 1 # "automatic", required for proxied records
  proxied = true
}

resource "cloudflare_dns_record" "grafana" {
  zone_id = var.cloudflare_zone_id
  name    = "grafana"
  type    = "CNAME"
  content = "${cloudflare_zero_trust_tunnel_cloudflared.api.id}.cfargotunnel.com"
  ttl     = 1 # "automatic", required for proxied records
  proxied = true
}

resource "cloudflare_dns_record" "kubeview" {
  zone_id = var.cloudflare_zone_id
  name    = "kubeview"
  type    = "CNAME"
  content = "${cloudflare_zero_trust_tunnel_cloudflared.api.id}.cfargotunnel.com"
  ttl     = 1 # "automatic", required for proxied records
  proxied = true
}

resource "cloudflare_dns_record" "kafka_ui" {
  zone_id = var.cloudflare_zone_id
  name    = "kafka-ui"
  type    = "CNAME"
  content = "${cloudflare_zero_trust_tunnel_cloudflared.api.id}.cfargotunnel.com"
  ttl     = 1 # "automatic", required for proxied records
  proxied = true
}

data "cloudflare_zero_trust_tunnel_cloudflared_token" "api" {
  account_id = var.cloudflare_account_id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.api.id
}

# parameter.tf
# The tunnel token, where the cluster can fetch it: External Secrets copies it into the
# cloudflared namespace, so nothing inside the cluster needs this layer's state.
# Parameter Store, not Secrets Manager: the token doesn't rotate, and a standard
# SecureString parameter with the AWS-managed aws/ssm key costs nothing.

#WHY? - Argo CD syncs only what is in Git, and a token cannot be in Git: it waits here for ESO

resource "aws_ssm_parameter" "tunnel_token" {
  name        = "/uber-lite/${var.env}/cloudflared/token"
  description = "cloudflared's tunnel token (the tunnel layer, 16.6)"
  type        = "SecureString"
  value       = data.cloudflare_zero_trust_tunnel_cloudflared_token.api.token
}
