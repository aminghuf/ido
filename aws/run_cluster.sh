#!/bin/bash
# Runs on ido-cluster. Prepares and records each run on a fixed clock; run_k6.sh on ido-k6 follows the same clock.
# usage: run_cluster.sh <batch> <start epoch> <cycle s> <prep s> <record s> <mode>...     mode = fixed:N | hpa | keda
set -u
BATCH=$1 START=$2 CYCLE=$3 PREP=$4 REC=$5; shift 5
OUT=$HOME/runs/$BATCH; mkdir -p "$OUT"; cd "$HOME"
export KUBECONFIG=$HOME/.kube/config
until_t(){ local s=$(( $1 - $(date +%s) )); [ $s -gt 0 ] && sleep $s; }
k(){ taskset -c 0-3 kubectl -n ido "$@"; }
i=0
declare -A rep=()
for mode in "$@"; do
  n=$(printf '%02d_%s' $((i+1)) "${mode/:/}"); t=$((START + i*CYCLE)); i=$((i+1))
  until_t $t
  { echo "== $n prep $(date)"
    k delete scaledobject demo-app --ignore-not-found 2>/dev/null; k delete hpa demo-app --ignore-not-found
    case $mode in fixed:*) want=${mode#fixed:};; *) want=1;; esac
    k scale deploy/demo-app --replicas="$want" && k rollout status deploy/demo-app --timeout=90s
    # The scaler's 15 s loop starts when it is created. Spread that over the loop (0, 3, 6, 9, 12 s; same for each mode),
    # so repetitions don't all meet the spike at the same point of it.
    r=${rep[$mode]:-0}; rep[$mode]=$((r+1)); off=$((r % 5 * 3))
    until_t $((t + 30 + off)); echo "scaler offset ${off}s"
    if [ "$mode" = hpa ]; then k apply -f "$HOME/hpa.yaml"
      for _ in $(seq 12); do k get hpa demo-app --no-headers | grep -q unknown || break; sleep 5; done; fi
    if [ "$mode" = keda ]; then k apply -f "$HOME/keda.yaml"
      for _ in $(seq 12); do k get hpa keda-hpa-demo-app --no-headers 2>/dev/null | grep -qv unknown && break; sleep 5; done; fi
    k get hpa,pods -o wide
    ready=$(k get deploy demo-app -o jsonpath='{.status.readyReplicas}')
    [ "$ready" = "$want" ] && echo "READY $ready/$want" || echo "NOT READY $ready/$want"
  } > "$OUT/$n.prep.log" 2>&1
  # record from 5 s before the load until REC seconds after it starts
  until_t $((t + PREP - 5)); end=$((t + PREP + REC))
  echo "t,desired,current,ready,metric" > "$OUT/$n.replicas.csv"
  while [ "$(date +%s)" -lt $end ]; do
    echo "$(date +%s.%N | cut -c1-14),$(k get deploy demo-app -o jsonpath='{.spec.replicas},{.status.replicas},{.status.readyReplicas}'),$(k get hpa -o jsonpath='{.items[0].status.currentMetrics[0].resource.current.averageUtilization}{.items[0].status.currentMetrics[0].external.current.averageValue}' 2>/dev/null)"
    sleep 2
  done >> "$OUT/$n.replicas.csv"
  { k get hpa,pods -o wide; k get events --sort-by=.lastTimestamp; } > "$OUT/$n.after.log" 2>&1
done
k delete scaledobject demo-app --ignore-not-found >/dev/null 2>&1; k delete hpa demo-app --ignore-not-found >/dev/null; k scale deploy/demo-app --replicas=1 >/dev/null
echo "done $(date)" > "$OUT/CLUSTER_DONE"
