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

O Projeto 1 tratou da deteção, monitorização e prevenção de ameaças sobre uma arquitetura de microsserviços. Ficaram dois problemas por resolver: o Service Registry era um ponto único de falha com o estado em memória, e um conjunto de sensores forjados conseguia falsificar a média calculada pelo Analytics. O sistema conseguia dar por alguns destes problemas, mas não evitava as consequências.

Neste projeto o objetivo passa a ser a tolerância, ou seja, que o serviço continue a responder corretamente enquanto a falha ou o ataque decorre. Do programa da unidade curricular escolhi dois mecanismos, porque respondem diretamente a estes dois problemas e não obrigam a acrescentar nova infraestrutura:

| | Mecanismo | Componente | Falha tolerada |
|---|---|---|---|
| **A** | *Distributed consensus* (Raft) | Service Registry | Crash de uma réplica do registry |
| **B** | *Anomaly detection and correction* | Analytics | Leituras forjadas por uma minoria de sensores |

Em resumo, os resultados obtidos (detalhados na secção 5) foram:

- Com o pod do registry removido à força, os pedidos de descoberta falhados passaram de 19.5% (39 em 200) para 0 em 200.
- Com 49% de leituras forjadas a 999 °C, a média corrigida ficou em 24.56 °C, quando a média simples dava 502.03 °C.
- Os dois mecanismos deixam de funcionar quando se perde a maioria, o que também foi testado.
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

Ao replicar o registry, criei também uma nova superfície de ataque, porque as réplicas comunicam entre si pela porta 4321 sem autenticação nem cifra. A biblioteca usada (PySyncObj) troca mensagens serializadas com `pickle`, um formato que permite executar código ao ser lido. Um atacante que chegue a essa porta a partir de outro pod poderia comprometer o registry. Por isso apliquei uma `NetworkPolicy` (`k8s/15-registry-netpol.yaml`) que só aceita tráfego nessa porta vindo das próprias réplicas. O acesso foi testado a partir de um pod sem relação com o registry:

| Porta | Antes | Depois |
|---|---|---|
| 4321 (Raft) | aberta nas 3 réplicas | recusada nas 3 réplicas |
| 5050 (API) | aberta | aberta |

O cluster manteve o quórum e a descoberta continuou a responder. A política reduz a exposição, mas não cifra o tráfego nem protege o registry de uma réplica ou de um nó já comprometidos.

## Attack and Defense Trees

As árvores seguem a notação de Kordy et al. [4]: elipses vermelhas para ataques, retângulos verdes para defesas e linhas pontilhadas para contramedidas. As defesas a tracejado são possíveis melhorias que não foram implementadas.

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

**Porque funciona?** Uma alteração só é aceite quando a maioria a tem. Duas maiorias têm sempre pelo menos uma réplica em comum, por isso um novo líder conhece todas as escritas confirmadas. Com três réplicas pode falhar uma; com cinco, duas.

## Falha B — Leituras forjadas

**Qual é a ameaça?** Um conjunto de dispositivos falsos (*botnet*) escreve leituras inventadas para alterar a média. É a Ameaça 3 do Projeto 1.

**Porque é relevante?** A média é o produto do sistema. Se for falsificável, as decisões tomadas com base nela também o são.

**Como pode ser explorada?** O atacante lê no registry o endereço interno do Storage e escreve diretamente em `POST /store`, contornando a validação da Ingestion. Com a média simples, um único valor extremo basta para alterar o resultado.

**Em que consiste o mecanismo?** O Analytics analisa cada janela de leituras em três passos:

1. **Deteção.** Calcula a mediana (o valor do meio) e a distância típica das leituras à mediana, o desvio absoluto mediano (MAD). Uma leitura é suspeita se estiver a mais de cerca de cinco vezes essa distância. É o limiar proposto por Iglewicz e Hoaglin [2], definido no código por `MAD_K = 3.5`.
2. **Correção.** A média oficial usa só as leituras aceites. O valor sem correção continua disponível em `average_raw`.
3. **Quarentena.** Um dispositivo com pelo menos três leituras, das quais metade ou mais suspeitas, é excluído dessa janela e registado no log.

As leituras não são apagadas do Storage, para preservar a possibilidade de auditoria.

**Porque funciona?** A média muda com um só valor extremo. A mediana e o MAD só podem ser arrastados sem limite quando o atacante controla pelo menos metade das leituras. O filtro não guarda estado entre pedidos, por isso pode ser replicado sem coordenação.

# Evaluation

Os testes foram feitos no cluster do laboratório. Cada cenário tem apenas uma execução válida, por isso os valores servem como indicação e não como médias estatísticas. Os scripts e os resultados estão no repositório (Anexo A).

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

Falharam 2 leituras em 200 e 2 escritas em 106, todas nos primeiros 1.5 s. É o tempo de os outros dois darem pela falta do líder e elegerem um novo. A réplica terminada voltou e recuperou o estado das outras:

```
antes:   registry-0 leader     registry-1 follower   registry-2 follower   term 5
depois:  registry-0 follower   registry-1 follower   registry-2 leader     term 7
```

O `term` é o número do mandato e aumenta a cada eleição tentada. Não há medição equivalente com uma réplica, por isso este resultado não deve ser comparado com os 8.71 s.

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

