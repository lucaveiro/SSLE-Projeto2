"""Service Registry: registo, descoberta, health checking e load balancing (round-robin).

Projeto 2 — Mecanismo de tolerância: Distributed Consensus (Raft, via PySyncObj).
  - O estado (registry) é replicado em N réplicas (StatefulSet). Cada escrita
    (register / unregister / remoção por health check) é um comando Raft: só é
    aplicada depois de confirmada por uma maioria (quórum = N//2 + 1).
  - Qualquer réplica aceita escritas: o PySyncObj reencaminha o comando para o líder.
  - Leituras (/services) são servidas localmente por qualquer réplica.
  - Sem quórum (sem líder), as escritas devolvem 503 e a réplica sai de "ready".
  - O health checker só corre no líder (evita N verificações e remoções concorrentes).
Tolera f = (N-1)//2 falhas por crash: com N=3, tolera 1.
"""
import os
import threading
import time
from datetime import datetime, timezone

import requests
from flask import Flask, jsonify, request
from pysyncobj import SyncObj, SyncObjConf, replicated
from pysyncobj.syncobj import SyncObjException

app = Flask(__name__)

HEALTH_INTERVAL = 10       # segundos entre verificações
MAX_FAILURES = 3           # falhas seguidas até remover a instância
WRITE_TIMEOUT = 3          # segundos à espera do quórum numa escrita

# --- Configuração Raft -------------------------------------------------------
# RAFT_SELF  = "registry-0.registry-raft.ssle.svc.cluster.local:4321"
# RAFT_PEERS = "registry-0....:4321,registry-1....:4321,registry-2....:4321"
RAFT_SELF = os.environ["RAFT_SELF"]
RAFT_PEERS = [p for p in os.environ["RAFT_PEERS"].split(",") if p and p != RAFT_SELF]

conf = SyncObjConf(
    dynamicMembershipChange=False,
    # Os IPs dos pods mudam quando um pod é recriado: o nome DNS fica, o IP não.
    # Por omissão o PySyncObj guarda a resolução DNS durante 600s, o que impedia
    # a réplica recriada de voltar ao cluster durante 10 minutos.
    dnsCacheTime=5.0,
    dnsFailCacheTime=5.0,
)


# Fora da classe: o PySyncObj serializa os atributos do objeto ao compactar o log
# (a cada 5 min) e um Lock nao e serializavel -> parava o Raft em todas as replicas.
state_lock = threading.Lock()


state_lock = threading.Lock()  # fora da classe: um Lock nao e serializavel


class RaftRegistry(SyncObj):
    """Estado replicado. Os métodos @replicated correm em TODAS as réplicas, pela
    mesma ordem (log Raft); por isso têm de ser deterministas: o timestamp é
    calculado ANTES e passado como argumento."""

    def __init__(self):
        super().__init__(RAFT_SELF, RAFT_PEERS, conf)
        self.registry = {}            # { "<serviço>": { "<instance_id>": {...} } }

    @replicated
    def put(self, name, instance_id, url, location, ts):
        with state_lock:
            previous = self.registry.get(name, {}).get(instance_id)
            self.registry.setdefault(name, {})[instance_id] = {
                "instance_id": instance_id,
                "url": url,
                "location": location,
                # re-registos (heartbeat) mantêm a data original de registo
                "registered_at": previous["registered_at"] if previous else ts,
                "last_seen": ts,
            }
        if previous is None:
            print(f"[+] {instance_id} -> {url}", flush=True)
        return previous is None

    @replicated
    def delete(self, name, instance_id):
        with state_lock:
            if name not in self.registry:
                return False
            if instance_id:
                if self.registry[name].pop(instance_id, None) is None:
                    return False
            else:
                self.registry[name].clear()
            if not self.registry[name]:
                del self.registry[name]
        print(f"[-] {instance_id or name} unregistered", flush=True)
        return True

    def snapshot(self):
        with state_lock:
            return {n: dict(insts) for n, insts in self.registry.items()}


raft = RaftRegistry()
rr_counters = {}           # round-robin: estado local de cada réplica (não precisa de consenso)
rr_lock = threading.Lock()


def now():
    return datetime.now(timezone.utc).isoformat()


def has_quorum():
    # ligado a uma maioria E com líder conhecido
    return raft.hasQuorum and raft._getLeader() is not None


# --- API (igual à do Projeto 1, para os clientes não mudarem) ---------------

