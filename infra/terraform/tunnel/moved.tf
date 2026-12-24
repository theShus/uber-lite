# These resources got new addresses in the code when they moved into for_each. Without these blocks Terraform would
# destroy and recreate them. Safe to delete once the change has been applied.

moved {
  from = cloudflare_dns_record.api
  to   = cloudflare_dns_record.tunnel["api"]
}

moved {
  from = cloudflare_dns_record.argocd
  to   = cloudflare_dns_record.tunnel["argocd"]
}

moved {
  from = cloudflare_dns_record.grafana
  to   = cloudflare_dns_record.tunnel["grafana"]
}

moved {
  from = cloudflare_dns_record.kubeview
  to   = cloudflare_dns_record.tunnel["kubeview"]
}

moved {
  from = cloudflare_dns_record.kafka_ui
  to   = cloudflare_dns_record.tunnel["kafka-ui"]
}

moved {
  from = cloudflare_zero_trust_access_application.argocd
  to   = cloudflare_zero_trust_access_application.ui["argocd"]
}

moved {
  from = cloudflare_zero_trust_access_application.grafana
  to   = cloudflare_zero_trust_access_application.ui["grafana"]
}

moved {
  from = cloudflare_zero_trust_access_application.kubeview
  to   = cloudflare_zero_trust_access_application.ui["kubeview"]
}

moved {
  from = cloudflare_zero_trust_access_application.kafka_ui
  to   = cloudflare_zero_trust_access_application.ui["kafka-ui"]
}
