#!/usr/bin/env bash
#
# loadtest.sh — fire N concurrent requests at the /test endpoint of both the
# Laravel (Octane) and Go (Gin) services and compare how each handles the load.
#
# Both services fan out to the same upstream on :8080, so we benchmark them
# SEQUENTIALLY (Laravel first, then Go) to keep the comparison fair.
#
# Usage:
#   ./loadtest.sh            # 15 concurrent requests (default)
#   ./loadtest.sh 30         # 30 concurrent requests
#
set -u

CONCURRENCY="${1:-15}"
LARAVEL_URL="http://192.168.10.96:8000/api/test"
GO_URL="http://192.168.10.96:8081/test"
MAX_TIME=300   # per-request hard cap (seconds)

# ---- helpers ---------------------------------------------------------------

now() { python3 -c 'import time; print(time.time())'; }

is_up() { # is_up base_url  -> 0 if the server returns ANY HTTP response
  # Hits the base URL (not /test, which is slow) with a short timeout. A real
  # HTTP status (even 404) means "up"; "000" means no response. Portable —
  # no bash /dev/tcp dependency.
  local code
  code="$(curl -s -o /dev/null -w '%{http_code}' \
            --connect-timeout 3 --max-time 5 "$1" 2>/dev/null)"
  [ -n "$code" ] && [ "$code" != "000" ]
}

# bench DIR URL  -> launches CONCURRENCY curls, writes "<code> <time>" per file,
#                   echoes "<start_epoch> <end_epoch>" of the whole batch.
bench() {
  local dir="$1" url="$2" i start end
  start="$(now)"
  for i in $(seq 1 "$CONCURRENCY"); do
    curl -s -o /dev/null \
         --max-time "$MAX_TIME" \
         -w '%{http_code} %{time_total}\n' \
         "$url" > "$dir/$i.txt" &
  done
  wait
  end="$(now)"
  echo "$start $end"
}

# ---- preflight -------------------------------------------------------------

printf '\n=== Concurrent load test: %s requests per service ===\n\n' "$CONCURRENCY"

is_up "${LARAVEL_URL%/test}" && LARAVEL_OK=1 || LARAVEL_OK=0
is_up "${GO_URL%/test}"      && GO_OK=1 || GO_OK=0

[ "$LARAVEL_OK" -eq 1 ] || echo "!! Laravel not reachable on :8000 — will skip it."
[ "$GO_OK" -eq 1 ]      || echo "!! Go not reachable on :8081 — will skip it."
[ "$LARAVEL_OK" -eq 0 ] && [ "$GO_OK" -eq 0 ] && { echo "Nothing to test."; exit 1; }

LDIR="$(mktemp -d)"; GDIR="$(mktemp -d)"
LWALL=""; GWALL=""

if [ "$LARAVEL_OK" -eq 1 ]; then
  echo ">> Laravel (:8000) — firing $CONCURRENCY concurrent requests..."
  LWALL="$(bench "$LDIR" "$LARAVEL_URL")"
fi

if [ "$GO_OK" -eq 1 ]; then
  echo ">> Go      (:8081) — firing $CONCURRENCY concurrent requests..."
  GWALL="$(bench "$GDIR" "$GO_URL")"
fi

# ---- report (all stats + comparison computed in one place) -----------------

python3 - "$CONCURRENCY" "$LDIR" "$LWALL" "$GDIR" "$GWALL" <<'PY'
import sys, glob, os

conc   = int(sys.argv[1])
ldir   = sys.argv[2]; lwall = sys.argv[3]
gdir   = sys.argv[4]; gwall = sys.argv[5]

def collect(d, wall):
    if not wall.strip():
        return None
    s, e = map(float, wall.split())
    times, codes = [], []
    for f in sorted(glob.glob(os.path.join(d, "*.txt"))):
        parts = open(f).read().split()
        if len(parts) >= 2:
            codes.append(parts[0])
            times.append(float(parts[1]))
    if not times:
        return None
    ok = sum(1 for c in codes if c.startswith("2"))
    times.sort()
    n = len(times)
    return {
        "wall": e - s,
        "n": n,
        "ok": ok,
        "min": times[0],
        "max": times[-1],
        "avg": sum(times) / n,
        "p50": times[int(0.50 * (n - 1))],
        "p95": times[int(0.95 * (n - 1))],
        "rps": n / (e - s) if e > s else 0.0,
    }

def report(name, st):
    print(f"\n--- {name} ---")
    if not st:
        print("  (skipped / no data)")
        return
    print(f"  requests        : {st['n']}  ({st['ok']} ok)")
    if st['ok'] < st['n']:
        print(f"  !! WARNING      : {st['n'] - st['ok']} request(s) did NOT return 2xx "
              f"(wrong service on this port, or it errored). Stats below are unreliable.")
    print(f"  total wall time : {st['wall']:.2f}s   <-- time to clear all {st['n']} requests")
    print(f"  throughput      : {st['rps']:.2f} req/s")
    print(f"  latency min/avg : {st['min']:.2f}s / {st['avg']:.2f}s")
    print(f"  latency p50/p95 : {st['p50']:.2f}s / {st['p95']:.2f}s")
    print(f"  latency max     : {st['max']:.2f}s")

L = collect(ldir, lwall)
G = collect(gdir, gwall)

report("Laravel / Octane (:8000)", L)
report("Go / Gin (:8081)",        G)

# Only compare when BOTH actually served real (2xx) responses — otherwise a
# connection-refused on a wrong port would masquerade as a blazing-fast result.
both_valid = bool(L and G and L['ok'] == L['n'] and G['ok'] == G['n'])

if L and G and not both_valid:
    print("\n=== Comparison ===")
    print("  Skipped: at least one service returned non-2xx responses, so a")
    print("  comparison would be meaningless. Make sure BOTH apps are actually")
    print("  running and serving /test (Laravel on :8000, Go on :8081).")

if both_valid:
    print("\n=== Comparison ===")
    print(f"  {'metric':<18}{'Laravel':>12}{'Go':>12}{'Go advantage':>16}")
    def row(label, lv, gv, lower_better=True, unit=""):
        if lower_better:
            adv = (lv / gv) if gv else float('inf')
        else:
            adv = (gv / lv) if lv else float('inf')
        print(f"  {label:<18}{lv:>11.2f}{unit}{gv:>11.2f}{unit}{adv:>14.2f}x")
    row("total wall (s)", L['wall'], G['wall'], lower_better=True)
    row("throughput rps", L['rps'],  G['rps'],  lower_better=False)
    row("avg latency (s)", L['avg'], G['avg'],  lower_better=True)
    row("p95 latency (s)", L['p95'], G['p95'],  lower_better=True)

    faster = "Go" if G['wall'] < L['wall'] else "Laravel"
    ratio  = max(L['wall'], G['wall']) / max(min(L['wall'], G['wall']), 1e-9)
    print(f"\n  => {faster} cleared the {conc} concurrent requests {ratio:.2f}x faster.")
    print("     (If each /test takes ~15s upstream, an ideal async server finishes")
    print("      all of them in ~15s; a worker-bound one needs ceil(N/workers) batches.)")
print()
PY

rm -rf "$LDIR" "$GDIR"
