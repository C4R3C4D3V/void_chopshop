--------------------------------------------------------------------
-- VOID CHOP SHOP — Fase 3 (server): DESMANCHE PARALELO por tarefas
-- Ao fim da preparação TODAS as tarefas ficam disponíveis ao mesmo
-- tempo; cada membro escolhe o que fazer e a ordem (realista):
--   · CHAVE (item configurável) → desmonta RODAS e solta o MOTOR
--   · MAÇARICO → corta PORTAS, CAPÔ e PORTA-MALA
--   · tudo que sai do carro vira item nas MÃOS do jogador →
--     rodas e peças vão ao ARMAZENAMENTO; o MOTOR é levado NA MÃO (carry_box)
--     locomover o motor NÃO exige a chave — qualquer membro leva)
-- Pagamento por tarefa, calculado SÓ no servidor. Quando rodas +
-- peças + motor estiverem armazenados, o veículo é removido.
-- Config vem de VCS_PERSIST (data/data.json).
--------------------------------------------------------------------
local RES = GetCurrentResourceName()

local steps = {}    -- [netId] = estado (ver stepStart)
local lastAct = {}  -- throttle por jogador
local toolOwned = {} -- [src] = 'wrench' | 'torch' — a ferramenta É DO PLAYER:
                     -- pega na bancada uma vez e continua na mão entre sessões
local errorLogAt = {} -- throttle dos erros repetidos nos loops do cliente

local cfg = nil
local function reloadCfg()
  cfg = VCS_PERSIST.load()
end

local function P(name)
  local p = cfg and cfg.points and cfg.points[name]
  if not p or not p.x then return nil end
  return vector3(p.x, p.y, p.z)
end

-- ponto DA FAC da sessão (fallback: pontos legados)
local function Pf(netId, name)
  local facId = netId and steps[netId] and steps[netId].facId
  local p = (facId and VCS.facPts) and VCS.facPts(facId, name) or nil
  if not (p and p.x) then p = cfg and cfg.points and cfg.points[name] end
  if not p or not p.x then return nil end
  return vector3(p.x, p.y, p.z)
end

local function facPtsTablePublic(facId)
  local f = facId and cfg.facs and cfg.facs[facId]
  local out = {}
  if f and type(f.points) == 'table' then
    for k, v in pairs(f.points) do
      if type(v) == 'table' and v.x then out[k] = { x = v.x, y = v.y, z = v.z, h = v.h or 0 } end
    end
  end
  return out
end

local function notify(src, msg)
  TriggerClientEvent('chop:client:notify', src, msg)
end

