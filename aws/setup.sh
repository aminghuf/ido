#!/bin/bash
# Run on the AWS cluster server, from a folder holding kind.yaml, values.yaml, deployments.yaml, servicemonitor.yaml and demo-app.tar.gz.
set -euo pipefail
sudo apt-get update -qq; sudo apt-get install -y -qq docker.io >/dev/null
sudo usermod -aG docker ubuntu
D="sudo docker"
cd ~
[ -x /usr/local/bin/kind ] || { curl -fsSLo kind https://kind.sigs.k8s.io/dl/v0.33.0/kind-linux-amd64; curl -fsSL https://kind.sigs.k8s.io/dl/v0.33.0/kind-linux-amd64.sha256sum | awk '{print $1"  kind"}' | sha256sum -c; sudo install kind /usr/local/bin/kind; }
[ -x /usr/local/bin/kubectl ] || { curl -fsSLo kubectl https://dl.k8s.io/release/v1.37.0/bin/linux/amd64/kubectl; echo "$(curl -fsSL https://dl.k8s.io/release/v1.37.0/bin/linux/amd64/kubectl.sha256)  kubectl" | sha256sum -c; sudo install kubectl /usr/local/bin/kubectl; }
[ -x /usr/local/bin/helm ] || { curl -fsSLo helm.tgz https://get.helm.sh/helm-v4.3.1-linux-amd64.tar.gz; echo "$(curl -fsSL https://get.helm.sh/helm-v4.3.1-linux-amd64.tar.gz.sha256sum | awk '{print $1}')  helm.tgz" | sha256sum -c; tar xzf helm.tgz; sudo install linux-amd64/helm /usr/local/bin/helm; }
gunzip -c demo-app.tar.gz | $D load
sudo kind get clusters 2>/dev/null | grep -qx kind || sudo kind create cluster --config kind.yaml --image kindest/node:v1.37.0@sha256:a1ed56cfb0e7b93589bdf97c8cd566405a265939e3620fc4f5de89adff580ae5
mkdir -p ~/.kube; sudo kind get kubeconfig > ~/.kube/config; chmod 600 ~/.kube/config
# 16 physical cores: 0-3 control plane + monitoring, 4-9 and 10-15 app workers
$D update --cpuset-cpus=0-3 kind-control-plane >/dev/null; $D update --cpuset-cpus=4-9 kind-worker >/dev/null; $D update --cpuset-cpus=10-15 kind-worker2 >/dev/null
sudo kind load docker-image demo-app:dev
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts >/dev/null
helm upgrade --install prometheus-stack prometheus-community/kube-prometheus-stack --version 94.2.2 -n monitoring --create-namespace -f values.yaml --timeout 10m >/dev/null
kubectl create namespace ido --dry-run=client -o yaml | kubectl apply -f -
kubectl -n ido apply -f deployments.yaml -f servicemonitor.yaml
kubectl -n ido rollout status deploy/demo-app --timeout=180s
kubectl -n monitoring wait --for=condition=Ready pod --all --timeout=300s
