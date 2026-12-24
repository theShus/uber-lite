#!/usr/bin/env bash
# node-timeline.sh: how long each step took, from pods being created to them running on new nodes (22.4).
# Usage: tools/ops/node-timeline.sh <kube context> <namespace> <pod label selector>
# Every time is in seconds after the first selected pod was created. Works with Karpenter (NodeClaims)
# and without it (22.6: only the nodes created since then).
set -euo pipefail
# shellcheck source=tools/lib.sh
source "$(git rev-parse --show-toplevel)/tools/lib.sh"; need kubectl jq
CTX=${1:?usage: node-timeline.sh <context> <namespace> <pod label selector>}
NS=${2:?usage: node-timeline.sh <context> <namespace> <pod label selector>}
SEL=${3:?usage: node-timeline.sh <context> <namespace> <pod label selector>}
k() { kubectl --context "$CTX" "$@"; }

pods=$(k -n "$NS" get pods -l "$SEL" -o json)
t0=$(jq -r '[.items[].metadata.creationTimestamp] | min // empty' <<<"$pods")
if [ -z "$t0" ]; then
  echo "no pods match '$SEL' in $NS"
  exit 1
fi

# rel: seconds since t0 for a timestamp, "-" for none. cond(t): when condition t last turned True.
# shellcheck disable=SC2016 # $t0 is jq's variable (--arg t0), not the shell's
defs='def rel: if . == null then "-" else ((sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) - ($t0 | fromdateiso8601) | tostring) end;
      def cond(t): [.status.conditions[]? | select(.type == t and .status == "True") | .lastTransitionTime][0];'

echo "== pods ($SEL), t0 = $t0"
jq -r --arg t0 "$t0" "$defs"'
  ["POD", "NODE", "CREATED", "SCHEDULED", "READY"],
  (.items | sort_by(.metadata.creationTimestamp)[] |
    [.metadata.name, (.spec.nodeName // "-"), (.metadata.creationTimestamp | rel),
     (cond("PodScheduled") | rel), (cond("Ready") | rel)])
  | @tsv' <<<"$pods" | column -t

if k get crd nodeclaims.karpenter.sh >/dev/null 2>&1; then
  echo "== NodeClaims created since t0"
  k get nodeclaims.karpenter.sh -o json | jq -r --arg t0 "$t0" "$defs"'
    ["NODECLAIM", "TYPE", "CAPACITY", "ZONE", "CREATED", "LAUNCHED", "REGISTERED", "INITIALIZED", "NODE"],
    (.items | map(select(.metadata.creationTimestamp >= $t0)) | sort_by(.metadata.creationTimestamp)[] |
      [.metadata.name, (.metadata.labels["node.kubernetes.io/instance-type"] // "-"),
       (.metadata.labels["karpenter.sh/capacity-type"] // "-"),
       (.metadata.labels["topology.kubernetes.io/zone"] // "-"),
       (.metadata.creationTimestamp | rel), (cond("Launched") | rel), (cond("Registered") | rel),
       (cond("Initialized") | rel), (.status.nodeName // "-")])
    | @tsv' | column -t
fi

echo "== nodes created since t0"
k get nodes -o json | jq -r --arg t0 "$t0" "$defs"'
  ["NODE", "TYPE", "CAPACITY", "CREATED", "READY"],
  (.items | map(select(.metadata.creationTimestamp >= $t0)) | sort_by(.metadata.creationTimestamp)[] |
    [.metadata.name, (.metadata.labels["node.kubernetes.io/instance-type"] // "-"),
     (.metadata.labels["karpenter.sh/capacity-type"] // .metadata.labels["eks.amazonaws.com/capacityType"] // "-"),
     (.metadata.creationTimestamp | rel), (cond("Ready") | rel)])
  | @tsv' | column -t
