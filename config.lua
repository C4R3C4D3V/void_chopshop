--------------------------------------------------------------------
-- VOID CHOP SHOP v2.0.0 — configuração compartilhada (semente)
-- Autoral e independente. Tudo é configurável no jogo (/chopadmin).
-- Fluxo definido pelo responsável do projeto:
--  · zona única de posicionamento do veículo (não há "entrada")
--  · tenda ÚNICA (um prop de cobertura em volta do veículo)
--  · bancada única: recolha/devolução da chave de roda e do maçarico
--  · rodas e peças seguem para o armazenamento; o motor é levado nos braços
--------------------------------------------------------------------

VCS = VCS or {}

VCS.ACE = 'void.chopshop.admin' -- add_ace group.admin void.chopshop.admin allow

VCS.Defaults = {
  enabled = true,
  facXp = {}, -- EXP compartilhada por fac; migra XP individual legado no load

  permissions = {
    ace = VCS.ACE,
    allowedIds = {},
    staffGroups = {}, -- Standalone: identificadores (license:, steam:, discord:)
    adminIds = { 1, 42 }, -- IDs de server com acesso total ao chopadmin
  },

  -- Pontos do mundo (x,y,z,h) — null = ainda não configurado
  -- NOTA: desmontagem das peças e retirada do motor acontecem NO PRÓPRIO
  -- VEÍCULO dentro da zona (não são pontos fixos).
  -- DESMANCHES POR FAC: cada fac tem seus PRÓPRIOS pontos (isolados)
  facs = {},

  points = {
    posVeiculo   = nil, -- Zona de início: posiciona o veículo e pressiona E
    posVeiculoAir = nil, -- Zona de início AÉREA: helicópteros e aviões (fora do galpão)
    bancada      = nil, -- Bancada de ferramentas (chave de roda + maçarico)
    rodasStore   = nil, -- Armazenamento das rodas e peças
    motorStore   = nil, -- Armazenamento do motor
  },

  -- TENDA = 4 PONTOS FIXOS no mundo (prop ba_prop_battle_emis_rig_04):
  -- três viram paredes e um fica de VÃO ABERTO (selecionável no painel).
  -- Ordem setada pelo responsável: imagem 4 (sul, VÃO de frente para a
  -- moto) → 1 (oeste) → 2 (norte) → 3 (leste)
  structure = {
    model = 'ba_prop_battle_emis_rig_04',
    scale = 0.35,
    gap = 'w1', -- ponto SEM parede (vão aberto de frente para a moto)
    walls = {
      -- h = rotação do prop: a face ILUMINADA (brilho) fica voltada
      -- para DENTRO da tenda (para o carro/player). w4 validada no teste.
      w1 = { x = 517.92, y = -1962.96, z = 24.87, h = 177.5 },  -- imagem 4 (sul · VÃO)
      w2 = { x = 512.61, y = -1955.55, z = 24.87, h = 71.3 },   -- imagem 1 (oeste)
      w3 = { x = 520.02, y = -1949.86, z = 24.87, h = 346.2 },  -- imagem 2 (norte)
      w4 = { x = 523.95, y = -1958.19, z = 24.87, h = 256.30 }, -- imagem 3 (leste) · CERTA
    },
  },

  -- Ferramentas: props nativos + animações (dict/clip). Vazio = sem prop.
  -- ITEM da chave exigido (etapa: rodas+motor). vazio/'none' = livre
  wrenchItem = 'weapon_wrench',

  tools = {
    wrench = { model = 'prop_tool_blowtorch', anim = 'amb@world_human_hammering@male@base', animClip = 'base' },
    torch  = { model = 'prop_tool_blowtorch', anim = 'amb@world_human_welding@male@base',  animClip = 'base',
      -- pose do maçarico NA MÃO (osso 57005): ajuste fino aqui ou com /tocha in-game
      offset = { x = 0.060, y = -0.230, z = -0.180, rx = -62.00, ry = 28.00, rz = 372.00 } },
    bench  = { model = 'prop_toolchest_03',   anim = '' },
    engine = { model = 'prop_car_engine_01',  anim = '' },
  },

  -- Pose das PEÇAS na mão (osso 60309) — ajuste fino com /partepos in-game
  -- porta = portas laterais, hood = capô, trunk = mala, roda = roda completa
  partsPose = {
    porta = { x = 0.42, y = 0.08, z = 0.12, rx = 0.0,    ry = 0.0,   rz = 90.0,  sc = 0.85 },
    trunk = { x = 0.10, y = 0.15, z = 0.30, rx = -135.0, ry = 290.0, rz = 0.0,   sc = 0.70 },
    hood  = { x = 0.10, y = 0.15, z = 0.30, rx = -135.0, ry = 290.0, rz = 0.0,   sc = 0.70 },
    roda  = { x = 0.025, y = 0.08, z = 0.255, rx = -145.0, ry = 290.0, rz = 0.0, sc = 1.0  },
  },

  -- Catálogo: valor-base por modelo spawn (atualizado automaticamente no boot
  -- com TODOS os veículos do servidor, incluindo addons; novos entram com
  -- valor de exemplo para ser configurado depois)
  -- RECALIBRAÇÃO VIDA REAL: preços de mercado BR (usado/conservado, R$)
  -- equivalentes reais de cada modelo — ajustável a qualquer hora no /chopadmin
  vehicles = {
    default = 45000,
    seed = {
      -- ── vanilla GTA (equivalente real) ──
      adder = 8000000,      -- Bugatti Veyron
      banshee = 800000,     -- Dodge Viper SRT
      bati = 45000,         -- Ducati Monster
      bison = 180000,       -- Chevrolet Silverado HD
      blista = 35000,       -- hatch compacto (Onix)
      burrito = 90000,      -- van de carga (Fiorino/Ducato pequena)
      comet2 = 600000,      -- Porsche 911
      dominator = 450000,   -- Ford Mustang GT
      dukes = 280000,       -- Dodge Charger clássico
      elegy2 = 900000,      -- Nissan GT-R
      faggio = 6000,        -- scooter 50cc
      gauntlet = 450000,    -- Dodge Challenger
      granger = 350000,     -- Chevrolet Tahoe/Suburban
      infernus = 2500000,   -- Lamborghini Murciélago
      insurgent = 1200000,  -- militar 6x6 blindado
      kamacho = 350000,     -- Jeep Wrangler
      kuruma = 200000,      -- Mitsubishi Lancer Evo
      mesa = 80000,         -- Jeep Wrangler antigo
      mule = 180000,        -- Mercedes Sprinter
      nightshade = 180000,  -- Cadillac CTS
      prairie = 60000,      -- Honda Fit
      rancher = 100000,     -- Chevrolet Blazer off-road
      rapidgt = 900000,     -- Aston Martin V8 Vantage
      rebla = 400000,       -- Audi Q7
      rumpo = 150000,       -- Ford Transit
      sanchez = 40000,      -- Honda CRF (trail)
      schafter2 = 450000,   -- Mercedes E63 AMG
      sentinel = 200000,    -- BMW 330i
      sultan = 120000,      -- Subaru Impreza WRX
      taipan = 2500000,     -- McLaren 720S
      tornado = 90000,      -- Chevrolet Bel Air (anos 50)
      voltic = 350000,      -- Tesla Model S
      zentorno = 2500000,   -- Lamborghini Huracán
      -- ── add-ons JOMC / veículos de serviço ──
      GALLARDOJOMC = 1800000, -- Lamborghini Gallardo
      BUGGYJOMC = 35000,      -- buggy off-road
      BBJOMC = 100000,        -- superbike premium (ajustável no /chopadmin)
      IRONJOMC = 65000,       -- Harley-Davidson Iron 883
      CBRJOMC = 85000,        -- Honda CBR 1000RR Fireblade
      YZJOMC = 90000,         -- Yamaha YZF-R1
      wrm3pol = 600000,       -- BMW M3 blindada (polícia)
      wrx7pol = 1200000,      -- BMW X7 blindada (polícia)
      wrcndbm = 3000000,      -- helicóptero de resgate (bombeiros)
      wrrgrbm = 800000,       -- Range Rover (bombeiros)
      wrsprbm = 350000,       -- esportivo de emergência
      wrtrbm = 300000,        -- picape de emergência
      wrdefbm = 250000,       -- SUV defesa civil
    },
    seedCat = {
      adder = 'super', banshee = 'sports', bati = 'motorcycles', bison = 'offroad', blista = 'compacts',
      burrito = 'vans', comet2 = 'sports', dominator = 'muscle', dukes = 'muscle', elegy2 = 'sports',
      faggio = 'motorcycles', gauntlet = 'muscle', granger = 'suvs', infernus = 'super', insurgent = 'offroad',
      kamacho = 'offroad', kuruma = 'sports', mesa = 'suvs', mule = 'industrial', nightshade = 'sedans',
      prairie = 'compacts', rancher = 'offroad', rapidgt = 'coupes', rebla = 'suvs', rumpo = 'vans',
      sanchez = 'offroad', schafter2 = 'sedans', sentinel = 'coupes', sultan = 'sports', taipan = 'super',
      tornado = 'coupes', voltic = 'super', zentorno = 'super',
      -- add-ons
      GALLARDOJOMC = 'super', BUGGYJOMC = 'super', BBJOMC = 'motorcycles', IRONJOMC = 'motorcycles',

      -- v2.4.8 (decisão do dono): peças que o MODELO NÃO TEM fisicamente
      -- (bone fantasma/placa única) — a peça sai do placar e do fluxo
      pecasNaoTem = {
        toros = { 'trunk' },   -- toros: SEM porta-mala (traseira é placa única)
      },
      CBRJOMC = 'motorcycles', YZJOMC = 'motorcycles',
      wrm3pol = 'emergency', wrx7pol = 'emergency', wrsprbm = 'emergency', wrtrbm = 'emergency',
      wrrgrbm = 'emergency', wrdefbm = 'suvs', wrcndbm = 'helicopters',
    },
    values = {}, -- preenchido no boot: { modelo = { value = n, enabled = true, cat = '' } }
  },

  -- Armazenamento (peças recuperadas)
  storage = {
    wheelsCapacity = 4,  -- rodas por operação
    motorsCapacity = 1,  -- motores por operação
    requireToolReturn = true,
  },

  economy = {
    minPayout = 5000,        -- legado: pagamento atual = 90% fixos do estimado
    maxPayout = 500000,      -- legado: pagamento atual = 90% fixos do estimado
    payoutMethod = 'dirty',  -- cash | dirty (dinheiro sujo) → SETADO: paga em Papel Moeda (dollars2)
    dirtyMoneyItem = 'dollars2', -- item configurável para QBCore/Qbox/vRP/Creative; ESX usa black_money
    waterPayoutPct = 0.6,    -- % pago ao descartar a carcaça na água

    -- ===================== CAVALETE OBRIGATÓRIO =====================
    -- exigeCavalete = true: o jogador SÓ tira as rodas se o cavalete estiver
    -- a até distCavalete metros do veículo (igual à opção ExigirMacaco do standalone)
    exigeCavalete = false,
    distCavalete = 3.5,

    -- ===================== VALOR ESTIMADO (pagamento ÚNICO no fim) =====================
    -- CARRO: preço do catálogo × pct, com mínimo/máximo e multiplicador por categoria
    -- ECONOMIA RECALIBRADA: Infernus (super) deve estimar ~70–100k
    valCarro = { pct = 0.40, min = 4000, max = 500000 },
    valClasse = {
      compacts = 0.9, sedans = 1.1, suvs = 1.1, coupes = 1.2, muscle = 1.3,
      sportsclassics = 1.5, sports = 1.6, super = 2.6, motorcycles = 0.8,
      offroad = 1.0, industrial = 0.9, utility = 0.9, vans = 0.9,
      cycles = 0.2, boats = 1.8, helicopters = 2.8, planes = 3.2, trains = 0.8,
      commercial = 1.0, service = 1.0, emergency = 1.2, military = 1.4, openwheel = 2.0,
    },
    -- RODAS: original (sem tuning) vs TUNADA por TIPO de roda (GetVehicleWheelType)
    -- tipos: 0 sport · 1 muscle · 2 lowrider · 3 suv · 4 offroad · 5 tuner · 6 bike · 7 highend
    valRodas = { original = 800, tunadaPadrao = 1600, tunada = { [0] = 1400, [1] = 1450, [2] = 1500, [3] = 1500, [4] = 1700, [5] = 1650, [7] = 2200 } },
    -- PEÇAS: valor cheio das peças disponíveis; pagamento final = 90% da soma estimada (qualidade não reduz valor).
    valPecas = { porta = 900, trunk = 650, hood = 1100 },
    -- VIDA REAL: peças e rodas PROPORCIONAIS ao preço do veículo:
    -- pecasShare = % do preço POR PEÇA (porta/capô/mala) · wheelShare = % do preço POR RODA.
    -- Sete 0 para voltar aos valores fixos (valPecas/valRodas).
    pecasShare = 3.0,
    wheelShare = 2.0,
    -- MOTOR: base + nível do mod 11 (+15% por nível) + turbo (toggle 18)
    -- MOTOR: % do VALOR DO VEÍCULO (50–70% recomendado) — a peça mais valiosa
    motorShare = 60,
    valMotor = { base = 5500, modPct = 0.20, turbo = 3000 },

    -- ===================== MINIGAME DE CORTE (por peça) =====================
    -- len = duração da linha (segundos) · tol = altura da faixa de tolerância (fração)
    corte = {
      d0 = { len = 6.0, tol = 0.16 }, d1 = { len = 6.0, tol = 0.16 },
      d2 = { len = 6.0, tol = 0.16 }, d3 = { len = 6.0, tol = 0.16 },
      trunk = { len = 8.0, tol = 0.13 },
      hood = { len = 10.0, tol = 0.11 },
      tentativas = 3,       -- máximo de tentativas por peça
      minQualidade = 40,    -- qualidade forçada depois de esgotar as tentativas
      limpa = 90,           -- 90–100 = corte limpo
      irregular = 60,       -- 60–89 = corte irregular
    },

    -- ===================== EXPERIÊNCIA COMPARTILHADA POR FAC =====================
    -- Cada desmanche concluído concede exatamente 1 EXP ao total da fac.
    -- Cada nível da fac acrescenta 1% ao pagamento final da sessão.
    xp = {
      xpPerChop = 1,
      req = { 25, 60, 150, 240, 360, 500, 770, 900, 1300 },
      growth = 1.35, -- requisito por nível após a tabela
      bonusPorLevel = 0.01,
    },
  },

  general = {
    prepTimeSec = 15,        -- contagem de preparação
    zoneRadius = 4.0,        -- raio do círculo dourado da zona (o roxo fica 20cm maior)
    zoneRadiusAir = 12.0,    -- raio da zona AÉREA (helicópteros/aviões)
    maxParticipants = 4,
    interactDist = 2.0,
    stepTimeoutSec = 300,    -- tempo máximo por etapa
    chopJob = 'chopshop',    -- TRABALHO do desmanche (adaptável ao framework:
                             -- job no QBCore/Qbox/ESX, grupo no vRP; editável no painel)
    blips = true,
    notifications = true,
    logs = true,
    language = 'pt-BR',
  },
}

