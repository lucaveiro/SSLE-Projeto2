#!/bin/bash
# Projeto 2 — Limite do Mecanismo A: perda de quórum (1 réplica viva em 3)
# Corre na VM, na raiz do SSLE-Projeto2:   bash poc-p2-quorum.sh
export LC_ALL=C
K="incus exec k3s-master -- k3s kubectl -n ssle"
OUT=./evidencia/p2-mecanismo-a
mkdir -p "$OUT"
LOG="$OUT/quorum-resumo.txt"

code() { incus exec k3s-master -- curl -s -o /dev/null -m 6 -w '%{http_code}' "$@"; }
probe() {   # estado visto pela registry-0 (direto ao pod) e pelos clientes (NodePort)
  IP=$($K get pod registry-0 -o jsonpath='{.status.podIP}')
  echo "--- $1  ($(date +%H:%M:%S))"
  echo "raft:                      $(incus exec k3s-master -- curl -s -m 3 "http://$IP:5050/raft")"
  echo "clientes: descoberta       $(code http://localhost:30050/services/storage-service)"
  echo "registry-0: /ready         $(code "http://$IP:5050/ready")"
  echo "registry-0: leitura local  $(code "http://$IP:5050/services/storage-service")"
  echo "registry-0: escrita        $(code -X POST "http://$IP:5050/register" -H 'Content-Type: application/json' \
        -d '{"name":"teste-quorum","url":"http://127.0.0.1:1","instance_id":"teste-quorum"}')"
}

$K get pod registry-0 >/dev/null || exit 1
IP=$($K get pod registry-0 -o jsonpath='{.status.podIP}')
if [ "$(code "http://$IP:5050/ready")" != "200" ]; then
  echo "ABORTADO: o cluster não tem quórum à partida."; exit 1
fi
# Aconteça o que acontecer, voltar às 3 réplicas
trap '$K scale statefulset registry --replicas=3 >/dev/null' EXIT

{
  probe "1. antes: 3 de 3 réplicas"
  $K scale statefulset registry --replicas=1
  # Esperar que os contentores terminem mesmo (até 30s: o Python é PID 1 e ignora o SIGTERM).
  # Com "delete --force" o pod sai da API, mas o processo continua vivo e ligado ao Raft.
  $K wait --for=delete pod/registry-1 pod/registry-2 --timeout=90s
  sleep 6
  $K get pods -l app=registry
  probe "2. sem quórum: 1 de 3 réplicas"
  $K scale statefulset registry --replicas=3
  T0=$(date +%s)
  for i in $(seq 1 60); do
    [ "$(code http://localhost:30050/services/storage-service)" = "200" ] && break
    sleep 1
  done
  echo "descoberta recuperada $(( $(date +%s) - T0 ))s depois de repor as 3 réplicas"
  $K rollout status statefulset/registry --timeout=120s
  sleep 15
  probe "3. depois: 3 de 3 réplicas"
  incus exec k3s-master -- curl -s -o /dev/null -X DELETE http://localhost:30050/unregister \
    -H 'Content-Type: application/json' -d '{"name":"teste-quorum","instance_id":"teste-quorum"}'
  $K get pods -l app=registry -o wide
} 2>&1 | tee "$LOG"
echo "Evidência em $LOG"
