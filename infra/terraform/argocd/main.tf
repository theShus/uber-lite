# THIS terraform is a Terra-GitOps bridge, meaning it will bridge data created by terraform into the ArgoCD for it to continue building the platform
# we will load the cluster info, RDS master user and CI docker image location/prefix so argo can build the apps

# network, ci, data and EKS need to be built before argo so we can get the data we need from the outputs
# other terraform components are not important for Argo so they can run before/parallel/after we dont care

data "terraform_remote_state" "network" { # aws VPC id (the Load Balancer Controller needs it, through the root)
  backend = "s3"
  config  = { bucket = var.state_bucket, key = "network/terraform.tfstate", region = var.region }
}

data "terraform_remote_state" "ci" { # location of images
  backend = "s3"
  config  = { bucket = var.state_bucket, key = "ci/terraform.tfstate", region = var.region }
}

data "terraform_remote_state" "data" { # RDS master user for EACH active environment (prod, and qa when active)
  for_each = toset(local.envs)
  backend  = "s3"
  config   = { bucket = var.state_bucket, key = "data/${each.key}/terraform.tfstate", region = var.region }
}

data "terraform_remote_state" "dns" { # the public Route 53 zone's ID: cert-manager writes Let's Encrypt's TXT records there
  backend = "s3"
  config  = { bucket = var.state_bucket, key = "dns/terraform.tfstate", region = var.region }
}

data "terraform_remote_state" "monitoring" { # Loki/Tempo bucket names (prod only) - used to extract bucket names and set them in the operator values yaml
  backend = "s3"
  config  = { bucket = var.state_bucket, key = "monitoring/terraform.tfstate", region = var.region }
}

data "aws_eks_cluster" "hub" { # endpoint + CA for the helm provider (versions.tf), and the cluster name
  name = "ul-prod"
}

data "aws_eks_cluster" "spoke" {
  for_each = toset(local.spokes)
  name     = "ul-${each.key}"
}


