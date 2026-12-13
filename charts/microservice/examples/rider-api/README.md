# rider-api, rendered: what the chart writes, one file per template

Documentation only. These are the manifests `charts/microservice` produces for **rider-api on prod**,
written out as if by hand, so you can read a template's result without decoding `{{ }}`.
Helm never reads this folder (it only renders `templates/`), and Argo CD never points at it.

Each file starts with a short header: which template made it and which values drove it.
Inline `# <- values:` comments point at the value behind a line. Everything else is a chart default.

## How it was rendered (chart 0.8.0, 2026-12-02)

```bash
helm template rider-api charts/microservice -n uber-lite \
  -f gitops/apps/rider-api/values.yaml \
  -f gitops/apps/rider-api/values-prod.yaml \
  --set image.repository="<registry>/uber-lite/rider-api" \
  --set tracing.enabled=true
```

- `image.repository`: on prod the services ApplicationSet sets the ECR registry. `<registry>` stands in for it (no account IDs in Git).
- `tracing.enabled=true`: on prod it comes from the ApplicationSet (cluster label `uber-lite/tracing`).
- Re-render after changing the chart and diff against these files. They don't update themselves.

## Files

| File | Template | Exists because |
| --- | --- | --- |
| [serviceaccount.yaml](serviceaccount.yaml) | serviceaccount.yaml | always |
| [configmap.yaml](configmap.yaml) | configmap.yaml | always (`env` + tracing) |
| [deployment.yaml](deployment.yaml) | deployment.yaml | always |
| [deployment-karpenter.yaml](deployment-karpenter.yaml) | deployment.yaml | chart 0.12.0 with `nodePool: workers` (prod and QA, 22.4): zone spread only, nodeSelector + toleration for the Karpenter pool; chart 0.13.0 adds the Reloader annotation on the Deployment (17.5) |
| [service.yaml](service.yaml) | service.yaml | always |
| [hpa.yaml](hpa.yaml) | hpa.yaml | `autoscaling.enabled` (default true); a second document adds `autoscaling.metrics` (requests per second, Prometheus Adapter) and `behavior`, as driver-api does |
| [pdb.yaml](pdb.yaml) | pdb.yaml | `pdb.enabled` (default true) |
| [networkpolicy.yaml](networkpolicy.yaml) | networkpolicy.yaml | `networkPolicy.enabled` (default true) |
| [httproute.yaml](httproute.yaml) | httproute.yaml | `route.enabled: true` |
| [migration-networkpolicy.yaml](migration-networkpolicy.yaml) | migration-networkpolicy.yaml | `migration.enabled: true` |
| [migration-job.yaml](migration-job.yaml) | migration-job.yaml | `migration.enabled: true` |
| [servicemonitor.yaml](servicemonitor.yaml) | servicemonitor.yaml | `metrics.serviceMonitor` (default on) |
| [prometheusrule.yaml](prometheusrule.yaml) | prometheusrule.yaml | `slos` is not empty |
| [service-headless.yaml](service-headless.yaml) | service-headless.yaml | **pricing-service** only (`service.headless: true`) |
| [grpcroute.yaml](grpcroute.yaml) | grpcroute.yaml | **pricing-service** only (`route.kind: GRPCRoute`) |

rider-api renders nothing for the last two, so those two files are pricing-service's render.
`../prometheus-rule.yaml` is the abridged, commented version of `prometheusrule.yaml`.

## Labels every object gets (`_helpers.tpl`)

```yaml
app.kubernetes.io/name: rider-api          # selector label (with instance)
app.kubernetes.io/instance: rider-api      # selector label: the Helm release name
app.kubernetes.io/version: "0.1.0"         # Chart.yaml appVersion
app.kubernetes.io/part-of: uber-lite
app.kubernetes.io/managed-by: Helm
helm.sh/chart: microservice-0.8.0          # chart name-version
```

Selectors use only `name` + `instance`: those never change between releases. `version` and `helm.sh/chart`
change, and a Deployment's selector is immutable.
