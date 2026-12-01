#!/bin/bash
# Runs on ido-k6. Fires each load test at its scheduled time; see run_cluster.sh.
# usage: run_k6.sh <batch> <start epoch> <cycle s> <prep s> <cluster ip> <mode>...     env: EXTRA="-e BASE_RPS=10 ..."
set -u
BATCH=$1 START=$2 CYCLE=$3 PREP=$4 IP=$5; shift 5
OUT=$HOME/runs/$BATCH; mkdir -p "$OUT"
IMG=grafana/k6@sha256:3d8e5c7f1d53ec59408c2ffbd9943602a0985ffcbd4a2430ec00f3ffca89796e
until_t(){ local s=$(( $1 - $(date +%s) )); [ $s -gt 0 ] && sleep $s; }
i=0
for mode in "$@"; do
  n=$(printf '%02d_%s' $((i+1)) "${mode/:/}"); t=$((START + i*CYCLE + PREP)); i=$((i+1))
  until_t $t
  date +%s > "$OUT/$n.start"
  sudo docker rm -f k6-run >/dev/null 2>&1
  sudo docker run --rm --name k6-run --user 0 -v "$HOME/load:/load" -v "$OUT:/out" $IMG run --quiet \
    -e BASE_URL=http://$IP:30080 -e SCENARIO=spike -e PRE_VUS=800 -e MAX_VUS=1000 -e ITER=60000 $EXTRA \
    --out csv=/out/$n.raw.csv --summary-export /out/$n.json /load/scenario1.js > "$OUT/$n.stdout.txt" 2> "$OUT/$n.stderr.txt"
  echo "exit $?" > "$OUT/$n.exit"; date +%s > "$OUT/$n.end"
  sudo gzip -f "$OUT/$n.raw.csv"; sudo chown -R ubuntu "$OUT"
done
echo "done $(date)" > "$OUT/K6_DONE"
