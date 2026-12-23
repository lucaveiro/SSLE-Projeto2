---
title: "SSLE — Projeto 2"
subtitle: "Mecanismos de Tolerância a Ataques numa Arquitetura Orientada a Serviços"
author: "Lucas Rebelo"
date: "Dezembro de 2026"
lang: pt-PT
toc: true
numbersections: true
geometry: margin=2.4cm
fontsize: 11pt
papersize: a4
mainfont: "DejaVu Serif"
monofont: "DejaVu Sans Mono"
monofontoptions: "Scale=0.8"
colorlinks: true
header-includes:
  - \usepackage{float}
  - \usepackage{needspace}
  - \floatplacement{figure}{H}
---

\newpage

# Introduction

O Projeto 1 tratou da deteção, monitorização e prevenção de ameaças sobre uma arquitetura de microsserviços. Ficaram dois problemas por resolver: o Service Registry era um ponto único de falha com o estado em memória, e um conjunto de sensores forjados conseguia falsificar a média calculada pelo Analytics. Detetar estes problemas não evitava as suas consequências.

Este projeto acrescenta **tolerância**: o serviço deve continuar correto enquanto a falha ou o ataque decorre. Foram escolhidos dois mecanismos do programa da unidade curricular:

| | Mecanismo | Componente | Falha tolerada |
|---|---|---|---|
| **A** | *Distributed consensus* (Raft) | Service Registry | Crash de uma réplica do registry |
| **B** | *Anomaly detection and correction* | Analytics | Leituras forjadas por uma minoria de sensores |

Os principais resultados, detalhados na secção 5, são os seguintes:

- Com o pod do registry removido à força, os pedidos de descoberta falhados passaram de 19.5% (39 em 200) para 0 em 200.
- Com 49% de leituras forjadas a 999 °C, a média corrigida ficou em 24.56 °C, quando a média simples dava 502.03 °C.
- Ambos os mecanismos têm um limite claro, a perda da maioria, que foi provocado e medido.
- As deteções do Projeto 1 continuam a funcionar sobre a nova arquitetura.

A secção 2 descreve a arquitetura, a secção 3 a análise de risco, a secção 4 os dois mecanismos, a secção 5 a avaliação e a secção 6 as conclusões.

# Service Architecture Used

## Função e componentes

O sistema recolhe temperaturas de sensores, guarda-as e disponibiliza estatísticas. É composto por cinco microsserviços Flask que se descobrem através de um Service Registry próprio, sem endereços fixos.

![Arquitetura do Projeto 2. A azul, o que mudou face ao Projeto 1. As linhas tracejadas representam a descoberta de serviços.](images/arquitetura.png){width=100%}

| Serviço | Função | Projeto 1 | Projeto 2 |
|---|---|---|---|
| Registry | Registo, descoberta, *health check* | `Deployment`, 1 réplica | `StatefulSet`, 3 réplicas com Raft |
| Ingestion | Valida e encaminha leituras | 2 réplicas | Sem alterações |
| Storage | Guarda leituras (SQLite) | 1 réplica | Sem alterações |
| Analytics | Média, mínimo, máximo, anomalias | Média simples | Filtro robusto e quarentena |
| Sensor | Gera leituras a cada 5 s | 1 réplica | Sem alterações |

A API do registry manteve-se igual, pelo que os outros serviços não precisaram de alterações de código. O sistema corre num cluster k3s com dois nós (`k3s-master` e `k3s-node1`), dentro de contentores Incus.

## Identificação dos elementos

Mantém-se o esquema hierárquico do Projeto 1:

```
país.região.datacenter.rack.nó.serviço.instância
pt.centro.dc-incus.k3s.k3s-node1.analytics-service.analytics-74d68df455-bx299
```