Até 49% de leituras falsas, a média corrigida quase não se altera. Com 30% e 49%, os 10 bots foram postos em quarentena. Com 10% não foi preciso: cada bot só tinha enviado uma leitura, que foi ignorada.

Com 51% acontece o contrário. A mediana passa a ser a do atacante, o Analytics aceita os 999 °C como normais e põe em quarentena os 10 sensores honestos. Neste caso o resultado é até pior do que sem correção.

Nota: estes ficheiros foram gerados com a primeira versão do serviço, que devolvia `min` e `max` já filtrados. A versão final devolve os valores brutos, de que a deteção do Projeto 1 depende. O cálculo da média é o mesmo nas duas.

\needspace{8\baselineskip}

## Escalabilidade

**Mecanismo A.** Foi criado um cluster de teste, separado do registry em uso, com 1, 3 e 5 réplicas (limite de 250m de CPU por pod).

![Débito do registry por número de réplicas, com 10 clientes em simultâneo.](images/eval-a.png){width=88%}

As leituras escalam bem, porque qualquer réplica pode responder: com cinco réplicas foram atendidos quase cinco vezes mais pedidos do que com uma. Com as escritas não acontece o mesmo, já que passam todas pelo líder e têm de ser confirmadas pela maioria. Aumentar o número de réplicas melhora a tolerância a falhas, mas não acelera os registos.

Cada serviço volta a registar-se a cada 15 s. Com três réplicas, a cerca de 59 escritas por segundo, o registry suportaria perto de 900 serviços. Acima disso seria preciso espaçar os registos ou dividir o registry por datacenter, o que o esquema de nomes já permite.

**Mecanismo B.** O custo do filtro cresce com o número de leituras, mas é pequeno. Com 1000 leituras, o máximo que o serviço aceita, o filtro gasta menos de 1 ms de um pedido que demora cerca de 40 ms. O limite está no acesso ao Storage, que tem uma só réplica, e não no filtro.

\needspace{14\baselineskip}

## Integração com o Projeto 1

| Ataque | O Projeto 1 deteta | O Projeto 2 tolera |
|---|---|---|
| Leitura forjada de 666 °C | Regra Wazuh 100300 (nível 12) | Média corrigida de 24.95 °C, quando a simples dava 31.36 °C |
| Registo falso de `storage-service` | Regra 100102 (nível 12) e remoção automática | Remoção aplicada nas 3 réplicas |

No primeiro caso, o alerta do Projeto 1 continua a disparar porque o Analytics devolve o máximo sem filtrar, e o valor médio registado no mesmo evento já é o corrigido.

No segundo caso, o registo falso foi aceite e copiado para as três réplicas, porque o Raft não avalia se um comando é legítimo. O Projeto 1 detetou-o e, cerca de 3 s depois do ataque, já não existia em nenhuma. A resposta automática precisou de um só pedido, que o consenso propagou. A própria remoção gerou um segundo alerta (regra 100103), um falso positivo causado pela resposta do sistema.

![Alertas no Wazuh (recorte do Threat Hunting, com o espaço vazio removido): em cima, o registo falso (100102) de 22/12; abaixo, os da leitura forjada (100300) de 18/12.](images/wazuh-alertas.png){width=100%}

Os alertas repetidos na figura vêm todos da mesma origem. Uma única leitura de 666 °C continuou a gerar alertas durante mais de 8 minutos, enquanto permaneceu na janela das últimas 100 leituras. A média já estava corrigida, mas o alerta repetia-se. Num sistema maior seria necessário agrupar estes alertas.

# Conclusions

## Principais resultados

Os dois mecanismos cumpriram o objetivo. O registry sobrevive ao crash de uma réplica com menos de 2 s de falhas, e a média resiste a uma minoria de até 49% de leituras extremas.

Apesar de serem muito diferentes, ambos dependem de haver uma maioria correta. Quando essa maioria se perde, o Raft deixa de aceitar pedidos e percebe-se que há um problema, enquanto o filtro continua a responder, mas com um valor errado. Considero este segundo caso mais perigoso, porque pode passar despercebido.

A ligação ao Projeto 1 mostrou que as duas abordagens se completam. A tolerância limita o dano no momento e a deteção permite saber o que o causou.

## Porque a solução não é perfeita

**Falha comum às três réplicas.** Na primeira versão que instalei, as três réplicas deixaram de funcionar ao mesmo tempo, cerca de cinco minutos depois do arranque. A causa era um erro de programação e, como todas corriam o mesmo código, falharam todas da mesma maneira. O erro foi corrigido, mas mostrou-me que ter três cópias não protege contra um problema que existe em todas elas. As técnicas de diversificação, também abordadas na unidade curricular, servem para estes casos.

**Réplicas maliciosas.** O Raft parte do princípio de que uma réplica pode parar, mas nunca mentir. Tolerar uma réplica que mente (falha bizantina) exigiria quatro réplicas e outro protocolo [5].

**Valores falsos mas plausíveis.** O sensor real varia entre 20 e 30 °C, o que torna larga a margem de aceitação. Numa simulação fora do cluster, 30% de leituras fixas em 35 °C desviaram a média cerca de 3 °C sem qualquer quarentena.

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
