#!/bin/bash
# Runs on ido-cluster. Waits for a batch to finish (optional arg), installs KEDA, checks that it reads the request rate, then removes the ScaledObject again.
set -u; cd ~; export KUBECONFIG=$HOME/.kube/config HOME=${HOME:-/home/ubuntu}
if [ -n "${1:-}" ]; then for _ in $(seq 360); do [ -e runs/$1/CLUSTER_DONE ] && break; sleep 5; done
  [ -e runs/$1/CLUSTER_DONE ] || { echo "batch $1 did not finish; not installing"; exit 1; }; fi
echo "start $(date)"
helm repo add kedacore https://kedacore.github.io/charts >/dev/null; helm repo update kedacore >/dev/null
helm upgrade --install keda kedacore/keda -n keda --create-namespace -f keda-values.yaml --wait --timeout 5m >/dev/null || exit 1
helm list -n keda; kubectl -n keda get pods -o wide
kubectl apply -f keda.yaml
for _ in $(seq 24); do kubectl -n ido get hpa keda-hpa-demo-app --no-headers 2>/dev/null | grep -q unknown || break; sleep 5; done
kubectl -n ido get scaledobject,hpa
( for _ in $(seq 400); do curl -s -o /dev/null "http://localhost:30080/work?iter=60000"; sleep 0.15; done ) &
for _ in $(seq 8); do sleep 8; kubectl -n ido get hpa keda-hpa-demo-app --no-headers; done; wait
kubectl -n ido describe scaledobject demo-app | sed -n '/Conditions/,/Events/p'; kubectl -n ido describe hpa keda-hpa-demo-app | sed -n '/Events/,$p'
kubectl -n ido delete scaledobject demo-app; kubectl -n ido scale deploy/demo-app --replicas=1
echo "KEDA_READY $(date)"