O nome indica a localização física e lógica da instância e permite delegar responsabilidades por nível. Os novos eventos usam-no: cada linha `[QUARANTINE]` do Analytics identifica o dispositivo e a instância que tomou a decisão. É também pelo nome que a regra 100102 do Projeto 1 reconhece um registo vindo de um nó desconhecido, o que permite localizar depressa a origem de um incidente. Este nome é, porém, declarado pelo próprio elemento: sem autenticação, ajuda a investigar mas não serve de prova.

No registry, a identidade passou a ser também um requisito do consenso. Cada réplica tem de conhecer as outras por um nome que não mude quando o pod é recriado com outro IP. O `StatefulSet` dá esses nomes (`registry-0`, `registry-1`, `registry-2`) através de DNS.

# Risk Management and Mitigation

## Attack surfaces

| Superfície | Exposição | Risco | Tratamento neste projeto |
|---|---|---|---|
| Disponibilidade do registry | Uma só réplica servia toda a descoberta | **Alto** | Mecanismo A |
| `POST /store` no Storage | Sem validação nem identidade do dispositivo | **Alto** | Mecanismo B |
| `POST /register` no registry | Sem autenticação, NodePort 30050 | **Alto** | Deteção e remoção do Projeto 1 |
| Porta 4321 (Raft) entre réplicas | **Nova**, introduzida por este projeto | **Alto** | `NetworkPolicy`; ver abaixo |
| Storage | Réplica única | Médio | Fora do âmbito |

Acrescentar tolerância também acrescentou superfície de ataque. As réplicas do registry comunicam pela porta 4321, sem autenticação nem cifra. A biblioteca usada (PySyncObj) troca mensagens serializadas com `pickle`, um formato que permite executar código ao ser lido. Um atacante que chegue a essa porta a partir de outro pod poderia comprometer o registry. Foi por isso aplicada uma `NetworkPolicy` (`k8s/15-registry-netpol.yaml`) que só aceita tráfego nessa porta vindo das próprias réplicas. O acesso foi testado a partir de um pod sem relação com o registry:

| Porta | Antes | Depois |
|---|---|---|
| 4321 (Raft) | aberta nas 3 réplicas | recusada nas 3 réplicas |
| 5050 (API) | aberta | aberta |

O cluster manteve o quórum e a descoberta continuou a responder. A política reduz a exposição, mas não cifra o tráfego nem protege o registry de uma réplica ou de um nó já comprometidos.

## Attack and Defense Trees

As árvores seguem a notação de Kordy et al. [4]: elipses vermelhas para ataques, retângulos verdes para defesas e linhas pontilhadas para contramedidas. As defesas a tracejado estão identificadas mas **não foram implementadas**.

![ADTree do Mecanismo A: impedir a descoberta de serviços. Os filhos da raiz são alternativos (OR).](images/adtree-a-registry.png){width=100%}

Na primeira árvore, o caminho mais simples, parar a única réplica, deixou de ser suficiente. O atacante passa a precisar de parar duas réplicas, provocar uma falha comum às três ou atacar a integridade do registo em vez da disponibilidade.

![ADTree do Mecanismo B: falsificar a média. A raiz é conjuntiva (AND).](images/adtree-b-analytics.png){width=82%}

Na segunda árvore, os valores extremos vindos de uma minoria ficam cobertos. Restam dois caminhos: controlar a maioria das leituras ou usar valores plausíveis. O primeiro é medido na secção 5 e o segundo é discutido na secção 6.

# Approach to the Two Faults

## Falha A — Crash do Service Registry

**Qual é a ameaça?** A paragem do registry, por avaria ou por ataque. No Projeto 1 corria uma réplica com o estado em memória: se parasse, a descoberta parava e o estado perdia-se.

**Porque é relevante?** Todos os serviços se encontram através do registry. Aumentar as réplicas da Ingestion não ajuda se nenhuma conseguir localizar o Storage.

**Como pode ser explorada?** Basta parar um pod. No teste de referência, a sua remoção forçada deixou a descoberta indisponível durante 8.71 s.

**Em que consiste o mecanismo?** O registry passou a três réplicas coordenadas pelo algoritmo Raft [1], através da biblioteca PySyncObj.