@app.post("/register")
def register():
    data = request.get_json(silent=True) or {}
    name, url = data.get("name"), data.get("url")
    if not name or not url:
        return jsonify({"error": "Missing name or url"}), 400
    instance_id = data.get("instance_id") or url
    try:
        raft.put(name, instance_id, url, data.get("location", {}), now(),
                 sync=True, timeout=WRITE_TIMEOUT)
    except SyncObjException as e:
        return jsonify({"error": f"no quorum ({e.errorCode})"}), 503
    return jsonify({"message": f"{instance_id} registered"}), 200


@app.delete("/unregister")
def unregister():
    data = request.get_json(silent=True) or {}
    name, instance_id = data.get("name"), data.get("instance_id")
    try:
        found = raft.delete(name, instance_id, sync=True, timeout=WRITE_TIMEOUT)
    except SyncObjException as e:
        return jsonify({"error": f"no quorum ({e.errorCode})"}), 503
    if not found:
        return jsonify({"error": "Not found"}), 404
    return jsonify({"message": "unregistered"}), 200


@app.get("/health")
def health():
    # liveness: o processo está vivo (não depende do quórum, senão o k8s
    # reiniciava em ciclo todas as réplicas durante uma partição)
    return jsonify({"status": "ok"}), 200


@app.get("/ready")
def ready():
    # readiness: só recebe tráfego do Service se fizer parte de uma maioria com líder
    if has_quorum():
        return jsonify({"status": "ready"}), 200
    return jsonify({"status": "no quorum"}), 503


@app.get("/raft")
def raft_status():
    s = raft.getStatus()
    leader = s.get("leader")
    return jsonify({
        "self": RAFT_SELF,
        "state": {0: "follower", 1: "candidate", 2: "leader"}.get(s.get("state"), s.get("state")),
        "leader": str(leader) if leader else None,
        "term": s.get("raft_term"),
        "commit_idx": s.get("commit_idx"),
        "last_applied": s.get("last_applied"),
        "partners_connected": sum(1 for k, v in s.items()
                                  if k.startswith("partner_node_status_server_") and v == 2),
        "partners_total": s.get("partner_nodes_count"),
        "has_quorum": has_quorum(),
    })


@app.get("/services")
def services():
    return jsonify(raft.snapshot())


@app.get("/services/<name>")
def get_service(name):
    """Discovery + load balancing: devolve UMA instância, em round-robin."""
    instances = list(raft.snapshot().get(name, {}).values())
    if not instances:
        return jsonify({"error": "Not found"}), 404
    with rr_lock:
        idx = rr_counters.get(name, 0) % len(instances)
        rr_counters[name] = idx + 1
    return jsonify(instances[idx])


# --- Health checker: só no líder ---------------------------------------------

def health_checker():
    failures = {}   # contador local do líder (não replicado: é estado transitório)
    last_state = None
    while True:
        time.sleep(HEALTH_INTERVAL)
        is_leader = raft._isLeader()
        if is_leader != last_state:
            print(f"[RAFT] {RAFT_SELF} -> {'LEADER' if is_leader else 'follower'} "
                  f"(term {raft.getStatus().get('raft_term')})", flush=True)
            last_state = is_leader
            failures.clear()
        if not is_leader:
            continue
        snapshot = [(n, iid, inst["url"])
                    for n, insts in raft.snapshot().items() for iid, inst in insts.items()]
        for name, iid, url in snapshot:
            try:
                ok = requests.get(f"{url}/health", timeout=2).status_code == 200
            except requests.RequestException:
                ok = False
            if ok:
                failures.pop(iid, None)
                continue
            failures[iid] = failures.get(iid, 0) + 1
            print(f"[!] {iid} falhou health check ({failures[iid]}/{MAX_FAILURES})", flush=True)
            if failures[iid] >= MAX_FAILURES:
                try:
                    raft.delete(name, iid, sync=True, timeout=WRITE_TIMEOUT)
                    print(f"[x] {iid} removido (morto)", flush=True)
                    failures.pop(iid, None)
                except SyncObjException:
                    pass   # perdeu o quórum entretanto: tenta no próximo ciclo


if __name__ == "__main__":
    threading.Thread(target=health_checker, daemon=True).start()
    app.run(host=os.getenv("BIND_HOST", "127.0.0.1"), port=int(os.getenv("PORT", 5050)),
            threaded=True)
