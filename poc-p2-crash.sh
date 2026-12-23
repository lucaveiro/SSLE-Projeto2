#!/bin/bash
# Projeto 2 — Mecanismo A: crash real do líder Raft (SIGKILL ao contentor)
# Corre na VM, na raiz do SSLE-Projeto2:   bash poc-p2-crash.sh
# Ao contrário do poc-p2-raft.sh (que remove o pod pela API), aqui o processo morre
# de repente e o Kubernetes tem de o descobrir. Mede leituras E escritas.
export LC_ALL=C
K="incus exec k3s-master -- k3s kubectl -n ssle"
OUT=./evidencia/p2-mecanismo-a
mkdir -p "$OUT"
R="$OUT/crash-leituras.txt"; W="$OUT/crash-escritas.txt"; E="$OUT/crash-resumo.txt"

estado() {
  for P in registry-0 registry-1 registry-2; do
    IP=$($K get pod "$P" -o jsonpath='{.status.podIP}')
    echo "$P: $(incus exec k3s-master -- curl -s -m 2 "http://$IP:5050/raft")"
  done
}

INI=$(estado)
VICTIM=$(echo "$INI" | grep '"state":"leader"' | grep '"has_quorum":true' | head -1 | cut -d: -f1)
[ -z "$VICTIM" ] && { echo "$INI"; echo "ABORTADO: não há líder com quórum."; exit 1; }
NODE=$($K get pod "$VICTIM" -o jsonpath='{.spec.nodeName}')
CID=$(incus exec "$NODE" -- k3s crictl ps -q --label "io.kubernetes.pod.name=$VICTIM" | head -1)
[ -z "$CID" ] && { echo "ABORTADO: não encontrei o contentor de $VICTIM em $NODE."; exit 1; }
{ echo "=== Antes ==="; echo "$INI"; echo "Líder a matar: $VICTIM ($NODE, contentor $CID)"; } | tee "$E"

incus exec k3s-master -- bash -c '
  for i in $(seq 1 200); do
    echo "$(date +%s.%N) $(curl -s -o /dev/null -m 1 -w "%{http_code}" http://localhost:30050/services/storage-service)"
    sleep 0.2
  done' > "$R" &
P1=$!
incus exec k3s-master -- bash -c '
  end=$(( $(date +%s) + 40 ))
  while [ $(date +%s) -lt $end ]; do
    echo "$(date +%s.%N) $(curl -s -o /dev/null -m 4 -w "%{http_code}" -X POST http://localhost:30050/register -H "Content-Type: application/json" -d "{\"name\":\"sonda-escrita\",\"url\":\"http://127.0.0.1:5050\",\"instance_id\":\"sonda-escrita\"}") $(date +%s.%N)"
    sleep 0.2
  done' > "$W" &
P2=$!

sleep 5
T=$(date +%s.%N)
incus exec "$NODE" -- k3s crictl stop --timeout 0 "$CID" >/dev/null
wait $P1 $P2

python3 - "$R" "$W" "$T" <<'PY' | tee -a "$E"
import sys
t = float(sys.argv[3])
r = [l.split() for l in open(sys.argv[1]) if len(l.split()) == 2]
w = [l.split() for l in open(sys.argv[2]) if len(l.split()) == 3]
def resumo(nome, rows):
    f = [x for x in rows if x[1] != "200"]
    print(f"{nome}: {len(rows)} pedidos, {len(f)} falhados {sorted(set(x[1] for x in f))}")
    if f:
        print(f"   primeira falha +{float(f[0][0])-t:.2f}s, última +{float(f[-1][0])-t:.2f}s após o crash")
print("=== Resultado (SIGKILL ao líder) ===")
resumo("leituras", r)
resumo("escritas", w)
ok = [float(x[2]) for x in w if x[1] == "200"]
gaps = [(b - a, a) for a, b in zip(ok, ok[1:])]
if gaps:
    g, a = max(gaps)
    print(f"   maior intervalo entre escritas confirmadas: {g:.2f}s (a partir de {a-t:+.2f}s)")
PY

incus exec k3s-master -- curl -s -o /dev/null -X DELETE http://localhost:30050/unregister \
  -H 'Content-Type: application/json' -d '{"name":"sonda-escrita","instance_id":"sonda-escrita"}'
sleep 10
{ echo "=== Depois ==="; estado; $K get pods -l app=registry; } | tee -a "$E"
echo "Evidência em $E"