- **Escritas** (`/register`, `/unregister` e remoções por *health check*): são comandos no log replicado. Só se aplicam depois de confirmados por uma maioria (2 de 3). Uma réplica que não seja a líder reencaminha o comando.
- **Leituras** (`/services`): qualquer réplica responde com o seu estado local, o que permite escalar as leituras.
- **Prontidão** (`/ready`): uma réplica sem quórum responde `503` e o Kubernetes deixa de lhe enviar clientes.
- **Vitalidade** (`/health`): só indica se o processo responde. Se dependesse do quórum, o Kubernetes reiniciaria todas as réplicas durante uma partição.

```python
@replicated
def put(self, name, instance_id, url, location, ts):
    # Corre em todas as réplicas, pela mesma ordem. O timestamp vem como
    # argumento: se fosse calculado aqui, seria diferente em cada réplica.
```

**Porque funciona?** Com $n$ réplicas, o Raft tolera $f = \lfloor (n-1)/2 \rfloor$ falhas por crash. Duas maiorias têm sempre pelo menos uma réplica em comum, por isso um novo líder conhece todas as escritas confirmadas. Com $n=3$, tolera-se uma falha.

## Falha B — Leituras forjadas

**Qual é a ameaça?** Um conjunto de dispositivos falsos (*botnet*) escreve leituras inventadas para alterar a média. É a Ameaça 3 do Projeto 1.

**Porque é relevante?** A média é o produto do sistema. Se for falsificável, as decisões tomadas com base nela também o são.

**Como pode ser explorada?** O atacante lê no registry o endereço interno do Storage e escreve diretamente em `POST /store`, contornando a validação da Ingestion. Com a média simples, um único valor extremo basta para alterar o resultado.

**Em que consiste o mecanismo?** O Analytics analisa cada janela de leituras em três passos:

1. **Deteção.** Calcula a mediana e o desvio absoluto mediano (MAD). Uma leitura $x$ é suspeita se
$$ \frac{0.6745 \cdot |x - \text{mediana}|}{\text{MAD}} > 3.5 $$
o limiar proposto por Iglewicz e Hoaglin [2].
2. **Correção.** A média oficial usa só as leituras aceites. O valor sem correção continua disponível em `average_raw`.
3. **Quarentena.** Um dispositivo com pelo menos três leituras, das quais metade ou mais suspeitas, é excluído dessa janela e registado no log.

As leituras não são apagadas do Storage, para preservar a possibilidade de auditoria.

**Porque funciona?** A média muda com um só valor extremo. A mediana e o MAD só podem ser arrastados sem limite quando o atacante controla pelo menos metade das leituras. O filtro não guarda estado entre pedidos, por isso pode ser replicado sem coordenação.

# Evaluation

Os testes correram no cluster do laboratório. Salvo indicação em contrário, cada cenário tem uma execução válida, pelo que os valores são indicativos e não médias estatísticas. Os scripts e os resultados estão no repositório (Anexo A).

## Mecanismo A: eficácia

**Remoção forçada do pod.** O mesmo script foi usado antes e depois da alteração: 200 pedidos de descoberta e, aos 5 s, a remoção do pod (no segundo caso, o líder).

| Métrica | 1 réplica (Projeto 1) | 3 réplicas com Raft |
|---|---|---|
| Pedidos falhados | 39 em 200 (19.5%) | **0 em 200** |
| Indisponibilidade | 8.71 s | nenhuma observada |
| Estado depois da falha | perdido, refeito por *heartbeat* | preservado |

A Ingestion tinha quatro instâncias no primeiro caso e duas no segundo, o que não altera o caminho medido, do cliente ao registry.

Este teste não equivale a um crash. O Kubernetes retira logo o pod do serviço, mas o processo pode continuar vivo até cerca de 30 s, porque o Python, como processo principal do contentor, ignora o sinal de paragem.

**Crash real do líder.** O contentor do líder foi terminado com `SIGKILL`, medindo leituras e escritas em simultâneo.

