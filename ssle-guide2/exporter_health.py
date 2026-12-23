import time
import requests
from prometheus_client import start_http_server, Gauge

health_metric = Gauge('service_health', 'Health status of the service', ['service'])

# NodePorts expostos no IP do k3s-master (eth0).
# O storage ficou ClusterIP de propósito, por isso não entra aqui.
K3S = '10.255.255.42'
SERVICES = {
    'ingestion': f'{K3S}:30001',
    'analytics': f'{K3S}:30003',
    'registry':  f'{K3S}:30050',
}

def check_service_health():
    for name, addr in SERVICES.items():
        try:
            r = requests.get(f'http://{addr}/health', timeout=2)
            alive = 1 if r.ok else 0
        except requests.RequestException:
            alive = 0
        health_metric.labels(service=name).set(alive)

if __name__ == '__main__':
    start_http_server(8000)
    print("Exporter em http://0.0.0.0:8000/metrics")
    while True:
        check_service_health()
        time.sleep(5)