-- Definições dos pontos para a interface (id, rótulo, tipo)
VCS.POINTS = {
  { id = 'posVeiculo',    label = 'Zona de início (posicione o veículo)',        kind = 'world' },
  { id = 'posVeiculoAir', label = 'Zona de início AÉREA (helicópteros/aviões)', kind = 'world' },
  { id = 'bancada',      label = 'Bancada de ferramentas',              kind = 'world' },
  { id = 'rodasStore',   label = 'Armazenamento das rodas',             kind = 'world' },
  { id = 'motorStore',   label = 'Armazenamento do motor',              kind = 'world' },
}

-- ============================ HOOKS DE INTEGRAÇÃO (server) ============================
-- STANDALONE: o pagamento ÚNICO do piloto usa o livro-caixa interno (data/money.json).
-- Para integrar QBCore/ESX/vRP (dinheiro real, itens, XP próprio), defina UMA função:
--   VCS.Hooks.recompensa = function(source, valor, metodo)
--     -- Exemplo QBCore:
--     -- local QBCore = exports['qb-core']:GetCoreObject()
--     -- local Player = QBCore.Functions.GetPlayer(source)
--     -- if Player then Player.Functions.AddMoney(metodo or 'cash', valor, 'VOID CHOP SHOP') end
--     return true -- true = você tratou (o livro-caixa interno NÃO é usado)
--   end
-- Deixe nil para usar o comportamento padrão standalone.
VCS.Hooks = { recompensa = nil }