| Operação | Pedidos | Falhados | Janela das falhas após o crash |
|---|---|---|---|
| Leituras | 200 | 2 (1.0%) | +0.78 s a +1.00 s |
| Escritas | 106 | 2 (1.9%) | +0.43 s a +1.44 s |

O maior intervalo entre duas escritas confirmadas foi de 1.63 s, o custo de detetar a falha e eleger novo líder. A réplica terminada voltou e recuperou o estado: as três ficaram com o mesmo índice de log (1117). O estado antes e depois, resumido a partir de `/raft`:

```
antes:   registry-0 leader     registry-1 follower   registry-2 follower   term 5
depois:  registry-0 follower   registry-1 follower   registry-2 leader     term 7
```

Não há medição equivalente com uma réplica, por isso este resultado não deve ser comparado com os 8.71 s.

**Perda de quórum.** Com uma só réplica viva em três:

| Verificação | Resultado |
|---|---|
| Descoberta pelos clientes | sem resposta |
| `/ready` | `503` |
| Leitura direta à réplica viva | `200` |
| Escrita | `503` |

Sem maioria, o sistema prefere parar a aceitar escritas que poderiam divergir. É uma escolha de consistência sobre disponibilidade, no sentido do teorema CAP [3]. A descoberta voltou 5 s depois de repostas as réplicas, com o estado anterior.

## Mecanismo B: eficácia

Cada cenário escreveu 100 leituras no Storage, com o sensor parado: as legítimas entre 23.6 e 25.6 °C e as da botnet a 999 °C.

![Média com e sem correção, por percentagem de leituras da botnet.](images/eval-b.png){width=88%}

| Botnet | Sem correção (°C) | Com correção (°C) | Dispositivos em quarentena |
|---|---|---|---|
| 0% | 24.47 | 24.51 | nenhum |
| 10% | 122.07 | **24.64** | nenhum (1 leitura por bot) |
| 30% | 316.88 | **24.54** | 10 bots |
| 49% | 502.03 | **24.56** | 10 bots |
| 51% | 521.58 | 999.00 | **10 sensores legítimos** |

Até 49%, o desvio face ao cenário sem ataque é inferior a 0.15 °C. Com 51% a mediana passa a ser a do atacante e o mecanismo **inverte-se**: aceita os 999 °C e exclui os sensores honestos. Nesse ponto o resultado é pior do que sem correção.

Nota: estes ficheiros foram gerados com a primeira versão do serviço, que devolvia `min` e `max` já filtrados. A versão final devolve os valores brutos, de que a deteção do Projeto 1 depende. O cálculo da média é o mesmo nas duas.

\needspace{16\baselineskip}

## Escalabilidade

**Mecanismo A.** Foi criado um cluster de teste, separado do registry em uso, com 1, 3 e 5 réplicas (limite de 250m de CPU por pod).

| Réplicas | Falhas toleradas | Escrita via líder, p50 | Escrita via seguidor, p50 | Escritas/s | Leituras/s |
|---|---|---|---|---|---|
| 1 | 0 | 101.5 ms | — | 87.6 | 99.5 |
| 3 | 1 | 103.1 ms | 205.6 ms | 58.6 | 286.6 |
| 5 | 2 | 103.7 ms | 206.1 ms | 56.8 | 491.8 |

![Débito do registry por número de réplicas, com 10 clientes em simultâneo.](images/eval-a.png){width=88%}

- **As leituras escalam quase linearmente**: 2.9 vezes com 3 réplicas e 4.9 vezes com 5.
- **As escritas não escalam.** Passam todas pelo líder e precisam de maioria: caem 33% de 1 para 3 réplicas e estabilizam.
- **A latência de escrita quase não depende do número de réplicas.** Os cerca de 100 ms são compatíveis com o ciclo interno de 50 ms da biblioteca, e não com a rede.

