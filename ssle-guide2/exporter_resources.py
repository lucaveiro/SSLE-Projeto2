"""
Exporter de recursos (secção 5 do guião): lê CPU e memória de cada pod via
'kubectl top pods' e expõe essas métricas em /metrics para o Prometheus.
Corre na VM, na porta 8001 (o exporter de liveness já usa a 8000).
"""
import re
import subprocess
import time

from prometheus_client import start_http_server, Gauge

NAMESPACE = "ssle"
PORT = 8001
INTERVAL = 5

# labels: service (ingestion, storage, ...) e pod (nome completo da réplica)
cpu = Gauge("pod_cpu_cores", "Uso de CPU do pod em cores", ["service", "pod"])
mem = Gauge("pod_memory_bytes", "Uso de memória do pod em bytes", ["service", "pod"])

# Comando que corre o kubectl top dentro do k3s-master, a partir da VM
TOP_CMD = ["incus", "exec", "k3s-master", "--",
           "k3s", "kubectl", "top", "pods", "-n", NAMESPACE, "--no-headers"]


def service_from_pod(pod_name):
    """ingestion-d86b5cbc6-5f5lv -> ingestion (tira os 2 sufixos do ReplicaSet)."""
    return re.sub(r"-[a-z0-9]+-[a-z0-9]+$", "", pod_name)


def parse_cpu(value):
    """'3m' -> 0.003 cores ; '1' -> 1.0 core."""
    if value.endswith("m"):
        return int(value[:-1]) / 1000.0
    return float(value)


def parse_mem(value):
    """'49Mi' -> bytes. Suporta Ki, Mi, Gi e valores sem sufixo."""
    units = {"Ki": 1024, "Mi": 1024**2, "Gi": 1024**3}
    for suf, mult in units.items():
        if value.endswith(suf):
            return int(value[:-2]) * mult
    return float(value)


def collect():
    try:
        out = subprocess.run(TOP_CMD, capture_output=True, text=True, timeout=10)
    except subprocess.TimeoutExpired:
        print("kubectl top: timeout", flush=True)
        return
    if out.returncode != 0:
        print("kubectl top falhou:", out.stderr.strip(), flush=True)
        return

    # Limpa métricas antigas (pods que desapareceram não ficam presos)
    cpu.clear()
    mem.clear()

    for line in out.stdout.strip().splitlines():
        parts = line.split()
        if len(parts) < 3:
            continue
        pod, c, m = parts[0], parts[1], parts[2]
        svc = service_from_pod(pod)
        cpu.labels(service=svc, pod=pod).set(parse_cpu(c))
        mem.labels(service=svc, pod=pod).set(parse_mem(m))


if __name__ == "__main__":
    start_http_server(PORT)
    print(f"Exporter de recursos em http://0.0.0.0:{PORT}/metrics", flush=True)
    while True:
        collect()
        time.sleep(INTERVAL)
