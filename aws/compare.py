#!/usr/bin/env python3
"""Compare the runs of a collected batch.   usage: aws/compare.py load/results/aws/<batch>
One line per run, then median [min-max] per scaler. Latency and failures are k6's (client side); times are seconds.
Spike = 120-310 s after the load starts. SLO = answered 200 within 200 ms. Pod-seconds = ready pods over 0-671 s."""
import collections, csv, glob, gzip, os, re, statistics, sys

D = sys.argv[1]
COLS = ['fail% spike', 'fail% all', 'SLO% spike', 'SLO% all', 'P99 ms spike', 'P99 ms 200-300', 'SLO back s',
        'first scale s', '8 ready s', 'peak pods', 'pod-s', 'down to 1 s']

def q(v, p):
    v = sorted(v)
    return v[min(len(v) - 1, int(p * len(v)))] if v else float('nan')

def run(n):
    raw = list(csv.DictReader(gzip.open(f'{D}/{n}.raw.csv.gz', 'rt')))
    d = [r for r in raw if r['metric_name'] == 'http_req_duration']
    dropped = sum(float(r['metric_value']) for r in raw if r['metric_name'] == 'dropped_iterations')
    # k6 stamps a request in whole seconds at its end; take the duration off to get its start
    t0 = min(int(x['timestamp']) - float(x['metric_value']) / 1000 for x in d)
    L = [(int(x['timestamp']) - t0 - float(x['metric_value']) / 1000, float(x['metric_value']), x['status']) for x in d]
    cut = lambda a, b: [x for x in L if a <= x[0] < b]
    fail = lambda s: 100 * sum(x[2] != '200' for x in s) / len(s)
    slo = lambda s: 100 * sum(x[2] == '200' and x[1] < 200 for x in s) / len(s)
    spike = cut(120, 310)
    # SLO is back from the first 10 s window after which every window of the hold stays >= 99%
    w = [(a, slo(cut(a, a + 10))) for a in range(120, 310, 10)]
    back = next((a - 120 for i, (a, _) in enumerate(w) if all(v >= 99 for _, v in w[i:])), float('nan'))
    R = []
    for r in csv.reader(open(f'{D}/{n}.replicas.csv')):
        try: R.append((float(r[0]) - t0, int(r[1]), int(r[3] or 0)))
        except (ValueError, IndexError): pass
    pods = sum(b[2] * (b[0] - a[0]) for a, b in zip(R, R[1:]) if 0 <= b[0] <= 671)
    when = lambda f: next((t - 120 for t, des, rdy in R if f(t, des, rdy)), float('nan'))
    peak_t = max((t for t, des, rdy in R if des > 1), default=0)
    down = next((t - 120 for t, des, _ in R if t > peak_t and des == 1), float('nan')) if peak_t else float('nan')
    early = [t for t, des, _ in R if des != R[0][1] and t < 119]
    steps = []
    for t, des, _ in R:
        if not steps or steps[-1][1] != des: steps.append((t, des))
    info = dict(n=len(L), dropped=dropped, early=bool(early), warm_fail=fail(cut(0, 119)), warm_p99=q([x[1] for x in cut(0, 119)], .99),
                other=dict(collections.Counter(x[2] for x in L if x[2] not in ('200', '503'))), steps=steps)
    if 'fixed' in n: when = lambda f: float('nan'); down = float('nan')   # scaling times mean nothing here
    return [fail(spike), fail(L), slo(spike), slo(L), q([x[1] for x in spike], .99), q([x[1] for x in cut(200, 300)], .99), back,
            when(lambda t, des, rdy: t >= 120 and des > 1), when(lambda t, des, rdy: rdy >= 8), max(r[2] for r in R), pods, down], info

names = sorted(os.path.basename(f)[:-len('.raw.csv.gz')] for f in glob.glob(f'{D}/*.raw.csv.gz'))
res = {n: run(n) for n in names}
print(f"{'run':10}" + ''.join(f'{c:>16}' for c in COLS))
for n, (v, _) in res.items(): print(f'{n:10}' + ''.join(f'{x:16.1f}' for x in v))
by = collections.defaultdict(list)
for n, (v, _) in res.items(): by[re.sub(r'^\d+_', '', n)].append(v)
print('\nmedian [min-max]')
for j, c in enumerate(COLS):
    print(f'  {c:16}' + '   '.join(f"{m} {statistics.median(x[j] for x in vs):.1f} [{min(x[j] for x in vs):.1f}-{max(x[j] for x in vs):.1f}]" for m, vs in by.items()))
print('\nchecks: requests, dropped, scaled during warmup?, warmup fail%, warmup P99, unusual statuses; desired pods over time (s after spike start)')
for n, (_, i) in res.items():
    print(f"  {n:10} {i['n']} {i['dropped']:.0f} {'YES' if i['early'] else 'no'} {i['warm_fail']:.1f}% {i['warm_p99']:.0f}ms {i['other']}  " + ' '.join(f'{s}@{t-120:.0f}' for t, s in i['steps'][1:]))