Cada instância faz uma escrita a cada 15 s (*heartbeat*). A 58.6 escritas por segundo, três réplicas suportariam na ordem das 880 instâncias. Acima disso seria preciso espaçar os *heartbeats* ou dividir o registry por datacenter, o que o esquema de nomes já permite.

**Mecanismo B.**

| Leituras | CPU, média simples | CPU, filtro robusto |
|---|---|---|
| 100 | 0.006 ms | 0.070 ms |
| 1 000 | 0.121 ms | 0.858 ms |
| 10 000 | 0.729 ms | 9.848 ms |
| 50 000 | 4.054 ms | 54.020 ms |

O custo cresce de forma aproximadamente linear. Com 1000 leituras, o máximo que o serviço aceita, o `/average` completo demorou 40.4 ms (p50) e o filtro representa cerca de 2% desse tempo. O limite de escala está no acesso ao Storage, que tem uma só réplica, e não no filtro.

\needspace{14\baselineskip}

## Integração com o Projeto 1

| Ataque | O Projeto 1 deteta | O Projeto 2 tolera |
|---|---|---|
| Leitura forjada de 666 °C | Regra Wazuh 100300 (nível 12) | Média corrigida de 24.95 °C, quando a simples dava 31.36 °C |
| Registo falso de `storage-service` | Regra 100102 (nível 12) e remoção automática | Remoção aplicada nas 3 réplicas |

No primeiro caso, o alerta do Projeto 1 continua a disparar porque o Analytics devolve o máximo sem filtrar, e o valor médio registado no mesmo evento já é o corrigido.

O segundo mostra a diferença entre tolerar crashes e tolerar ataques. O registo falso foi aceite e **estava nas três réplicas 1 s depois**, porque o Raft não avalia se um comando é legítimo. O alerta surgiu 2 s depois do ataque e, aos 3 s, o registo já não existia em nenhuma réplica. A resposta automática precisou de um só pedido, que o consenso propagou. A própria remoção gerou um segundo alerta (regra 100103), um falso positivo causado pela resposta do sistema.

![Alertas no Wazuh (recorte do Threat Hunting, com o espaço vazio removido): em cima, o registo falso (100102) de 22/12; abaixo, os da leitura forjada (100300) de 18/12.](images/wazuh-alertas.png){width=100%}

A figura mostra também um custo operacional. Uma única leitura de 666 °C, enviada às 21:25:58, continuou a gerar alertas até às 21:34:24, enquanto permaneceu na janela das últimas 100 leituras. O dado já estava corrigido, mas o alerta repetia-se. Em grande escala, estes alertas teriam de ser agrupados.

# Conclusions

## Principais resultados

- Os dois mecanismos cumprem o objetivo: o registry sobrevive ao crash de uma réplica com cerca de 1.6 s sem escritas, e a média resiste a uma minoria de até 49% de leituras extremas.
- Os dois dependem do mesmo princípio, **uma maioria correta**, e falham quando ela se perde. A forma de falhar é diferente: o Raft para e assinala-o; o filtro continua a responder com um valor errado. O segundo caso é mais perigoso.
- Deteção e tolerância complementam-se. A tolerância limita o dano enquanto a deteção identifica a causa.

## Porque a solução não é perfeita

**Uma falha comum derruba todas as réplicas.** Na primeira versão, as três réplicas deixaram de funcionar ao mesmo tempo, cerca de cinco minutos depois do arranque. Um `Lock` guardado no objeto replicado impedia a biblioteca de o serializar quando compactava o log pela primeira vez. O `/health` continuou a responder `200`; só o `/ready` mostrou o problema. O erro foi corrigido, mas mostra o limite da abordagem: **replicar o mesmo código tolera avarias independentes, não um erro comum a todas as cópias**. É o problema a que respondem as técnicas de diversificação.

**A migração desligou uma deteção sem aviso.** O serviço que envia os logs do registry para o Wazuh seguia o `Deployment` antigo. Quando este foi substituído, a deteção de *hijacking* ficou inativa cerca de cinco horas e meia, sem qualquer alerta. A ausência de dados deveria ser, ela própria, um alarme.

