#!/bin/bash
# From the laptop: start a batch of runs on AWS (then the laptop can be turned off), check it, or collect results.
#   aws/runs.sh start <batch> <mode>...    mode = fixed:N | hpa | keda    e.g. aws/runs.sh start day1 hpa fixed:6 hpa fixed:6
#   aws/runs.sh status <batch> | collect <batch> | cancel
# env: BASE_RPS=10 PEAK_RPS=75 WARMUP=2m HOLD=3m COOLDOWN=6m RUN_S=675 (seconds one load run lasts) TAIL=150
set -euo pipefail
cd "$(dirname "$0")/.."
export AWS_REGION=eu-central-1 AWS_PAGER=
KEY=$HOME/.ssh/ido-bench
pub(){ aws ec2 describe-instances --filters Name=tag:Name,Values=$1 Name=instance-state-name,Values=running --query 'Reservations[0].Instances[0].PublicIpAddress' --output text; }
priv(){ aws ec2 describe-instances --filters Name=tag:Name,Values=$1 Name=instance-state-name,Values=running --query 'Reservations[0].Instances[0].PrivateIpAddress' --output text; }
CIP=$(pub ido-cluster); KIP=$(pub ido-k6); [ "$CIP" != None ] && [ "$KIP" != None ] || { echo "servers are not running"; exit 1; }
C="ssh -i $KEY -o ConnectTimeout=10 ubuntu@$CIP"; K="ssh -i $KEY -o ConnectTimeout=10 ubuntu@$KIP"
cmd=${1:?}; batch=${2:-}
case $cmd in
start)
  shift 2; [ $# -gt 0 ] || { echo "give at least one mode"; exit 1; }
  [[ $batch =~ ^[A-Za-z0-9_-]+$ ]] || { echo "batch name: letters, digits, _ -"; exit 1; }
  for m in "$@"; do [[ $m =~ ^(hpa|keda|fixed:([1-9]|10))$ ]] || { echo "unknown mode: $m"; exit 1; }; done
  RUN_S=${RUN_S:-675} TAIL=${TAIL:-150} PREP=120; CYCLE=$((PREP + RUN_S + TAIL + 20)); START=$(( $(date +%s) + 45 ))
  END=$((START + CYCLE * $#))
  for h in "$C" "$K"; do
    stop=$($h 'sed -n s/^USEC=//p /run/systemd/shutdown/scheduled 2>/dev/null' || true)
    [ -z "$stop" ] || [ $((stop / 1000000)) -gt $((END + 120)) ] || { echo "won't fit: needs until $(date -d @$END +%T), auto-stop is at $(date -d @$((stop/1000000)) +%T)"; exit 1; }
    $h "! systemctl is-active -q ido-run && [ ! -e runs/$batch ]" || { echo "a batch is already running, or '$batch' exists on a server"; exit 1; }
  done
  scp -q -i $KEY aws/run_cluster.sh aws/hpa.yaml aws/keda.yaml "ubuntu@$CIP:"; scp -q -i $KEY aws/run_k6.sh "ubuntu@$KIP:"; scp -q -i $KEY load/scenario1.js "ubuntu@$KIP:load/"
  PIP=$(priv ido-cluster)
  EXTRA="-e BASE_RPS=${BASE_RPS:-10} -e PEAK_RPS=${PEAK_RPS:-75} -e WARMUP=${WARMUP:-2m} -e HOLD=${HOLD:-3m} -e COOLDOWN=${COOLDOWN:-6m}"
  $C "sudo systemd-run --quiet --collect --unit=ido-run -p User=ubuntu -E HOME=/home/ubuntu bash /home/ubuntu/run_cluster.sh $batch $START $CYCLE $PREP $((RUN_S + TAIL)) $*"
  $K "sudo systemd-run --quiet --collect --unit=ido-run -p User=ubuntu -E HOME=/home/ubuntu -E 'EXTRA=$EXTRA' bash /home/ubuntu/run_k6.sh $batch $START $CYCLE $PREP $PIP $*"
  echo "started '$batch': $# run(s), first load $(date -d @$((START+PREP)) +%T), all done $(date -d @$END +%T). The laptop can be turned off." ;;
status)
  for h in "$C" "$K"; do $h "hostname; systemctl is-active ido-run || true; ls runs/$batch 2>/dev/null; cat runs/$batch/*DONE 2>/dev/null; grep -h READY runs/$batch/*.prep.log 2>/dev/null; date" || true; done ;;
collect)
  D=load/results/aws/$batch; mkdir -p "$D"
  scp -q -i $KEY "ubuntu@$CIP:runs/$batch/*" "$D/"; scp -q -i $KEY "ubuntu@$KIP:runs/$batch/*" "$D/"; ls -la "$D" ;;
cancel)
  $C 'sudo systemctl stop ido-run' || true; $K 'sudo systemctl stop ido-run; sudo docker rm -f k6-run' || true; echo "cancelled (an HPA may still be active)" ;;
*) echo "unknown command"; exit 1 ;;
esac
