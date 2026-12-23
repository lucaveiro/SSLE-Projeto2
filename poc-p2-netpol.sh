#!/bin/bash
# Projeto 2 — Fechar a porta Raft (4321) a tudo o que não seja réplica do registry
# Corre na VM, na raiz do SSLE-Projeto2:   bash poc-p2-netpol.sh
export LC_ALL=C
K="incus exec k3s-master -- k3s kubectl -n ssle"
OUT=./evidencia/p2-mecanismo-a; mkdir -p "$OUT"
trap '$K delete pod netcli --ignore-not-found --grace-period=1 >/dev/null 2>&1' EXIT
$K delete pod netcli --ignore-not-found --grace-period=1 >/dev/null 2>&1
$K run netcli --image=ssle/analytics:v2 --image-pull-policy=Never --restart=Never --command -- sleep 600 >/dev/null
$K wait --for=condition=Ready pod/netcli --timeout=60s >/dev/null || { echo "ABORTADO: netcli não arrancou"; exit 1; }
testa() {
  echo "--- $1"
  for P in registry-0 registry-1 registry-2; do
    IP=$($K get pod $P -o jsonpath='{.status.podIP}')
    $K exec netcli -- python -c "
import socket
def t(p):
    try: socket.create_connection(('$IP', p), 3).close(); return 'ABERTA'
    except OSError as e: return 'fechada (%s)' % type(e).__name__
print('$P  4321:', t(4321), '  5050:', t(5050))"
  done
  echo "descoberta (NodePort): $(incus exec k3s-master -- curl -s -o /dev/null -m 5 -w '%{http_code}' http://localhost:30050/services/storage-service)"
  IP=$($K get pod registry-0 -o jsonpath='{.status.podIP}')
  echo "raft: $(incus exec k3s-master -- curl -s -m 3 http://$IP:5050/raft)"
}
{
  testa "antes: acesso a partir de um pod qualquer"
  $K apply -f - < ssle-guide2/k8s/15-registry-netpol.yaml
  sleep 20
  testa "depois da NetworkPolicy"
} 2>&1 | tee "$OUT/netpol.txt"
echo "Evidência em $OUT/netpol.txt"
echo "Para reverter: incus exec k3s-master -- k3s kubectl -n ssle delete networkpolicy registry-raft-only-peers"
