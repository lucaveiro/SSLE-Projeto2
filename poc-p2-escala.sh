#!/bin/bash
# Projeto 2 — Escalabilidade dos dois mecanismos
# Corre na VM, na raiz do SSLE-Projeto2:   bash poc-p2-escala.sh
# A: cluster Raft de teste, separado do registry real, com 1, 3 e 5 réplicas
# B: custo do filtro robusto e latência do /average em função do nº de leituras
export LC_ALL=C
K="incus exec k3s-master -- k3s kubectl -n ssle"
OUT=./evidencia/p2-escala; mkdir -p "$OUT"
limpa() {
  $K delete statefulset regbench --ignore-not-found >/dev/null 2>&1
  $K delete service regbench-raft --ignore-not-found >/dev/null 2>&1
  $K delete pod benchcli --ignore-not-found --grace-period=1 >/dev/null 2>&1
}
trap limpa EXIT
limpa

manifesto() {   # $1 = nº de réplicas
  D=regbench-raft.ssle.svc.cluster.local:4321; PEERS=""
  for i in $(seq 0 $(($1 - 1))); do PEERS="$PEERS${PEERS:+,}regbench-$i.$D"; done
  cat <<YAML
apiVersion: v1
kind: Service
metadata: {name: regbench-raft, namespace: ssle}
spec:
  clusterIP: None
  publishNotReadyAddresses: true
  selector: {app: regbench}
  ports: [{name: raft, port: 4321}]
---
apiVersion: apps/v1
kind: StatefulSet
metadata: {name: regbench, namespace: ssle}
spec:
  replicas: $1
  serviceName: regbench-raft
  podManagementPolicy: Parallel
  selector: {matchLabels: {app: regbench}}
  template:
    metadata: {labels: {app: regbench}}
    spec:
      terminationGracePeriodSeconds: 1
      securityContext: {runAsNonRoot: true, runAsUser: 10001}
      containers:
        - name: registry
          image: ssle/registry:v2
          imagePullPolicy: Never
          env:
            - {name: POD_NAME, valueFrom: {fieldRef: {fieldPath: metadata.name}}}
            - {name: RAFT_SELF, value: "\$(POD_NAME).$D"}
            - {name: RAFT_PEERS, value: "$PEERS"}
          readinessProbe: {httpGet: {path: /ready, port: 5050}, periodSeconds: 2}
          resources:
            requests: {cpu: 50m, memory: 64Mi}
            limits: {cpu: 250m, memory: 128Mi}
YAML
}

cat > /tmp/bench_raft.py <<'PY'
import statistics as st, sys, threading, time, requests
urls = ["http://%s" % a for a in sys.argv[1:]]
s = requests.Session()
info = {u: s.get(u + "/raft", timeout=3).json() for u in urls}
lider = [u for u in urls if info[u]["state"] == "leader"][0]
seg = [u for u in urls if u != lider]
def corpo(i): return {"name": "bench", "url": "http://127.0.0.1:5050", "instance_id": "b%d" % (i % 20)}
def lat(f, n=100):
    v, err = [], 0
    for i in range(n):
        t = time.perf_counter(); r = f(i); v.append((time.perf_counter() - t) * 1000)
        err += r.status_code != 200
    v.sort(); return "p50 %6.1f ms  p95 %6.1f ms  erros %d" % (st.median(v), v[int(.95 * n) - 1], err)
def debito(f, thr=10, dur=8):
    ok = [0] * thr; fim = time.time() + dur
    def w(k):
        c = requests.Session(); i = k
        while time.time() < fim:
            try: ok[k] += f(c, i).status_code == 200
            except requests.RequestException: pass
            i += thr
    ts = [threading.Thread(target=w, args=(k,)) for k in range(thr)]
    [t.start() for t in ts]; [t.join() for t in ts]
    return "%6.1f pedidos/s" % (sum(ok) / dur)
