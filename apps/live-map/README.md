# live-map

The cluster as a metro map that moves: each service is a stop, each pod a dot in it, traffic is trains, and messages waiting in Kafka stand on the platform. A slider changes how many simulated people use the app. It's for showing how the system works. For finding out why it doesn't, use Grafana.

## Where the numbers come from
Only Prometheus. The service doesn't talk to the Kubernetes API and has no permissions in the cluster.

| On the map | Metric |
|---|---|
| trains to rider-api and driver-api | the simulator's own count, otherwise `http_requests_total` |
| rider-api asking pricing-service | `grpc_server_handled_total` |
| trains into and out of a Kafka topic | `kafka_messages_produced_total`, `kafka_messages_consumed_total` |
| people on a platform | `kafka_consumergroup_lag` |
| dots in a stop | `kube_deployment_spec_replicas`, `kube_deployment_status_replicas_ready` |

One train is many requests at busy times: the count grows with the traffic, but slower, or it would cover the line. The path and the numbers next to it are real, the speed is for the eye. The numbers are 10 to 40 seconds behind (scrape interval plus the rate's window), the slider's own traffic is immediate.

## Run it
```bash
pip install -r requirements.txt
PROMETHEUS_URL=http://localhost:9090 SIMULATOR_URL=http://localhost:8081 uvicorn app.main:app --port 8080
```
Without a cluster: open the page with **`?demo`**. The numbers are then invented in the browser, by the same scaling rules, and the page says so. Useful when the cluster is down in the middle of a presentation.

## Environment
| Variable | Default | Meaning |
|---|---|---|
| `PROMETHEUS_URL` | `http://localhost:9090` | |
| `SIMULATOR_URL` | `http://simulator` | the load generator (`apps/simulator`, `app.control`). Not there: the slider is off, the map still works |
| `EDGE` | `false` | `true` on prod: traffic comes through Cloudflare, the tunnel, the load balancer and Kong. `false` draws those faded: on dev the simulator calls the services directly |
| `ENVIRONMENT` | `dev` | shown under the title |
| `RATE_WINDOW` | `30s` | at least twice the scrape interval, or `rate()` returns nothing |
| `REFRESH_SECONDS` | `2` | how often Prometheus is asked |

## Who may move the slider
Anyone who can open the page. On prod that is Cloudflare Access: only the listed Google accounts. `PUT /api/load` also needs the `X-Live-Map` header, so another site open in the same browser can't send it.

## Files
`app/collector.py` PromQL to one picture · `app/main.py` the three endpoints · `app/static/network.js` the stops and lines (**change the map here**) · `map.js` drawing · `app.js` the rest of the page · `demo.js` the invented cluster

The typeface is Barlow Semi Condensed (SIL Open Font License, `app/static/fonts/OFL.txt`).