-- HUD somente para QUEM ESTÁ DESMANDANDO (participantes da sessão)
local members = {} -- [netId] = { [src] = true }
local function targets(netId)
  local t, seen = {}, {}
  local sessionMembers = VCS.participants and VCS.participants(netId) or nil
  for _, mem in ipairs({ sessionMembers or {}, members[netId] or {} }) do
    for p in pairs(mem) do
      if GetPlayerName(p) and not seen[p] then t[#t + 1] = p; seen[p] = true end
    end
  end
  return t
end

local function sendSession(netId, eventName, payload)
  for _, dst in ipairs(targets(netId)) do
    TriggerClientEvent(eventName, dst, payload)
  end
end

-- Efeitos visuais (rodas/peças/animações) também são enviados a observadores
-- próximos da carcaça. Isso não concede acesso ao estado nem às ações da sessão.
local function sendNearbyVisual(netId, eventName, payload)
  local seen = {}
  -- Participantes recebem o efeito mesmo que já tenham se afastado da carcaça.
  for _, dst in ipairs(targets(netId)) do
    TriggerClientEvent(eventName, dst, payload)
    seen[dst] = true
  end
  -- Observadores próximos veem apenas o efeito visual; a ação continua restrita
  -- aos participantes validados pelo servidor em stepAct.
  local veh = NetworkGetEntityFromNetworkId(netId)
  if not veh or veh == 0 or not DoesEntityExist(veh) or GetEntityType(veh) ~= 2 then return end
  local vpos = GetEntityCoords(veh)
  for _, playerId in ipairs(GetPlayers()) do
    local dst = tonumber(playerId)
    local ped = dst and GetPlayerPed(dst) or 0
    if dst and not seen[dst] and ped and ped ~= 0 and DoesEntityExist(ped)
      and #(GetEntityCoords(ped) - vpos) <= 120.0 then
      TriggerClientEvent(eventName, dst, payload)
    end
  end
end

local function clearSessionVisuals(netId, sessionState, recipients)
  local participants = {}
  for p in pairs(VCS.participants and VCS.participants(netId) or {}) do participants[p] = true end
  for p in pairs(members[netId] or {}) do participants[p] = true end
  for p in pairs(sessionState and sessionState.carrying or {}) do participants[p] = true end
  for p in pairs(sessionState and sessionState.tool or {}) do participants[p] = true end
  local visualRecipients, visualSeen = {}, {}
  for _, dst in ipairs(recipients or {}) do
    if GetPlayerName(dst) and not visualSeen[dst] then
      visualRecipients[#visualRecipients + 1] = dst
      visualSeen[dst] = true
    end
  end
  local veh = NetworkGetEntityFromNetworkId(netId)
  if veh and veh ~= 0 and DoesEntityExist(veh) and GetEntityType(veh) == 2 then
    local vpos = GetEntityCoords(veh)
    for _, playerId in ipairs(GetPlayers()) do
      local dst = tonumber(playerId)
      local ped = dst and GetPlayerPed(dst) or 0
      if dst and not visualSeen[dst] and ped and ped ~= 0 and DoesEntityExist(ped)
        and #(GetEntityCoords(ped) - vpos) <= 120.0 then
        visualRecipients[#visualRecipients + 1] = dst
        visualSeen[dst] = true
      end
    end
  end
  for _, dst in ipairs(visualRecipients) do
    TriggerClientEvent('chop:client:sessionVisualClear', dst, { netId = netId })
    for player in pairs(participants) do
      if GetPlayerName(player) then
        -- A FERRAMENTA fica com o player no fim da sessão (só devolve na bancada)
        local held = (sessionState and sessionState.tool and sessionState.tool[player])
          or (sessionState and sessionState.wrench and sessionState.wrench[player] and 'wrench')
          or (sessionState and sessionState.torch and sessionState.torch[player] and 'torch')
          or toolOwned[player]
        TriggerClientEvent('chop:client:toolCarry', dst, { netId = netId, player = player, tool = held })
        TriggerClientEvent('chop:client:partCarry', dst, { netId = netId, player = player, part = nil })
        TriggerClientEvent('chop:client:wheelCarry', dst, { netId = netId, player = player, on = false })
        TriggerClientEvent('chop:client:pedAnimStop', dst, { player = player, netId = netId })
      end
    end
  end
end

local function push(netId)
  local s = steps[netId]
  if not s then return end
  local sessionParticipants = VCS.participants and VCS.participants(netId) or nil
  if sessionParticipants then
    members[netId] = members[netId] or {}
    for p in pairs(sessionParticipants) do members[netId][p] = true end
  end
  local partLocks = {}
  local lockNow = GetGameTimer()
  for key, lock in pairs(s.partLocks or {}) do
    if type(lock) == 'table' and tonumber(lock.expires) and lock.expires > lockNow then
      partLocks[key] = true
    else
      s.partLocks[key] = nil
    end
  end
  local wrenchActive, torchActive = false, false
  for player in pairs(sessionParticipants or members[netId] or {}) do
    if (s.wrench and s.wrench[player]) or (s.tool and s.tool[player] == 'wrench') then wrenchActive = true end
    if (s.torch and s.torch[player]) or (s.tool and s.tool[player] == 'torch') then torchActive = true end
  end
  for _, dst in ipairs(targets(netId)) do
    local heldTool = s.tool and s.tool[dst] or nil
    -- As flags e o visual podem divergir depois de wheel/cut; a bancada e o HUD
    -- devem refletir o estado autoritativo para permitir devolver corretamente.
    if s.wrench and s.wrench[dst] then heldTool = 'wrench'
    elseif s.torch and s.torch[dst] then heldTool = 'torch' end
    TriggerClientEvent('chop:client:stepSync', dst, {
      netId = netId, wheels = s.wheels, ground = s.ground,
      facId = s.facId, participants = (VCS.participants and VCS.participants(netId)) or {},
      step = 'active',
      facPoints = (VCS.facPts and s.facId) and facPtsTablePublic(s.facId) or nil,
      deposited = s.deposited, parts = s.parts, partLocks = partLocks, partsDep = s.partsDep,
      partsTotal = s.partsTotal or 0, wheelIndices = s.wheelIndices or {},
      hasHood = (s.est and s.est.availableParts and s.est.availableParts['hood']) == true,
      hasEngine = s.hasEngine ~= false,
      -- v2.4.19: engineRear + availableParts sincronizados — o cliente precisa
      -- saber se o motor é TRASEIRO (acesso pela MALA) e quais peças o modelo
      -- tem (gate de acesso do motor)
      engineRear = s.engineRear == true,
      engineCount = s.engineCount or 1, enginesDone = s.enginesDone or 0,
      engineCur = s.engineCur or 1, engineBones = s.engineBones,
      engineOut = s.engineOut, engineStored = s.engineStored,
      engineBy = s.engineBy,
      wrenchHeld = s.wrench[dst] == true, torchHeld = s.torch[dst] == true,
      carrying = s.carrying[dst] or nil,
      wheelCount = s.wheelCount or 4,
      toolHeld = heldTool,
      wrenchActive = wrenchActive, torchActive = torchActive,
      earned = s.earned or 0,
      estFull = s.est and {
        wheels = s.est.wheels, partsSum = s.est.partsSum,
        engine = s.est.engine, partsFull = s.est.partsFull, total = s.est.total,
        -- v2.4.19: peças do modelo no sync (gate de acesso do motor no cliente)
        availableParts = s.est.availableParts,
      } or nil,
    })
  end
  -- Status/placa somente para os participantes autorizados.
  sendSession(netId, 'chop:client:sessionStatus', {
    netId = netId, phase = 'active', facId = s.facId,
    wheelCount = s.wheelCount or 4,
    wheelIndices = s.wheelIndices or {},
    partsTotal = s.partsTotal or 0,
    hasEngine = s.hasEngine ~= false,
    engineRear = s.engineRear == true,
    engineCount = s.engineCount or 1, enginesDone = s.enginesDone or 0,
    engineCur = s.engineCur or 1, engineBones = s.engineBones,
    wheels = s.wheels, parts = s.parts,
    engineOut = s.engineOut, engineStored = s.engineStored,
    wrenchActive = wrenchActive, torchActive = torchActive,
    hasHood = (s.est and s.est.availableParts and s.est.availableParts['hood']) == true,
    est = s.est and s.est.total or nil,
    estFull = s.est and {
      wheels = s.est.wheels, partsSum = s.est.partsSum,
      engine = s.est.engine, partsFull = s.est.partsFull, total = s.est.total,
    } or nil,
    earned = s.earned or 0,
  })
  -- CHAVE/MAÇARICO na mão: TODOS os players veem (prop no ped do colega)
  -- se o player está CARREGANDO (roda/peça/motor), a ferramenta NÃO aparece
  -- junto — a mão dele está ocupada (visual coerente com a tela do dono)
  for tSrc, tTool in pairs(s.tool or {}) do
    if s.carrying and s.carrying[tSrc] then
      sendSession(netId, 'chop:client:toolCarry', { netId = netId, player = tSrc, tool = nil })
    else
      sendSession(netId, 'chop:client:toolCarry', { netId = netId, player = tSrc, tool = tTool })
    end
  end
end

local function cancel(netId)
  if steps[netId] then
    local recipients, seen = {}, {}
    local facId = steps[netId].facId
    local sessionParticipants = VCS.participants and VCS.participants(netId) or nil
    for p in pairs(sessionParticipants or members[netId] or {}) do
      if GetPlayerName(p) and not seen[p] then recipients[#recipients + 1] = p; seen[p] = true end
    end
    for p in pairs(members[netId] or {}) do
      if GetPlayerName(p) and not seen[p] then recipients[#recipients + 1] = p; seen[p] = true end
    end
    clearSessionVisuals(netId, steps[netId], recipients)
    steps[netId] = nil
    for _, dst in ipairs(recipients) do
      TriggerClientEvent('chop:client:stepSync', dst, { netId = netId, facId = facId, step = 'cancel' })
      TriggerClientEvent('chop:client:sessionClear', dst, { netId = netId })
      TriggerClientEvent('chop:client:sessionStatus', dst, { netId = netId, facId = facId, phase = 'none' })
    end
    members[netId] = nil
  end
end

AddEventHandler('onResourceStart', function(res)
  if res ~= RES then return end
  reloadCfg()
end)

-- cliente pede config + estado corrente (no boot e ao reabrir o recurso)
RegisterNetEvent('chop:server:stepRequest', function(netId)
  local src = source
  reloadCfg()
  local requestedNetId = type(netId) == 'number' and netId or nil
  if requestedNetId then
    local session = VCS.sessions and VCS.sessions[requestedNetId]
    if not session or not session.participants or not session.participants[src] then return end
  elseif not VCS.isChopper(src) then
    return
  end
  local pts = {}
  for k, v in pairs(cfg and cfg.points or {}) do
    if type(v) == 'table' and v.x then pts[k] = { x = v.x, y = v.y, z = v.z } end
  end
  local tools = cfg and cfg.tools or {}
  TriggerClientEvent('chop:client:stepCfg', src, {
    points = pts,
    partsPose = cfg.partsPose or {},
    engineHandPose = cfg.engineHandPose or { x = 0.10, y = 0.15, z = 0.30, rx = -135, ry = 290, rz = 0, sc = 0.8 },
    wrenchItem = cfg.wrenchItem or tools.wrenchItem or 'weapon_wrench',
    wrenchProp = 'prop_tool_wrench',
    torchModel = (tools.torch and tools.torch.model) or 'prop_tool_blowtorch',
    engineModel = (tools.engine and tools.engine.model) or 'prop_car_engine_01',
    exigeCavalete = (cfg.economy and cfg.economy.exigeCavalete) or false,
    distCavalete = (cfg.economy and cfg.economy.distCavalete) or 3.5,
    corte = (cfg.economy and cfg.economy.corte) or { tentativas = 3, minQualidade = 40, limpa = 90, irregular = 60 },
  })
  -- Só revela estado da sessão explicitamente solicitada e se o chamador participa.
  local st = type(netId) == 'number' and steps[netId] or nil
  local participants = st and VCS.participants and VCS.participants(netId) or nil
  if st and participants and participants[src] then
    members[netId] = members[netId] or {}
    members[netId][src] = true
    push(netId)
  end
end)

-- RE-SYNC AUTOMÁTICO: a cada 3s reenvia o estado das sessões ativas
-- (cura qualquer dessincronização de estado no client — ex.: [E] depositar sumido)
CreateThread(function()
  while true do
    Wait(3000)
    for netId, st in pairs(steps) do
      local ok, err = pcall(push, netId)
      if not ok then logStepError('push falhou', err) end
    end
  end
end)

RegisterNetEvent('chop:server:stepCancel', function(netId)
  local src = source
  if steps[netId] and VCS.logEvent then
    VCS.logEvent(src, 'CANCELOU a sessão do ' .. tostring(steps[netId].model or netId))
  end
  local s = type(netId) == 'number' and steps[netId] or nil
  if not s or not members[netId] or not members[netId][src] then return end
  if s.pilot ~= src then return end
  cancel(netId)
  if VCS.cancelSession then VCS.cancelSession(netId) end
end)

-- início das etapas: o cliente chama automaticamente quando a contagem
-- acaba (o personagem sai do carro sozinho — sem "[E] sair do carro")
RegisterNetEvent('chop:server:stepStart', function(netId, wc, dc)
  local src = source
  if type(netId) ~= 'number' then return end
  if steps[netId] then return end
  local ses0 = VCS.sessions and VCS.sessions[netId] or nil
  if not ses0 or ses0.phase ~= 'active' or not ses0.participants or not ses0.participants[src] then return end
  local veh = NetworkGetEntityFromNetworkId(netId)
  if not veh or veh == 0 or GetEntityType(veh) ~= 2 then return end
  -- FACS: a sessão pertence à fac do piloto (zona é a DELE)
  local facId = ses0.facId
  -- facPts devolve TABELA {x,y,z,h} — converter para vector3 (era a causa do
  -- "unsupported operation on a vector value" que matava TODAS as etapas)
  local z, za = P('posVeiculo'), P('posVeiculoAir')
  local ft = VCS.facPts and VCS.facPts(facId, 'posVeiculo') or nil
  if ft and ft.x then z = vector3(ft.x, ft.y, ft.z) end
  local fat = VCS.facPts and VCS.facPts(facId, 'posVeiculoAir') or nil
  if fat and fat.x then za = vector3(fat.x, fat.y, fat.z) end
  if not z and not za then notify(src, '~r~Zona de desmanche não configurada.'); return end
  local maxD = ((cfg and cfg.general and cfg.general.zoneRadius) or 4.0) + 6.0
  local maxDA = ((cfg and cfg.general and cfg.general.zoneRadiusAir) or 12.0) + 8.0
  local vpos = GetEntityCoords(veh)
  local okZone = (z and #(vpos - z) <= maxD) or (za and #(vpos - za) <= maxDA)
  if not okZone then
    notify(src, '~r~Veículo fora da zona de desmanche desta fac. Posicione-o no ponto da fac.')
    return
  end
  -- por segurança: fora do veículo e perto da carcaça (validado no servidor)
  local ped = GetPlayerPed(src)
  local inSeat = false
  for seat = -1, 8 do
    if GetPedInVehicleSeat(veh, seat) == ped then inSeat = true; break end
  end
  if #(GetEntityCoords(ped) - GetEntityCoords(veh)) > 12.0 then
    notify(src, '~r~Aproxime-se do veículo para iniciar as etapas.')
    return
  end
  if inSeat then
    notify(src, '~r~Saia do veículo para começar as etapas do desmanche.')
    return
  end
  -- Valores de rodas/portas vêm da sessão calculada no servidor; não confia nos parâmetros do client.
  local ses = ses0
  wc = tonumber(ses.wheelCount) or 4
  dc = tonumber(ses.est and ses.est.doorCount) or 4
  wc = math.floor(math.max(0, math.min(8, wc)))
  dc = math.floor(math.max(0, math.min(4, dc)))
  steps[netId] = {
    wheels = {}, -- mapa dinâmico: [i+1] = true quando removida
    parts = {}, -- mapa dinâmico: hood/trunk/d0..d3 conforme o carro
    ground = 0, deposited = 0, partsDep = 0,
    engineOut = false, engineStored = false, engineBy = nil, engineQual = 100,
    -- v2.3.0 CLASSES: motor MÚLTIPLO (náutico 2-4 · aéreo 2-6 · terrestre 1) —
    -- fluxo ITERATIVO: solta → entrega → o próximo motor fica disponível.
    engineCount = math.floor(math.max(1, math.min(6, tonumber(ses.engineCount) or 1))),
    enginesDone = 0, engineCur = 1,
    engineBones = type(ses.engineBones) == 'table' and ses.engineBones or nil,
    -- v2.4.28 (RAIZ do bug do motor: esta tabela NUNCA copiava engineRear —
    -- o sync mandava false e o cliente usava 'hood' mesmo em motor TRASEIRO;
    -- prova do dono: servidor decidiu TRASEIRO mas o F8 mostrava acess=hood)
    engineRear = ses and ses.engineRear == true or false,
    partLocks = {}, hasEngine = ses.hasEngine ~= false,
    wheelCount = wc,
    wheelIndices = type(ses.wheelIndices) == 'table' and ses.wheelIndices or {},
    doorCount = dc,
    pilot = ses and ses.pilot or src,
    est = ses and ses.est or nil,
    base = ses and ses.base or nil,
    t0 = os.time(),
    facId = facId,
    qual = {}, attempts = {}, earned = 0,
    -- MOTO: só RODAS + MOTOR (sem peças de maçarico)
    partsTotal = ses and ses.est and ses.est.partsTotal or (dc + 2),
    wrench = {}, torch = {}, tool = {}, carrying = {},
  }
  if VCS.logEvent then
    local okN, modelName = pcall(GetDisplayNameFromVehicleModel, GetEntityModel(veh))
    VCS.logEvent(src, ('INICIOU sessão de desmanche: %s (rodas %d · peças %d)'):format(
      tostring(okN and modelName or netId), wc, (ses and ses.est and ses.est.partsTotal) or (dc + 2)))
  end
  -- HUD para todos os participantes da operação (o iniciante + quem entrou)
  local mem = VCS.participants and VCS.participants(netId) or nil
  members[netId] = {}
  if mem then
    for p in pairs(mem) do members[netId][p] = true end
  end
  members[netId][src] = true
  -- FERRAMENTA É DO PLAYER: quem já pegou chave/maçarico em outra sessão
  -- entra nesta com a ferramenta na mão (estado + visual sincronizados)
  do
    local owned = toolOwned[src]
    if owned == 'wrench' then s.wrench[src] = true; s.tool[src] = 'wrench'
    elseif owned == 'torch' then s.torch[src] = true; s.tool[src] = 'torch' end
  end
  -- envia config/pontos ao client (bancada, storage) — sem isso o HUD não desenha
  do
    local pts = {}
    for k, v in pairs(cfg and cfg.points or {}) do
      if type(v) == 'table' and v.x then pts[k] = { x = v.x, y = v.y, z = v.z } end
    end
    local tools = cfg and cfg.tools or {}
    local stepCfgPayload = {
      points = pts,
      partsPose = cfg.partsPose or {},
      engineHandPose = cfg.engineHandPose or { x = 0.10, y = 0.15, z = 0.30, rx = -135, ry = 290, rz = 0, sc = 0.8 },
      wrenchItem = cfg.wrenchItem or tools.wrenchItem or 'weapon_wrench',
      wrenchProp = 'prop_tool_wrench',
      torchModel = (tools.torch and tools.torch.model) or 'prop_tool_blowtorch',
      engineModel = (tools.engine and tools.engine.model) or 'prop_car_engine_01',
      -- mapa DEFINITIVO por modelo (cravado). PROVA REAL do native (console
      -- do dono, v2.3.4): arrancou native 1 e a roda caiu no lado DIREITO
      -- (X=+0.82) com alvo na ESQUERDA; depois arrancou native 0 e caiu na
      -- esquerda (CALIBRADO lado verificado 0->0); native 3 = traseira
      -- direita (3->3 verificado). Ou seja: no toros a ordem do native É a
      -- ordem visual — mapa IDENTIDADE (0->0, 1->1, 2->2, 3->3). A antiga
      -- 'frente invertida' vinha do AVALIA de bones, que mente.
      -- Slots do marcador: 0=FL,1=FR,2=LR,3=RR
      -- CRAVADO VENCE o aprendizado persistido.
      -- v2.3.1: OFFSETS DE RODA POR MODELO (a verdade do DONO, /rodaponto) —
      -- vence bones e geometria no client; grava no data.json (persistente)
      wheelPosMap = (type(cfg.wheelPosMap) == 'table' and cfg.wheelPosMap) or {},
      wheelIdxMap = (function()
        local CRAVED = { toros = { ['0'] = 0, ['1'] = 1, ['2'] = 2, ['3'] = 3 } }
        if type(cfg) == 'table' and type(cfg.wheelIdxMap) == 'table' then
          for m, t in pairs(cfg.wheelIdxMap) do
            if not CRAVED[m] and type(t) == 'table' then CRAVED[m] = t end
          end
        end
        return CRAVED
      end)(),
      -- v2.4.53: troca de EIXO meio<->traseira por modelo (verdade do dono, /rodaxle)
      wheelAxleSwap = (type(cfg.wheelAxleSwap) == 'table' and cfg.wheelAxleSwap) or {},
      exigeCavalete = (cfg.economy and cfg.economy.exigeCavalete) or false,
      distCavalete = (cfg.economy and cfg.economy.distCavalete) or 3.5,
      corte = (cfg.economy and cfg.economy.corte) or { tentativas = 3, minQualidade = 40, limpa = 90, irregular = 60 },
      torchOffset = (tools.torch and tools.torch.offset) or nil,
      torchCutOffset = (tools.torch and tools.torch.cutOffset) or nil,
    }
    for m in pairs(members[netId]) do
      TriggerClientEvent('chop:client:stepCfg', m, stepCfgPayload)
    end
  end
  push(netId)
end)

local function nearPed(src, point, maxD)
  if not point then return false end
  return #(GetEntityCoords(GetPlayerPed(src)) - point) <= (maxD or 3.5)
end

-- o jogador tem o item/arma da chave de roda? (item configurável no painel)
local function hasItem(src, item)
  if not item or item == '' or item == 'none' then return true end -- livre
  local okQ, QBCore = pcall(function() return exports['qb-core']:GetCoreObject() end)
  if okQ and type(QBCore) == 'table' and QBCore.Functions and QBCore.Functions.GetPlayer then
    local p = QBCore.Functions.GetPlayer(src)
    if not p then return false end
    if p.Functions and p.Functions.GetItemByName then return p.Functions.GetItemByName(item) ~= nil end
    local okI, found = pcall(function() return exports['qb-inventory']:GetItemByName(src, item) end)
    if okI then return found ~= nil end
    return false
  end
  local okX, qbx = pcall(function() return exports['qbx_core']:GetPlayer(src) end)
  if okX and type(qbx) == 'table' then
    local items = qbx.PlayerData and qbx.PlayerData.items
    if type(items) == 'table' then
      for _, entry in pairs(items) do
        if type(entry) == 'table' and entry.name == item and (tonumber(entry.amount) or 0) > 0 then return true end
      end
      return false
    end
    return false
  end
  local okE, ESX = pcall(function() return exports['es_extended']:getSharedObject() end)
  if okE and type(ESX) == 'table' and ESX.GetPlayerFromId then
    local x = ESX.GetPlayerFromId(src)
    if x and x.getInventoryItem then
      local found = x.getInventoryItem(item)
      return found ~= nil and (tonumber(found.count or found.amount) or 0) > 0
    end
    return false
  end
  -- Standalone não possui inventário integrado; mantém a compatibilidade.
  if VCS.Framework and VCS.Framework.detected and #VCS.Framework.detected > 0 then return false end
  return true
end

-- ANIMAÇÃO sincronizada apenas com membros autorizados da sessão.
RegisterNetEvent('chop:server:pedAnim', function(dict, clip, dur, flag, netId)
  local src = source
  if type(dict) ~= 'string' or #dict > 128 or type(clip) ~= 'string' or #clip > 128 then return end
  local s = type(netId) == 'number' and steps[netId] or nil
  if not s or not members[netId] or not members[netId][src] then return end
  local session = VCS.sessions and VCS.sessions[netId]
  if not session or session.phase ~= 'active' or not session.participants or not session.participants[src] then return end
  sendNearbyVisual(netId, 'chop:client:pedAnim', { player = src, netId = netId, dict = dict, clip = clip, dur = tonumber(dur) or -1, flag = tonumber(flag) or 1 })
end)

RegisterNetEvent('chop:server:pedAnimStop', function(netId)
  local src = source
  local s = type(netId) == 'number' and steps[netId] or nil
  local session = VCS.sessions and VCS.sessions[netId]
  if s and session and session.phase == 'active' and session.participants and session.participants[src]
    and members[netId] and members[netId][src] then
    sendNearbyVisual(netId, 'chop:client:pedAnimStop', { player = src, netId = netId })
  end
end)

-- aviso de minigame do motor aberto (validação real acontece no stepAct 'engine')
RegisterNetEvent('chop:server:minigameOpen', function()
end)

-- v2.4.13: BATERIA REMOVIDA (decisão do dono) — o índice 6 não existe mais
local PART_KEYS = { [0] = 'd0', [1] = 'd1', [2] = 'd2', [3] = 'd3', [4] = 'hood', [5] = 'trunk' }
local PART_LABEL = { hood = 'CAPÔ', trunk = 'PORTA-MALA', d0 = 'PORTA', d1 = 'PORTA', d2 = 'PORTA', d3 = 'PORTA' }
-- v2.4.5 CORES nos níveis de corte (decisão do dono):
-- 40-59 VERMELHO (danificada) · 60-89 AMARELO (irregular) ·
-- 90-99 VERDE (limpo) · 100 ROXO (perfeito) — faixas do config economia.corte
local function qualColor(q)
  q = tonumber(q) or 0
  local cqL = (cfg and cfg.economy and cfg.economy.corte) or {}
  if q >= 100 then return '~p~' end
  if q >= (tonumber(cqL.limpa) or 90) then return '~g~' end
  if q >= (tonumber(cqL.irregular) or 60) then return '~y~' end
  return '~r~'
end

local function sendCutReservation(src, netId, idx, granted, reason)
  TriggerClientEvent('chop:client:cutReserveResult', src, {
    netId = netId, idx = idx, granted = granted == true, reason = reason,
  })
end

RegisterNetEvent('chop:server:cutReserve', function(netId, rawIdx)
  local src = source
  local idx = tonumber(rawIdx)
  local s = type(netId) == 'number' and steps[netId] or nil
  local session = type(netId) == 'number' and VCS.sessions and VCS.sessions[netId] or nil
  local key = idx and idx == math.floor(idx) and PART_KEYS[idx] or nil
  local function deny(reason) sendCutReservation(src, netId, rawIdx, false, reason) end
  if not s or not session or session.phase ~= 'active' or not session.participants or not session.participants[src]
    or not members[netId] or not members[netId][src] then
    deny('Sessão de desmanche indisponível.'); return
  end
  if not key or s.parts[key] or not (s.est and s.est.availableParts and s.est.availableParts[key]) then
    deny('Esta peça não está disponível para corte.'); return
  end
  if not (s.torch[src] or s.tool[src] == 'torch') or s.carrying[src] then
    deny('Pegue o maçarico e mantenha as mãos livres.'); return
  end
  local veh = NetworkGetEntityFromNetworkId(netId)
  local ped = GetPlayerPed(src)
  if not veh or veh == 0 or GetEntityType(veh) ~= 2 or not ped or ped == 0 or not DoesEntityExist(ped)
    or #(GetEntityCoords(ped) - GetEntityCoords(veh)) > 6.0 then
    deny('Fique junto ao veículo para cortar a peça.'); return
  end
  local now = GetGameTimer()
  s.partLocks = s.partLocks or {}
  for lockedKey, lock in pairs(s.partLocks) do
    if type(lock) ~= 'table' or not tonumber(lock.expires) or lock.expires <= now then
      s.partLocks[lockedKey] = nil
    elseif lock.src == src and lockedKey ~= key then
      deny('Você já está cortando outra peça.'); return
    end
  end
  local lock = s.partLocks[key]
  if lock and lock.src ~= src then
    deny('Outro participante já está cortando essa peça.'); return
  end
  s.partLocks[key] = { src = src, expires = now + 120000 }
  sendCutReservation(src, netId, idx, true)
  push(netId)
end)

RegisterNetEvent('chop:server:cutRelease', function(netId, rawIdx)
  local src = source
  local idx = tonumber(rawIdx)
  local key = idx and idx == math.floor(idx) and PART_KEYS[idx] or nil
  local s = type(netId) == 'number' and steps[netId] or nil
  local lock = s and key and s.partLocks and s.partLocks[key]
  if lock and lock.src == src then
    s.partLocks[key] = nil
    push(netId)
  end
end)

-- pagamento por tarefa (servidor calcula; cliente nunca envia valores)
-- PAGAMENTO ÚNICO no fim (piloto): durante a operação só AVISO de estoque
local function taskNotify(src, what)
  notify(src, ('~b~%s'):format(what))
end

local function logStepError(kind, err)
  local now = GetGameTimer()
  if now - (errorLogAt[kind] or 0) < 10000 then return end
  errorLogAt[kind] = now
  print(('^1[VCS] %s: %s^7'):format(kind, tostring(err)))
end

-- desmanche concluído: carro some e a operação encerra
local function finalize(netId, finalActor)
  local s = steps[netId]
  if not s then return end
  local veh = NetworkGetEntityFromNetworkId(netId)
  -- Só o autor da última ação recebe a saída local; demais participantes não
  -- recebem coordenadas nem são reposicionados.
  if finalActor and GetPlayerName(finalActor) and veh and veh ~= 0 then
    local minDim, maxDim
    pcall(function() minDim, maxDim = GetModelDimensions(GetEntityModel(veh)) end)
    local minX = tonumber(minDim and minDim.x) or -1.0
    local maxX = tonumber(maxDim and maxDim.x) or 1.0
    local side = -1
    local ped = GetPlayerPed(finalActor)
    if ped and ped ~= 0 and DoesEntityExist(ped) then
      local pc = GetEntityCoords(ped)
      local okOffset, localPos = pcall(GetOffsetFromEntityGivenWorldCoords, veh, pc.x, pc.y, pc.z)
      if okOffset and localPos then side = localPos.x >= 0.0 and 1 or -1 end
    end
    local xOffset = side > 0 and (maxX + 0.5) or (minX - 0.5)
    local target
    pcall(function() target = GetOffsetFromEntityInWorldCoords(veh, xOffset, 0.0, 0.0) end)
    local heading = 0.0
    pcall(function() heading = GetEntityHeading(veh) end)
    if not target then
      local vpos = GetEntityCoords(veh)
      local rad = math.rad(heading)
      target = { x = vpos.x + math.cos(rad) * xOffset, y = vpos.y - math.sin(rad) * xOffset, z = vpos.z }
    end
    if target then
      TriggerClientEvent('chop:client:finalExit', finalActor, {
        netId = netId, x = target.x, y = target.y, z = target.z,
        heading = heading, side = side,
      })
      if Cfg and Cfg.general and Cfg.general.logs then
        print(('^3[VCS] finalExit -> %s @ %.2f,%.2f,%.2f (side %d)^7'):format(
          GetPlayerName(finalActor) or '?', target.x, target.y, target.z, side))
      end
    else
      print('^1[VCS] finalExit: target INVALIDO (nao teleporta)^7')
    end
  end
  -- Guarda os membros e limpa os efeitos de observadores antes de remover a carcaça.
  local recipients, seen = {}, {}
  local sessionParticipants = VCS.participants and VCS.participants(netId) or nil
  for p in pairs(sessionParticipants or members[netId] or {}) do
    if GetPlayerName(p) and not seen[p] then recipients[#recipients + 1] = p; seen[p] = true end
  end
  for p in pairs(members[netId] or {}) do
    if GetPlayerName(p) and not seen[p] then recipients[#recipients + 1] = p; seen[p] = true end
  end
  clearSessionVisuals(netId, s, recipients)
  if veh and veh ~= 0 then
    pcall(SetEntityAsMissionEntity, veh, true, true)
    pcall(DeleteEntity, veh)
  end
  steps[netId] = nil
  if VCS.finishSession then VCS.finishSession(netId)
  elseif VCS.sessions then VCS.sessions[netId] = nil end

  -- ==================== PAGAMENTO FINAL ÚNICO (PILOTO) ====================
  local pilot = s.pilot
  if pilot and GetPlayerName(pilot) then
    local reloadOk, reloadErr = pcall(reloadCfg) -- lê método de pagamento e XP persistida
    if not reloadOk then logStepError('reload antes do pagamento falhou', reloadErr) end
    local econ = (cfg and cfg.economy) or {}
    local est = s.est or {}
    local partsSum = tonumber(est.partsSum) or 0
    -- v2.4.4 (decisão do dono): SEM os 90% — pagamento FINAL = o SALDO
    -- (total da estimativa − o que os depósitos já creditaram, com a
    -- qualidade do corte já aplicada em cada peça/motor).
    local total = tonumber(est.total) or ((est.car or 0) + (est.wheels or 0) + partsSum + (est.engine or 0))
    local earnedAlready = tonumber(s.earned) or 0
    local pay = math.max(0, math.floor(total) - earnedAlready)
    -- XP: FAC (compartilhada, requisitos escalados pelos membros setados)
    -- + PESSOAL (individual, +1 EXP por desmanche para cada participante).
    -- UMA ÚNICA gravação para os dois (otimização do disco).
    local facId = s.facId
    local facKey = facId or '_global'
    cfg = type(cfg) == 'table' and cfg or (VCS.Defaults or {})
    cfg.facXp = type(cfg.facXp) == 'table' and cfg.facXp or {}
    cfg.playerXp = type(cfg.playerXp) == 'table' and cfg.playerXp or {}
    local oldExp = math.max(0, math.floor(tonumber(cfg.facXp[facKey]) or 0))
    local oldLvl = (VCS.levelFromExp and VCS.levelFromExp(oldExp, facId)) or 0
    local expTotal, xpSaved = oldExp, false
    local persUpdate = {} -- [src] = { key, old, new }
    if reloadOk then
      expTotal = oldExp + 1
      cfg.facXp[facKey] = expTotal
      -- +1 EXP PESSOAL para cada participante da sessão (identidade real)
      for _, pp in ipairs(recipients) do
        local idents = (VCS.playerIdents and VCS.playerIdents(pp)) or {}
        local key = idents[1] or ('src:' .. tostring(pp))
        local pe = math.max(0, math.floor(tonumber(cfg.playerXp[key]) or 0))
        persUpdate[pp] = { key = key, old = pe, new = pe + 1 }
        cfg.playerXp[key] = pe + 1
      end
      local saveCallOk, saved = pcall(VCS_PERSIST.save, cfg)
      xpSaved = saveCallOk and saved == true
      if not xpSaved then
        cfg.facXp[facKey] = oldExp
        expTotal = oldExp
        for srcP, up in pairs(persUpdate) do cfg.playerXp[up.key] = up.old; persUpdate[srcP] = nil end
        print('^1[VCS] Falha ao persistir a XP (fac + pessoal); mantendo os totais anteriores.^7')
      end
    else
      print('^1[VCS] XP (fac/pessoal) não alterada: falha ao recarregar a configuração.^7')
    end
    local newLvl, rest, req = 0, 0, 1
    if VCS.levelFromExp then newLvl, rest, req = VCS.levelFromExp(expTotal, facId) end
    local facPct = (VCS.bonusPctForLevel and VCS.bonusPctForLevel(newLvl)) or newLvl
    -- BÔNUS PESSOAL do piloto (quem recebe o pagamento)
    local pUp = persUpdate[pilot]
    local pExpNew = pUp and pUp.new or 0
    local persLvl = (VCS.levelFromExp and VCS.levelFromExp(pExpNew, nil)) or 0
    local persPct = (VCS.bonusPctForLevel and VCS.bonusPctForLevel(persLvl)) or persLvl
    -- v2.3.9 BÔNUS DE TUNAGEM: +0,5% por nível de tuning do veículo
    -- (motor LSC 0-3 + roda LSC 0-7 = até 10 níveis = +5% no total)
    local tunLvl = math.max(0, math.floor(tonumber(s.tuningLvl) or 0))
    local tunPct = math.floor(tunLvl * 0.5 * 10) / 10
    local totalBonusPct = facPct + persPct + tunPct
    pay = math.floor(pay * (1.0 + totalBonusPct / 100.0))
    if pay > 0 then
      -- v2.4.47 (dono: 3 formas): mão (cash) · banco (bank) · sujo (dirty)
      local method = (econ.payoutMethod == 'dirty' or econ.payoutMethod == 'bank') and econ.payoutMethod or 'cash'
      local payCallOk, payResult, info = pcall(VCS.pay, pilot, pay, method, econ.dirtyMoneyItem)
      local okPay = payCallOk and payResult == true
      if not payCallOk then info = payResult end
      local label = ({ cash = 'dinheiro em mãos', bank = 'banco', dirty = 'dinheiro sujo' })[method] or 'pagamento'
      if okPay then
        notify(pilot, ('~g~PAGAMENTO FINAL: ~y~$%s~g~ (%s)'):format(pay, label))
        -- v2.4.1 (decisão do dono): PAGAMENTO ANIMADO estilo GTA —
        -- o valor SOBE no formato do heist e mostra o TOTAL no fim
        TriggerClientEvent('chop:client:payTicker', pilot, {
          items = {
            { l = 'CARCAÇA',  v = tonumber(est.car) or 0 },
            { l = 'RODAS',    v = tonumber(est.wheels) or 0 },
            { l = 'PEÇAS',    v = partsSum },
            { l = 'MOTOR',    v = tonumber(est.engine) or 0 },
          },
          bonuses = {
            { l = 'BÔNUS FAC', p = facPct },
            { l = 'SEU NÍVEL', p = persPct },
            { l = 'TUNAGEM',   p = tunPct },
          },
          total = math.floor(total),
          saldo = pay,
          credited = earnedAlready,
        })
      else
        print(('^1[VCS] Falha no pagamento do piloto %s: %s^7'):format(tostring(pilot), tostring(info)))
        -- v2.4.47 (regra 16): o MOTIVO aparece na tela, nunca silêncio
        notify(pilot, ('~r~Falha no pagamento (%s): ~w~%s'):format(
          econ.payoutMethod == 'dirty' and 'sujo' or econ.payoutMethod == 'bank' and 'banco' or 'mão',
          tostring(info or 'desconhecida')))
      end
      if xpSaved then
        notify(pilot, ('~w~XP FAC: ~y~+1~w~ · total %d · nível %d (bônus +%d%% p/ todos)'):format(expTotal, newLvl, facPct))
        notify(pilot, ('~w~XP PESSOAL: ~y~+1~w~ · total %d · nível %d (bônus +%d%% só seu)'):format(pExpNew, persLvl, persPct))
      else
        notify(pilot, '~r~XP (fac/pessoal) não foi salva; avise um administrador.')
      end
      -- A XP é COMPARTILHADA: toda a fac da sessão recebe o aviso de progresso
      -- (o piloto recebe as linhas completas; os demais recebem o resumo).
      local facMsg, facLvlMsg
      if newLvl > oldLvl then
        notify(pilot, ('~p~LEVEL UP da FAC! Nível ~y~%d'):format(newLvl))
        facLvlMsg = ('~p~A FAC subiu para o NÍVEL ~y~%d~p~! Bônus: +%d%% para todos os membros'):format(newLvl, facPct)
      else
        notify(pilot, ('~w~XP da fac: faltam ~y~%d~w~ para o nível ~y~%d'):format(math.max(0, req - rest), newLvl + 1))
      end
      facMsg = ('~w~XP da fac: ~y~+1~w~ · total ~y~%d~w~ · nível ~y~%d~w~ (bônus +%d%% p/ todos)'):format(
        expTotal, newLvl, facPct)
      for _, other in ipairs(recipients) do
        if other ~= pilot then
          notify(other, facMsg)
          if facLvlMsg then notify(other, facLvlMsg) end
          local up = persUpdate[other]
          if up and xpSaved then
            local oLvl = (VCS.levelFromExp and VCS.levelFromExp(up.new, nil)) or 0
            local oPct = (VCS.bonusPctForLevel and VCS.bonusPctForLevel(oLvl)) or oLvl
            notify(other, ('~w~XP PESSOAL: ~y~+1~w~ · total %d · nível %d (bônus +%d%% quando pilotar)'):format(up.new, oLvl, oPct))
          end
        end
      end
      if VCS.logEvent then
        VCS.logEvent(pilot, ('CONCLUIU o desmanche do %s · PAGAMENTO $%d (estimado $%d · bônus %d%%: fac +%d%% pessoal +%d%%) · fac n%d · pessoal n%d'):format(
          s.model or '?', pay, est.total or total, totalBonusPct, facPct, persPct, newLvl, persLvl))
      end
      if cfg.general and cfg.general.logs then
        print(('^2[VCS] DESMANCHE %s · %s · estimado $%d · pago $%d (fac n%d · pessoal n%d · bônus %d%%)^7'):format(
          s.model or '?', GetPlayerName(pilot) or '?', est.total or total, pay, newLvl, persLvl, totalBonusPct))
      end
    end
  end

  members[netId] = nil
  for _, p in ipairs(recipients) do
    TriggerClientEvent('chop:client:sessionClear', p, { netId = netId })
    TriggerClientEvent('chop:client:carcassDespawn', p, { netId = netId })
    TriggerClientEvent('chop:client:sessionStatus', p, { netId = netId, phase = 'none', facId = s.facId })
    TriggerClientEvent('chop:client:stepSync', p, { netId = netId, facId = s.facId, step = 'done' })
    if p ~= pilot then
      notify(p, '~g~DESMANCHE CONCLUÍDO! O pagamento foi para o PILOTO da operação.')
    end
  end
end

local function allDone(s)
  -- DECISÃO DO DONO: entregar o motor FINALIZA a sessão e paga o VALOR TOTAL.
  -- Exigências: todas as rodas depositadas + motor guardado (motor é opcional
  -- quando o veículo não tem). PEÇAS não travam mais o pagamento.
  return (s.deposited or 0) >= (s.wheelCount or 4)
    and (s.hasEngine == false or s.engineStored)
end

-- A RODA QUE REALMENTE CAIU pode ser outra (permutação física de add-ons):
-- o cliente confirma, pela posição do prop, qual roda caiu — e a sessão
-- marca a CERTA (o marcador da roda que continua no carro permanece).
-- CORREÇÃO DE LADO: a roda que REALMENTE caiu é do lado do marcador `rightIdx`
-- (o client verifica pelo offset X do native). A sessão troca a marcação para
-- refletir a realidade física — o marcador que continua no carro volta a
-- aparecer e o HUD nunca mente sobre qual roda foi.
RegisterNetEvent('chop:server:wheelSideFix', function(netId, wrongIdx, rightIdx)
  local src = source
  local s = VCS.sessions and VCS.sessions[netId]
  if not s then return end
  wrongIdx, rightIdx = tonumber(wrongIdx), tonumber(rightIdx)
  if not wrongIdx or not rightIdx or wrongIdx == rightIdx then return end
  local listedA, listedB = false, false
  for _, wi in ipairs(s.wheelIndices or {}) do
    if tonumber(wi) == wrongIdx then listedA = true end
    if tonumber(wi) == rightIdx then listedB = true end
  end
  if not listedA or not listedB then return end
  if not s.wheels[wrongIdx + 1] or s.wheels[rightIdx + 1] then return end
  s.wheels[wrongIdx + 1] = nil
  s.wheels[rightIdx + 1] = true
  if VCS.logEvent then VCS.logEvent(src, ('RODA (índice %d) marcada no índice real %d (lado verificado) do %s'):format(wrongIdx, rightIdx, tostring(s.model or netId))) end
  push(netId)
end)

-- APRENDIZADO PERSISTIDO (por modelo, sobrevive a restart): grava qual índice
-- físico REAL responde por cada marcador — mas SÓ entra no mapa o que o client
-- verificou pelo offset X (lado conferido). A função nunca trava na alternativa.
-- ═══════════════════════════════════════════════════════════════
-- v2.3.1 — OFFSETS DE RODA POR MODELO (a verdade do DONO)
--   chop:server:wheelPosSet(modelo, { ['0']={x,y,z}, ... } | nil)
--   nil no tbl = APAGA o modelo. Persistente (data.json) e broadcast.
-- ═══════════════════════════════════════════════════════════════
RegisterNetEvent('chop:server:wheelPosSet', function(modelo, tbl)
  local src = source
  if not VCS or not VCS.isAdmin or not VCS.isAdmin(src) then
    print(('^1[VCS] wheelPosSet NEGADO para %s (sem permissão admin)^7'):format(tostring(src)))
    return
  end
  modelo = tostring(modelo or ''):lower():gsub('%s+', '')
  if modelo == '' then return end
  cfg = type(cfg) == 'table' and cfg or (VCS.Defaults or {})
  if tbl == nil then
    if cfg.wheelPosMap and cfg.wheelPosMap[modelo] then
      cfg.wheelPosMap[modelo] = nil
      pcall(VCS_PERSIST.save, cfg)
      print(('^2[VCS] wheelPosMap[%s] APAGADO (persistido)^7'):format(modelo))
    end
  else
    if type(tbl) ~= 'table' then return end
    local limpo = {}
    for k, t in pairs(tbl) do
      if type(t) == 'table' and tonumber(t.x) and tonumber(t.y) then
        limpo[tostring(tonumber(k))] = {
          x = tonumber(t.x) + 0.0, y = tonumber(t.y) + 0.0, z = (tonumber(t.z) or 0.0) + 0.0,
        }
      end
    end
    if next(limpo) == nil then return end
    cfg.wheelPosMap = type(cfg.wheelPosMap) == 'table' and cfg.wheelPosMap or {}
    local atual = type(cfg.wheelPosMap[modelo]) == 'table' and cfg.wheelPosMap[modelo] or {}
    for k, t in pairs(limpo) do atual[k] = t end
    cfg.wheelPosMap[modelo] = atual
    pcall(VCS_PERSIST.save, cfg)
    for k, t in pairs(limpo) do
      print(('^2[VCS] wheelPosMap[%s][%s] = (x%.2f, y%.2f, z%.2f) (persistido)^7'):format(modelo, k, t.x, t.y, t.z))
      break
    end
  end
  for _, playerId in ipairs(GetPlayers()) do
    local pid = tonumber(playerId)
    if pid then TriggerClientEvent('chop:client:stepCfg', pid, { wheelPosMap = cfg.wheelPosMap }) end
  end
end)

-- v2.3.8: a roda ERRADA foi consertada no carro (FixVehicleWheel) — o slot
-- volta a estar disponível (o [E] reaparece na roda que não saiu de verdade)
RegisterNetEvent('chop:server:wheelRevert', function(netId, idx)
  local src = source
  local s = type(netId) == 'number' and steps[netId] or nil
  local session = type(netId) == 'number' and VCS.sessions and VCS.sessions[netId] or nil
  idx = tonumber(idx)
  if not s or not session or not idx then return end
  if not (session.participants and session.participants[src]) then return end
  if s.wheels then s.wheels[idx + 1] = nil end
  if s.carrying and s.carrying[src] == 'wheel' then s.carrying[src] = nil end
  push(netId)
end)

RegisterNetEvent('chop:server:wheelIdxLearn', function(netId, idx, brkIdx)
  local s = VCS.sessions and VCS.sessions[netId]
  if not s or not s.model then return end
  idx, brkIdx = tonumber(idx), tonumber(brkIdx)
  if not idx or not brkIdx or brkIdx < 0 or brkIdx > 9 then return end
  cfg = type(cfg) == 'table' and cfg or (VCS.Defaults or {})
  cfg.wheelIdxMap = type(cfg.wheelIdxMap) == 'table' and cfg.wheelIdxMap or {}
  local nome = tostring(s.model):lower()
  -- Modelo CRAVADO não aprende: o mapa definitivo já é a prova de console.
  if nome == 'toros' then return end
  cfg.wheelIdxMap[nome] = type(cfg.wheelIdxMap[nome]) == 'table' and cfg.wheelIdxMap[nome] or {}
  if cfg.wheelIdxMap[nome][tostring(idx)] ~= brkIdx then
    cfg.wheelIdxMap[nome][tostring(idx)] = brkIdx
    pcall(VCS_PERSIST.save, cfg)
    for _, playerId in ipairs(GetPlayers()) do
      local pid = tonumber(playerId)
      if pid then TriggerClientEvent('chop:client:stepCfg', pid, { wheelIdxMap = cfg.wheelIdxMap }) end
    end
    print(('^2[VCS] wheelIdxMap[%s][%d] = %d (persistido)^7'):format(nome, idx, brkIdx))
  end
end)

RegisterNetEvent('chop:server:wheelRemap', function(netId, from, to)
  local src = source
  netId, from, to = tonumber(netId), tonumber(from), tonumber(to)
  if not netId or not from or not to or from == to then return end
  if from < 0 or from > 9 or to < 0 or to > 9 then return end
  local s = VCS.sessions and VCS.sessions[netId]
  if not s or type(s.wheels) ~= 'table' then return end
  if not s.wheels[from + 1] then return end
  if s.wheels[to + 1] then
    s.wheels[from + 1] = nil
  else
    s.wheels[from + 1] = nil
    s.wheels[to + 1] = true
  end
  if VCS.logEvent then VCS.logEvent(src, ('PERMUTA de roda do %s: marcador %d -> roda %d (ordem física do modelo)'):format(tostring(s.model or netId), from, to)) end
  push(netId)
end)

RegisterNetEvent('chop:server:stepAct', function(netId, act, idx, quality, ttime)
  local src = source
  local s0 = type(netId) == 'number' and steps[netId] or nil
  if type(act) ~= 'string' or #act > 24 then return end
  if type(idx) == 'number' and math.abs(idx) > 32 then return end
  local s = s0
  local cutIdx = tonumber(idx)
  local cutKey = cutIdx and cutIdx == math.floor(cutIdx) and PART_KEYS[cutIdx] or nil
  local function releaseCutLock(message)
    if act ~= 'cut' or not s or not cutKey then return end
    local lock = s.partLocks and s.partLocks[cutKey]
    if lock and lock.src == src then
      s.partLocks[cutKey] = nil
      push(netId)
    end
    if message then notify(src, message) end
  end
  local session = VCS.sessions and VCS.sessions[netId]
  if not session or session.phase ~= 'active' or not session.participants or not session.participants[src] then
    releaseCutLock()
    return
  end
  -- A participação já foi autorizada pelo servidor quando o ocupante do carro
  -- entrou na sessão; isso permite ajuda sem conceder acesso a outras operações.
  if not s then
    notify(src, '~r~Nenhuma etapa ativa para este veículo.')
    -- LIMPA A SESSÃO ZUMBI do client (para de spammar [E] em sessão morta)
    TriggerClientEvent('chop:client:stepSync', src, { netId = netId, step = 'cancel' })
    return
  end
  -- só QUEM ESTÁ DESMANDANDO (participante da operação) age
  if not (members[netId] and members[netId][src]) then
    releaseCutLock()
    notify(src, '~r~Você não está participando deste desmanche.')
    return
  end
  if not session or session.phase ~= 'active' or not session.participants or not session.participants[src] then
    releaseCutLock()
    notify(src, '~r~A sessão não está ativa para sua participação.')
    return
  end

  -- throttle anti-spam
  local now = GetGameTimer()
  if lastAct[src] and now - lastAct[src] < 250 then
    releaseCutLock('~y~Aguarde um instante e tente cortar a peça novamente.')
    return
  end
  lastAct[src] = now

  local veh = NetworkGetEntityFromNetworkId(netId)
  local vehOk = veh and veh ~= 0 and GetEntityType(veh) == 2
  local ped = GetPlayerPed(src)
  if not ped or ped == 0 or not DoesEntityExist(ped) then
    releaseCutLock()
    return
  end
  local pc = GetEntityCoords(ped)
  if not vehOk then
    releaseCutLock()
    notify(src, '~r~Veículo da operação indisponível; ação cancelada.')
    return
  end
  -- Ferramentas são retiradas/devolvidas na bancada; motor carregado é entregue no motorStore.
  -- Cada ação continua validando seu próprio ponto (bancada/motorStore), portanto não exige proximidade da carcaça.
  if act ~= 'engineStore' and act ~= 'wrench' and act ~= 'torch'
    and #(pc - GetEntityCoords(veh)) > 18.0 then
    releaseCutLock()
    notify(src, '~r~Você está longe demais do veículo desta operação.')
    return
  end

  -- valor-base do veículo (catálogo ou padrão) — para pagar por tarefa
  local name
  if vehOk then
    local hash = GetEntityModel(veh)
    name = (function()
      for m in pairs(cfg.vehicles.values or {}) do
        local ok, h = pcall(GetHashKey, m)
        if ok and h == hash then return m end
      end
    end)()
    if not name then
      local ok, dn = pcall(GetDisplayNameFromVehicleModel, hash)
      if ok and dn and dn ~= '' and dn ~= 'CARNOTFOUND' then name = dn:lower() end
    end
  end
  local entry = name and cfg.vehicles.values and cfg.vehicles.values[name]
  local base = (entry and entry.value) or (cfg.vehicles and cfg.vehicles.default) or 25000
  local econ = cfg.economy or {}
  local wrenchItem = cfg.wrenchItem or (cfg.tools and cfg.tools.wrenchItem) or 'weapon_wrench'

  -------------------------------------------------- FERRAMENTAS (paralelas)
  if act == 'wrench' then
    local bptD = Pf(netId, 'bancada')
    local pdD = bptD and math.floor(#(GetEntityCoords(GetPlayerPed(src)) - bptD) * 10) / 10 or -1
    if s.carrying[src] then notify(src, '~y~Guarde o que está carregando primeiro.'); return end
    if s.wrench[src] or s.tool[src] == 'wrench' then
      -- Um clique devolve a chave mantida; evita estado visual travado.
      s.wrench[src] = false
      s.tool[src] = nil
      toolOwned[src] = nil
      sendSession(netId, 'chop:client:toolCarry', { netId = netId, player = src, tool = nil })
      notify(src, '~b~Chave de roda DEVOLVIDA à bancada.')
      push(netId); return
    end
    -- v2.4.25 (decisão do dono: TROCA DIRETA na bancada) — segurando o
    -- maçarico e clicando na CHAVE: devolve o maçarico E pega a chave na
    -- mesma troca (o fluxo de pegar a chave abaixo já devolve o maçarico).
    if s.torch[src] or s.tool[src] == 'torch' then
      notify(src, '~b~Maçarico devolvido — pegando a ~y~CHAVE DE RODA~b~...')
      -- SEM return: cai direto no fluxo de pegar a chave abaixo
    end
    -- TOLERANTE: sem ponto de bancada configurado, pode pegar perto do carro
    local bpt = bptD
    if bpt and not nearPed(src, bpt) then
      notify(src, '~r~Vá até a BANCADA para pegar a chave de roda.'); return
    end
    -- SEM item no inventário: a ferramenta é pega/entregue NA BANCADA (uma por vez)
    s.torch[src] = false -- UMA POR VEZ: devolve o maçarico se estava com ele
    s.wrench[src] = true
    s.tool[src] = 'wrench'
    toolOwned[src] = 'wrench'
    if VCS.logEvent then VCS.logEvent(src, 'PEGOU a CHAVE DE RODA (wrench) na bancada') end
    sendSession(netId, 'chop:client:toolCarry', { player = src, tool = 'wrench' })
    push(netId)

  elseif act == 'torch' then
    local bptD = Pf(netId, 'bancada')
    local pdD = bptD and math.floor(#(GetEntityCoords(GetPlayerPed(src)) - bptD) * 10) / 10 or -1
    if s.carrying[src] then notify(src, '~y~Guarde o que está carregando primeiro.'); return end
    if s.torch[src] or s.tool[src] == 'torch' then
      -- DEVOLVE à bancada mesmo se o prop visual divergente/sumido.
      -- (SEMPRE antes do bloqueio de peças: sem isso o player fica preso com o
      -- maçarico numa moto/veículo sem peças e não consegue pegar a chave)
      s.torch[src] = false
      s.tool[src] = nil
      toolOwned[src] = nil
      sendSession(netId, 'chop:client:toolCarry', { netId = netId, player = src, tool = nil })
      notify(src, '~b~Maçarico DEVOLVIDO à bancada.')
      push(netId); return
    end
    if (s.partsTotal or 0) <= 0 then
      notify(src, '~y~Este veículo não tem peças de maçarico (só rodas e motor).')
      return
    end
    -- v2.4.25: TROCA DIRETA — segurando a CHAVE e clicando no MAÇARICO:
    -- devolve a chave E pega o maçarico na mesma troca (o fluxo abaixo já
    -- limpa s.wrench antes de dar o maçarico).
    if s.wrench[src] or s.tool[src] == 'wrench' then
      notify(src, '~b~Chave devolvida — pegando o ~y~MAÇARICO~b~...')
      -- SEM return: cai direto no fluxo de pegar o maçarico abaixo
    end
    -- TOLERANTE: sem ponto de bancada configurado, pode pegar perto do carro
    local bpt = bptD
    if bpt and not nearPed(src, bpt) then
      notify(src, '~r~Vá até a BANCADA para pegar o maçarico.'); return
    end
    -- SEM item no inventário: pega na bancada
    s.wrench[src] = false -- UMA POR VEZ: devolve a chave se estava com ela
    s.torch[src] = true
    s.tool[src] = 'torch'
    toolOwned[src] = 'torch'
    if VCS.logEvent then VCS.logEvent(src, 'PEGOU o MAÇARICO (torch) na bancada') end
    sendSession(netId, 'chop:client:toolCarry', { player = src, tool = 'torch' })
    push(netId)

  elseif act == 'wheel' then
    if not (s.wrench[src] or s.tool[src] == 'wrench') then notify(src, '~r~Pegue a CHAVE DE RODA (WRENCH) na bancada primeiro.'); return end
    -- exigeCavalete está desativado no fluxo atual (sem posicionamento do cavalete).
    if s.carrying[src] then notify(src, '~y~Guarde o que está carregando primeiro.'); return end
    idx = tonumber(idx)
    -- espaco de indice REAL dos natives (doc Cfx): 0..NumWheels-1
    -- 4 rodas: 0=diant-esq, 1=diant-dir, 2=tras-esq, 3=tras-dir
    -- 6 rodas: 0..5 com eixos centrais no meio; moto: 0=dianteira, 1=traseira
    if not idx or math.floor(idx) ~= idx or idx < 0
      or (idx > 7 and idx ~= 45 and idx ~= 47) then return end
    -- A lista validada no início é a fonte única: nenhum índice é inferido da
    -- contagem/número nativo de rodas.
    local listedWheel = false
    for _, wheelIdx in ipairs(s.wheelIndices or {}) do
      if tonumber(wheelIdx) == idx then listedWheel = true; break end
    end
    if not listedWheel then return end
    if s.wheels[idx + 1] then
      if quality == true then
        -- SELF-HEAL: a sessao marcou esta roda, mas ela segue FISICAMENTE no
        -- carro (dessincronia de indice na moto) - corrige a sessao e prossegue.
        s.wheels[idx + 1] = nil
      else
        return
      end
    end
    if not vehOk or #(pc - GetEntityCoords(veh)) > 7.0 then
      notify(src, '~r~Fique junto ao veículo para desmontar a roda.')
      return
    end
    s.wheels[idx + 1] = true
    s.tool[src] = 'wrench'
    s.carrying[src] = 'wheel' -- a roda vai DIRETO para as mãos do jogador
    if VCS.logEvent then VCS.logEvent(src, ('DESMONTOU a RODA (índice %d) do %s'):format(idx, tostring(s.model or netId))) end
    sendNearbyVisual(netId, 'chop:client:wheelBreak', {
      netId = netId, idx = idx, wheelCount = s.wheelCount or 4,
      wheelIndices = s.wheelIndices or {}, player = src,
    })
    sendNearbyVisual(netId, 'chop:client:wheelCarry', { netId = netId, on = true, player = src })
    local total = 0
    for _, w in pairs(s.wheels) do if w then total = total + 1 end end
    notify(src, ('~y~Roda na mão (%d/%d): leve ao ARMAZENAMENTO.'):format(total, s.wheelCount or 4))
    -- FEED ESTILO BMTB: o valor só vira CRÉDITO na entrega no círculo verde
    -- (v2.4.7 — decisão do dono). A roda paga valor INTEGRAL.
    local perW = math.floor((s.est and s.est.wheels or 0) / math.max(1, s.wheelCount or 4))
    -- v2.4.33 (pedido do dono): mensagens MAIS SIMPLES
    taskNotify(src, ('~o~[DESMANCHE]~w~ RODA REMOVIDA · ~g~$%d'):format(perW))
    push(netId)

  elseif act == 'pickup' then
    if s.carrying[src] then notify(src, '~y~Você já está carregando algo.'); return end
    if (s.ground or 0) <= 0 then notify(src, '~r~Não há rodas no chão.'); return end
    if not vehOk or #(pc - GetEntityCoords(veh)) > 4.5 then
      notify(src, '~r~As rodas estão junto à carcaça.')
      return
    end
    s.ground = s.ground - 1
    s.carrying[src] = 'wheel'
    sendNearbyVisual(netId, 'chop:client:wheelCarry', { netId = netId, on = true, player = src })
    notify(src, '~y~Roda na mão · leve ao ARMAZENAMENTO.')
    push(netId)

  elseif act == 'store' then
    if s.carrying[src] ~= 'wheel' then notify(src, '~r~Você não está carregando uma roda.'); return end
    local r = Pf(netId, 'rodasStore')
    if not r then notify(src, '~r~Ponto de ARMAZENAMENTO não configurado.'); return end
    if #(pc - r) > 4.5 then notify(src, '~r~Vá até o ponto do ARMAZENAMENTO.'); return end
    s.carrying[src] = nil
    s.deposited = (s.deposited or 0) + 1
    sendNearbyVisual(netId, 'chop:client:wheelCarry', { netId = netId, on = false, player = src })
    taskNotify(src, ('Roda armazenada (%d/%d)'):format(s.deposited, s.wheelCount or 4))
    -- v2.4.4 (decisão do dono): sem os 90% — crédito INTEGRAL da roda
    s.earned = (s.earned or 0) + math.floor((s.est and s.est.wheels or 0) / math.max(1, s.wheelCount or 4))
    if VCS.logEvent then VCS.logEvent(src, ('ARMAZENOU a RODA (%d/%d)'):format(s.deposited or 0, s.wheelCount or 4)) end
    push(netId)
    if allDone(s) then
      taskNotify(src, '~o~[DESMANCHE]~w~ RODAS + MOTOR COMPLETOS · ~g~PAGAMENTO LIBERADO')
      finalize(netId, src)
    end

  -------------------------------------------------- PEÇAS (exige MAÇARICO)
  elseif act == 'cut' then
    local torchOkS = (s.torch[src] or s.tool[src] == 'torch')
    if not torchOkS then releaseCutLock('~r~Pegue o MAÇARICO na bancada primeiro.'); return end
    if s.carrying[src] then releaseCutLock('~y~Guarde o que está carregando primeiro.'); return end
    if (s.partsTotal or 0) <= 0 then
      releaseCutLock('~r~Este veículo não tem peças disponíveis para corte.')
      return
    end
    idx = tonumber(idx)
    local key = PART_KEYS[idx]
    if not key or s.parts[key] then releaseCutLock(); return end
    local cutLock = s.partLocks and s.partLocks[key]
    if not cutLock or cutLock.src ~= src or cutLock.expires <= GetGameTimer() then
      if cutLock and cutLock.src == src then s.partLocks[key] = nil; push(netId) end
      notify(src, '~r~O corte desta peça não está reservado para você. Tente novamente.')
      return
    end
    -- O servidor usa a lista de bones informada no início da sessão para bloquear
    -- qualquer peça inexistente (portas, capô ou porta-malas).
    if s.est and s.est.availableParts and not s.est.availableParts[key] then releaseCutLock(); return end
    if not vehOk or #(pc - GetEntityCoords(veh)) > 6.0 then
      releaseCutLock('~r~Fique junto ao veículo para cortar a peça.')
      return
    end
    -- MINIGAME DE CORTE: servidor valida só a QUALIDADE (corte rápido é permitido)
    local cq = (cfg.economy and cfg.economy.corte) or {}
    -- A qualidade não é confiável se vier do cliente; sorteia no servidor
    -- dentro da mesma faixa do fluxo atual (60–95%).
    -- v2.4.4 (decisão do dono): A CADA 5 NÍVEIS, +1% de chance do corte
    -- sair 100% (CORTE PERFEITO) — nível PESSOAL do player que corta.
    local bonusPerfeito = 0
    do
      local idents = (VCS.playerIdents and VCS.playerIdents(src)) or {}
      local xKey = idents[1]
      local xExp = math.max(0, math.floor(tonumber(cfg and cfg.playerXp and cfg.playerXp[xKey]) or 0))
      local xLvl = (VCS.levelFromExp and select(1, VCS.levelFromExp(xExp, nil))) or 0
      bonusPerfeito = math.min(20, math.floor(xLvl / 5)) -- nível 5=1% ... 100=20%
    end
    local quality = math.random(60, 95)
    if math.random(100) <= bonusPerfeito then quality = 100 end
    s.attempts[key] = (s.attempts[key] or 0) + 1
    if s.attempts[key] >= ((tonumber(cq.tentativas) or 3) + 1) then
      quality = tonumber(cq.minQualidade) or 40 -- esgotou as tentativas: qualidade mínima
    end
    s.qual[key] = quality
    -- v2.4.5 CORES nos níveis de corte (decisão do dono):
    -- 40-59 VERMELHO (danificada) · 60-89 AMARELO (irregular) ·
    -- 90-99 VERDE (limpo) · 100 ROXO (perfeito)
    local qCol = qualColor(quality)
    local qLabel = ('%sPEÇA DANIFICADA'):format(qCol)
    if quality >= 100 then qLabel = qCol .. 'CORTE PERFEITO (100%)'
    elseif quality >= (tonumber(cq.limpa) or 90) then qLabel = qCol .. 'CORTE LIMPO'
    elseif quality >= (tonumber(cq.irregular) or 60) then qLabel = qCol .. 'CORTE IRREGULAR' end
    s.partLocks[key] = nil
    s.parts[key] = true
    s.carrying[src] = key
    s.tool[src] = 'torch'
    if VCS.logEvent then VCS.logEvent(src, ('CORTOU a PEÇA %s (qualidade %d%%) do %s'):format(PART_LABEL[key] or key, quality, tostring(s.model or netId))) end
    sendNearbyVisual(netId, 'chop:client:partBreak', { netId = netId, idx = idx, player = src })
    sendNearbyVisual(netId, 'chop:client:partCarry', { netId = netId, part = key, player = src })
    local pv = (s.est and s.est.partsFull and s.est.partsFull[key]) or 0
    -- v2.4.7 (decisão do dono): o valor só é CRÉDITO de verdade na ENTREGA
    -- no círculo verde do ARMAZENAMENTO — no corte é só o valor potencial
    -- (já descontando a qualidade do corte)
    -- v2.4.33 (pedido do dono): mensagens MAIS SIMPLES
    taskNotify(src, ('~o~[DESMANCHE]~w~ %s REMOVIDA · ~g~$%d')
      :format(PART_LABEL[key] or key:upper(), math.floor(pv * quality / 100.0)))
    notify(src, ('%s ~w~(%s%d%%~w~) · leve ao ARMAZENAMENTO.'):format(qLabel, qCol, quality))
    push(netId)

  elseif act == 'partStore' then
    local part = s.carrying[src]
    if not part or part == 'wheel' or part == 'engine' then
      notify(src, '~r~Você não está carregando uma peça.'); return
    end
    local r = Pf(netId, 'rodasStore')
    if not r then notify(src, '~r~Ponto de ARMAZENAMENTO não configurado.'); return end
    if #(pc - r) > 4.5 then notify(src, '~r~Vá até o ponto do ARMAZENAMENTO.'); return end
    s.carrying[src] = nil
    s.partsDep = (s.partsDep or 0) + 1
    sendNearbyVisual(netId, 'chop:client:partCarry', { netId = netId, part = nil, player = src })
    -- v2.4.5: qualidade no depósito COM cor do nível de corte
    do
      local qSt = math.max(1, math.min(100, tonumber(s.qual and s.qual[part]) or 100))
      taskNotify(src, ('%s armazenada (%d/%d) · qualidade %s%d%%'):format(PART_LABEL[part] or 'peça', s.partsDep, s.partsTotal or 0, qualColor(qSt), qSt))
    end
    if VCS.logEvent then VCS.logEvent(src, ('ARMAZENOU a PEÇA %s (%d/%d)'):format(PART_LABEL[part] or part, s.partsDep or 0, s.partsTotal or 0)) end
    local full = (s.est and s.est.partsFull and s.est.partsFull[part]) or 0
    -- v2.4.4 (decisão do dono): a QUALIDADE DO CORTE influencia o valor
    local qualPct = math.max(1, math.min(100, tonumber(s.qual and s.qual[part]) or 100))
    s.earned = (s.earned or 0) + math.floor(full * qualPct / 100.0)
    push(netId)
    if allDone(s) then
      taskNotify(src, '~o~[DESMANCHE]~w~ RODAS + MOTOR COMPLETOS · ~g~PAGAMENTO LIBERADO')
      finalize(netId, src)
    end

  -------------------------------------------------- MOTOR (solta com CHAVE)
  elseif act == 'engine' then
    if s.hasEngine == false then return end
    -- ACESSO POR BONE (v2.3.7): motor na FRENTE sai DEPOIS do CAPÔ; motor
    -- na TRASEIRA (infernus etc.) sai DEPOIS do PORTA-MALA. Painel
    -- inexistente no modelo não exige (peças são opcionais — decisão do dono).
    local accessKey = s.engineRear and 'trunk' or 'hood'
    if s.est and s.est.availableParts and s.est.availableParts[accessKey] and not s.parts[accessKey] then
      notify(src, s.engineRear and '~r~Tire o PORTA-MALA antes de arrancar o motor.' or '~r~Tire o CAPÔ antes de arrancar o motor.')
      return
    end
    -- SEM CARRINHO: o motor sai do carro (após TODAS rodas + peças) e CAI NO CHÃO
    -- na frente do carro (sem colisão). O player pega NA MÃO (carry_box) e leva
    -- até o ARMAZENAMENTO DO MOTOR ([E]) — sem dano/pena de carreira.
    -- v2.4.34 (decisão FINAL do dono): motor = ÚLTIMA função — só libera com
    -- o carro TODO depenado: TODAS as RODAS + TODAS as PEÇAS (+ painel acima).
    do
      local wt, wn = 0, (s.wheelCount or 4)
      for _, w in pairs(s.wheels or {}) do if w then wt = wt + 1 end end
      local pt, pn = 0, (s.partsTotal or 0)
      for _, p in pairs(s.parts or {}) do if p then pt = pt + 1 end end
      if wt < wn then notify(src, ('~r~Tire TODAS as RODAS antes de soltar o motor ~w~(%d/%d)'):format(wt, wn)); return end
      if pt < pn then notify(src, ('~r~Falta(m) ~y~%d peça(s)~r~ antes de soltar o motor.'):format(pn - pt)); return end
    end
    if not (s.wrench[src] or s.tool[src] == 'wrench') then notify(src, '~r~Pegue a CHAVE DE RODA (WRENCH) na bancada para soltar o motor.'); return end
    if s.carrying[src] then
      notify(src, '~y~Guarde o que está carregando primeiro.'); return
    end
    -- v2.4.36 (decisão do dono: fluxo ÚNICO, sem fantasma): minigame acaba →
    -- motor FORA na hora (o estado NÃO depende mais do confirm visual do
    -- prop — prova do dono: o [E] voltava e o motor nunca caía). O prop é
    -- só o visual; se ele falhar, o cliente refaz o visual sozinho.
    if s.engineOut then return end
    -- v2.4.29 (decisão do dono): SÓ o PAINEL DE ACESSO libera o motor —
    -- capô (frente) / porta-mala (traseira). Rodas/peças NÃO bloqueiam mais.
    -- FATOS MOTOS: sem CAPÔ e sem PEÇAS — o motor solta com a CHAVE logo
    -- depois das 2 rodas ficarem opcionais (a checagem de eixo é genérica).
    if not vehOk or #(pc - GetEntityCoords(veh)) > 6.0 then
      notify(src, '~r~Fique junto ao veículo para retirar o motor.')
      return
    end
    s.enginePending = nil
    s.engineOut = true
    s.engineBy = nil
    s.engineQual = 100 -- levar manualmente, sem carrinho: pagamento integral do motor
    print(('^3[VCS][motor-SRV] %s completou o minigame -> MOTOR FORA (estado imediato)^7'):format(GetPlayerName(src) or src))
    sendNearbyVisual(netId, 'chop:client:engineOut', { netId = netId, player = src })
    push(netId)

  elseif act == 'engineConfirm' then
    -- v2.4.36: o estado já é imediato no 'engine' — o confirm é só
    -- compatibilidade (o fluxo funciona sem ele).
    local s2 = steps[netId]
    if not s2 or s2.engineOut then return end
    -- v2.4.31: o cliente manda o ok na 4ª posição (quality) — nunca em 'ok'
    local okC = (quality == true) or (idx == true)
    if okC then
      s2.engineOut = true
      if VCS.logEvent then VCS.logEvent(src, 'SOLTOU o MOTOR do ' .. tostring(s2.model or netId)) end
      notify(src, '~y~Motor no chão. Qualquer participante com as mãos livres pode pegar com [E] e levar ao ARMAZENAMENTO.')
      push(netId)
    else
      notify(src, '~r~O motor não soltou — tenta de novo com a chave de roda.')
      push(netId)
    end

  elseif act == 'engineHand' then
    if s.hasEngine == false then return end
    -- Qualquer participante com as mãos livres pode pegar o motor do chão;
    -- não é necessário estar com a chave. Só um participante carrega por vez.
    if not s.engineOut or s.engineStored then return end
    if type(s.engineBy) == 'number' and GetPlayerName(s.engineBy) then
      notify(src, '~r~Alguém já está carregando o motor.')
      return
    end
    if not s.carrying then s.carrying = {} end
    if s.carrying[src] then notify(src, '~y~Guarde o que está carregando primeiro.'); return end
    if not veh or veh == 0 or not DoesEntityExist(veh) then
      notify(src, '~r~O veículo da operação não está disponível.'); return
    end
    -- O prop é client-side e pode estar alguns metros fora do centro do veículo.
    -- A ação continua limitada à sessão e exige proximidade da carcaça.
    if #(pc - GetEntityCoords(veh)) > 12.0 then
      notify(src, '~r~Chegue perto do motor para pegá-lo.')
      return
    end
    if s.carrying[src] then notify(src, '~y~Guarde o que está carregando primeiro.'); return end
    -- Não apaga a chave/maçarico ao pegar o motor. O visual da ferramenta fica
    -- oculto durante o transporte e o estado é restaurado quando guardar o motor.
    -- Não exige ferramenta: qualquer participante autorizado pega o motor NA MÃO.
    for cSrc, c in pairs(s.carrying) do
      if c == 'engine' and cSrc ~= src then
        notify(src, '~r~Alguém já está carregando o motor.')
        return
      end
    end
    s.carrying[src] = 'engine'
    s.engineHand = s.engineHand or {}
    s.engineHand[src] = true
    s.engineBy = src
    sendNearbyVisual(netId, 'chop:client:engineCarry', { netId = netId, player = src, mode = 'hand' })
    notify(src, '~g~Motor nos braços: leve até o ARMAZENAMENTO ([E] no ponto).')
    push(netId)

  elseif act == 'engineStore' then
    if s.hasEngine == false then return end
    -- motor carregado NA MÃO (carry_box) — qualquer participante que estiver com ele
    if s.carrying[src] ~= 'engine' then
      notify(src, '~r~Você não está com o motor.'); return end
    local r = Pf(netId, 'motorStore') or Pf(netId, 'rodasStore')
    if not r then notify(src, '~r~Ponto de ARMAZENAMENTO (motor) não configurado.'); return end
    if #(pc - r) > 4.5 then notify(src, '~r~Vá até o ponto do ARMAZENAMENTO (motor).'); return end
    s.carrying[src] = nil
    s.engineBy = nil
    -- É só limpeza visual: todos os clientes apagam qualquer prop local do motor
    -- que tenham visto enquanto o participante o transportava.
    local storedVisual = { netId = netId, player = src }
    for _, playerId in ipairs(GetPlayers()) do
      local dst = tonumber(playerId)
      if dst then TriggerClientEvent('chop:client:engineStored', dst, storedVisual) end
    end
    local q = tonumber(s.engineQual) or 100
    if s.engineHand then s.engineHand[src] = nil end
    -- v2.3.0 CLASSES: valor por MOTOR (total dividido pela contagem real)
    local ec = math.max(1, tonumber(s.engineCount) or 1)
    s.enginesDone = math.min(ec, (s.enginesDone or 0) + 1)
    -- v2.4.4: qualidade do motor influencia o valor
    local perE = math.floor(((s.est and s.est.engine or 0) / ec) * (tonumber(q) or 100) / 100.0)
    s.earned = (s.earned or 0) + perE
    taskNotify(src, ('MOTOR %d/%d armazenado (%d%%)'):format(s.enginesDone, ec, q))
    taskNotify(src, ('~o~[DESMANCHE]~w~ MOTOR %d/%d ENTREGUE · ~g~$%d~w~ creditado'):format(s.enginesDone, ec, perE))
    -- v2.4.5: cor do nível no motor também
    notify(src, ('~w~Motor armazenado! Qualidade: %s%d%%'):format(qualColor(q), q))
    if VCS.logEvent then VCS.logEvent(src, ('ARMAZENOU o MOTOR %d/%d (qualidade %d%%) do %s'):format(s.enginesDone, ec, q, tostring(s.model or netId))) end
    if s.enginesDone >= ec then
      s.engineStored = true -- TODOS os motores guardados
    else
      -- PRÓXIMO MOTOR (fluxo iterativo): limpa o estado do motor atual
      s.engineOut = false
      s.enginePending = nil
      s.engineQual = 100
      s.engineCur = math.min(ec, (s.engineCur or 1) + 1)
      s.engineStored = false
      taskNotify(src, ('~y~Resta(m) %d motor(es) — o próximo já pode ser solto.'):format(ec - s.enginesDone))
    end
    push(netId)
    if allDone(s) then
      taskNotify(src, '~o~[DESMANCHE]~w~ RODAS + MOTOR COMPLETOS · ~g~PAGAMENTO LIBERADO')
      finalize(netId, src)
    end
  end
end)

-- desconexão: devolve o que estava em mãos (nada se perde)
AddEventHandler('playerDropped', function()
  local src = source
  for netId, s in pairs(steps) do
    if s.carrying[src] == 'engine' then
      s.carrying[src] = nil
      s.engineBy = nil
      -- motor (no chão ou no braço do player que saiu) volta como PROP NO CHÃO
      sendNearbyVisual(netId, 'chop:client:engineOut', { netId = netId })
    elseif s.carrying[src] and s.carrying[src] ~= 'wheel' then
      local key = s.carrying[src]
      s.carrying[src] = nil
      if s.parts[key] then s.parts[key] = false end -- pode cortar de novo
    elseif s.carrying[src] == 'wheel' then
      s.carrying[src] = nil
      s.ground = (s.ground or 0) + 1
    end
    s.wrench[src] = nil
    s.torch[src] = nil
    toolOwned[src] = nil
    for key, lock in pairs(s.partLocks or {}) do
      if lock and lock.src == src then s.partLocks[key] = nil end
    end
    if members[netId] then members[netId][src] = nil end
    local n = 0
    if members[netId] then for _ in pairs(members[netId]) do n = n + 1 end end
    if s.pilot == src or n == 0 then
      cancel(netId)
      if VCS.cancelSession then VCS.cancelSession(netId) end
    end
  end
end)

-- parada do recurso: cancela tudo
AddEventHandler('onResourceStop', function(res)
  if res ~= RES then return end
  for netId in pairs(steps) do
    cancel(netId)
    if VCS.cancelSession then VCS.cancelSession(netId) end
  end
end)