s.post(lider + "/register", json=corpo(0), timeout=5)
print("escrita via lider     ", lat(lambda i: s.post(lider + "/register", json=corpo(i), timeout=5)))
if seg: print("escrita via seguidor  ", lat(lambda i: s.post(seg[0] + "/register", json=corpo(i), timeout=5)))
print("leitura (1 replica)   ", lat(lambda i: s.get(lider + "/services/bench", timeout=5)))
print("debito escritas (10 clientes)         ", debito(lambda c, i: c.post(urls[i % len(urls)] + "/register", json=corpo(i), timeout=5)))
print("debito leituras (10 clientes, todas)  ", debito(lambda c, i: c.get(urls[i % len(urls)] + "/services/bench", timeout=5)))
PY
cat > /tmp/bench_filtro.py <<'PY'
import random, sys, time
sys.path.insert(0, "/app")
import analytics as a
random.seed(1)
for n in (100, 1000, 10000, 50000):
    r = [{"device_id": "s%d" % (i % 50), "temperature": round(random.uniform(20, 30), 2)} for i in range(n)]
    k = max(3, 5000 // n)
    t = time.process_time()
    for _ in range(k): sum(x["temperature"] for x in r) / n
    m = (time.process_time() - t) / k * 1000
    t = time.process_time()
    for _ in range(k): a.robust_filter(r)
    f = (time.process_time() - t) / k * 1000
    print("%6d leituras: media simples %8.3f ms   filtro robusto %8.3f ms" % (n, m, f))
PY
cat > /tmp/bench_avg.py <<'PY'
import statistics as st, sys, time, requests
s = requests.Session()
for lim in (100, 250, 500, 1000):
    v = []; c = None
    for _ in range(40):
        t = time.perf_counter(); r = s.get("http://%s/average" % sys.argv[1], params={"limit": lim}, timeout=10)
        v.append((time.perf_counter() - t) * 1000); c = r.json().get("count")
    v.sort(); print("limit=%4d (count %s): p50 %6.1f ms  p95 %6.1f ms" % (lim, c, st.median(v), v[37]))
PY
[ -n "$SO_GERAR" ] && { manifesto 3; trap - EXIT; exit 0; }

$K run benchcli --image=ssle/analytics:v2 --image-pull-policy=Never --restart=Never --command -- sleep 3600 >/dev/null
$K wait --for=condition=Ready pod/benchcli --timeout=60s >/dev/null || { echo "ABORTADO: benchcli não arrancou"; exit 1; }

echo "=== A: Raft com N réplicas ($(date '+%F %T'))" | tee "$OUT/raft-replicas.txt"
for N in 1 3 5; do
  manifesto $N | $K apply -f - >/dev/null
  if ! $K rollout status statefulset/regbench --timeout=120s >/dev/null; then
    echo "N=$N: não ficou pronto" | tee -a "$OUT/raft-replicas.txt"; $K get pods -l app=regbench -o wide; continue
  fi
  sleep 8
  ADDR=$($K get pods -l app=regbench -o jsonpath='{range .items[*]}{.status.podIP}:5050 {end}')
  { echo "--- N=$N  quórum=$((N/2+1))  tolera f=$(((N-1)/2))"
    $K exec -i benchcli -- python - $ADDR < /tmp/bench_raft.py; } 2>&1 | tee -a "$OUT/raft-replicas.txt"
  $K delete statefulset regbench >/dev/null
  $K wait --for=delete pod -l app=regbench --timeout=60s >/dev/null 2>&1
done

echo "=== B1: custo do filtro, tempo de CPU ($(date '+%F %T'))" | tee "$OUT/analytics.txt"
$K exec -i deploy/analytics -- python - < /tmp/bench_filtro.py 2>&1 | tee -a "$OUT/analytics.txt"
echo "=== B2: latência do /average completo (registry + storage + filtro)" | tee -a "$OUT/analytics.txt"
AIP=$($K get pods -l app=analytics -o jsonpath='{.items[0].status.podIP}')
$K exec -i benchcli -- python - "$AIP:5003" < /tmp/bench_avg.py 2>&1 | tee -a "$OUT/analytics.txt"
echo "Evidências em $OUT"
