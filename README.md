# VOID CHOPSHOP

Desmanche de veículos para FiveM — autoral, **standalone**, multi-framework (vRP / vRP2 / Creative / QBCore detectados automaticamente).

> **Versão atual: 2.4.13**

---

## 🎯 O fluxo

1. Traga um veículo até a **zona** e inicie a sessão de desmanche (`/chop` — job/gang Desmanche).
2. Com a **bancada** (🔴 vermelho) pegue as ferramentas: **maçarico** (lataria) e **chave de roda** (rodas/bateria/motor).
3. Desmonte peça por peça — cada peça tem seu círculo e sua ação `[E]`:
   - 🟠 **Laranja** — capô, porta-mala, portas (maçarico)
   - 🟡 **Amarelo** — rodas (chave de roda; cada roda é independente, pode começar por qualquer uma)
   - 🔵 **Azul** — motor (soltar do carro com a chave e carregar do chão pra mão)
   - O corte do motor é sempre visual (sem bone real); cai no chão na **frente** (motor dianteiro) ou **trás** (traseiro).
4. Entregue tudo na **ARMAZENAMENTO** (🟢 verde) — o crédito só vira valor garantido na entrega lá.
5. Finalize: o pagamento final é pela **carcaça** (`est.car`), somado aos créditos das peças.

O placar no topo (`RODAS x/4 · PEÇAS x/6 · MOTOR`) conta em tempo real, e é **verdadeiro**: bone fantasma não conta peça, e peça que o modelo não tem (ex.: toros não tem porta-mala) nem entra no fluxo (`pecasNaoTem` no `config.lua`).

## 💰 Balance (definitivo do dono)

| Item | Valor | Regra |
|---|---|---|
| Carcaça | **$150 – $2.500.000** | % do preço do carro, travado no mínimo/máximo |
| Portas | 2% do carro | clamp $1.500 – $15.000 |
| Capô / Porta-mala | 2,5% do carro | clamp $2.000 – $20.000 |
| Rodas | **metade da loja LSC** | $1.000 a $9.750; tunada paga mais |
| Motor | N1 $6.000 · N2 $12.000 · N3 $18.000 · N4 $24.000 | por nível de tunagem |

v2.4.13: **sistema de BATERIA removido** (decisão do dono).

**Qualidade do corte (real, nunca 100%):** cada peça/motor sai com qualidade **40–95%** e paga `valor × qualidade`. **Corte perfeito:** a cada 5 níveis de XP +1% de chance do corte sair 100% (máx. 20% no nível 100). Bônus: +1% de pagamento por nível + **+0,5% por nível de tunagem** (máx. +5%). Não existe multiplicador de 90% em nenhum lugar: rodas pagam integral, peça/motor pagam `valor × qualidade`, e o fechamento paga a carcaça.

## 🛡️ Bloqueios (painel `/chopadmin`)

- **Bloqueio DONO/FAC** — não desmancha veículo próprio nem veículo de FAC (`work='true'` na tabela `vehicles`) — anti-dupe.
- **Bloqueio de GRINGO (NPC)** — placa sem registro na DB é bloqueada (padrão: **desligado**, ligue no painel).
- Anti-dupe server-authoritative em todas as ações; dupes são rejeitadas e revertidas.

## ⭐ Extras

- **Catálogo completo (1.936 modelos)** — concessionária + vehicles.meta de todos os recursos, com spawn names de addons (`config_catalogo.lua`, gerado; regenere ao instalar addon novo).
- **Pagamento animado estilo GTA heist** — "DESMANCHADO!" + valor subindo + peças somando uma a uma + total verde pulsando.
- **Log em tempo real** no webhook do canal `#logs`.
- **Multi-emprego local**: até 4 players desmancham juntos, cada um com seu bone/peça independente.
- **Náutico/aéreo** suportados; zonas próprias por facção.
- `/rodaponto`, `/pecaponto` — ajuste visual de pontos in-game.

## 📦 Instalação

1. Copie a pasta inteira para `resources/void_chopshop`.
2. Garanta `ensure void_chopshop` no `server.cfg`.
3. MySQL: o recurso usa a tabela `vehicles` (colunas `Passport`, `plate`, `work`, `rental`) para dono/FAC/gringo.
4. Nada mais — sem dependências externas.

## 🗂️ Estrutura

```
fxmanifest.lua         manifesto (v2.4.10)
config.lua             balance, cores dos círculos, pecasNaoTem, zonas
config_catalogo.lua    catálogo de 1.936 modelos
bridge/framework.lua   adaptador multi-framework
client/  main.lua · steps.lua · phases.lua
server/  main.lua · steps.lua · phases.lua · persistence.lua · antidupe.lua
data/    data.json     estado do painel/estoque (backup automático .bak)
html/    admin (painel /chopadmin) · minigame (bancada, corte, motor, rodas, ícones)
```

## ⚙️ Config rápido (`config.lua`)

- `general.ownerBlock` — bloqueio dono/FAC (on/off)
- `general.npcBlock` — bloqueio de gringo (padrão off)
- `Defaults.pecasNaoTem` — lista por modelo de peças que o carro não tem (ex.: `toros = { 'trunk' }`)
- Cores dos círculos centralizadas em `CIRCLES` (client/steps.lua): vermelho bancada, verde armazenamento, amarelo rodas, azul motor, laranja lataria
- O placar de peças conta EXATAMENTE as peças do modelo (infernus 3 · toros 5 · vanilla 6)
- O [E] do motor só aparece com a CHAVE DE RODA na mão, após TODAS as rodas e peças — sem chave, um aviso na tela orienta buscar na bancada

---

**VOID RP** — script autoral. Todos os valores e regras são decisão do dono e estão travados no código.
