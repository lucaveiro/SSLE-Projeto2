"""Simulação (fora do cluster): minoria de leituras forjadas com valores plausíveis.
Corre na raiz do SSLE-Projeto2:  python3 sim-plausiveis.py
Copia a regra de deteção do analytics.py (MAD_K=3.5, MAD_FLOOR=0.5) para não exigir o Flask."""
import random, statistics as st
random.seed(7)
def filtra(rs):
    t = [v for _, v in rs]; med = st.median(t); mad = max(st.median(abs(x - med) for x in t), .5)
    mau = [.6745 * abs(v - med) / mad > 3.5 for _, v in rs]
    dev = {}
    for (d, _), b in zip(rs, mau): n, k = dev.get(d, (0, 0)); dev[d] = (n + 1, k + b)
    q = {d for d, (n, k) in dev.items() if n >= 3 and k / n >= .5}
    return [v for (d, v), b in zip(rs, mau) if not b and d not in q] or [med], q
print("sensores legítimos: uniforme 20-30 °C (média 25); 200 repetições de 100 leituras")
for pct in (10, 30, 49):
    for valor in (30, 35, 37):
        desvio, quar = [], 0
        for _ in range(200):
            rs = [(f"s{i%10}", random.uniform(20, 30)) for i in range(100 - pct)] + [(f"bot{i%10}", valor) for i in range(pct)]
            ok, q = filtra(rs); desvio.append(st.mean(ok) - 25); quar += bool(q)
        print(f"{pct:2d}% a {valor} °C: desvio médio {st.mean(desvio):+.2f} °C, quarentena em {quar/2:.0f}% das repetições")
