# One tunnel per environment. It costs nothing, so it lives "forever":
# make up/down only start and stop the connectors (cloudflared pods) that use it.

resource "cloudflare_zero_trust_tunnel_cloudflared" "api" {
  account_id = var.cloudflare_account_id
  name       = "ul-${var.env}"
  config_src = "cloudflare" # routes are managed here, not in a file inside the pods
}

locals {
  # The admin UIs: hostname (before the domain) => where cloudflared sends it. Everything a UI needs is built from
  # this map: its DNS record, its Access application (access.tf) and its tunnel rule. A new UI = one new line.
  uis = {
    # Argo CD's UI. Straight to argocd-server, not through Kong: Argo CD has its own login and
    # runs with server.insecure (plain HTTP), because TLS already ended at Cloudflare's edge.
    argocd  = "http://argocd-server.argocd.svc.cluster.local:80" # the Service's 80 → the pod's 8080
    grafana = "http://kube-prometheus-stack-grafana.monitoring.svc.cluster.local:80"
    # KubeView's UI. It has no login of its own, so Access (and the token check) is all that guards it.
    kubeview = "http://kubeview.kubeview.svc.cluster.local:8000"
    # Kafbat UI (read-only). No login of its own either: Access and the token check guard it.
    kafka-ui = "http://kafka-ui.kafka-ui.svc.cluster.local:8080"
    # live-map, the moving picture of the cluster. Its slider makes load, so Access matters here too.
    map = "http://live-map.uber-lite.svc.cluster.local:80"
  }
}

resource "cloudflare_zero_trust_tunnel_cloudflared_config" "api" {
  account_id = var.cloudflare_account_id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.api.id
  config = {
    ingress = concat(
      [{
        # The API goes through the internal load balancer. Three names, each with its own job:
        #   service             where to connect: a DNS lookup in the private zone gives the NLB's address, nothing more.
        #   origin_server_name  the SNI, and the name Kong's certificate must cover. Kong picks the certificate by it.
        #   Host header         stays api.<domain>, as the phone sent it. Kong picks the route by it.
        # SNI and Host are the same name, so the request lands on the gateway's https-public listener (gateway.yaml).
        hostname = "api.${var.domain}"
        service  = "https://api.aws.${var.domain}:443"
        origin_request = {
          origin_server_name = "api.${var.domain}" # SNI - we are requeting a cert with the same domain as CF (api.uberlite.xyz), so our host would be the same as the SNI.
        }                                          # we need to then set the SNI because otherwise it will use the service for TLS insdead of SNI.
      }],
      [for name, service in local.uis : {
        # The UIs skip Kong and go straight to their Service.
        # origin_request = how cloudflared talks to the origin for THIS rule (the last hop only).
        # access: cloudflared checks the Cf-Access-Jwt-Assertion header the edge adds after a login.
        # Defense in depth: if the Access application is ever deleted or misconfigured, the edge would
        # let requests in without a login, but cloudflared still refuses them here.
        hostname = "${name}.${var.domain}"
        service  = service
        origin_request = {
          access = {
            required  = true                                                    # no valid token, no request
            team_name = var.cloudflare_team_name                                # where the signing keys come from
            aud_tag   = [cloudflare_zero_trust_access_application.ui[name].aud] # tokens for THIS app only. THIS connects the tunnel entry point to its Access application (access.tf)
          }
        }
      }],
      [{ service = "http_status:404" }], # required catch-all, last
    )
  }
}

# The zone's ID, looked up by name: a new domain is one change, var.domain. The API token needs Zone Read on it.
data "cloudflare_zone" "this" {
  filter = { name = var.domain }
}

resource "cloudflare_dns_record" "tunnel" {
  for_each = toset(concat(["api"], keys(local.uis)))
  zone_id  = data.cloudflare_zone.this.zone_id
  name     = each.key
  type     = "CNAME"
  content  = "${cloudflare_zero_trust_tunnel_cloudflared.api.id}.cfargotunnel.com"
  ttl      = 1 # "automatic", required for proxied records
  proxied  = true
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
