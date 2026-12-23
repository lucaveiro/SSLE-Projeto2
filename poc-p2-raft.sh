#!/bin/bash
# Projeto 2 — Validação do Mecanismo A (Distributed Consensus no Service Registry)
# Corre na VM (lucas@ssle):   bash poc-p2-raft.sh <etiqueta>
#   etiqueta: "baseline" (ANTES do deploy, registry antigo, 1 réplica)
#             "raft"     (DEPOIS do deploy, StatefulSet de 3 réplicas)
#
# Mede a disponibilidade da descoberta (GET /services/storage-service via NodePort)
# a cada 0.2s durante 40s, e ao fim de 5s remove à força (delete --force) o pod
# do registry: o único (baseline) ou o LÍDER Raft (raft).

LABEL="${1:?uso: bash poc-p2-raft.sh baseline|raft}"
export LC_ALL=C
K="incus exec k3s-master -- k3s kubectl -n ssle"
OUT=./evidencia/p2-mecanismo-a
mkdir -p "$OUT"
LOG="$OUT/${LABEL}-disponibilidade.txt"

echo "=== Estado inicial ($LABEL) ===" | tee "$OUT/${LABEL}-estado.txt"
$K get pods -l app=registry -o wide | tee -a "$OUT/${LABEL}-estado.txt"

# Escolher o pod a matar: o líder Raft, se houver /raft; senão o único pod
VICTIM=""
for P in $($K get pods -l app=registry -o jsonpath='{.items[*].metadata.name}'); do
  IP=$($K get pod "$P" -o jsonpath='{.status.podIP}')
  ST=$(incus exec k3s-master -- curl -s -m 2 "http://$IP:5050/raft")
  echo "$ST" | grep -q '"self"' && echo "$P: $ST" | tee -a "$OUT/${LABEL}-estado.txt"
  if echo "$ST" | grep -q '"state":"leader"' && echo "$ST" | grep -q '"has_quorum":true'; then
    VICTIM="$P"
  fi
done
# Num teste com Raft, sem líder com quórum não há nada válido para medir
if [ "$LABEL" != "baseline" ] && [ -z "$VICTIM" ]; then
  echo "ABORTADO: não há líder com quórum. O teste não foi feito e nenhum pod foi morto."
  exit 1
fi
[ -z "$VICTIM" ] && VICTIM=$($K get pods -l app=registry -o jsonpath='{.items[0].metadata.name}')
echo "Pod a matar: $VICTIM" | tee -a "$OUT/${LABEL}-estado.txt"

# Sonda: 200 pedidos de descoberta, um a cada 0.2s (40s), a partir do k3s-master
incus exec k3s-master -- bash -c '
  for i in $(seq 1 200); do
    echo "$(date +%s.%N) $(curl -s -o /dev/null -m 1 -w "%{http_code}" http://localhost:30050/services/storage-service)"
    sleep 0.2
  done' > "$LOG" &
PROBE=$!

sleep 5
T_KILL=$(date +%s.%N)
echo "Crash de $VICTIM em $T_KILL" | tee -a "$OUT/${LABEL}-estado.txt"
$K delete pod "$VICTIM" --grace-period=0 --force >/dev/null 2>&1
wait $PROBE

# Análise
python3 - "$LOG" "$T_KILL" <<'EOF' | tee "$OUT/${LABEL}-resumo.txt"
import sys
rows = [l.split() for l in open(sys.argv[1]) if len(l.split()) == 2]
t_kill = float(sys.argv[2])
fails = [(float(t), c) for t, c in rows if c != "200"]
print(f"pedidos: {len(rows)}   falhados: {len(fails)}   ({100*len(fails)/max(len(rows),1):.1f}%)")
if fails:
    codes = {}
    for _, c in fails: codes[c] = codes.get(c, 0) + 1
    print(f"códigos de falha: {codes}")
    print(f"primeira falha: +{fails[0][0]-t_kill:.2f}s após o crash")
    print(f"última falha:   +{fails[-1][0]-t_kill:.2f}s após o crash")
    print(f"janela de indisponibilidade: {fails[-1][0]-fails[0][0]:.2f}s")
else:
    print("nenhuma falha: descoberta sempre disponível durante o crash")
EOF

sleep 10
echo "=== Estado final ($LABEL) ===" | tee -a "$OUT/${LABEL}-estado.txt"
$K get pods -l app=registry -o wide | tee -a "$OUT/${LABEL}-estado.txt"
for P in $($K get pods -l app=registry -o jsonpath='{.items[*].metadata.name}'); do
  IP=$($K get pod "$P" -o jsonpath='{.status.podIP}')
  ST=$(incus exec k3s-master -- curl -s -m 2 "http://$IP:5050/raft")
  echo "$ST" | grep -q '"self"' && echo "$P: $ST" | tee -a "$OUT/${LABEL}-estado.txt"
done
incus exec k3s-master -- curl -s http://localhost:30050/services | python3 -c \
  "import sys,json; d=json.load(sys.stdin); print({k: len(v) for k, v in d.items()})" 2>&1 | tail -1 \
  | tee -a "$OUT/${LABEL}-estado.txt"
echo "Evidências em $OUT"
