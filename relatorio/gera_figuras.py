"""Gera as figuras do relatório (graphviz + matplotlib)."""
import subprocess
import matplotlib; matplotlib.use("Agg")
import matplotlib.pyplot as plt

F = 'fontname="DejaVu Sans"'
def dot(nome, corpo, extra="rankdir=TB"):
    src = (f'digraph G {{ {extra}; nodesep=0.28; ranksep=0.5; dpi=200; node [{F}, fontsize=11, penwidth=2];'
           f' edge [{F}, fontsize=10, arrowhead=none, penwidth=1.3]; {corpo} }}')
    subprocess.run(["dot", "-Tpng", "-o", f"images/{nome}.png"], input=src.encode(), check=True)

A = 'shape=ellipse, color="#d62728"'
D = 'shape=box, color="#2ca02c"'
N = 'shape=box, color="#2ca02c", style=dashed, fontcolor="#555555"'

dot("adtree-a-registry", f'''
 r [{A}, label="Impedir a descoberta\\nde serviços"];
 c [{A}, label="Parar uma réplica\\ndo registry"];
 q [{A}, label="Tirar o quórum\\n(parar 2 de 3)"];
 m [{A}, label="Falha comum a\\ntodas as réplicas"];
 h [{A}, label="Registar um\\nserviço falso"];
 r -> {{c q m h}};
 q1 [{A}, label="Perder o nó com\\n2 réplicas"]; q2 [{A}, label="Parar duas\\nréplicas"]; q -> {{q1 q2}};
 dc [{D}, label="Raft, 3 réplicas\\n(tolera f=1)"]; c -> dc [style=dotted];
 d1 [{N}, label="3.º nó k3s"]; q1 -> d1 [style=dotted];
 d2 [{D}, label="Parar em segurança:\\n/ready 503"]; q2 -> d2 [style=dotted];
 dm [{N}, label="Diversificar\\nimplementações"]; m -> dm [style=dotted];
 dh [{D}, label="P1: regra 100102 +\\nremoção automática"]; h -> dh [style=dotted];
 dh2 [{N}, label="mTLS no registo"]; h -> dh2 [style=dotted];
''')
dot("adtree-b-analytics", f'''
 r [{A}, label="Falsificar a média\\nde temperatura (AND)"];
 i [{A}, label="Obter o IP do storage\\nno registry"];
 w [{A}, label="Injetar leituras forjadas\\nem POST /store"];
 r -> i [label=" AND"]; r -> w;
 x [{A}, label="Valores extremos,\\nminoria"]; s [{A}, label="Valores plausíveis,\\nminoria"]; j [{A}, label="Maioria das\\nleituras (>50%)"];
 w -> {{x s j}};
 di [{N}, label="Não expor URLs\\ninternos"]; i -> di [style=dotted];
 dx [{D}, label="Mediana + MAD,\\nquarentena"]; x -> dx [style=dotted];
 dx1 [{D}, label="P1: regra 100300"]; x -> dx1 [style=dotted];
 ds [{N}, label="Histórico por\\ndispositivo"]; s -> ds [style=dotted];
 dj [{N}, label="Credencial por\\ndispositivo"]; j -> dj [style=dotted];
''')
dot("arquitetura", '''
 node [shape=box, style="rounded,filled", fillcolor=white, color="#444444", penwidth=1.3];
 edge [arrowhead=normal, color="#444444"];
 sensor [label="sensor"]; ing [label="ingestion\\n(2 réplicas)"]; sto [label="storage\\n(1 réplica, SQLite)"];
 ana [label="analytics\\nfiltro robusto (Mecanismo B)", fillcolor="#e8f1fd", color="#257de0", penwidth=2];
 subgraph cluster_r { label="Service Registry: StatefulSet + Raft (Mecanismo A)"; fontname="DejaVu Sans"; fontsize=11; color="#257de0"; penwidth=2;
   r0 [label="registry-0"]; r1 [label="registry-1"]; r2 [label="registry-2"];
   r0 -> r1 -> r2 [dir=both, color="#257de0", constraint=false]; r0 -> r2 [style=invis, constraint=false]; }
 siem [label="Projeto 1: Wazuh + Zabbix\\nregras 100102 e 100300", color="#888888", style="rounded,dashed"];
 {rank=same; sensor; ing; sto; ana}
 sensor -> ing -> sto [label=" POST"]; sto -> ana [label=" GET", dir=back];
 {sensor ing ana} -> r1 [style=dashed, color="#999999", constraint=false];
 r1 -> ing [style=invis];
 r2 -> siem [label=" logs", constraint=false, color="#888888"]; ana -> siem [label=" poller", color="#888888"];
''')

INK, SEC, C1, C2 = "#191919", "#666666", "#257de0", "#f47230"
plt.rcParams.update({"font.family": "DejaVu Sans", "font.size": 9, "axes.edgecolor": "#cccccc", "text.color": INK,
                     "axes.labelcolor": SEC, "xtick.color": SEC, "ytick.color": SEC})
def limpa(ax):
    ax.spines[["top", "right"]].set_visible(False); ax.grid(axis="y", color="#e8e8e8", lw=.7); ax.set_axisbelow(True); ax.tick_params(length=0)

fig, ax = plt.subplots(figsize=(6.3, 2.9))
p = ["0%", "10%", "30%", "49%", "51%"]; raw = [24.47, 122.07, 316.88, 502.03, 521.58]; cor = [24.51, 24.64, 24.54, 24.56, 999.0]
x = range(5)
ax.bar([i - .19 for i in x], raw, .34, color=C2, label="sem correção"); ax.bar([i + .19 for i in x], cor, .34, color=C1, label="com correção")
for i in x:
    ax.text(i - .19, raw[i] + 14, f"{raw[i]:.1f}", ha="center", fontsize=7.5); ax.text(i + .19, cor[i] + 14, f"{cor[i]:.1f}", ha="center", fontsize=7.5)
ax.set_xticks(list(x), p); ax.set_xlabel("Leituras da botnet na janela"); ax.set_ylabel("Média (°C)"); ax.set_ylim(0, 1090); limpa(ax)
ax.legend(frameon=False, loc="upper left"); fig.tight_layout(); fig.savefig("images/eval-b.png", dpi=200); plt.close(fig)

fig, axs = plt.subplots(1, 2, figsize=(6.3, 2.5))
for ax, v, t in zip(axs, ([99.5, 286.6, 491.8], [87.6, 58.6, 56.8]), ("Leituras (pedidos/s)", "Escritas (pedidos/s)")):
    ax.bar(range(3), v, .45, color=C1); ax.set_xticks(range(3), ["1", "3", "5"]); ax.set_xlabel("Réplicas"); ax.set_title(t, fontsize=9.5, loc="left", color=INK); limpa(ax)
    ax.set_ylim(0, max(v) * 1.15)
    for i, y in enumerate(v): ax.text(i, y + max(v) * .02, f"{y:.0f}", ha="center", fontsize=8)
fig.tight_layout(); fig.savefig("images/eval-a.png", dpi=200)
