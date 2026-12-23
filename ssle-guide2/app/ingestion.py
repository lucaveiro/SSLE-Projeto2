"""Ingestion Service: recebe dados, valida/normaliza e encaminha para o Storage.

Inclui rate-limiting por origem (device_id) como defesa contra flooding — secção 7 do guião.
"""
import os
import time
from collections import defaultdict, deque

import requests
from flask import Flask, jsonify, request

from common import BIND_HOST, service_url, discover, make_instance_id, register_service

SERVICE_NAME = "ingestion-service"
PORT = int(os.getenv("PORT", 5001))

INSTANCE_ID = make_instance_id(SERVICE_NAME, PORT)

app = Flask(__name__)

# ---- Rate limiting (sliding window por origem) ----
# Permite no máximo RATE_MAX pedidos por RATE_WINDOW segundos, por device_id.
# O sensor legítimo faz 1 pedido / 5s, por isso nunca se aproxima do limite.
RATE_MAX = int(os.getenv("RATE_MAX", 5))          # pedidos permitidos
RATE_WINDOW = float(os.getenv("RATE_WINDOW", 10))  # janela, em segundos
RATE_ENABLED = os.getenv("RATE_ENABLED", "1") == "1"  # liga/desliga para o antes/depois

_hits = defaultdict(deque)   # origem -> timestamps dos últimos pedidos
_blocked = defaultdict(int)  # origem -> nº de pedidos recusados (para métricas)


def rate_limited(origin):
    """True se esta origem já excedeu o limite na janela atual."""
    now = time.monotonic()
    dq = _hits[origin]
    # descarta os timestamps fora da janela
    while dq and dq[0] <= now - RATE_WINDOW:
        dq.popleft()
    if len(dq) >= RATE_MAX:
        _blocked[origin] += 1
        return True
    dq.append(now)
    return False


@app.get("/metrics")
def metrics():
    """Métricas em formato Prometheus: pedidos recusados por origem."""
    lines = ["# HELP ingestion_blocked_total Pedidos recusados por rate-limiting",
             "# TYPE ingestion_blocked_total counter"]
    for origin, n in _blocked.items():
        safe = origin.replace('\\', '').replace('"', '')
        lines.append(f'ingestion_blocked_total{{origin="{safe}"}} {n}')
    return "\n".join(lines) + "\n", 200, {"Content-Type": "text/plain"}


@app.get("/health")
def health():
    return jsonify({"status": "ok"}), 200


@app.post("/ingest")
def ingest():
    data = request.get_json(silent=True)
    # 1) Validação
    if not isinstance(data, dict) or "device_id" not in data or "temperature" not in data:
        return jsonify({"error": "device_id and temperature required"}), 400
    try:
        temp = float(data["temperature"])
    except (TypeError, ValueError):
        return jsonify({"error": "temperature must be numeric"}), 400
    if not -50.0 <= temp <= 150.0:
        return jsonify({"error": "temperature out of range"}), 422

    # 2) Normalização
    record = {"device_id": str(data["device_id"])[:64], "temperature": round(temp, 2)}

    # 2b) Rate limiting por origem (defesa contra flooding)
    origin = record["device_id"]
    if RATE_ENABLED and rate_limited(origin):
        return jsonify({"error": "rate limit exceeded", "origin": origin}), 429

    print(f"[{INSTANCE_ID}] Received:", record, flush=True)

    # 3) Routing: descobrir o storage via registry (nada hardcoded)
    storage_url = discover("storage-service")
    if not storage_url:
        return jsonify({"error": "storage-service unavailable"}), 503
    try:
        res = requests.post(f"{storage_url}/store", json=record, timeout=3)
        return jsonify({"stored": res.ok, "handled_by": INSTANCE_ID}), res.status_code
    except requests.RequestException as e:
        return jsonify({"error": str(e)}), 502


if __name__ == "__main__":
    register_service(SERVICE_NAME, service_url(PORT), INSTANCE_ID)
    app.run(host=BIND_HOST, port=PORT)