**O Raft não tolera réplicas maliciosas.** Assume que as réplicas podem parar, mas não mentir. Tolerar comportamento bizantino exigiria $3f+1$ réplicas [5], quatro para uma falha, e outro protocolo.

**Valores plausíveis passam pelo filtro.** O sensor real varia entre 20 e 30 °C, o que torna larga a margem de aceitação. Numa simulação fora do cluster, 30% de leituras fixas em 35 °C desviaram a média cerca de 3 °C sem qualquer quarentena.

**Outras limitações:**

- Com dois nós, um deles aloja sempre duas réplicas. Se esse nó falhar, perde-se o quórum.
- O estado do Raft está só em memória. Se as três réplicas caírem em simultâneo, volta a depender dos *heartbeats*.
- Uma escrita que devolva `503` pode ainda assim vir a ser aplicada. Repetir um registo não tem efeitos secundários.
- O Storage continua com uma só réplica.

## Trabalho futuro

1. Autenticar o registo de serviços (mTLS) e as leituras dos dispositivos. Fecharia o *hijacking* e tornaria caro obter uma maioria de sensores falsos.
2. Acrescentar um terceiro nó, com uma réplica do registry em cada um.
3. Comparar cada dispositivo com o seu próprio histórico, para detetar desvios plausíveis.
4. Replicar o Storage e testar diversificação, com implementações diferentes do registry.
5. Alertar quando uma fonte de logs deixa de enviar dados.

# Referências {-}

[1] D. Ongaro e J. Ousterhout, "In Search of an Understandable Consensus Algorithm", *USENIX Annual Technical Conference*, 2014.

[2] B. Iglewicz e D. Hoaglin, *How to Detect and Handle Outliers*, ASQC Quality Press, 1993.

[3] S. Gilbert e N. Lynch, "Brewer's Conjecture and the Feasibility of Consistent, Available, Partition-Tolerant Web Services", *ACM SIGACT News*, 33(2), 2002.

[4] B. Kordy, S. Mauw, S. Radomirović e P. Schweitzer, "Foundations of Attack–Defense Trees", *FAST*, 2010.

[5] L. Lamport, R. Shostak e M. Pease, "The Byzantine Generals Problem", *ACM TOPLAS*, 4(3), 1982.

[6] PySyncObj, biblioteca de replicação Raft em Python, <https://github.com/bakwc/PySyncObj>.

# Anexo A — Repositório e evidências {-}

Repositório: <https://github.com/lucaveiro/SSLE-Projeto2>

| Teste | Script | Evidência |
|---|---|---|
| Remoção do pod, antes e depois | `poc-p2-raft.sh` | `evidencia/p2-mecanismo-a/baseline-*`, `raft-*` |
| Crash do líder | `poc-p2-crash.sh` | `evidencia/p2-mecanismo-a/crash-*` |
| Perda de quórum | `poc-p2-quorum.sh` | `evidencia/p2-mecanismo-a/quorum-resumo.txt` |
| Acesso à porta Raft | `poc-p2-netpol.sh` | `evidencia/p2-mecanismo-a/netpol.txt` |
| Botnet de 0% a 51% | `poc-p2-botnet.sh` | `evidencia/p2-mecanismo-b/average-*.json` |
| Integração, leitura forjada | manual | `evidencia/p2-mecanismo-b/integracao-p1-*` |
| Integração, *hijacking* | `poc-p2-hijack.sh` | `evidencia/p2-integracao-p1/hijack-raft.txt` |
| Escalabilidade | `poc-p2-escala.sh` | `evidencia/p2-escala/` |
| Simulação de valores plausíveis | `sim-plausiveis.py` | saída do próprio script |

A primeira execução do teste da botnet foi inválida, porque um erro de formatação decimal fez rejeitar as leituras legítimas. Foi mantida e identificada em `evidencia/p2-mecanismo-b-run1-maioria-atacante/`.
