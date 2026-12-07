# REGRAS VOID CHOPSHOP — cravadas pelo dono (C4R3C4D3V)

1. **Senior dev** — edição direta em `C:\VOIDvRP-TestServer` (recurso `void_chopshop`).
2. **Version bump a cada edição** — `fxmanifest.lua` (ex.: 2.4.42).
3. **Está funcionando? NÃO MEXE** — trabalho pronto é intocável.
4. **Verificar primeiro** — nunca afirmar sem prova (F8 / vídeo / log do dono).
5. **Não parar** — seguir até o comportamento estar verificado.
6. **Restart só com autorização do dono** — nunca por conta própria.
7. **STANDALONE** — sem dependência de framework (vRP/Creative só por adaptadores).
8. **Push imediato após cada versão** — repo `VOID-ChopShop` (GitHub).
9. **NUNCA silêncio no jogo** — estado travado mostra NA TELA o motivo
    (antiga "rule 16"; os comentários do código ainda citam 'regra 16' para ela).
10. **Repo limpo** — arquivo temporário/prévia não entra no commit.
11. **Commit como C4R3C4D3V**.
12. **Validar sintaxe Lua antes de falar "done"** (`loadfile` em todo arquivo tocado).
13. **Causa única** — cada versão conserta UMA raiz, com prova do bug.
14. **A SESSÃO DO SERVIDOR é a única verdade** — placar/estado de rodas, peças
    e motor vêm de `steps[netId]` no servidor; cache do cliente não decide
    (v2.4.6: a sonda do cliente mente em add-on).
15. **CONTAGEM DAS PEÇAS ≥ 90% do VALOR ESTIMADO do carro** — a soma do que
    se paga em rodas/peças/motor tem que bater PELO MENOS 90% do valor
    estimado do veículo; bate 100% SÓ se o player ou a FAC tiver bônus de
    QUALIDADE vinculado ao sistema de EXP.
16. **MAPA CONGELADO por sessão** — o mapa de bones (rodas/peças/motor) é
    capturado no INÍCIO da sessão com o carro inteiro e não muda no meio
    (v2.4.20: AVALIA de bones mente com carro pendendo/renomeando bones).

*Gravadas em 07/12/2026 após o dono confirmar uma a uma.*
