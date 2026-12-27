# SSLE — Projeto 2: Mecanismos de Tolerância a Ataques

Segurança em Sistemas de Larga Escala, Universidade de Aveiro, 2026/27. Autor: Lucas Rebelo.

Continuação do Projeto 1 (deteção e monitorização). A mesma arquitetura de microsserviços passa a **tolerar** duas falhas:

| | Mecanismo | Componente | Falha tolerada |
|---|---|---|---|
| **A** | *Distributed consensus* (Raft, PySyncObj) | Service Registry, 3 réplicas | Crash de uma réplica |
| **B** | *Anomaly detection and correction* (mediana + MAD, quarentena) | Analytics | Leituras forjadas por uma minoria de sensores |

O relatório está em [`relatorio/`](relatorio/).

## Estrutura

```
ssle-guide2/app/        código dos serviços (registry.py e analytics.py são os alterados)
ssle-guide2/k8s/        manifestos k3s (10-registry.yaml: StatefulSet; 15-registry-netpol.yaml: porta Raft)
ssle-guide2/scripts/    build das imagens e deploy
poc-p2-*.sh             testes
sim-plausiveis.py       simulação de leituras forjadas com valores plausíveis
evidencia/              resultados dos testes
relatorio/              relatório e figuras
```

## Instalar

Requer o ambiente dos guiões: contentores Incus `docker`, `k3s-master` e `k3s-node1`.

```bash
cd ssle-guide2
./scripts/build-and-import.sh
./scripts/deploy-k8s.sh
incus exec k3s-master -- k3s kubectl -n ssle get pods
```

Se vier do Projeto 1, apagar primeiro o registry antigo: `kubectl -n ssle delete deploy registry`.

## Testes (correr na raiz do repositório)

| Script | O que mostra | Evidência |
|---|---|---|
| `poc-p2-raft.sh baseline\|raft` | Remoção forçada do pod, antes e depois do Raft | `evidencia/p2-mecanismo-a/` |
| `poc-p2-crash.sh` | Crash do líder (SIGKILL): leituras e escritas | `evidencia/p2-mecanismo-a/` |
| `poc-p2-quorum.sh` | Limite do Mecanismo A: 1 de 3 réplicas | `evidencia/p2-mecanismo-a/` |
| `poc-p2-netpol.sh` | Acesso à porta Raft, antes e depois da NetworkPolicy | `evidencia/p2-mecanismo-a/` |
| `MASTER=<ip> poc-p2-botnet.sh` | Botnet de 0% a 51% das leituras | `evidencia/p2-mecanismo-b/` |
| `poc-p2-hijack.sh` | Integração: registo falso detetado e removido pelo Projeto 1 | `evidencia/p2-integracao-p1/` |
| `poc-p2-escala.sh` | Escalabilidade dos dois mecanismos | `evidencia/p2-escala/` |

Os testes de integração precisam também do Wazuh e do contentor `attacker` do Projeto 1.
Os scripts param pods do registry de propósito: usar só em laboratório.

## Video Demo

https://github.com/lucaveiro/SSLE-Projeto2/releases/tag/Demo-Video