locals {
  image_prefix = "${data.terraform_remote_state.ci.outputs.registry}/uber-lite/"

  # read by the microservices ApplicationSet: where the images are, and which repository and branch to deploy from
  cluster_annotations = {
    "uber-lite/image-prefix" = local.image_prefix
    "uber-lite/repo-url"     = var.repo_url
    "uber-lite/revision"     = var.revision
  }

  # we load master secret arn from data output. WE NEED TRY() because make down destroys this layer and the data layer
  # at the same time (a RACE): once data is destroyed its state has no outputs, and reading a missing output is an error,
  # so the destroy of THIS layer would fail. try() gives "" instead; the precondition below still blocks an apply with ""

  db_master_secret_arns = {
    for env in local.envs : env => try(data.terraform_remote_state.data[env].outputs.master_secret_arn, "")
  }

  # Turn "qa" into ["qa"], or "" into [] (compact removes empty strings after split)
  spokes = compact(split(",", var.spokes))
  # Always manage prod, plus whatever spokes were passed in (e.g. ["prod", "qa"])
  envs = concat(["prod"], local.spokes)

  clusters = merge(
    {
      # clusters is the values-prod.yaml for argo helm install (gitops\bootstrap\argocd\values-dev.yaml)
      # why is it in terraform and not yaml? because it holds my aws account id / registry that we dont want to hard code and put on git
      in-cluster = {
        server      = "https://kubernetes.default.svc"                                                                                                  # node-pool is for karpenter V
        labels      = { "uber-lite/env" = "prod", "uber-lite/microservices" = "true", "uber-lite/tracing" = "true", "uber-lite/node-pool" = "workers" } # 19.8, 22.4
        annotations = local.cluster_annotations
        config      = { tlsClientConfig = { insecure = false } }
      }
    },

    # 2. Remote spokes (e.g. ul-qa): notice there are NO static passwords or kubeconfigs here!
    # `awsAuthConfig` tells Argo CD to mint a short-lived EKS token on the fly using its own
    # Pod Identity role (`ul-prod-argocd`), while `caData` verifies qa's API TLS certificate.
    {
      for s in local.spokes : "ul-${s}" => {
        server      = data.aws_eks_cluster.spoke[s].endpoint                                                                                        # node-pool is for karpenter V
        labels      = { "uber-lite/env" = s, "uber-lite/microservices" = "true", "uber-lite/tracing" = "false", "uber-lite/node-pool" = "workers" } # no Collector on QA
        annotations = merge(local.cluster_annotations, { "uber-lite/app-suffix" = "-${s}" })                                                        # rider-api-qa: prod already has a rider-api in this Argo CD
        config = {
          awsAuthConfig   = { clusterName = "ul-${s}" }
          tlsClientConfig = { insecure = false, caData = data.aws_eks_cluster.spoke[s].certificate_authority[0].data }
        }
      }
    }
  )

  # The root Application - same as the root (app of apps) we had for dev (gitops\bootstrap\dev\root.yaml)
  # why not yaml - because we want a one command cluster build, this way we can run the app as we run the terra argocd chart
  # else we would need to with a command / manually go to EKS and run the k apply -f root.yaml
  # + it has vpc id and other stuff in it that we want to hide

  # ROOT APPLICATIONS (App of Apps per environment, both living inside prod's argocd namespace)
  roots = {
    for env in local.envs : (env == "prod" ? "root" : "root-${env}") => {
      namespace = "argocd"
      project   = "default"
      # When we tear down qa (`make down ENV=qa`), Terraform removes `root-qa` from this map.
      # Adding this finalizer makes Argo CD cleanly delete all 9 platform Applications that `root-qa`
      # created on the hub, instead of leaving orphaned red Applications behind.
      finalizers = env == "prod" ? [] : ["resources-finalizer.argocd.argoproj.io"] # if we delete root app we delete all of their children, aka all else
      source = {
        repoURL        = var.repo_url
        targetRevision = var.revision
        path           = "gitops/bootstrap/root"
        helm = {
          valuesObject = { # THIS OVERRIDES THE valyes.yaml (acts as valyes-prod.yaml). If we used an actuall file we would need valuesFiles: [] var
            env      = env
            revision = var.revision
            # Only prod ("home = true") renders AppProjects and the microservices ApplicationSet;
            # qa ("home = false") only renders its 9 platform components (no ingress/edge).
            home = env == "prod"
            # Where this root's children should deploy their workloads (prod locally, qa remotely)
            destination = env == "prod" ? "https://kubernetes.default.svc" : data.aws_eks_cluster.spoke[env].endpoint
            cluster = {
              name              = "ul-${env}"
              region            = var.region
              vpcId             = data.terraform_remote_state.network.outputs.vpc_id
              dbMasterSecretArn = local.db_master_secret_arns[env]
              publicZoneId      = data.terraform_remote_state.dns.outputs.zone_id # for the ClusterIssuers
              # S3 bucket for Loki (monitoring layer): the name holds the account ID, so it never goes into Git. prod only
              logsBucket   = env == "prod" ? data.terraform_remote_state.monitoring.outputs.buckets.loki : ""
              tracesBucket = env == "prod" ? data.terraform_remote_state.monitoring.outputs.buckets.tempo : ""
            }
          }
        }
      }
      destination = { server = "https://kubernetes.default.svc", namespace = "argocd" }
      syncPolicy = {
        automated = { prune = true, selfHeal = true }
        # An app that is Degraded for a moment (Kong while its certificate is issued) fails root's whole sync.
        # Argo CD's default is 5 retries, and then the later waves never start.
        retry = { limit = 20, backoff = { duration = "10s", factor = 2, maxDuration = "1m" } }
      }
    }
  }
}

# this is the helm chart install that installs ArgoCD (controller pods and CRDs) and we give it values.yaml and local.clusters (values-prod.yaml) files
resource "helm_release" "argocd" {
  name             = "argocd"
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-cd"
  version          = var.argocd_chart_version
  namespace        = "argocd"
  create_namespace = true
  wait             = true
  timeout          = 600

  # The shared values file from your checkout, then this cluster's Secret. Helm merges the maps.
  values = [
    file("${path.module}/../../../gitops/bootstrap/argocd/values.yaml"),
    yamlencode({ configs = { clusterCredentials = local.clusters } }),
  ]
}

# THIS IS THE ROOT APP RUN
# this is the equivalent of typing "k apply -f root.yaml" manually.
# why does it exist? we cant simply use kubernetes_manifest (a resource of the terraform kubernetes provider, it talks to
# the API server, no kubectl involved): it needs the CRD's schema already at PLAN time, and before argo is installed
# there is no Application CRD, so the plan fails. no reason to add additional providers and others
# so Argo chart made this wrapper that you can input your root app yaml and it will start the root app

resource "helm_release" "bootstrap" {
  name       = "bootstrap"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argocd-apps"
  version    = "2.0.6"
  namespace  = "argocd"

  depends_on = [helm_release.argocd] # the Application CRD has to exist first

  values = [yamlencode({ applications = local.roots })] # <-- giving it the root app yaml here

  lifecycle { # we need to have master arn for RDS, if not throw, check for both envs, prod and qa
    precondition {
      condition     = alltrue([for env, arn in local.db_master_secret_arns : startswith(arn, "arn:aws:secretsmanager:")])
      error_message = "A data layer has no master secret. Run 'make data-up ENV=<env>' for prod and for every spoke first."
    }
  }
}
