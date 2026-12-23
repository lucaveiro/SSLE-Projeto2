#!/bin/bash
# Projeto 2 — Validação do Mecanismo B (Anomaly Detection and Correction)
# Mesmo caminho de ataque da PoC 3 do Projeto 1:
#   Fase A: o IP do pod storage é obtido via GET /services/storage-service (registry)
#   Fase B: escrita direta em POST /store a partir do k3s-master
#
# Corre na VM (lucas@ssle):   MASTER=<IP_k3s-master> bash poc-p2-botnet.sh
# Para cada cenário escreve 100 leituras: (100-PCT) legítimas (~24.6 °C) + PCT botnet (999 °C)

MASTER="${MASTER:?define MASTER=<IP do k3s-master>}"
# Locale C: com locale pt_PT o printf do awk pode gerar "24,83" (vírgula) -> JSON inválido -> 400
export LC_ALL=C
K="incus exec k3s-master -- k3s kubectl -n ssle"
OUT=./evidencia/p2-mecanismo-b
mkdir -p "$OUT"

# Fase A — disclosure do IP do pod (igual ao Projeto 1)
STORAGE_URL=$(incus exec attacker -- curl -s "http://$MASTER:30050/services/storage-service" \
  | python3 -c "import sys,json; print(json.load(sys.stdin)['url'])")
echo "storage pod url: $STORAGE_URL"

# Parar o sensor durante o teste, para as últimas 100 leituras serem só as do cenário
SENSOR_REPLICAS=$($K get deploy sensor -o jsonpath='{.spec.replicas}')
$K scale deploy/sensor --replicas=0
sleep 5

# Gera os pedidos todos e executa-os numa só sessão dentro do k3s-master (muito mais rápido
# do que um "incus exec" por pedido)
post_batch() {   # $1 = nº legítimos, $2 = nº botnet
  {
    for i in $(seq 1 "$1"); do
      T=$(awk -v s="$RANDOM" 'BEGIN{srand(s); printf "%.2f", 24.6 + (rand() - 0.5) * 2}')
      echo "curl -s -o /dev/null -w '%{http_code}\\n' -X POST '$STORAGE_URL/store' -H 'Content-Type: application/json' -d '{\"device_id\":\"sensor-legit-$((i % 10))\",\"temperature\":$T}'"
    done
    for i in $(seq 1 "$2"); do
      echo "curl -s -o /dev/null -w '%{http_code}\\n' -X POST '$STORAGE_URL/store' -H 'Content-Type: application/json' -d '{\"device_id\":\"bot-$((i % 10))\",\"temperature\":999.0}'"
    done
  } | incus exec k3s-master -- bash | sort | uniq -c | sed 's/^/   POST \/store -> /'
}

for PCT in 0 10 30 49 51; do
  echo "=== Cenário: ${PCT}% botnet ==="
  post_batch $((100 - PCT)) "$PCT" | tee "$OUT/store-status-${PCT}pct.txt"
  incus exec attacker -- curl -sS "http://$MASTER:30003/average?limit=100" | tee "$OUT/average-${PCT}pct.json"
  echo
done

# Repor o sensor
$K scale deploy/sensor --replicas="$SENSOR_REPLICAS"

# Linhas de quarentena registadas pelo analytics (todas as réplicas)
$K logs -l app=analytics --since=15m --tail=-1 --prefix | grep QUARANTINE | tee "$OUT/quarantine-log.txt"
echo "Evidências em $OUT"