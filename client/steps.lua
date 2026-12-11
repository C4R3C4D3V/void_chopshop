-- ======= BLINDAGEM DO LOOP DE ETAPAS (corpo isolado em StepsOne) =======
local StepsOne


--------------------------------------------------------------------
-- VOID CHOP SHOP — DESMANCHE PARALELO (client)
-- Todas as tarefas abrem ao mesmo tempo; cada membro escolhe a ordem:
--   · BANCADA [E] → UI para pegar a CHAVE e/ou o MAÇARICO
--   · CHAVE → desmonta RODAS (minigame dos parafusos) e solta o MOTOR
--   · MAÇARICO → corta PORTAS, CAPÔ e PORTA-MALA
--   · motor sai do carro e é levado NA MÃO (carry_box)
--     o conjunto é arrastado até o armazenamento do motor
-- Tudo que sai vira item nas MÃOS; deposita no ARMAZENAMENTO [E].
-- Ícones girando sobre cada peça + status ao vivo sobre o carro,
-- visível para todos os players em volta. Server é autoritativo.
--------------------------------------------------------------------
local RES = GetCurrentResourceName()
-- banner: versão NUMÉRICA do fxmanifest (v*.*.*)
local okV, ver = pcall(GetResourceMetadata, RES, 'version', 0)
print(('^2[VCS] ChopShop v%s^7'):format(tostring(ver or '?')))

-- ---------------------- estado local ----------------------
local SCfg = nil                 -- snapshot de pontos/props do servidor
-- resolve netId SEM spam de warning: quando o carro despawnou, só tenta
-- de novo a cada 5s (evita "GetNetworkObject: no object by ID" a cada frame)
local netFail = {} -- [netId] = timestamp de expiração
local function netVeh(netId)
  local now = GetGameTimer()
  local f = netFail[netId]
  if f and now < f then return 0 end
  local ok, veh = pcall(NetworkGetEntityFromNetworkId, netId)
  if not ok or not veh or veh == 0 or not DoesEntityExist(veh) then
    netFail[netId] = now + 5000
    return 0
  end
  return veh
end

local steps = {}                 -- [netId] = meu estado na sessão
local prep = {}                  -- espelho de chop:client:prep
local boards = {}                -- [netId] = status ao vivo (para TODOS)
local busy = false               -- UI/progresso em curso
local pendingCut = nil            -- reserva server-side aguardando confirmação
local cutGame = nil
local cutCleanup

local heldWrench, heldTorch = nil, nil
local chopDbg = false -- /chopdbg: painel de diagnóstico
local wheelCarryObj, partCarryObj = nil, nil
local partPoseKey = nil -- peça atualmente ajustável com /partepos
local partCarryRemote = {} -- peças na mão de OUTROS players (todos veem)
local wheelCarryRemote = {} -- rodas na mão de OUTROS players (todos veem)
local remoteCarryKind = {} -- tipo do objeto carregado por cada player remoto
local remoteCarryNetId = {} -- sessão dona do prop remoto; evita limpar sessões paralelas
local remoteCarryGen = {} -- invalida anexos remotos atrasados após depósito/troca
local clearRemoteSession
local toolCarryRemote = {} -- CHAVE/MAÇARICO na mão de OUTROS players (todos veem)
local stepErrShown = false -- HUD: erro das etapas já avisado (1x por sessão)
local stepErrLast = nil -- HUD: texto do ÚLTIMO erro (mostrado na tela em vermelho)
local dbgSteps = nil -- HUD: diagnóstico INTERNO do bloco das peças (StepsOne)
local dbgDisc, dbgTxt = -1, -1 -- HUD: discos/textos de peça desenhados no último frame
local dbgLogT = 0 -- throttle do log F8 do diag
local dbgGateT = 0 -- throttle do log do gate das peças
local enginePropObj = {} -- [netId] = motor no chão
local engineGroundPos = {} -- [netId] = posição do motor mesmo antes de o prop carregar
local engDbgT = 0 -- v2.4.23: gate do diagnóstico do motor (1 print / 3s)
local engineVisualGen = {} -- invalida props atrasados após pegar/guardar o motor
local engineHandObj = {} -- [netId] = motor carregado por participante
local visualSessionClosed = {} -- bloqueia eventos visuais tardios até nova sessão
local remoteAnimNetId = {} -- sessão da última animação remota por jogador
local animNetId = nil
local myFacOk

local function localSessionPlayer(serverId)
  serverId = tonumber(serverId)
  if not serverId then return false end
  local myId = GetPlayerServerId(PlayerId())
  if serverId == myId then return true end
  for netId, state in pairs(steps) do
    if prep[netId] and prep[netId].phase == 'active'
      and state.participants and state.participants[serverId] then return true end
  end
  return false
end

local function localSessionNetId(serverId)
  serverId = tonumber(serverId)
  if not serverId then return nil end
  for netId, state in pairs(steps) do
    if prep[netId] and prep[netId].phase == 'active'
      and state.participants and state.participants[serverId] then return netId end
  end
  return nil
end

local PART_DEFS = {
  { idx = 0, bone = 'door_dside_f', key = 'd0',    label = 'PORTA ESQUERDA' },
  { idx = 1, bone = 'door_pside_f', key = 'd1',    label = 'PORTA DIREITA' },
  { idx = 2, bone = 'door_dside_r', key = 'd2',    label = 'PORTA TRAS. ESQ.' },
  { idx = 3, bone = 'door_pside_r', key = 'd3',    label = 'PORTA TRAS. DIR.' },
  { idx = 4, bone = 'bonnet',       key = 'hood',  label = 'CAPÔ' },
  { idx = 5, bone = 'boot',         key = 'trunk', label = 'PORTA-MALA' },
}
-- v2.4.13 (decisão do dono): SISTEMA DE BATERIA REMOVIDO COMPLETAMENTE.

-- PROPS REAIS (modelos certos: capô/mala da DLC import/export, porta e roda)
local PART_PROPS = {
  d0 = 'prop_rub_carpart_02', d1 = 'prop_rub_carpart_02',
  d2 = 'prop_rub_carpart_02', d3 = 'prop_rub_carpart_02',
  hood = 'imp_prop_impexp_bonnet_04a', trunk = 'imp_prop_impexp_trunk_01a',
  engineHand = 'prop_car_engine_01',
  roda = 'prop_wheel_01',
}

-- ---------------------------------------------------------------
-- helpers básicos
-- ---------------------------------------------------------------
-- Resolve o ped de um jogador PELO SERVER ID da forma certa:
-- GetPlayerPed espera ÍNDICE de player, não server id (bug que quebrava
-- TODAS as animações broadcast e a peça na mão)
local function authorPed(sid)
  if not sid then return nil end
  local okP, pidx = pcall(GetPlayerFromServerId, sid)
  if not okP or not pidx or pidx == -1 then return nil end
  local okQ, ped = pcall(GetPlayerPed, pidx)
  if not okQ or not ped or ped == 0 or not DoesEntityExist(ped) then return nil end
  return ped
end

local function drawTxt3D(x, y, z, text, scale)
  local on, _x, _y = World3dToScreen2d(x, y, z)
  if not on then return end
  SetTextScale(scale or 0.42, scale or 0.42)
  SetTextFont(4)
  SetTextCentre(true)
  SetTextOutline()
  SetTextEntry('STRING')
  AddTextComponentString(text)
  DrawText(_x, _y)
end

-- seta para BAIXO apontando o alvo (marcador tipo 2 invertido)
-- disco de chão aterrissado no piso REAL (não afunda quando o ponto
-- foi setado na altura dos pés)
local function groundZ(x, y, zRef)
  local _, gz = GetGroundZFor_3dCoord(x, y, zRef + 0.5)
  if gz and gz > 0.0 then return gz + 0.05 end
  return zRef - 1.0
end

-- v2.4.39 — LINHA DE VISÃO (esquema do dono): ícone do CARRO só aparece
-- quando o player consegue vê-lo — atrás do carro = oculto; do lado certo
-- (rodando ao redor) = visível, para TODOS os players (cada client testa o
-- raio da PRÓPRIA câmera, multiplayer ok). Ray da câmera até o ponto:
-- bateu em algo (carro/prop/parede) ANTES de chegar = oculto.
-- 0.35m de tolerância: o ponto mordia a própria lataria (a roda É do carro).
local losCache = {}
local function losVisible(x, y, z)
  local cam = GetGameplayCamCoord()
  local dx, dy, dz = x - cam.x, y - cam.y, z - cam.z
  local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
  if dist < 0.5 then return true end
  local key = ('%.1f_%.1f_%.1f'):format(x, y, z)
  local now = GetGameTimer()
  local c = losCache[key]
  if c and (now - c.t) < 120 then return c.v end
  local visible = true
  local okS, handle = pcall(StartShapeTestRay, cam.x, cam.y, cam.z, x, y, z, 30, PlayerPedId(), 0)
  if okS and handle then
    local _, hit, endC = GetShapeTestResult(handle)
    if hit and hit == 1 and endC then
      local hd = #(vector3(endC.x, endC.y, endC.z) - vector3(cam.x, cam.y, cam.z))
      if hd < dist - 0.35 then visible = false end
    end
  end
  losCache[key] = { t = now, v = visible }
  return visible
end

-- v2.4.38 (prova do print do dono: com SÓ poly, o círculo da bancada e a
-- seta SUMIRAM) — desenho DUPLO:
--   · DrawMarker nativo = formato/cor clássicos (mas pode ser tapado)
--   · cilindro DrawPoly em tela (8 camadas, 0.5m) = SEM depth-test, sempre
--     visível de qualquer ângulo — corrige o disco plano que virava linha
-- Um falha, o outro aparece. Nunca mais círculo sumido.
local function discAt(x, y, zRef, size, rr, gg, bb, aa, oculto)
  if oculto and not losVisible(x, y, zRef) then return end
  -- 1) marker clássico (o olho já conhece esse formato)
  DrawMarker(1, x, y, groundZ(x, y, zRef), 0, 0, 0, 0, 0, 0, size, size, 0.6,
    rr, gg, bb, aa, false, false, 2, false, nil, nil, false)
  -- 2) cilindro em tela (sempre visível, sem depth-test)
  pcall(function()
    local gz = groundZ(x, y, zRef)
    local seg, CAMADAS, ALT = 20, 6, 0.45
    local aneis = {}
    for k = 0, CAMADAS do
      local zk = gz + (k / CAMADAS) * ALT
      local px, py = {}, {}
      for i = 0, seg - 1 do
        local ang = (i / seg) * (math.pi * 2)
        local ok, sx, sy = World3dToScreen2d(x + math.cos(ang) * size, y + math.sin(ang) * size, zk)
        if not ok then return end
        px[i], py[i] = sx, sy
      end
      aneis[k + 1] = { px, py }
    end
    for k = 1, CAMADAS do
      local pA, pB = aneis[k], aneis[k + 1]
      for i = 0, seg - 1 do
        local j = (i + 1) % seg
        DrawPoly(pA.px[i], pA.py[i], pA.px[j], pA.py[j], pB.px[i], pB.py[i], rr, gg, bb, aa)
        DrawPoly(pA.px[i], pA.py[i], pB.px[i], pB.py[i], pB.px[j], pB.py[j], rr, gg, bb, aa)
        DrawPoly(pA.px[i], pA.py[i], pB.px[j], pB.py[j], pA.px[j], pA.py[j], rr, gg, bb, aa)
      end
    end
  end)
end

-- ═══════════ ESQUEMA DE CÍRCULOS DO DONO (v2.4.8) ═══════════
-- 🔴 VERMELHO = BANCADA (pegar ferramenta)
-- 🟢 VERDE   = ARMAZENAMENTO (entrega — onde o valor é GARANTIDO)
-- 🟠 LARANJA  = LATARIA (peças: capô · porta-mala · portas)
-- 🔵 AZUL     = MOTOR (soltar do carro · carregar na mão — chave de roda)
local CIRCLES = {
  bancada = { 255, 70, 70, 120 },   -- vermelho
  store   = { 90, 255, 120, 120 },  -- verde
  rodas   = { 255, 212, 71, 110 },  -- amarelo
  motor   = { 60, 150, 255, 120 },  -- azul
  lataria = { 255, 140, 50, 120 },  -- laranja
}
-- TODO círculo do desmanche nasce AQUI (uma fonte, reorganizado)
-- v2.4.39: oculto = mostrar SÓ com linha de visão (rodas/peças/motor —
-- ficam atrás do carro = ocultos). bancada/store: sempre visíveis.
local function discCircle(tipo, x, y, zRef, size, oculto)
  local c = CIRCLES[tipo] or CIRCLES.rodas
  discAt(x, y, zRef, size, c[1], c[2], c[3], c[4], oculto)
end

-- v2.4.40: SETA DE VERDADE — o '▼' NÃO EXISTE na fonte do GTA (desenhava
-- como quadradinho vazio, prova do print do dono na armazenagem). Agora a
-- seta é feita com TRIÂNGULOS DrawPoly em tela (não depende de fonte) + o
-- DrawMarker clássico por baixo. Cor segue o círculo (dourado/verde/…).
local function drawArrowAt(x, y, z, rr, gg, bb)
  local on, sx, sy = World3dToScreen2d(x, y, z)
  if not on then return end
  local w, h = 0.016, 0.024          -- tamanho na TELA (mesmo de longe)
  local sw, sh = w * 0.36, h * 0.5
  local cy = sy - h * 0.45
  local lx, rx2 = sx - sw, sx + sw
  local ty, by = cy, cy + sh
  -- corpo da seta (retângulo = 2 triângulos)
  DrawPoly(lx, ty, lx, by, rx2, ty, rr, gg, bb, 235)
  DrawPoly(lx, by, rx2, by, rx2, ty, rr, gg, bb, 235)
  -- ponta (triângulo invertido)
  local hw = w * 0.62
  DrawPoly(sx - hw, by, sx, by + h * 0.5, sx + hw, by, rr, gg, bb, 235)
end

local function drawPointer(x, y, z, rr, gg, bb)
  local bob = 0.85 + math.sin((GetGameTimer() % 2000) / 2000 * math.pi * 2) * 0.12
  rr, gg, bb = rr or 255, gg or 212, bb or 71
  DrawMarker(2, x, y, z + bob, 0.0, 0.0, 0.0, 180.0, 0.0, 0.0, 0.30, 0.30, 0.30,
    rr, gg, bb, 220, false, true, 2, false, nil, nil, false)
  drawArrowAt(x, y, z + bob, rr, gg, bb)
end

local function loadModel(hash)
  RequestModel(hash)
  local t0 = GetGameTimer()
  while not HasModelLoaded(hash) and GetGameTimer() - t0 < 5000 do Wait(10) end
  return HasModelLoaded(hash)
end

-- anexa um objeto QUE JÁ EXISTE ao ped (mesma pose do box_carry)
local function attachExisting(obj, boneId, ox, oy, oz, rx, ry, rz, scale, pedAlvo)
  if not obj or not DoesEntityExist(obj) then return nil end
  -- v2.4.58: pedAlvo = QUEM carrega (o padrão é o próprio player; sem isso,
  -- no client de quem SÓ ASSISTIA o motor caía na mão do observador)
  local ped = (pedAlvo and DoesEntityExist(pedAlvo)) and pedAlvo or PlayerPedId()
  -- useSoftPinning=false: com soft pin o prop SOLTA quando atravessa geometria
  -- (portal da garagem, carro) e fica congelado no chão
  AttachEntityToEntity(obj, ped, GetPedBoneIndex(ped, boneId),
    ox or 0.0, oy or 0.0, oz or 0.0, rx or 0.0, ry or 0.0, rz or 0.0,
    true, false, false, true, 1, true)
  if scale and scale ~= 1.0 then pcall(SetEntityScale, obj, scale, scale, scale) end
  return obj
end

local function attachProp(model, boneId, ox, oy, oz, rx, ry, rz, scale)
  local hash = joaat(model)
  if not loadModel(hash) then return nil end
  local ped = PlayerPedId()
  -- cria PERTO do player (objetos nascidos em 0,0,0 ficam invisiveis/nao ativam)
  local pc = GetEntityCoords(ped)
  local obj = CreateObject(hash, pc.x, pc.y, pc.z, false, false, false)
  if not obj or obj == 0 then SetModelAsNoLongerNeeded(hash); return nil end
  AttachEntityToEntity(obj, ped, GetPedBoneIndex(ped, boneId),
    ox or 0.0, oy or 0.0, oz or 0.0, rx or 0.0, ry or 0.0, rz or 0.0,
    true, false, false, true, 1, true)
  if scale and scale ~= 1.0 then pcall(SetEntityScale, obj, scale, scale, scale) end
  SetModelAsNoLongerNeeded(hash)
  return obj
end

-- PROP na mão de OUTRO player (todos veem a peça/roda na mão do colega)
-- deleção GARANTIDA de prop local (sem isso sobra prop fantasma = maçarico duplo)
local function delProp(obj)
  if obj and DoesEntityExist(obj) then
    pcall(SetEntityAsMissionEntity, obj, true, true)
    pcall(DeleteEntity, obj)
  end
end

local function attachPropTo(ped, model, boneId, ox, oy, oz, rx, ry, rz, scale)
  if not ped or ped == 0 or not DoesEntityExist(ped) then return nil end
  local hash = joaat(model)
  if not loadModel(hash) then return nil end
  local pc = GetEntityCoords(ped)
  local obj = CreateObject(hash, pc.x, pc.y, pc.z, false, false, false)
  if not obj or obj == 0 then SetModelAsNoLongerNeeded(hash); return nil end
  AttachEntityToEntity(obj, ped, GetPedBoneIndex(ped, boneId),
    ox or 0.0, oy or 0.0, oz or 0.0, rx or 0.0, ry or 0.0, rz or 0.0,
    true, false, false, true, 1, true)
  if scale and scale ~= 1.0 then pcall(SetEntityScale, obj, scale, scale, scale) end
  SetModelAsNoLongerNeeded(hash)
  return obj
end

local function attachEngineCarryProp(ped, pose)
  pose = type(pose) == 'table' and pose or {}
  local configured = (SCfg and SCfg.engineModel)
    or (VCS.Defaults and VCS.Defaults.tools and VCS.Defaults.tools.engine and VCS.Defaults.tools.engine.model)
    or 'prop_car_engine_01'
  local models, seen = { configured, 'prop_car_engine_01', 'prop_car_engine_02' }, {}
  for _, model in ipairs(models) do
    if type(model) == 'string' and model ~= '' and not seen[model] then
      seen[model] = true
      -- v2.4.39: SEM SetEntityScale — único caminho do motor que as rodas
      -- não atravessam (rodas sc=1.0 = visíveis; motor sc=0.8 = invisível
      -- no build b3095, F8 do dono: prop "NA MÃO criado" e nada na tela).
      -- Pose do dono (engineHandPose) mantida: osso 60309, x/y/z/rx/ry/rz.
      local obj = attachPropTo(ped, model, 60309,
        pose.x or 0.10, pose.y or 0.15, pose.z or 0.30,
        pose.rx or -135.0, pose.ry or 290.0, pose.rz or 0.0, nil)
      if obj and DoesEntityExist(obj) then
        SetEntityVisible(obj, true, false)
        pcall(ResetEntityAlpha, obj)
        pcall(SetEntityLoadState, obj, true)
        pcall(SetEntityCollision, obj, false, false)
        print(('^2[VCS][motor-mao] prop %s h=%d vis=%s^7'):format(model, obj, tostring(IsEntityVisible(obj))))
        -- AUTO-EXIBIÇÃO: se algum sistema do jogo esconder o prop nos 4s
        -- após o pegar, volta sozinho (crava no F8)
        CreateThread(function()
          local t0 = GetGameTimer()
          while DoesEntityExist(obj) and GetGameTimer() - t0 < 4000 do
            if not IsEntityVisible(obj) then
              SetEntityVisible(obj, true, false)
              pcall(ResetEntityAlpha, obj)
              print('^3[VCS][motor-mao] prop estava INVISIVEL — reexibido^7')
            end
            Wait(400)
          end
        end)
        return obj
      end
    end
  end
  return nil
end

local function wheelCarryPose()
  local poses = (SCfg and SCfg.partsPose) or (VCS.Defaults and VCS.Defaults.partsPose) or {}
  local pose = type(poses.roda) == 'table' and poses.roda or {}
  return pose.x or 0.025, pose.y or 0.08, pose.z or 0.255,
    pose.rx or -145.0, pose.ry or 290.0, pose.rz or 0.0, pose.sc or 1.0
end

-- FX: faíscas + som de furadeira durante o corte (estilo chopshop)
local function ptfxReady()
  RequestNamedPtfxAsset('core')
  local t0 = GetGameTimer()
  while not HasNamedPtfxAssetLoaded('core') and GetGameTimer() - t0 < 3000 do Wait(10) end
  return HasNamedPtfxAssetLoaded('core')
end

local function fxStartOnBone(veh, boneName, scale)
  if not ptfxReady() then return nil end
  local bi = GetEntityBoneIndexByName(veh, boneName or '')
  UseParticleFxAssetNextCall('core', 'ent_sht_electrical_box_sp', 0)
  local fx = StartParticleFxLoopedOnEntityBone('ent_sht_electrical_box_sp', veh,
    0.0, 0.0, 0.0, 0.0, 0.0, 0.0, scale or 0.35, false, false, false, bi)
  return fx
end

local function fxStop(fx)
  if fx and fx ~= 0 then pcall(StopParticleFxLooped, fx, false) end
end

local function toScreen(x, y, z)
  local on, sx, sy = World3dToScreen2d(x, y, z)
  if not on then return nil end
  return { x = sx, y = sy }
end

-- Posição do motor somente pelo bone real; sem coordenada substituta.
local function enginePos(veh)
  local bi = GetEntityBoneIndexByName(veh, 'engine')
  if bi == -1 then return nil end
  return GetWorldPositionOfEntityBone(veh, bi)
end
-- Posição compartilhada do motor no chão: usada para criar o prop e para
-- manter o [E] disponível mesmo se o objeto visual atrasar no client.
-- v2.3.0: posição do motor ATUAL (motor múltiplo usa o bone do índice ei)
local function engineDropPos(veh, ei)
  -- v2.3.9 (decisão do dono): a QUEDA segue o ACESSO do motor —
  -- motor na FRENTE (capô): cai NO CHÃO na FRENTE do carro ·
  -- motor na TRASEIRA (porta-mala, infernus): cai NO CHÃO ATRÁS do carro.
  -- SEM bone (motor é sempre visual): cai na FRENTE, no chão.
  local vc0 = GetEntityCoords(veh)
  local f0 = GetEntityForwardVector(veh)
  -- v2.4.26 (decisão do dono: motor é 100% VISUAL, sem bone): a decisão
  -- frente/trás vem da LISTA DE MOTORES TRASEIROS (config_motores.lua) —
  -- o bone 'engine' só reforça quando existe. A dimensão do modelo NUNCA
  -- mais decide (quebrava: bound inflado mandava o ponto 20m+ longe —
  -- prova do dono: d=23.8 com ele ENCOSTADO no carro).
  local rear = VCS_ENGINE_IS_REAR and VCS_ENGINE_IS_REAR(veh) or false
  -- v2.4.25: MEIO-COMPRIMENTO pelos BONES DE RODA (nunca quebram) —
  -- a maior projeção |Y| das rodas + 0.35 = bico do carro. Clamp 1.6..3.6.
  local halfL = 2.2
  do
    local maxProj = 0.0
    for _, wbn in ipairs({ 'wheel_lf', 'wheel_rf', 'wheel_lr', 'wheel_rr', 'wheel_lm', 'wheel_rm', 'wheeloff_lf', 'wheeloff_rf', 'wheeloff_lr', 'wheeloff_rr' }) do
      local wbi = GetEntityBoneIndexByName(veh, wbn)
      if wbi ~= -1 then
        local wp = GetWorldPositionOfEntityBone(veh, wbi)
        if wp then
          local ap = math.abs((wp.x - vc0.x) * f0.x + (wp.y - vc0.y) * f0.y)
          if ap > maxProj then maxProj = ap end
        end
      end
    end
    if maxProj > 0.5 then halfL = math.min(3.6, math.max(1.6, maxProj + 0.35)) end
  end
  local yOff = rear and -(halfL + 0.6) or (halfL + 0.6)
  local off = GetOffsetFromEntityInWorldCoords(veh, 0.0, yOff, 0.0)
  local gz = off.z
  local okG, gZ = pcall(GetGroundZFor_3dCoord, off.x, off.y, off.z + 2.0)
  if okG and gZ then gz = gZ end
  return vector3(off.x, off.y, gz + 0.05)
end

-- v2.3.0: bones de motor da sessão atual (preenchido no sync)
engineBonesCache = engineBonesCache or nil
-- A peça só entra no fluxo se o veículo tiver o bone correspondente.
local function partExists(veh, def)
  -- v2.4.8 (decisão do dono): peça que o MODELO NÃO TEM (ex.: toros SEM
  -- porta-mala) — lista configurável em config.lua (pecasNaoTem). A peça
  -- listada nunca entra no fluxo, no círculo, no [E] nem no placar.
  local okM3, m3 = pcall(GetEntityModel, veh)
  if okM3 and m3 then
    local okN3, dn3 = pcall(GetDisplayNameFromVehicleModel, m3)
    if okN3 and dn3 and dn3 ~= '' then
      local naoTem = (SCfg and SCfg.pecasNaoTem) or (VCS.Defaults and VCS.Defaults.pecasNaoTem) or nil
      local lista = naoTem and naoTem[string.lower(dn3)] or nil
      if lista then
        for _, nk in ipairs(lista) do if nk == def.key then return false end end
      end
    end
  end
  return GetEntityBoneIndexByName(veh, def.bone) ~= -1
end

-- Ponto de interação da peça. v2.2.7 (ZONAS — FATOS add-on provados no dono):
-- o bone da peça pode nascer FANTASMA no CENTRO do carro (portas com x~0,
-- capô/mala com y~0) e a âncora caía no meio do veículo. Detecção de fantasma:
-- a posição vem da GEOMETRIA do modelo (dimensões + eixo do carro), mantendo
-- a altura do bone. Bone bom continua mandando (Youga3 etc. intactos).
local function partAnchor(veh, def)
  local bi = GetEntityBoneIndexByName(veh, def.bone)
  if bi == -1 then return nil end
  local wp = GetWorldPositionOfEntityBone(veh, bi)
  if not wp then return nil end
  local vc = GetEntityCoords(veh)
  if #(wp - vc) > 12.0 then return nil end
  local localPos = GetOffsetFromEntityGivenWorldCoords(veh, wp.x, wp.y, wp.z)
  local k = def.key
  local okD, mn, mx = pcall(GetModelDimensions, GetEntityModel(veh))
  local halfW = (okD and mx and math.abs(mx.x)) or 0.92
  local halfL = (okD and mx and tonumber(mx.y)) or 2.1
  if halfW < 0.3 then halfW = 0.35 end
  local lx, ly, fantasma = localPos.x, localPos.y, false
  if k == 'd0' or k == 'd2' then
    if lx > -0.35 then lx = -(halfW + 0.10); fantasma = true end
  elseif k == 'd1' or k == 'd3' then
    if lx < 0.35 then lx = (halfW + 0.10); fantasma = true end
  elseif k == 'hood' then
    if ly < 0.9 then ly = halfL * 0.55; fantasma = true end
  elseif k == 'trunk' then
    if ly > -0.9 then ly = -halfL * 0.55; fantasma = true end
  end
  local x, y, z = lx, ly, localPos.z
  if fantasma then
    if k == 'd0' or k == 'd2' then x = x - 0.20
    elseif k == 'd1' or k == 'd3' then x = x + 0.20
    elseif k == 'hood' then y = y + 0.20
    else y = y - 0.20 end
  else
    if k == 'd0' or k == 'd2' then x = x - 0.20 -- lado esquerdo
    elseif k == 'd1' or k == 'd3' then x = x + 0.20 -- lado direito
    elseif k == 'hood' then y = y + 0.20 -- frente
    else y = y - 0.20 end -- traseira
  end
  return GetOffsetFromEntityInWorldCoords(veh, x, y, z)
end

-- v2.4.29 (decisão do dono): o MOTOR nasce NO MESMO LUGAR do círculo de
-- corte do CAPÔ (motor frente) ou do PORTA-MALA (motor traseiro) —
-- reaproveita o partAnchor da própria peça. Fallback: bico do carro pelos
-- bones das RODAS (nunca quebram).
local function enginePanelAnchor(veh, rear)
  local wantKey = rear and 'trunk' or 'hood'
  for _, def in ipairs(PART_DEFS) do
    if def.key == wantKey then
      local p = partAnchor(veh, def)
      if p then return p end
      break
    end
  end
  local vc = GetEntityCoords(veh)
  local f = GetEntityForwardVector(veh)
  local maxProj = 0.0
  for _, wbn in ipairs({ 'wheel_lf', 'wheel_rf', 'wheel_lr', 'wheel_rr', 'wheel_lm', 'wheel_rm' }) do
    local wbi = GetEntityBoneIndexByName(veh, wbn)
    if wbi ~= -1 then
      local wp = GetWorldPositionOfEntityBone(veh, wbi)
      if wp then
        local ap = math.abs((wp.x - vc.x) * f.x + (wp.y - vc.y) * f.y)
        if ap > maxProj then maxProj = ap end
      end
    end
  end
  local halfL = (maxProj > 0.5) and math.min(3.6, math.max(1.6, maxProj + 0.2)) or 2.0
  return GetOffsetFromEntityInWorldCoords(veh, 0.0, rear and -(halfL * 0.75) or (halfL * 0.75), 0.0)
end

-- ---------------------------------------------------------------
-- RODAS DINÂMICAS: motos 2 · carros 4 · 6 rodas · o que vier
-- (bones reais do veículo, com cache)
-- ---------------------------------------------------------------
-- bones de roda CONHECIDOS (não existe GetEntityBoneName no client):
-- slots de posicao (lf/rf/ml/mr/rl/rr) — indice real resolvido no wheelList (0..NumWheels-1)
-- Slots de posição (lf/rf/ml/mr/rl/rr) em vez de índice fixo: o índice REAL
-- dos natives depende de GetVehicleNumberOfWheels e é resolvido no wheelList.
-- Ordem importa: bones canônicos primeiro; variantes caem no dedupe por posição.
local WHEEL_BONES = {
  { 'wheel_lf', 'lf' }, { 'wheel_rf', 'rf' },
  { 'wheel_lr', 'rl' }, { 'wheel_rr', 'rr' },
  { 'wheel_f', 'f' }, { 'wheel_rear', 'r' },
  { 'wheel_lm', 'ml' }, { 'wheel_rm', 'mr' },
  { 'wheel_lm1', 'ml' }, { 'wheel_rm1', 'mr' },
  { 'wheel_lm2', 'ml' }, { 'wheel_rm2', 'mr' },
  { 'wheel_lm3', 'ml' }, { 'wheel_rm3', 'mr' },
  { 'wheels_l', 'lf' }, { 'wheels_r', 'rf' },
  { 'wheel_l', 'lf' }, { 'wheel_r', 'rf' }
}
local wheelCache, wheelCacheT = {}, {}
local wheelLogged = {} -- log único de sondagem por veículo (F8)
local wheelInverted = {} -- [veh] = true quando o modelo responde com os índices trocados (add-ons)

-- A roda esta FISICAMENTE no veiculo? MESMO espaco de indice dos natives de
-- quebra (doc Cfx): 0 ate NumWheels-1 — carro de 4 rodas: 0=LF · 1=RF ·
-- 2=LR · 3=RR (2/3 sao as TRASEIRAS); moto: 0=dianteira · 1=traseira.
local function wheelPhysicallyPresent(veh, idx)
  -- FATOS GTA V: broken-off É o estado da roda ARRANCADA (0xCF1BC668);
  -- 'removed' é o estado da roda escondida — checamos os dois.
  local okA, bro = pcall(IsVehicleWheelBrokenOff, veh, idx)
  if okA and bro == true then return false end
  local okB, rem = pcall(IsVehicleWheelRemoved, veh, idx)
  if not okB then return true end -- sem natives: presume presente (servidor corrige)
  return rem == false
end

-- Mapeia o indice wheelList (0=LF,1=RF,2=LR,3=RR · moto 0=frente,1=tras) para o
-- indice REAL do BreakOffVehicleWheel.
-- FATOS GTA V (a pegadinha definitiva): o BreakOff usa o INDICE SEQUENCIAL na
-- ordem canonica dos bones de roda:
--   wheel_lf(0), wheel_rf(1), wheel_lm1(2), wheel_rm1(3), wheel_lr(4), wheel_rr(5),
--   wheel_lm2(6), wheel_rm2(7), wheel_lm3(8), wheel_rm3(9)
-- CONTANDO os slots VIRTUAIS do chassi: add-ons baseados em chassi 6 rodas tem
-- lm1/rm1 fantasma no eixo do meio, entao as traseiras reais ficam em 4/5 —
-- arrancar 2/3 nao faz NADA (rodas fantasma). A regra do indice:
--   andar a lista canonica; cada bone ATIVO consome 1 indice real;
--   cada slot VAZIO do eixo do meio consome 1 indice VIRTUAL (fanta)
--   ate esgotar os virtuais (GetVehicleNumberOfWheels - rodas ativas).
-- Camada extra: calibração aprendida por flip (IsVehicleWheelBrokenOff) por MODELO.
local wheelSpaceCalib = {} -- [modelHash] = { [wantIdx] = nativeIdx }
-- FATO CONFIRMADO EM TESTE (toros): o PAR TRASEIRO de alguns add-ons vem com
-- a ordem física TROCADA (o índice canônico do LR arranca o RR e vice-versa)
-- enquanto as dianteiras vêm CERTAS. E GetVehicleWheelYOffset NÃO EXISTE
-- (Y=nil) — sem ele, frente/trás empata. Solução: TROCA FIXA do par traseiro
-- por NOME de modelo (persistida no servidor, toros já vem de fábrica),
-- comandável por admin (chop:server:toggleRearSwap).

local CANONICAL_WHEEL_BONES = {
  'wheel_lf', 'wheel_rf', 'wheel_lm1', 'wheel_rm1', 'wheel_lr',
  'wheel_rr', 'wheel_lm2', 'wheel_rm2', 'wheel_lm3', 'wheel_rm3'
}

-- retorna { bone = physicsIdx } para as rodas ATIVAS do veiculo
-- v2.4.20: MAPA CONGELADO (prova do F8 do dono: AVALIA muda a cada roda
-- removida — 'wheel_rf->0' com a esquerda fora — porque o bone RENOMEIA
-- quando a roda quebra). O mapa é computado UMA VEZ com o carro INTEIRO
-- (todos os bones vivos = posição certa de cada um) e fica travado pro
-- resto da sessão. Fallback/hide/visual usam o mapa CONFIÁVEL.
local wheelMapFrozen = {}
-- v2.4.53: TROCA EIXO MEIO<->TRASEIRA por modelo (verdade do dono, /rodaxle).
-- Prova do dono no Hauler: apertava a roda do MEIO e saía a TRASEIRA — o
-- GTA numera o eixo traseiro ANTES do do meio nesse modelo. As posições
-- dos [E] ficam INTOCADAS; só o índice da arrancada troca.
local function aplicarSwapEixo(veh, mapa)
  if not mapa then return mapa end
  local okM, model = pcall(GetEntityModel, veh)
  if not okM or not model then return mapa end
  local okN, dn = pcall(GetDisplayNameFromVehicleModel, model)
  if not okN or type(dn) ~= 'string' or dn == '' then return mapa end
  -- v2.4.54: HAULER de fábrica — provado no F8 do dono (apertou a 6/traseira
  -- e saiu a 4/meio): a ordem nativa é 0,1 dianteiras · 2,3 TRASEIRAS ·
  -- 4,5 MEIO. /rodaxle pode LIGAR outros modelos ou DESLIGAR este.
  local AXL = { hauler = true, hauler2 = true } -- v2.4.55: hauler2 é o addon do dono (mesma família)
  local swap = SCfg and SCfg.wheelAxleSwap and SCfg.wheelAxleSwap[string.lower(dn)]
  if swap == nil then swap = AXL[string.lower(dn)] end
  if not swap then return mapa end
  local lm, lr = mapa['wheel_lm1'], mapa['wheel_lr']
  local rm, rr = mapa['wheel_rm1'], mapa['wheel_rr']
  if lm and lr then mapa['wheel_lm1'], mapa['wheel_lr'] = lr, lm end
  if rm and rr then mapa['wheel_rm1'], mapa['wheel_rr'] = rr, rm end
  return mapa
end
local function buildBonePhysicsMap(veh)
  if wheelMapFrozen[veh] then return wheelMapFrozen[veh] end
  local okNW, nW = pcall(GetVehicleNumberOfWheels, veh)
  if not okNW or not nW or nW < 1 then return nil end
  local vc = GetEntityCoords(veh)
  local mapa, contador, virtuais = {}, 0, 0
  -- v2.4.3 FATO (prova do dono, toros): ao quebrar a roda o BONE RENOMEIA
  -- (wheel_lf -> 'syntl16') e some do GetEntityBoneIndexByName — mas o native
  -- segue contando a roda (nW=4). Contar as quebradas como 'virtuais'
  -- empurrava as rodas VIVAS pros slots das MORTAS (wheel_rf->0 com a 0 já
  -- fora) e o [E] da dianteira-direita nunca chegava. AGORA: quando a
  -- contagem de bones VIVOS casa com a de rodas NÃO quebradas, os bones
  -- vivos recebem os ÍNDICES VIVOS, em ordem canônica.
  local vivo = {}
  for i = 0, nW - 1 do
    local okA, bro = pcall(IsVehicleWheelBrokenOff, veh, i)
    vivo[#vivo + 1] = not (okA and bro == true)
  end
  -- primeiro: quantos bones de roda REAIS existem
  local ativos = {}
  for _, boneName in ipairs(CANONICAL_WHEEL_BONES) do
    local bi = GetEntityBoneIndexByName(veh, boneName)
    if bi ~= -1 then
      local pos = GetWorldPositionOfEntityBone(veh, bi)
      local d = #(pos - vc)
      if d > 0.5 then ativos[#ativos + 1] = boneName end
    end
  end
  local nVivos = 0
  for i = 1, #vivo do if vivo[i] then nVivos = nVivos + 1 end end
  if #ativos ~= nVivos then
    virtuais = nW - #ativos
    if virtuais < 0 then virtuais = 0 end
    -- andar a ordem canonica: bone ativo = roda real; slot vazio do meio = fantasma
    local restantesVirtuais = virtuais
    for _, boneName in ipairs(CANONICAL_WHEEL_BONES) do
      local bi = GetEntityBoneIndexByName(veh, boneName)
      local pos = (bi ~= -1) and GetWorldPositionOfEntityBone(veh, bi) or nil
      local ativo = pos and (#(pos - vc) > 0.5)
      if ativo then
        mapa[boneName] = contador
        contador = contador + 1
      elseif restantesVirtuais > 0 and boneName:find('l[mr]') then
        -- slot fantasma (eixo do meio sem bone/roda visivel) — consome indice
        restantesVirtuais = restantesVirtuais - 1
        contador = contador + 1
      end
    end
    return aplicarSwapEixo(veh, mapa)
  end
  -- NOVO: bones vivos -> índices vivos, em ordem canônica (roda quebrada
  -- NÃO consome slot — o seu bone renomeou e saiu da lista)
  local li = 0
  for _, boneName in ipairs(CANONICAL_WHEEL_BONES) do
    local bi = GetEntityBoneIndexByName(veh, boneName)
    if bi ~= -1 then
      local pos = GetWorldPositionOfEntityBone(veh, bi)
      if pos and #(pos - vc) > 0.5 then
        while li <= #vivo and not vivo[li + 1] do li = li + 1 end
        if li <= #vivo then mapa[boneName] = li; li = li + 1 end
      end
    end
  end
  return aplicarSwapEixo(veh, mapa)
end

local function nativeWheelIndex(veh, wantIdx, boneName)
  -- 1) calibração aprendida por modelo manda
  local okM, model = pcall(GetEntityModel, veh)
  if okM and model and wheelSpaceCalib[model] and wheelSpaceCalib[model][wantIdx] then
    return wheelSpaceCalib[model][wantIdx]
  end
  -- 2) ordem canonica com slots virtuais (o fix definitivo)
  if boneName then
    local mapa = buildBonePhysicsMap(veh)
    if mapa and mapa[boneName] then return mapa[boneName] end
  end
  -- 3) fallback: identidade (comportamento antigo)
  return wantIdx
end

-- ─── DETECÇÃO AUTOMÁTICA da convenção dos offsets + PERMUTA física ───
-- Testa 4 hipóteses de eixo para GetVehicleWheelX/YOffset (X=lateral/Y=prof
-- e a cruzada, com os 2 sinais) e escolhe a que melhor casa as posições
-- físicas com os bones reais. Resultado cacheado POR MODELO.
local wheelAxisCache = {} -- [modelHash] = { pos = { [i] = {lat=,fwd=} } }

local function detectWheelAxis(veh)
  local okM, model = pcall(GetEntityModel, veh)
  if okM and model and wheelAxisCache[model] then return wheelAxisCache[model] end
  local okNW, nW = pcall(GetVehicleNumberOfWheels, veh)
  if not okNW or not nW or nW < 1 then return nil end
  local off = {}
  for i = 0, nW - 1 do
    local okX, x = pcall(GetVehicleWheelXOffset, veh, i)
    local okY, y = pcall(GetVehicleWheelYOffset, veh, i)
    if not okX or not okY then return nil end -- sem offsets: fallback canônico
    off[i] = { x = tonumber(x) or 0.0, y = tonumber(y) or 0.0 }
  end
  local wheels = wheelList(veh)
  if #wheels == 0 then return nil end
  local best, bestScore = nil, math.huge
  for h = 1, 4 do
    local score = 0.0
    for _, w in ipairs(wheels) do
      local melhor = math.huge
      for i = 0, nW - 1 do
        local lat, fwd
        if h == 1 then lat, fwd = off[i].x, off[i].y
        elseif h == 2 then lat, fwd = off[i].x, -off[i].y
        elseif h == 3 then lat, fwd = off[i].y, off[i].x
        else lat, fwd = off[i].y, -off[i].x end
        local dd = math.abs(lat - (w.side or 0.0)) + math.abs(fwd - (w.fwd or 0.0))
        if dd < melhor then melhor = dd end
      end
      score = score + melhor
    end
    if score < bestScore then best, bestScore = h, score end
  end
  if not best or bestScore > 0.9 then return nil end -- offsets inúteis
  local pos = {}
  for i = 0, nW - 1 do
    local lat, fwd
    if best == 1 then lat, fwd = off[i].x, off[i].y
    elseif best == 2 then lat, fwd = off[i].x, -off[i].y
    elseif best == 3 then lat, fwd = off[i].y, off[i].x
    else lat, fwd = off[i].y, -off[i].x end
    pos[i] = { lat = lat, fwd = fwd }
  end
  local res = { pos = pos }
  if okM and model then wheelAxisCache[model] = res end
  return res
end

-- snapshot do estado da roda: broken-off É o estado da roda ARRANCADA;
-- removed é o estado da roda 'escondida' — mecanismos DIFERENTES no GTA V
local function snapshotWheelStates(veh)
  local okNW, nW = pcall(GetVehicleNumberOfWheels, veh)
  local st = {}
  if not okNW or not nW or nW < 1 then return st end
  for i = 0, nW - 1 do
    local okA, bro = pcall(IsVehicleWheelBrokenOff, veh, i)
    if okA then
      st[i] = (bro == true) or false
    else
      local okB, rem = pcall(IsVehicleWheelRemoved, veh, i)
      st[i] = (okB and rem == true) or false
    end
  end
  return st
end

-- apos uma quebra: qual indice mudou de presente->arrancada?
local function findFlippedWheel(veh, before)
  local okNW, nW = pcall(GetVehicleNumberOfWheels, veh)
  if not okNW or not nW then return nil end
  for i = 0, nW - 1 do
    local okA, bro = pcall(IsVehicleWheelBrokenOff, veh, i)
    local agora = (okA and bro == true) or false
    if agora and not before[i] then return i end
  end
  for i = 0, nW - 1 do
    local okA, rem = pcall(IsVehicleWheelRemoved, veh, i)
    local agora = (okA and rem == true) or false
    if agora and not before[i] then return i end
  end
  return nil
end

local function wheelList(veh, allowedIndices)
  -- Sem bones detectados não há roda válida para marcar ou remover.
  if type(allowedIndices) == 'table' and #allowedIndices == 0 then return {} end
  local now = GetGameTimer()
  local cached = wheelCache[veh]
  if cached and now - (wheelCacheT[veh] or 0) < 1500 then
    if type(allowedIndices) ~= 'table' then return cached end
    local allowed, filtered = {}, {}
    for _, idx in ipairs(allowedIndices) do allowed[tonumber(idx)] = true end
    for _, wheel in ipairs(cached) do if allowed[wheel.idx] then filtered[#filtered + 1] = wheel end end
    return filtered
  end
  local allowed = nil
  if type(allowedIndices) == 'table' then
    allowed = {}
    for _, idx in ipairs(allowedIndices) do
      idx = tonumber(idx)
      if idx and idx >= 0 and (idx <= 7 or idx == 45 or idx == 47) then allowed[idx] = true end
    end
  end
  local okNW, numWheels = pcall(GetVehicleNumberOfWheels, veh)
  if not okNW or not numWheels or numWheels < 1 then numWheels = 4 end
  local vc = GetEntityCoords(veh)
  local fvec = GetEntityForwardVector(veh)
  -- GetEntityRightVector nao existe nesta runtime; right = forward girado 90 graus
  local rvec = vector3(fvec.y, -fvec.x, 0.0)
  -- PASSO 1: coleta todos os bones de roda reais (dedupe por posicao —
  -- variantes tipo wheel_l/wheels_l caem no mesmo lugar do bone canonico)
  local cands, seenPos = {}, {}
  for _, entry in ipairs(WHEEL_BONES) do
    local boneIndex = GetEntityBoneIndexByName(veh, entry[1])
    if boneIndex ~= -1 then
      local pos = GetWorldPositionOfEntityBone(veh, boneIndex)
      if pos then
        local dx, dy = pos.x - vc.x, pos.y - vc.y
        local distance = math.sqrt(dx * dx + dy * dy)
        if distance > 0.5 then
          local posKey = string.format('%.1f_%.1f_%.1f', pos.x, pos.y, pos.z)
          if not seenPos[posKey] then
            seenPos[posKey] = true
            cands[#cands + 1] = {
              pos = pos, dx = dx, dy = dy,
              fwd = dx * fvec.x + dy * fvec.y,
              side = dx * rvec.x + dy * rvec.y,
              bone = entry[1],
            }
          end
        end
      end
    end
  end
  -- PASSO 2: indice NO ESPACO DO NATIVE (0..NumWheels-1, doc Cfx).
  -- A ordem da lista de rodas do jogo é pares (esq,dir) da FRENTE para TRAS:
  -- 4 rodas: 0=LF · 1=RF · 2=LR · 3=RR (2/3 sao as TRASEIRAS)
  -- 2 rodas: 0=dianteira · 1=traseira · 6 rodas: 0..5 com eixos no meio.
  -- Era aqui que saia a roda errada: usava 4/5 (enumeracao de BONE) onde o
  -- native espera 0..N-1. Mapeamento por POSIÇÃO REAL (à prova de add-on).
  -- PASSO 2 (v2.2.5): SLOTS EXPLÍCITOS por eixo+lado.
  -- FATOS ADD-ON (toros/infernus, provas [VCS][AVALIA] do dono): bones FANTASMA
  -- no centro do carro (s0.00·f0.00) e pares FALTANDO faziam marcadores
  -- nascerem no lugar ERRADO ou NÃO ACHEGAREM ('não consigo acessar as duas
  -- rodas da direita'). Agora cada slot do native (0..N-1, pares esq/dir da
  -- frente pra trás; moto 0=frente/1=trás) tem a posição esperada calculada
  -- pelas dimensões do MODELO; casa o bone real mais próximo da posição e
  -- SINTETIZA o marcador do que faltar. Rodas vanilla (4 bones reais) caem
  -- exatamente nos mesmos slots de antes.
  local okDim, mnD, mxDim = pcall(GetModelDimensions, GetEntityModel(veh))
  local lenV = (okDim and mxDim and (mxDim.y - mnD.y)) or 4.0
  local halfWv = (okDim and mxDim and math.abs(mxDim.x) or 0.92)
  if halfWv < 0.3 then halfWv = 0.35 end
  local byIdx, usados = {}, {}
  local function nearest(dir, tf)
    local melhor, melhorD = nil, nil
    for _, c in ipairs(cands) do
      local fantasma = math.abs(c.side) <= 0.05 and math.abs(c.fwd) <= 0.05
      local okLado = (dir == 0) or (dir < 0 and c.side < -0.1) or (dir > 0 and c.side > 0.1)
      if not usados[c] and not fantasma and okLado then
        local df = math.abs(c.fwd - tf)
        -- CAP: bone de EIXO ERRADO não casa (toros: o único bone esquerdo é o
        -- TRASEIRO — sem cap ele rouba o slot da frente e a traseira fica sem
        -- marcador). Longe demais = slot SINTETIZADO.
        if df <= lenV * 0.25 and (not melhorD or df < melhorD) then melhor, melhorD = c, df end
      end
    end
    return melhor
  end
  local function sintetiza(dir, tf)
    -- ALTURA DE RODA (prova dos vídeos do dono): z do CENTRO do chassi = meio
    -- do corpo (altura de janela). Roda fica rente ao solo: base do modelo +
    -- raio aproximado.
    local sz = (okDim and mnD and (mnD.z + (numWheels == 2 and 0.30 or 0.36))) or (vc.z - 0.30)
    local ox = fvec.x * tf + rvec.x * dir * halfWv
    local oy = fvec.y * tf + rvec.y * dir * halfWv
    return { pos = vector3(vc.x + ox, vc.y + oy, sz),
      dx = ox, dy = oy, side = dir * halfWv, fwd = tf,
      bone = ('synt%s%s'):format(dir > 0 and 'r' or (dir < 0 and 'l' or 'm'), tostring(math.floor(tf * 10))) }
  end
  local nAx = math.ceil(numWheels / 2)
  for s = 0, numWheels - 1 do
    local eixo = math.floor(s / 2) + 1
    local frac = (nAx > 1) and (0.32 * (1 - 2 * (eixo - 1) / (nAx - 1))) or 0.0
    -- moto: marcadores no EIXO (dir 0); carro: par=esquerdo, ímpar=direito
    local dir = (numWheels == 2) and 0 or ((s % 2 == 0) and -1 or 1)
    local c = nearest(dir, frac * lenV)
    if not c then c = sintetiza(dir, frac * lenV) end
    usados[c] = true
    byIdx[s] = c
  end
  -- ─── OFFSETS DO DONO (v2.3.1): tabela por modelo vence TUDO ───
  -- FATOS add-on: bones mentem (fantasma/cruzados) e geometria é genérica.
  -- O offset registrado com /rodaponto é a VERDADE do dono para o modelo
  -- (mesma filosofia do chopshop: pose fixa e confiável por modelo).
  local nomeOvr = nil
  do
    local okM4, model4 = pcall(GetEntityModel, veh)
    if okM4 and model4 then
      local okN4, dn4 = pcall(GetDisplayNameFromVehicleModel, model4)
      if okN4 and type(dn4) == 'string' and dn4 ~= '' then nomeOvr = string.lower(dn4) end
    end
  end
  local posOvr = (nomeOvr and SCfg and SCfg.wheelPosMap) and SCfg.wheelPosMap[nomeOvr] or nil
  if posOvr and next(posOvr) ~= nil then
    local full = {}
    for idx = 0, numWheels - 1 do
      local t = posOvr[tostring(idx)]
      if type(t) == 'table' and t.x and t.y then
        local wp = GetOffsetFromEntityInWorldCoords(veh, t.x, t.y, t.z or 0.0)
        local lx, ly = t.x, t.y
        local outward = math.max(math.sqrt(lx * lx + ly * ly), 0.001)
        full[#full + 1] = {
          idx = idx,
          pos = vector3(wp.x + lx / outward * 0.20, wp.y + ly / outward * 0.20, wp.z),
          wheelPos = wp, bone = ('ovr%d'):format(idx),
        }
      end
    end
    if #full > 0 then
      table.sort(full, function(a, b) return a.idx < b.idx end)
      wheelCache[veh] = full
      wheelCacheT[veh] = now
      if allowed then
        local f = {}
        for _, w in ipairs(full) do if allowed[w.idx] then f[#f + 1] = w end end
        table.sort(f, function(a, b) return a.idx < b.idx end)
        return f
      end
      return full
    end
  end
  local full = {}
  for idx, c in pairs(byIdx) do
    local outward = math.max(math.sqrt(c.dx * c.dx + c.dy * c.dy), 0.001)
    -- Marcador/prompt 20 cm para fora do centro do veículo, mantendo
    -- wheelPos no bone real para identificar o índice removido.
    local markerPos = vector3(c.pos.x + c.dx / outward * 0.20,
      c.pos.y + c.dy / outward * 0.20, c.pos.z)
    full[#full + 1] = { idx = idx, pos = markerPos, wheelPos = c.pos, bone = c.bone }
  end
  table.sort(full, function(a, b) return a.idx < b.idx end)
  -- cache guarda a lista COMPLETA; o filtro por allowedIndices não contamina
  wheelCache[veh] = full
  wheelCacheT[veh] = now
  local list = full
  if allowed then
    local f = {}
    for _, w in ipairs(full) do
      if allowed[w.idx] then f[#f + 1] = w end
    end
    list = f
  end
  table.sort(list, function(a, b) return a.idx < b.idx end)
  wheelCacheT[veh] = wheelCacheT[veh] or now
  if not wheelLogged[veh] then
    wheelLogged[veh] = true
    if chopDbg then
      local parts = {}
      for _, w in ipairs(list) do parts[#parts + 1] = ('%s@%d'):format(w.bone, w.idx) end
      local okN, dn = pcall(GetDisplayNameFromVehicleModel, GetEntityModel(veh))
      print(('^3[VCS] %s rodas: %s^7'):format(tostring(okN and dn or '?'),
        #list > 0 and table.concat(parts, ', ') or 'nenhum bone de roda'))
    end
  end
  return list
end

-- ---------------------------------------------------------------
-- CAVALETES (jack stands) da sessão
-- 4 cavaletes vermelhos EMBAIXO DO CHASSI (um junto a cada roda): aparecem
-- quando a sessão do desmanche INICIA, somem se a sessão acabar/cancelar
-- (player sair, carro despawnar) e no pagamento (stepSync done). Locais,
-- sem colisão (decorativo) — nada trava o jogador.
-- ---------------------------------------------------------------
local jackStandProps = {} -- [netId] = { obj, ... }
local JACK_STAND_MODELS = { 'imp_prop_axel_stand_01a', 'xs_prop_x18_axel_stand_01a', 'ba_dlc_ba_int2_axel_stand_01a' }

local function delJackStands(netId)
  local list = jackStandProps[netId]
  if list then
    for _, obj in ipairs(list) do delProp(obj) end
    jackStandProps[netId] = nil
  end
end

local function ensureJackStands(netId)
  if jackStandProps[netId] then return end
  local veh = NetworkGetEntityFromNetworkId(netId)
  if not veh or veh == 0 or not DoesEntityExist(veh) then return end
  local class = GetVehicleClass(veh)
  if class == 8 or class == 13 then return end -- moto/bicicleta não usa cavalete
  -- NÃO MEXE NO VEÍCULO (fato v2.1.1: SetEntityCoords/Freeze no carro de
  -- rede dessincroniza o dono da entidade -> carro 'indisponível' -> sessão
  -- cancelada e despawn). Os cavaletes se ADAPTAM à altura do chassi.
  local model = nil
  for _, m in ipairs(JACK_STAND_MODELS) do
    local h = joaat(m)
    if loadModel(h) then model = h; SetModelAsNoLongerNeeded(h); break end
  end
  if not model then print('^1[VCS] modelo do cavalete não carregou^7'); return end
  local vc = GetEntityCoords(veh)
  local stands = {}
  local wheels = wheelList(veh)
  local n = math.min(#wheels, 4)
  for i = 1, n do
    local w = wheels[i]
    local bp = w.wheelPos or w.pos
    if bp then
      -- NO LUGAR DA RODA: logo junto dela, meio passo pra dentro do chassi
      local tcx, tcy = vc.x - bp.x, vc.y - bp.y
      local tl = math.sqrt(tcx * tcx + tcy * tcy)
      if tl > 0.01 then tcx, tcy = tcx / tl, tcy / tl end
      local spx, spy = bp.x + tcx * 0.08, bp.y + tcy * 0.08
      local okG, gz = pcall(GetGroundZFor_3dCoord, spx, spy, bp.z + 1.0, false)
      local spz = (okG and type(gz) == 'number') and gz or (bp.z - 0.35)
      -- escala: o TOPO do cavalete encosta no eixo/chassi no ponto da roda
      -- (imp_prop_axel_stand_01a tem ~0.76m de altura nativa)
      local s = ((bp.z - 0.03) - spz) / 0.76
      if s < 0.35 then s = 0.35 elseif s > 1.1 then s = 1.1 end
      local obj = CreateObject(model, spx, spy, spz, false, false, false)
      if obj and obj ~= 0 then
        SetEntityHeading(obj, GetEntityHeading(veh))
        pcall(SetEntityScale, obj, s, s, s)
        FreezeEntityPosition(obj, true)
        pcall(SetEntityCollision, obj, false, false)
        stands[#stands + 1] = obj
      end
    end
  end
  if #stands > 0 then
    jackStandProps[netId] = stands
  else
    SetModelAsNoLongerNeeded(model)
  end
end

-- ---------------------------------------------------------------
-- sync do servidor
-- ---------------------------------------------------------------
RegisterNetEvent('chop:client:stepCfg', function(data)
  if type(data) ~= 'table' then return end
  SCfg = SCfg or {}
  local incoming = type(data.toolsCfg) == 'table' and data.toolsCfg or data
  for k, v in pairs(incoming) do SCfg[k] = v end
end)

RegisterNetEvent('chop:client:stepSync', function(data)
  if not data or type(data.netId) ~= 'number' then return end
  if data.step == 'done' or data.step == 'cancel' then
    do
      local vehC = NetworkGetEntityFromNetworkId(data.netId)
      if vehC and vehC ~= 0 then wheelMapFrozen[vehC] = nil end
    end
    if cutGame and cutGame.netId == data.netId and cutCleanup then cutCleanup(true) end
    if pendingCut and pendingCut.netId == data.netId then
      TriggerServerEvent('chop:server:cutRelease', pendingCut.netId, pendingCut.idx)
      pendingCut = nil
      busy = false
    end
    steps[data.netId] = nil
    boards[data.netId] = nil
    delJackStands(data.netId) -- cavaletes somem com o fim da sessão
    if prep[data.netId] then prep[data.netId].phase = 'none' end
    VCS_prepMirror[data.netId] = nil
    stepErrShown = false
    stepErrLast = nil
    dbgSteps = nil
    -- A FERRAMENTA fica com o player (não volta sozinha à bancada no fim
    -- da sessão): só peças/rodas/anexos da sessão são limpos.
    if clearRemoteSession then clearRemoteSession(data.netId) end
    return
  end
  if data.step ~= 'done' and data.step ~= 'cancel'
    and not (prep[data.netId] and prep[data.netId].phase == 'active') then return end
  -- BLINDAGEM DE TIPOS: JSON do servidor pode vir como string/ímpar —
  -- comparações numéricas em Lua quebram o StepsOne inteiro se vier errado
  data.wheelCount = tonumber(data.wheelCount) or 4
  data.hasEngine = data.hasEngine ~= false
  -- v2.3.0 CLASSES: motor múltiplo + VALORES reais por item (HUD)
  data.engineCount = tonumber(data.engineCount) or 1
  data.enginesDone = tonumber(data.enginesDone) or 0
  data.engineCur = tonumber(data.engineCur) or 1
  data.engineBones = type(data.engineBones) == 'table' and data.engineBones or nil
  data.estFull = type(data.estFull) == 'table' and data.estFull or nil
  data.partsTotal = tonumber(data.partsTotal) or 0
  data.ground = tonumber(data.ground) or 0
  data.deposited = tonumber(data.deposited) or 0
  data.partsDep = tonumber(data.partsDep) or 0
  data.earned = tonumber(data.earned) or 0
  data.engineBy = tonumber(data.engineBy)
  if type(data.parts) ~= 'table' then data.parts = {} end
  if type(data.partLocks) ~= 'table' then data.partLocks = {} end
  if type(data.wheels) ~= 'table' then data.wheels = {} end
  if type(data.wheelIndices) ~= 'table' then data.wheelIndices = {} end
  data.participants = type(data.participants) == 'table' and data.participants or {}
  steps[data.netId] = data
  engineBonesCache = data.engineBones -- v2.3.0: motor múltiplo (bones da sessão)
  -- cavaletes sob o chassi assim que a sessão fica ativa
  CreateThread(function()
    Wait(200)
    ensureJackStands(data.netId)
    -- v2.4.20: congela o mapa de bones com o carro INTEIRO (integro = confiável)
    local vehF = NetworkGetEntityFromNetworkId(data.netId)
    if vehF and vehF ~= 0 and DoesEntityExist(vehF) then
      local todasVivas = true
      for i = 0, ((select(2, pcall(GetVehicleNumberOfWheels, vehF)) or 4) - 1) do
        if not wheelPhysicallyPresent(vehF, i) then todasVivas = false; break end
      end
      if todasVivas and not wheelMapFrozen[vehF] then
        wheelMapFrozen[vehF] = buildBonePhysicsMap(vehF)
        print('^3[VCS][roda] MAPA CONGELADO (carro inteiro)^7')
      end
    end
  end)
end)

-- Status de sessão recebido somente pelos participantes autorizados.
RegisterNetEvent('chop:client:prepStatus', function(data)
  if not data or type(data.netId) ~= 'number' then return end
  if data.phase ~= 'cancel' and data.phase ~= 'none' and not myFacOk(data.facId, data.netId) then return end
  if data.phase == 'prep' or data.phase == 'active' then visualSessionClosed[data.netId] = nil end
  if data.phase == 'cancel' or data.phase == 'none' then
    prep[data.netId] = nil
    VCS_prepMirror[data.netId] = nil
    if joinAsked then joinAsked[data.netId] = nil end
    boards[data.netId] = nil
    steps[data.netId] = nil
    local veh = NetworkGetEntityFromNetworkId(data.netId)
    if veh and veh ~= 0 and DoesEntityExist(veh) then
      FreezeEntityPosition(veh, false)
      SetVehicleUndriveable(veh, false)
      SetVehicleEngineOn(veh, true, true, false)
    end
    return
  end
  local current = prep[data.netId] or {}
  current.phase = data.phase or current.phase
  current.endTime = data.endTime or current.endTime or 0
  current.base = data.base or current.base or 0
  current.est = data.est or current.est or 0
  current.pilot = data.pilot or current.pilot
  current.facId = data.facId or current.facId
  prep[data.netId] = current
  VCS_prepMirror[data.netId] = current
end)

RegisterNetEvent('chop:client:sessionStatus', function(d)
  if not d or type(d.netId) ~= 'number' then return end
  if d.phase == 'none' then
    boards[d.netId] = nil
  elseif myFacOk(d.facId, d.netId) then
    visualSessionClosed[d.netId] = nil
    boards[d.netId] = d
    if d.engineBones then engineBonesCache = d.engineBones end
  end
end)

-- PÉ NO CHÃO: Z real do local (nunca flutua)
local function groundZAt(x, y, zRef)
  local okG, hitG, gz = pcall(GetGroundZFor_3dCoord, x, y, zRef + 1.0, false)
  if okG and hitG and type(gz) == 'number' and gz > 0.0 then return gz end
  return zRef
end

-- ---------------------------------------------------------------
-- prep: motor DESLIGADO desde o início; ao fim sai do carro
-- ---------------------------------------------------------------
-- (único handler de chop:client:prep — o de main.lua foi consolidado aqui)
-- VCS_prepMirror: espelho GLOBAL para main.lua (zona [E] INICIAR) ler o estado
VCS_prepMirror = VCS_prepMirror or {}
RegisterNetEvent('chop:client:prep', function(data)
  if not data or type(data.netId) ~= 'number' then return end
  prep[data.netId] = { phase = data.phase, endTime = data.endTime or 0, base = data.base or 0, est = data.est or 0, pilot = data.pilot, facId = data.facId }
  if data.phase == 'active' then
    TriggerServerEvent('chop:server:stepRequest', data.netId)
    local activeNetId = data.netId
    CreateThread(function()
      Wait(750)
      local activePrep = prep[activeNetId]
      if activePrep and activePrep.phase == 'active' and not steps[activeNetId] then
        local veh = NetworkGetEntityFromNetworkId(activeNetId)
        if veh and veh ~= 0 and DoesEntityExist(veh) then
          local wc = 0 -- compatibilidade do evento; o servidor usa a contagem da sessão.
          local dc = 0
          for _, bn in ipairs({ 'door_dside_f', 'door_pside_f', 'door_dside_r', 'door_pside_r' }) do
            if GetEntityBoneIndexByName(veh, bn) ~= -1 then dc = dc + 1 end
          end
          TriggerServerEvent('chop:server:stepStart', activeNetId, wc, dc)
        end
      end
    end)
  end
  if data.phase ~= 'prep' and joinAsked then joinAsked[data.netId] = nil end
  if data.phase == 'cancel' or data.phase == 'none' then
    VCS_prepMirror[data.netId] = nil
    if joinAsked then joinAsked[data.netId] = nil end
    boards[data.netId] = nil
    steps[data.netId] = nil
    return
  end
  if data.phase == 'prep' then
    if joinAsked then joinAsked[data.netId] = nil end -- nova sessão: adesão novamente
  end
  VCS_prepMirror[data.netId] = prep[data.netId]
  if data.phase == 'prep' then
    -- ANTI-SUMIÇO: o carro vira MISSIN ENTITY (o jogo não limpa) e não sofre culling
    CreateThread(function()
      while true do
        Wait(2000)
        local pr = prep[data.netId]
        if not pr or (pr.phase ~= 'prep' and pr.phase ~= 'active') then break end
        local veh = NetworkGetEntityFromNetworkId(data.netId)
        if veh and veh ~= 0 and DoesEntityExist(veh) then
          pcall(SetEntityAsMissionEntity, veh, true, true)
          pcall(SetEntityDistanceCullingRadius, veh, 1000.0)
          pcall(NetworkRegisterEntityAsNetworked, veh)
        else break end
      end
    end)
    -- AO INICIAR: o carro VOLTA CONSERTADO e abre TODAS as portas + capô + mala
    CreateThread(function()
      local veh = NetworkGetEntityFromNetworkId(data.netId)
      if not veh or veh == 0 or not DoesEntityExist(veh) then return end
      Wait(50)
      pcall(SetEntityAsMissionEntity, veh, true, true)
      pcall(SetEntityDistanceCullingRadius, veh, 1000.0)
      pcall(SetVehicleFixed, veh)
      pcall(SetVehicleDirtLevel, veh, 0.0)
      pcall(SetVehicleUndriveable, veh, false)
      -- v2.4.44 (regra do dono): NADA abre na entrada — nem porta, nem capô,
      -- nem porta-mala. Cada peça abre SÓ quando está sendo usada ([E]) e
      -- fecha de volta se o corte abortar.
      pcall(SetVehicleEngineOn, veh, false, true, true)
    end)
    -- o carro DESLIGA e permanece desligado durante toda a janela
    CreateThread(function()
      local veh = NetworkGetEntityFromNetworkId(data.netId)
      if not veh or veh == 0 then return end
      local t0 = GetGameTimer()
      while GetGameTimer() - t0 < 60000 do
        local pr = prep[data.netId]
        if not pr or pr.phase ~= 'prep' then break end
        if DoesEntityExist(veh) then
          pcall(SetVehicleEngineOn, veh, false, true, true)
          -- Não zerar a saúde do motor: o veículo poderia explodir antes de desmontar.
          pcall(SetVehicleUndriveable, veh, true)
        else break end
        Wait(400)
      end
      local veh2 = NetworkGetEntityFromNetworkId(data.netId)
      if veh2 and veh2 ~= 0 and DoesEntityExist(veh2) then pcall(SetVehicleUndriveable, veh2, false) end
    end)
  end
  if data.phase == 'active' then
    CreateThread(function()
      -- RETRY: espera a entidade resolver (rede pode atrasar 1 frame)
      local veh = 0
      for _ = 1, 24 do
        veh = NetworkGetEntityFromNetworkId(data.netId)
        if veh and veh ~= 0 and DoesEntityExist(veh) then break end
        Wait(250)
      end
      if not veh or veh == 0 or not DoesEntityExist(veh) then
        print(('^1[VCS] ERRO: carro do desmanche (netId %s) não resolveu no client — sem ejeção/etapas^7'):format(data.netId))
        return
      end
      pcall(SetVehicleUndriveable, veh, false)
      local ped = PlayerPedId()
      local seat = nil
      if IsPedInAnyVehicle(ped, false) and GetVehiclePedIsIn(ped, false) == veh then
        for i = -1, 8 do
          if GetPedInVehicleSeat(veh, i) == ped then seat = i; break end
        end
        TaskLeaveVehicle(ped, veh, 16)
      end
      local t0 = GetGameTimer()
      while GetVehiclePedIsIn(PlayerPedId(), false) ~= 0 and GetGameTimer() - t0 < 8000 do Wait(200) end
      local pp = PlayerPedId()
      -- Todos os participantes saem; se o jogo falhou na animação, liberta o ped
      -- no lado correspondente ao assento, evitando empilhar os passageiros.
      if DoesEntityExist(veh) and IsPedInAnyVehicle(pp, false) and GetVehiclePedIsIn(pp, false) == veh then
        local side = (seat == -1 or (seat and seat > 0 and seat % 2 == 1)) and -2.5 or 2.5
        local sp = GetOffsetFromEntityInWorldCoords(veh, side, 0.0, 0.0)
        local gz = groundZAt(sp.x, sp.y, sp.z + 1.0)
        ClearPedTasksImmediately(pp)
        SetEntityCoords(pp, sp.x, sp.y, gz, false, false, false, false)
      end
      local wc = 0 -- compatibilidade do evento; o servidor usa a contagem da sessão.
      -- PORTAS REAIS por osso: coupe = 2, sedan = 4 (GetNumberOfVehicleDoors mente em mod)
      local dc = 0
      for _, bn in ipairs({ 'door_dside_f', 'door_pside_f', 'door_dside_r', 'door_pside_r' }) do
        if GetEntityBoneIndexByName(veh, bn) ~= -1 then dc = dc + 1 end
      end
      -- Não força número mínimo: a contagem de peças vem dos bones detectados.
      -- garante que o client tem os pontos/config (bancada, storage) antes das etapas
      TriggerServerEvent('chop:server:stepRequest', data.netId)
      TriggerServerEvent('chop:server:stepStart', data.netId, wc, dc)
    end)
  end
end)

-- ---------------------------------------------------------------
-- NUI: minigame da roda + bancada de ferramentas
-- ---------------------------------------------------------------
local wheelGame = nil -- { netId, idx }
local engineGame = nil -- minigame dos 8 parafusos do motor
local engineByLocal = {} -- [netId] = serverId de quem carregava o motor
local storeBlip = nil -- blip da armazenagem (só quando carregando)

-- MULTIPLAYER LOCAL: HUD/tempo/status visíveis SÓ para quem é da MESMA fac.
-- (as zonas chegam do servidor via chop:client:zones com 'allowed' = sou membro)
myFacOk = function(facId, netId)
  if not facId then return true end -- sessão global/legada sem fac
  -- Ocupantes autorizados pelo piloto recebem a sessão diretamente, mesmo
  -- sem pertencerem à fac; o servidor limita os dados/ações a este netId.
  local sessionPrep = netId and prep[netId]
  if sessionPrep and sessionPrep.phase ~= 'none' and sessionPrep.phase ~= 'cancel'
    and tostring(sessionPrep.facId) == tostring(facId) then return true end
  local zs = _G.chopZones
  if type(zs) ~= 'table' then return false end
  for _, z in ipairs(zs) do
    if tostring(z.id) == tostring(facId) then return z.allowed == true end
  end
  -- Falha fechada: não revela HUD de outra fac enquanto as zonas carregam.
  return false
end

-- callbacks do minigame do MOTOR (engine.html via roteador)
-- ═════════════════════════════════════════════════════════════════
-- v2.3.1 — OFFSETS DE RODA POR MODELO (a verdade do DONO)
--   /rodaponto <0-3>   em pé AO LADO da roda do carro da sessão
--     slots: 0=diant-esq · 1=diant-dir · 2=tras-esq · 3=tras-dir
--            moto: 0=dianteira · 1=traseira
--   /rodaponto limpar <modelo>  → apaga os offsets gravados do modelo
-- Grava no servidor (data.json) e vence bones/geometria no wheelList.
-- ═════════════════════════════════════════════════════════════════
RegisterCommand('rodaponto', function(_, args)
  local slot = args and args[1] and tostring(args[1]):lower() or nil
  if not slot then
    TriggerEvent('chop:client:notify', '~y~Uso: /rodaponto <0-3> (em pé ao lado da roda) · /rodaponto limpar <modelo>')
    return
  end
  local ped = PlayerPedId()
  local veh = nil
  if IsPedInAnyVehicle(ped, false) then veh = GetVehiclePedIsIn(ped, false) end
  if not veh or veh == 0 then
    local melhor, melhorD = nil, nil
    local pc0 = GetEntityCoords(ped)
    for netId, s in pairs(steps) do
      local v = netVeh(netId)
      if v and v ~= 0 and DoesEntityExist(v) then
        local d = #(pc0 - GetEntityCoords(v))
        if d < 12.0 and (not melhorD or d < melhorD) then melhor, melhorD = v, d end
      end
    end
    veh = melhor
  end
  if not veh or veh == 0 or not DoesEntityExist(veh) then
    TriggerEvent('chop:client:notify', '~r~Nenhum veículo da sessão por perto — traga o carro NO PONTO.')
    return
  end
  if slot == 'limpar' then
    local modelo = args[2] and tostring(args[2]):lower() or nil
    if not modelo then
      local okM, model = pcall(GetEntityModel, veh)
      if okM and model then
        local okN, dn = pcall(GetDisplayNameFromVehicleModel, model)
        modelo = (okN and type(dn) == 'string') and dn:lower() or nil
      end
    end
    if not modelo then TriggerEvent('chop:client:notify', '~r~Modelo não identificado.'); return end
    TriggerServerEvent('chop:server:wheelPosSet', modelo, nil)
    TriggerEvent('chop:client:notify', ('~g~Offsets de roda do modelo ~w~%s~g~ APAGADOS.'):format(modelo))
    return
  end
  local num = tonumber(slot)
  if not num or num < 0 or num > 3 then
    TriggerEvent('chop:client:notify', '~r~Slot inválido: 0=diant-esq · 1=diant-dir · 2=tras-esq · 3=tras-dir (moto: 0=frente, 1=trás).')
    return
  end
  local pc = GetEntityCoords(ped)
  local lp = GetOffsetFromEntityGivenWorldCoords(veh, pc.x, pc.y, pc.z)
  local okM, model = pcall(GetEntityModel, veh)
  if not okM or not model then TriggerEvent('chop:client:notify', '~r~Modelo não identificado.'); return end
  local okN, dn = pcall(GetDisplayNameFromVehicleModel, model)
  if not okN or type(dn) ~= 'string' or dn == '' then TriggerEvent('chop:client:notify', '~r~Modelo não identificado.'); return end
  TriggerServerEvent('chop:server:wheelPosSet', dn:lower(), {
    [tostring(num)] = { x = lp.x + 0.0, y = lp.y + 0.0, z = lp.z + 0.0 },
  })
  wheelCache[veh] = nil; wheelCacheT[veh] = nil -- recalcula na hora
  TriggerEvent('chop:client:notify', ('~g~RODA %d do ~w~%s~g~ registrada ONDE VOCÊ ESTÁ. Ande para a próxima e repita.'):format(num, dn:lower()))
  print(('^2[VCS] rodaponto %s slot %d = local(%.2f, %.2f, %.2f)^7'):format(dn:lower(), num, lp.x, lp.y, lp.z))
end, false)

-- v2.4.53: /rodaxle — alterna a troca de EIXO (meio<->traseira) pro modelo do
-- carro mais próximo; grava no servidor (data.json) e vale pra sempre.
-- /rodaxle · /rodaxle limpar <modelo>
local function rodaxleAplicar(modelLower, on)
  SCfg = SCfg or {}
  SCfg.wheelAxleSwap = type(SCfg.wheelAxleSwap) == 'table' and SCfg.wheelAxleSwap or {}
  if on then SCfg.wheelAxleSwap[modelLower] = true else SCfg.wheelAxleSwap[modelLower] = nil end
  for veh2 in pairs(wheelCache or {}) do wheelCache[veh2] = nil; wheelCacheT[veh2] = nil end
  for veh2 in pairs(wheelMapFrozen or {}) do wheelMapFrozen[veh2] = nil end
end
RegisterCommand('rodaxle', function(_, args)
  local a1 = args and args[1] and tostring(args[1]):lower() or nil
  if a1 == 'limpar' then
    local mdl = args and args[2] and tostring(args[2]):lower() or nil
    if not mdl then TriggerEvent('chop:client:notify', '~r~Uso: /rodaxle limpar <modelo>'); return end
    rodaxleAplicar(mdl, false)
    TriggerServerEvent('chop:server:cfgTool', 'wheelAxleSwap', { model = mdl, on = false })
    TriggerEvent('chop:client:notify', ('~y~Troca de eixo APAGADA para %s'):format(mdl))
    return
  end
  local ped = PlayerPedId()
  local pcoords = GetEntityCoords(ped)
  local okH, handle, primeiroVeh = pcall(FindFirstVehicle)
  if not okH then TriggerEvent('chop:client:notify', '~r~Nenhum veículo por perto.'); return end
  local best, bestD = nil, 12.0
  local v = primeiroVeh
  local seguindo = true
  while seguindo do
    if v and DoesEntityExist(v) then
      local d = #(GetEntityCoords(v) - pcoords)
      if d < bestD then best, bestD = v, d end
    end
    local okN2, nv2 = pcall(FindNextVehicle, handle)
    seguindo = okN2
    v = nv2
  end
  pcall(EndFindVehicle, handle)
  if not best then TriggerEvent('chop:client:notify', '~r~Nenhum veículo a 12m para o /rodaxle.'); return end
  local okM, model = pcall(GetEntityModel, best)
  local okN, dn = pcall(GetDisplayNameFromVehicleModel, model or 0)
  if not okN or type(dn) ~= 'string' or dn == '' then TriggerEvent('chop:client:notify', '~r~Modelo não identificado.'); return end
  local mdl = string.lower(dn)
  local atual = SCfg and SCfg.wheelAxleSwap and SCfg.wheelAxleSwap[mdl] or false
  rodaxleAplicar(mdl, not atual)
  TriggerServerEvent('chop:server:cfgTool', 'wheelAxleSwap', { model = mdl, on = not atual })
  if not atual then
    TriggerEvent('chop:client:notify', ('~g~%s: MEIO<->TRASEIRA trocados (salvo no servidor)'):format(mdl))
    print(('^2[VCS] rodaxle %s = TROCA EIXO meio/traseira^7'):format(mdl))
  else
    TriggerEvent('chop:client:notify', ('~y~%s: troca de eixo DESLIGADA (padrão canônico)'):format(mdl))
    print(('^3[VCS] rodaxle %s = padrão canônico^7'):format(mdl))
  end
end, false)

RegisterNUICallback('minigameSuccess', function(_, cb)
  cb('ok')
  SetNuiFocus(false, false)
  busy = false
  local ped = PlayerPedId()
  ClearPedTasks(ped)
  FreezeEntityPosition(ped, false)
  if engineGame then
    local n = engineGame.netId
    engineGame = nil
    TriggerServerEvent('chop:server:stepAct', n, 'engine')
  end
end)

RegisterNUICallback('minigameFailed', function(_, cb)
  cb('ok')
  SetNuiFocus(false, false)
  busy = false
  local ped = PlayerPedId()
  ClearPedTasks(ped)
  FreezeEntityPosition(ped, false)
  if engineGame then
    TriggerEvent('chop:client:notify', '~r~Tempo esgotado! Tente de novo.')
  end
  engineGame = nil
end)
local benchNetId = nil

RegisterNUICallback('chopWheelDone', function(_, cb)
  cb('ok')
  SetNuiFocus(false, false)
  busy = false
  local ped = PlayerPedId()
  ClearPedTasks(ped)
  FreezeEntityPosition(ped, false)
  TriggerServerEvent('chop:server:pedAnimStop', animNetId)
  animNetId = nil
  if engineGame then
    -- parafusos do motor soltos: motor sai do carro
    local n = engineGame.netId
    engineGame = nil
    TriggerServerEvent('chop:server:stepAct', n, 'engine')
    return
  end
  if wheelGame then
    -- phys=true no slot 'quality': diz ao servidor que a roda clicada esta
    -- FISICAMENTE no carro (self-heal de dessincronia de indice na moto)
    TriggerServerEvent('chop:server:stepAct', wheelGame.netId, 'wheel', wheelGame.idx, wheelGame.phys)
    wheelGame = nil
  end
end)

RegisterNUICallback('chopWheelAbort', function(_, cb)
  cb('ok')
  SetNuiFocus(false, false)
  busy = false
  local ped = PlayerPedId()
  ClearPedTasks(ped)
  FreezeEntityPosition(ped, false)
  TriggerServerEvent('chop:server:pedAnimStop', animNetId)
  animNetId = nil
  wheelGame = nil
  engineGame = nil
end)

RegisterNUICallback('chopBenchPick', function(d, cb)
  cb('ok')
  SetNuiFocus(false, false)
  busy = false
  local netId = benchNetId
  benchNetId = nil
  if d and d.tool and netId then
    TriggerServerEvent('chop:server:stepAct', netId, d.tool)
  end
end)

RegisterNUICallback('chopBenchClose', function(_, cb)
  cb('ok')
  SetNuiFocus(false, false)
  busy = false
  benchNetId = nil
end)

-- ---------------------------------------------------------------
-- visuais: ferramentas na mão, peças e motor
-- ---------------------------------------------------------------
-- v2.4.22 (tabela de PTFX do dono): efeito CERTO de maçarico de corte =
-- ent_amb_blowtorch (scr_ba_bb, After Hours) — chama azul/laranja com faíscas;
-- alternativa: ent_anim_welder (core). LOOPED no prop do maçarico, no TIP,
-- e parado com StopParticleFxLooped quando o corte termina. Nativos com nome
-- SINGULAR (StartParticleFxLoopedAtCoord/OnEntity — o ...AtCoords não existe).
local sparkFxHandle = nil
local function torchSparksStop()
  if sparkFxHandle then
    pcall(StopParticleFxLooped, sparkFxHandle, false)
    sparkFxHandle = nil
  end
end
local function torchSparksStart()
  if sparkFxHandle then return end
  if not (heldTorch and DoesEntityExist(heldTorch)) then return end
  local dict, fx = 'scr_ba_bb', 'ent_amb_blowtorch'
  RequestNamedPtfxAsset(dict)
  local t0 = GetGameTimer()
  while not HasNamedPtfxAssetLoaded(dict) and GetGameTimer() - t0 < 3000 do Wait(10) end
  if not HasNamedPtfxAssetLoaded(dict) then return end
  UseParticleFxAssetNextCall(dict)
  if StartParticleFxLoopedOnEntity then
    sparkFxHandle = StartParticleFxLoopedOnEntity(fx, heldTorch, 0.0, 0.0, 0.28, 0.0, 0.0, 0.0, 0.8, false, false, false)
  end
end

local function clearHeld()
  torchSparksStop() -- v2.4.22: chama/faísca morre junto com o maçarico
  if heldWrench and DoesEntityExist(heldWrench) then DeleteEntity(heldWrench) end
  heldWrench = nil
  if heldTorch and DoesEntityExist(heldTorch) then DeleteEntity(heldTorch) end
  heldTorch = nil
end

local function currentTorchOffset()
  return (SCfg and SCfg.torchOffset)
    or (VCS.Defaults and VCS.Defaults.tools and VCS.Defaults.tools.torch and VCS.Defaults.tools.torch.offset)
    or {}
end

-- v2.4.42: pose do maçarico DURANTE o CORTE (WORLD_HUMAN_WELDING) — fica na
-- mão DIREITA, mas posicionado como se estivesse NAS DUAS MÃOS, bico pra
-- frente (pedido do dono). Afinador ao vivo: /tochalive corte
local function currentTorchCutOffset()
  return (SCfg and SCfg.torchCutOffset) or {}
end
local cutPoseOn = false     -- true SÓ durante a animação de solda
local torchCutFlag = false  -- última flag aplicada ao prop na mão

-- v2.4.18: FAÍSCAS do maçarico (pedido do dono) — PTFX de solda na PONTA
-- do prop enquanto o corte está rodando. Tip em espaço do PROP (tanque
-- vertical, bico no topo ≈ z +0.28).

-- a ferramenta na mão é a ÚLTIMA USADA (troca automática)
local heldToolLog
local function updateHeld(toolHeld)
  if heldToolLog ~= toolHeld then
    heldToolLog = toolHeld
    if chopDbg then print(('^3[VCS] ferramenta na mao: %s^7'):format(tostring(toolHeld))) end
  end
  local wantWrench = toolHeld == 'wrench'
  local wantTorch = toolHeld == 'torch'
  -- v2.4.42: a flag do corte mudou → re-anexa o maçarico com a pose nova
  if wantTorch and cutPoseOn ~= torchCutFlag then
    torchCutFlag = cutPoseOn
    if heldTorch and DoesEntityExist(heldTorch) then DeleteEntity(heldTorch) end
    heldTorch = nil
  end
  if wantWrench and not heldWrench then
    clearHeld()
    -- MESMO MODELO da ARMA wrench (w_me_wrench): tamanho idêntico ao da roda de armas
    heldWrench = attachProp('w_me_wrench', 57005, 0.10, 0.02, 0.0, -100.0, 0.0, -15.0)
  elseif wantTorch and not heldTorch then
    clearHeld()
    do
      local toff = cutPoseOn and currentTorchCutOffset() or currentTorchOffset()
      -- osso 28422 (PH_R_Hand): ponto FIXO da palma — o 57005 entorta com os dedos
      heldTorch = attachProp((SCfg and SCfg.torchModel) or 'prop_tool_blowtorch', 28422,
        toff.x or (cutPoseOn and -0.04 or 0.04),
        toff.y or (cutPoseOn and 0.12 or 0.011),
        toff.z or (cutPoseOn and 0.02 or -0.02),
        toff.rx or (cutPoseOn and 0.0 or -90.0),
        toff.ry or 0.0,
        -- v2.4.46 (dono): TORÇÃO -80° no eixo do prop — o bico gira pra
        -- FRENTE (só o giro do próprio eixo, sem mover/sem de ponta-cabeça)
        toff.rz or (cutPoseOn and -80.0 or 90.0))
    end
  elseif not wantWrench and heldWrench then
    if DoesEntityExist(heldWrench) then DeleteEntity(heldWrench) end
    heldWrench = nil
  elseif not wantTorch and heldTorch then
    if DoesEntityExist(heldTorch) then DeleteEntity(heldTorch) end
    heldTorch = nil
  end
end

-- (limpeza de morte/resource stop fica no fim do arquivo, depois das definições)

-- SNAP: teleporta o player a um ponto de frente para o alvo (antes de mexer)
local function snapTo(sp, face)
  local ped = PlayerPedId()
  local zF = groundZAt(sp.x, sp.y, sp.z)
  SetEntityCoords(ped, sp.x, sp.y, zF, false, false, false, false)
  SetEntityHeading(ped, GetHeadingFromVector_2d(face.x - sp.x, face.y - sp.y))
end

-- ANIMAÇÃO SINCRONIZADA: todos os clients animam o ped do autor (agachar na roda etc.)
RegisterNetEvent('chop:client:pedAnim', function(d)
  if d and tonumber(d.netId) then visualSessionClosed[tonumber(d.netId)] = nil end
  -- O servidor encaminha a animação apenas para observadores próximos após
  -- validar que o autor participa desta sessão.
  if not d or not d.player then return end
  local player = tonumber(d.player)
  if not player then return end
  remoteAnimNetId[player] = tonumber(d.netId)
  local ped = authorPed(player)
  if not ped or ped == 0 or not DoesEntityExist(ped) then return end
  -- PÉS NO CHÃO: aterrissa no chão REAL e SÓ DEPOIS congela
  -- (SetEntityCoords em entidade congelada é ignorado — por isso a ordem)
  FreezeEntityPosition(ped, false)
  local pcA = GetEntityCoords(ped)
  SetEntityCoords(ped, pcA.x, pcA.y, groundZAt(pcA.x, pcA.y, pcA.z), false, false, false, false)
  FreezeEntityPosition(ped, true)
  pcall(function()
    RequestAnimDict(d.dict)
    local t0 = GetGameTimer()
    while not HasAnimDictLoaded(d.dict) and GetGameTimer() - t0 < 2500 do Wait(10) end
    if HasAnimDictLoaded(d.dict) then
      TaskPlayAnim(ped, d.dict, d.clip or 'base', 2.0, -2.0, d.dur or -1, d.flag or 1, 0, false, false, false)
    end
  end)
end)

RegisterNetEvent('chop:client:pedAnimStop', function(d)
  -- Encerramento também pode ser visto por quem está observando a sessão.
  if not d or not d.player then return end
  local player = tonumber(d.player)
  if not player then return end
  local activeNetId = remoteAnimNetId[player]
  if d.netId and activeNetId ~= tonumber(d.netId) then return end
  remoteAnimNetId[player] = nil
  local ped = authorPed(player)
  if ped and ped ~= 0 and DoesEntityExist(ped) then
    ClearPedTasks(ped)
    FreezeEntityPosition(ped, false)
  end
end)

-- ORFAOS: um restart do recurso pode deixar a tocha/chave presa no ped
-- (props criados pelo script antigo). Na carga, remove so os models nossos.
CreateThread(function()
  Wait(1500)
  local ped = PlayerPedId()
  if not ped or ped == 0 then return end
  local okPool, pool = pcall(GetGamePool, 'CObject')
  if not okPool or type(pool) ~= 'table' then return end
  for _, obj in ipairs(pool) do
    if DoesEntityExist(obj) and IsEntityAttachedToEntity(obj, ped) then
      local m = GetEntityModel(obj)
      if m == GetHashKey('prop_tool_blowtorch') or m == GetHashKey('w_me_wrench') then
        DeleteEntity(obj)
      end
    end
  end
end)

-- pose de carregar com os DOIS BRACOS na frente (roda, capo, portas, mala)
local function playCarryAnim(ped)
  pcall(function()
    RequestAnimDict('anim@heists@box_carry@')
    local t0 = GetGameTimer()
    while not HasAnimDictLoaded('anim@heists@box_carry@') and GetGameTimer() - t0 < 3000 do Wait(10) end
    if HasAnimDictLoaded('anim@heists@box_carry@') then
      TaskPlayAnim(ped, 'anim@heists@box_carry@', 'idle', 8.0, -8.0, -1, 49, 0, false, false, false)
    end
  end)
end

local function stopCarryAnim(ped)
  StopAnimTask(ped, 'anim@heists@box_carry@', 'idle', 1.0)
  ClearPedSecondaryTask(ped)
end

local function clearRemoteCarry(player, kind, netId)
  if netId and remoteCarryNetId[player] and remoteCarryNetId[player] ~= netId then return end
  remoteCarryGen[player] = (remoteCarryGen[player] or 0) + 1
  if (not kind or kind == 'wheel') and wheelCarryRemote[player] then
    delProp(wheelCarryRemote[player])
    wheelCarryRemote[player] = nil
  end
  if (not kind or kind == 'part') and partCarryRemote[player] then
    delProp(partCarryRemote[player])
    partCarryRemote[player] = nil
  end
  if not kind or remoteCarryKind[player] == kind then
    remoteCarryKind[player] = nil
    remoteCarryNetId[player] = nil
  elseif netId and remoteCarryNetId[player] == netId and not remoteCarryKind[player] then
    remoteCarryNetId[player] = nil
  end
end

clearRemoteSession = function(netId)
  for player, carryNetId in pairs(remoteCarryNetId) do
    if carryNetId == netId then clearRemoteCarry(player, nil, netId) end
  end
end

local function attachRemoteCarry(player, kind, model, ox, oy, oz, rx, ry, rz, scale, netId)
  clearRemoteCarry(player)
  remoteCarryNetId[player] = netId
  local gen = (remoteCarryGen[player] or 0) + 1
  remoteCarryGen[player] = gen
  CreateThread(function()
    for _ = 1, 24 do
      if remoteCarryGen[player] ~= gen then return end
      local ped = authorPed(player)
      if ped and ped ~= 0 and DoesEntityExist(ped) then
        local map = kind == 'wheel' and wheelCarryRemote or partCarryRemote
        local existing = map[player]
        if existing and DoesEntityExist(existing) and remoteCarryKind[player] == kind
          and IsEntityAttachedToEntity(existing, ped) then
          playCarryAnim(ped)
          return
        end
        if wheelCarryRemote[player] then delProp(wheelCarryRemote[player]); wheelCarryRemote[player] = nil end
        if partCarryRemote[player] then delProp(partCarryRemote[player]); partCarryRemote[player] = nil end
        local obj = attachPropTo(ped, model, 60309, ox, oy, oz, rx, ry, rz, scale)
        if remoteCarryGen[player] ~= gen then
          delProp(obj)
          return
        end
        if obj and DoesEntityExist(obj) then
          map[player] = obj
          remoteCarryKind[player] = kind
        end
        playCarryAnim(ped)
        return
      end
      Wait(250)
    end
  end)
end

local function clearCarry()
  if wheelCarryObj and DoesEntityExist(wheelCarryObj) then DeleteEntity(wheelCarryObj) end
  wheelCarryObj = nil
  if partCarryObj and DoesEntityExist(partCarryObj) then DeleteEntity(partCarryObj) end
  partCarryObj = nil
end

-- LIMPEZA de MORTE: solta props/animação se o jogador morrer no meio
CreateThread(function()
  while true do
    Wait(1000)
    if IsEntityDead(PlayerPedId()) then
      if wheelCarryObj or partCarryObj then clearCarry() end
      if cutGame then
        SetNuiFocus(false, false)
        cutCleanup()
      end
    end
  end
end)

RegisterNetEvent('chop:client:wheelBreak', function(d)
  if not d or type(d.netId) ~= 'number' then return end
  local veh = NetworkGetEntityFromNetworkId(d.netId)
  if not veh or veh == 0 or not DoesEntityExist(veh) then return end
  local idx = tonumber(d.idx) or 0
  local vehicleClass = GetVehicleClass(veh)
  local isBike = vehicleClass == 8 or vehicleClass == 13
  -- O indice chega JÁ no espaco correto (0..NumWheels-1, doc Cfx) — passa direto.
  -- Modelos ADD-ON raros podem responder com ordem TROCADA: a calibração
  -- abaixo detecta e usa 0=traseira / 1=dianteira nesses (motos).
  -- bone + posicao da roda alvo
  local boneAlvo, wpos = nil, nil
  for _, wheel in ipairs(wheelList(veh, d.wheelIndices)) do
    if wheel.idx == idx then boneAlvo = wheel.bone; wpos = wheel.wheelPos or wheel.pos; break end
  end

  -- ─── CANDIDATOS À QUEBRA (garantia universal: 2/4/6/8 rodas, busão, caminhão) ───
  -- Ordem: 1º índice calibrado por modelo; 2º mapeamento canônico dos bones;
  -- depois TODOS os índices físicos do MESMO LADO do alvo, ordenados pela
  -- proximidade da posição (offsets X/Y do native vs posição do bone).
  local function wheelCandidates()
    local lista, primeiro = {}, nil
    local okM, model = pcall(GetEntityModel, veh)
    -- FATO CONFIRMADO PELO DONO (toros): o lado DIREITO do modelo é CERTO
    -- (dianteira e traseira), mas o lado ESQUERDO está ESPELHADO frente<->trás
    -- (o índice canônico da dianteira-esquerda quebra a roda de trás e
    -- vice-versa). Função INVERTIDA nas esquerdas desse modelo, visual mantido.
    local LEFT_FLIP_MODELS = { toros = true }
    local vc0m = GetEntityCoords(veh)
    local fvec0m = GetEntityForwardVector(veh)
    local rvec0m = vector3(fvec0m.y, -fvec0m.x, 0.0)
    local fwdTm, sideTm = nil, nil
    if wpos then
      local dxm, dym = wpos.x - vc0m.x, wpos.y - vc0m.y
      fwdTm = dxm * fvec0m.x + dym * fvec0m.y
      sideTm = dxm * rvec0m.x + dym * rvec0m.y
    end
    local alvoEsq = sideTm and (sideTm < 0)
    local leftFlip = false
    if okM and model then
      local okN2, dn2 = pcall(GetDisplayNameFromVehicleModel, model)
      if okN2 and type(dn2) == 'string' then
        leftFlip = LEFT_FLIP_MODELS[string.lower(dn2)] == true
      end
    end

    -- índice APRENDIDO pra OUTRA roda não é candidato pra esta (permuta)
    local usadoPorOutra = {}
    if okM and model and wheelSpaceCalib[model] then
      for wi, ni in pairs(wheelSpaceCalib[model]) do
        local niN = tonumber(ni)
        if wi ~= idx and niN then usadoPorOutra[niN] = true end
      end
    end
    -- 1º candidato: índice APRENDIDO e PERSISTIDO no servidor (por modelo) —
    -- só entra no mapa o que foi VERIFICADO de verdade (lado confere)
    local nomeMdl = nil
    if okM and model then
      local okN, dn = pcall(GetDisplayNameFromVehicleModel, model)
      if okN and type(dn) == 'string' and dn ~= '' then nomeMdl = string.lower(dn) end
    end
    if nomeMdl and SCfg and SCfg.wheelIdxMap then
      local li = tonumber(SCfg.wheelIdxMap[nomeMdl] and SCfg.wheelIdxMap[nomeMdl][tostring(idx)])
      if li then primeiro = li; lista[#lista + 1] = primeiro end
    end
    if okM and model and wheelSpaceCalib[model] and wheelSpaceCalib[model][idx] then
      local ci2 = wheelSpaceCalib[model][idx]
      if ci2 ~= primeiro then primeiro = primeiro or ci2; lista[#lista + 1] = ci2 end
    end
    -- ALVO TRASEIRO: o canônico NÃO manda (o LADO dos índices do par traseiro
    -- vem CRUZADO nesses add-ons). A traseira quebra por POSIÇÃO (abaixo).
    local alvoTras = fwdTm and (fwdTm < -0.3)
      and (boneAlvo == 'wheel_lr' or boneAlvo == 'wheel_rr')
    if boneAlvo then
      local mapa = buildBonePhysicsMap(veh)
      if mapa and mapa[boneAlvo] then
        local mi = mapa[boneAlvo]
        -- LADO ESQUERDO ESPELHADO: função invertida frente<->trás nas
        -- esquerdas (o visual/[E] fica no lugar certo — a direita intocada)
        if leftFlip and alvoEsq then
          local espelho = (boneAlvo == 'wheel_lf') and mapa['wheel_lr']
            or (boneAlvo == 'wheel_lr') and mapa['wheel_lf'] or nil
          if espelho then mi = espelho end
        end
        if mi ~= primeiro and not usadoPorOutra[mi] then
          lista[#lista + 1] = mi
        end
      end
    end
    local okNW, nW = pcall(GetVehicleNumberOfWheels, veh)
    nW = (okNW and nW and nW > 0) and nW or 4
    local vc = GetEntityCoords(veh)
    local fvec = GetEntityForwardVector(veh)
    local rvec = vector3(fvec.y, -fvec.x, 0.0)
    local sideT, fwdT = 0.0, 0.0
    if wpos then
      local dx, dy = wpos.x - vc.x, wpos.y - vc.y
      sideT = dx * rvec.x + dy * rvec.y
      fwdT = dx * fvec.x + dy * fvec.y
    end
    -- ─── FUNÇÃO DAS TRASEIRAS: a roda que sai é a do LUGAR do [E] ───
    -- Eixo = par canônico LR/RR (confiável por EIXO em qualquer add-on);
    -- Lado = offset X REAL do native (o native diz onde cada índice está).
    -- O modelo com o par cruzado é desfeito AQUI, na primeira apertada:
    -- o índice do par traseiro cujo X REAL está do lado do marcador.
    if alvoTras and not (leftFlip and alvoEsq) then
      local mapaPar = buildBonePhysicsMap(veh)
      local eixoA, eixoB = mapaPar and mapaPar['wheel_lr'], mapaPar and mapaPar['wheel_rr']
      if eixoA and eixoB and sideT ~= 0.0 then
        local melhor, melhorAbs = nil, nil
        for _, ei in ipairs({ eixoA, eixoB }) do
          local okX, px = pcall(GetVehicleWheelXOffset, veh, ei)
          if okX and px and math.abs(px) > 0.3 and (px * sideT) > 0 and not usadoPorOutra[ei] then
            local al = math.abs(px - sideT)
            if not melhorAbs or al < melhorAbs then melhor, melhorAbs = ei, al end
          end
        end
        if melhor then
          if melhor ~= primeiro then
            primeiro = primeiro or melhor
            lista[#lista + 1] = melhor
          end
          print(('^3[VCS][roda] TRASEIRA POR POSIÇÃO: lado %.2f -> índice %d (X real)'):format(sideT, melhor))
        end
      end
    end
    local ordenados = {}
    -- FRENTE/TRÁS sem Y-offset: decide pelo EIXO CANÔNICO (as dianteiras
    -- provaram que o par frontal do canônico está certo)
    local mapaAx = buildBonePhysicsMap(veh)
    local rearIdxA = mapaAx and mapaAx['wheel_lr']
    local rearIdxB = mapaAx and mapaAx['wheel_rr']
    local det = detectWheelAxis(veh)
    if det and det.pos then
      -- convenção detectada: casamento exato posição-física vs bone
      for i = 0, nW - 1 do
        if not usadoPorOutra[i] then
          local po = det.pos[i]
          local dist = po and (math.abs(po.lat - sideT) + math.abs(po.fwd - fwdT)) or 50.0
          if po and ((sideT < -0.05 and po.lat > 0.05) or (sideT > 0.05 and po.lat < -0.05)) then dist = dist + 100.0 end
          ordenados[#ordenados + 1] = { i = i, dist = dist }
        end
      end
    else
      for i = 0, nW - 1 do
        if not usadoPorOutra[i] then
          local okX, x = pcall(GetVehicleWheelXOffset, veh, i)
          local okY, y = pcall(GetVehicleWheelYOffset, veh, i)
          local px = (okX and tonumber(x)) or 0.0
          local py = (okY and tonumber(y)) or 0.0
          local dist = math.abs(px - sideT) + 0.5 * math.abs(py - fwdT)
          if (sideT < -0.05 and px > 0.05) or (sideT > 0.05 and px < -0.05) then dist = dist + 100.0 end
          -- eixo canônico resolve frente/trás sem Y-offset:
          if rearIdxA and rearIdxB then
            if fwdT < -0.3 and i ~= rearIdxA and i ~= rearIdxB then dist = dist + 5.0 end
            if fwdT >= -0.3 and (i == rearIdxA or i == rearIdxB) then dist = dist + 5.0 end
          end
          ordenados[#ordenados + 1] = { i = i, dist = dist }
        end
      end
    end
    table.sort(ordenados, function(a, b) return a.dist < b.dist end)
    for _, c in ipairs(ordenados) do
      local ja = false
      for _, j in ipairs(lista) do if j == c.i then ja = true break end end
      if not ja then lista[#lista + 1] = c.i end
    end
    return lista
  end
  -- Usa a posição do bone real correspondente para localizar a roda que caiu.
  local wpos = nil
  for _, wheel in ipairs(wheelList(veh, d.wheelIndices)) do
    if wheel.idx == idx then wpos = wheel.wheelPos or wheel.pos; break end
  end
  local before = {}
  if wpos then
    local okP, pool = pcall(GetGamePool, 'CObject')
    if okP and type(pool) == 'table' then
      for _, obj in ipairs(pool) do
        if DoesEntityExist(obj) and #(GetEntityCoords(obj) - wpos) < 5.0 then before[obj] = true end
      end
    end
  end
  -- FATOS GTA V: o estado 'removida' por índice ANTES da quebra é a referência
  -- para descobrir em QUE índice o native realmente agiu (calibração).
  local estadoAntes = snapshotWheelStates(veh)
  -- ─── DEBUG ÚNICO (dados reais do modelo — crava a permuta) ───
  do
    local dbg = {}
    local okNW, nW = pcall(GetVehicleNumberOfWheels, veh)
    dbg[#dbg + 1] = ('nW=%s'):format(tostring(nW))
    for i = 0, (nW or 4) - 1 do
      local okX, x = pcall(GetVehicleWheelXOffset, veh, i)
      local okY, y = pcall(GetVehicleWheelYOffset, veh, i)
      dbg[#dbg + 1] = ('i%d[X=%s,Y=%s]'):format(i,
        (okX and x) and string.format('%.2f', x) or 'nil',
        (okY and y) and string.format('%.2f', y) or 'nil')
    end
    for _, wheel in ipairs(wheelList(veh, d.wheelIndices)) do
      dbg[#dbg + 1] = ('w%d(%s)[s%.2f f%.2f]'):format(wheel.idx, tostring(wheel.bone), wheel.side or 0, wheel.fwd or 0)
    end
    print(('^3[VCS][roda-DBG] alvo %d · %s^7'):format(idx, table.concat(dbg, ' ')))
    do
      local av = {}
      local okM3, model3 = pcall(GetEntityModel, veh)
      local okN3, dn3 = pcall(GetDisplayNameFromVehicleModel, model3 or 0)
      local okNW3, nW3 = pcall(GetVehicleNumberOfWheels, veh)
      av[#av + 1] = ('modelo=%s nW=%s'):format(tostring(dn3), tostring(nW3))
      local mapa3 = buildBonePhysicsMap(veh)
      for b, i in pairs(mapa3 or {}) do av[#av + 1] = ('%s->%d'):format(b, i) end
      if okN3 and dn3 and SCfg and SCfg.wheelIdxMap then
        local m3 = SCfg.wheelIdxMap[string.lower(dn3)]
        if m3 then for k, v in pairs(m3) do av[#av + 1] = ('mapa[%s]=%s'):format(k, tostring(v)) end end
      end
      if okM3 and model3 and wheelSpaceCalib[model3] then
        for k, v in pairs(wheelSpaceCalib[model3]) do av[#av + 1] = ('calib[%s]=%s'):format(tostring(k), tostring(v)) end
      end
      print(('^3[VCS][AVALIA] %s^7'):format(table.concat(av, ' · ')))
    end
  end
  -- CONTROLE DE REDE: precisa ser o DONO para o estado sincronizar
  NetworkRequestControlOfEntity(veh)
  local t0 = GetGameTimer()
  while not NetworkHasControlOfEntity(veh) and GetGameTimer() - t0 < 800 do Wait(0) end
  -- ─── TENTATIVAS EM CASCATA ───
  -- Aplica BreakOff candidato a candidato até CONFIRMAR a arrancada da roda
  -- ALVO (uma roda por etapa — nunca o carro inteiro). FATO DOS ADD-ONS
  -- (toros e afins): as sondas de estado respondem 'presente' MESMO com a
  -- roda arrancada — então o sinal de sucesso à prova de add-on é a roda
  -- CAIR COMO PROP perto da posição do alvo (dentro de 1.5m).
  -- Sinal de erro: prop de roda apareceu LONGE do alvo → índice errado →
  -- interrompe a cascata na hora (não arranca o carro inteiro).
  -- v2.3.8: inclinação ANTES da arrancada — roda da FRENTE sai e o nariz
  -- desce; TRASEIRA e o nariz SOBE (prova frente/trás à prova de add-on)
  local pitchBefore = select(2, pcall(GetEntityPitch, veh))
  local cands = wheelCandidates()
  -- v2.4.11 FIX (prova do dono, infernus F8): com as DIANTEIRAS fora, o mapa
  -- de bones embaralha o PAR TRASEIRO (wheel_rr->2 quando o native 2 é o lado
  -- ESQUERDO X=-0.79) e a arrancada caía na roda errada. Prova de lado ANTES
  -- de quebrar: GetVehicleWheelXOffset(ci) revela o LADO REAL de cada índice
  -- native — candidatos do MESMO lado do alvo vão PRIMEIRO; lado trocado vai
  -- pro fim (fallback). A calibração (CALIBRADO) grava o acerto e as próximas
  -- já nascem certas.
  if wpos then
    local vcC = GetEntityCoords(veh)
    local fvC = GetEntityForwardVector(veh)
    local rvC = vector3(fvC.y, -fvC.x, 0.0)
    local dxC, dyC = wpos.x - vcC.x, wpos.y - vcC.y
    local sideT0 = dxC * rvC.x + dyC * rvC.y
    if math.abs(sideT0) > 0.15 then
      local comLado, semLado = {}, {}
      for _, ci in ipairs(cands) do
        local okX2, x2 = pcall(GetVehicleWheelXOffset, veh, ci)
        if okX2 and x2 and math.abs(x2) > 0.2 and (x2 * sideT0) < 0 then
          semLado[#semLado + 1] = ci
        else
          comLado[#comLado + 1] = ci
        end
      end
      if #semLado > 0 then
        local novo = {}
        for _, ci in ipairs(comLado) do novo[#novo + 1] = ci end
        for _, ci in ipairs(semLado) do novo[#novo + 1] = ci end
        cands = novo
        print(('^3[VCS][roda] LADO-PRIMEIRO: alvo %d lado %.2f · ordem %s'):format(idx, sideT0, table.concat(novo, ',')))
      end
    end
  end
  local brkIdx, flipou, propObj = cands[1] or idx, nil, nil
  -- v2.4.20 (prova do F8 do dono): a roda caída ROLA no chão — 450ms depois
  -- ela já andou metros e a PONTA mentia ('native 2 caiu na PONTA F' para um
  -- alvo traseiro). A prova usa a posição de NASCIMENTO, capturada na hora
  -- em que o prop é detectado no pool.
  local propSpawnPos = nil
  print(('^3[VCS][roda] alvo %d (%s) · candidatos %s'):format(idx, tostring(boneAlvo), table.concat(cands, ',')))
  for _, ci in ipairs(cands) do
    if not DoesEntityExist(veh) then break end
    -- FATOS ADD-ON: a sonda MENTE ('arrancada' com a roda no carro) — tenta
    -- TODOS os candidatos (BreakOff em que já caiu é no-op e não vira flip).
    do
      pcall(SetVehicleWheelRemoved, veh, ci, false)
      pcall(BreakOffVehicleWheel, veh, ci, false, false, true, false)
      local t1 = GetGameTimer()
      while GetGameTimer() - t1 < 450 and not propObj and not flipou do
        Wait(40)
        local depois = snapshotWheelStates(veh)
        for i = 0, 9 do
          if depois[i] and not estadoAntes[i] then flipou = i; break end
        end
        if not propObj then
          local okP2, pool2 = pcall(GetGamePool, 'CObject')
          if okP2 and type(pool2) == 'table' then
            local vcc = GetEntityCoords(veh)
            for _, obj in ipairs(pool2) do
              if not before[obj] and DoesEntityExist(obj) and not IsEntityAttached(obj)
                and #(GetEntityCoords(obj) - vcc) < 7.0 then
                propObj = obj
                propSpawnPos = GetEntityCoords(obj) -- posição de NASCIMENTO
                break
              end
            end
          end
        end
      end
      brkIdx = ci
      if propObj or flipou then
        -- v2.4.17 (prova final do F8 do dono: 'alvo 1 via native idx 3'):
        -- a cascata confirmava a PRIMEIRA roda que caiu — mesmo lado, outra
        -- PONTA (apertou na FR, caiu a RR) — e PARAVA. Agora a PONTA do prop
        -- é conferida AQUI, dentro da cascata: nasceu na outra ponta = roda
        -- errada → devolve (FixVehicleWheel), apaga o prop e CONTINUA pro
        -- próximo candidato na MESMA apertada. TIROU A RODA X = SAI A RODA X
        -- sem reapertar [E].
        if propObj and wpos then
          local ppcC = propSpawnPos or GetEntityCoords(propObj)
          local pvcC = GetEntityCoords(veh)
          local fvC2 = GetEntityForwardVector(veh)
          local pfC2 = (ppcC.x - pvcC.x) * fvC2.x + (ppcC.y - pvcC.y) * fvC2.y
          local wfC2 = (wpos.x - pvcC.x) * fvC2.x + (wpos.y - pvcC.y) * fvC2.y
          if math.abs(pfC2) > 2.0 and ((pfC2 > 0) ~= (wfC2 > 0)) then
            print(('^1[VCS][roda] PONTA-CASCATA: native %d caiu na PONTA %s mas o alvo é %s — DEVOLVENDO e tentando o próximo'):format(ci, (pfC2 > 0) and 'F' or 'R', (wfC2 > 0) and 'F' or 'R'))
            pcall(FixVehicleWheel, veh, ci)
            pcall(SetVehicleWheelRemoved, veh, ci, false)
            pcall(SetEntityAsMissionEntity, propObj, true, true)
            if DoesEntityExist(propObj) then DeleteEntity(propObj) end
            brkIdx, propObj, flipou = nil, nil, nil
          else
            flipou = flipou or ci
            print(('^2[VCS][roda] ARRANCADA: alvo %d via native idx %d (confirmado)'):format(idx, ci))
            break
          end
        else
          flipou = flipou or ci
          print(('^2[VCS][roda] ARRANCADA: alvo %d via native idx %d (confirmado)'):format(idx, ci))
          break
        end
      else
        print(('^3[VCS][roda] idx %d sem sinal — próximo candidato'):format(ci))
      end
    end
  end
  -- ─── RESOLUÇÃO ───
  -- FATO CONFIRMADO (toros): o prop nasce LONGE de todas as rodas (centro do
  -- carro) — a posição do prop NÃO identifica a roda. Remap por prop = ruído
  -- (marcava errado e travava a contagem em 2/4). A sessão confia no mapeamento
  -- (canônico + troca do par traseiro) e a roda caída é APAGADA: 'some' igual
  -- a dianteira (a roda na mão é outro prop, do carry).
  -- v2.4.16: a posição do prop é CAPTURADA ANTES da deleção — a prova de
  -- PONTA usa essa coordenada (depois de apagar, DoesEntityExist = false)
  local propPos = propSpawnPos
  if propObj and DoesEntityExist(propObj) then
    local pc = propPos or GetEntityCoords(propObj)
    propPos = pc
    local ds = {}
    for _, wheel in ipairs(wheelList(veh, d.wheelIndices)) do
      local bp = wheel.wheelPos or wheel.pos
      ds[#ds + 1] = ('w%d=%.2f'):format(wheel.idx, bp and #(pc - bp) or -1)
    end
    print(('^3[VCS][roda-DBG] prop %.1f,%.1f,%.1f · %s^7'):format(pc.x, pc.y, pc.z, table.concat(ds, ' ')))
    pcall(SetEntityAsMissionEntity, propObj, true, true)
    DeleteEntity(propObj) -- SOME da vista
  end
  -- ─── VERIFICAÇÃO DE LADO (a prova de 'função travada na alternativa') ───
  -- O native diz o offset X REAL da roda que quebrou. Se o lado dela NÃO é o
  -- lado do marcador alvo, a roda errada caiu: a sessão é CORRIGIDA (marca o
  -- marcador do lado que realmente caiu) e NADA é aprendido — a função nunca
  -- trava num índice alternativo. Só se aprende (e persiste no servidor,
  -- sobrevive a restart) quando o lado CONFERE.
  local ladoOk, ladoErrado = false, false
  do
    local okPX, physX = pcall(GetVehicleWheelXOffset, veh, brkIdx)
    if okPX and physX and math.abs(physX) > 0.2 and wpos then
      local vcR = GetEntityCoords(veh)
      local fvecR = GetEntityForwardVector(veh)
      local rvecR = vector3(fvecR.y, -fvecR.x, 0.0)
      local dxR, dyR = wpos.x - vcR.x, wpos.y - vcR.y
      local sideT = dxR * rvecR.x + dyR * rvecR.y
      ladoOk = (physX * sideT) > 0
      ladoErrado = not ladoOk
      -- v2.3.8 FRENTE/TRÁS (a prova da DIANTEIRA-DIREITA): o lado só confere
      -- esq/dir — FL confunde com LR e FR com RR (lado IGUAL). A inclinação
      -- do carro delata qual ponta perdeu a roda.
      if ladoOk and pitchBefore then
        Wait(250) -- suspensão assenta
        local okP3, pitch3 = pcall(GetEntityPitch, veh)
        if okP3 and pitch3 and DoesEntityExist(veh) then
          local dp = pitch3 - pitchBefore
          local fv3 = GetEntityForwardVector(veh)
          local fwdT = dxR * fv3.x + dyR * fv3.y
          local endMeas = (dp < -0.35) and 'F' or ((dp > 0.35) and 'R' or '?')
          local endTgt = (fwdT > 0) and 'F' or 'R'
          -- v2.4.15 (PROVA DO F8 DO DONO: 'alvo 1 via native idx 3' — apertou
          -- na DIANTEIRA-DIREITA e caiu a TRASEIRA-DIREITA): inclinação não
          -- mede em add-on (dp=+0.00 'indefinido') e FR/RR são do MESMO lado —
          -- a prova de lado sozinha não separa. Prova de PONTA pela posição
          -- do PROP que caiu: nasceu na outra ponta = roda errada → devolve.
          if endMeas == '?' and propPos then
            local ppc = propPos
            local pvc = GetEntityCoords(veh)
            local pf = (ppc.x - pvc.x) * fv3.x + (ppc.y - pvc.y) * fv3.y
            local wf = (wpos.x - pvc.x) * fv3.x + (wpos.y - pvc.y) * fv3.y
            if math.abs(pf) > 2.0 and ((pf > 0) ~= (wf > 0)) then
              endMeas = (pf > 0) and 'F' or 'R'
              print(('^3[VCS][roda] PONTA-PROP: caiu na PONTA %s mas o alvo é %s^7'):format(endMeas, endTgt))
            end
          end
          print(('^3[VCS][roda] PONTA: alvo %s · carro pendeu %+.2f graus (%s)^7'):format(endTgt, dp, endMeas ~= '?' and endMeas or 'indefinido'))
          if endMeas ~= '?' and endMeas ~= endTgt then
            ladoOk, ladoErrado = false, true
          end
        end
      end
      if ladoErrado then
        print(('^1[VCS][roda] LADO ERRADO: caiu X=%.2f mas alvo é lado %.2f — DEVOLVENDO a roda^7'):format(physX, sideT))
        -- v2.3.6 (decisão do dono: apertou na roda X, CAI A RODA X):
        -- a roda ERRADA volta pro carro na hora (FixVehicleWheel) e NADA
        -- é remapeado — o marcador continua no alvo e o próximo candidato
        -- tenta. Fim do 'troca de lugar'.
        pcall(FixVehicleWheel, veh, brkIdx)
        -- v2.3.8: a sessão tinha MARCADO o slot com a roda ERRADA — reverte
        -- pra o [E] voltar a aparecer na roda que não saiu de verdade
        if netId then TriggerServerEvent('chop:server:wheelRevert', netId, idx) end
      end
    end
  end
  -- v2.4.57: PROVA FINAL — a roda DO ALVO precisa estar FORA de verdade.
  -- Prova do F8 do dono (hauler): o PONTA-CASCATA devolveu a roda CERTA
  -- (prop rolou/centro) e a cascata aceitou a do MEIO no lugar — a sessão
  -- marcou rf como feita com a rf AINDA NO CARRO → 5/6 eterno. Agora:
  -- se o alvo continua no carro, DEVOLVE o que saiu, anula aprendizado e
  -- o slot fica pendente ([E] volta na roda certa).
  do
    local mapaPF = buildBonePhysicsMap(veh)
    local nativoAlvo = (mapaPF and boneAlvo) and mapaPF[boneAlvo] or nil
    if nativoAlvo and brkIdx and brkIdx ~= nativoAlvo and wheelPhysicallyPresent(veh, nativoAlvo) then
      pcall(FixVehicleWheel, veh, brkIdx)
      pcall(SetVehicleWheelRemoved, veh, brkIdx, false)
      if netId then TriggerServerEvent('chop:server:wheelRevert', netId, idx) end
      propObj, flipou, brkIdx = nil, nil, nil
      ladoErrado = true -- a thread do visual sai sem esconder a roda devolvida
      TriggerEvent('chop:client:notify', '~y~A roda não saiu onde devia; aperte [E] de novo.')
      print('^3[VCS][roda] PROVA FINAL: alvo ainda no carro — slot não confirmado, roda devolvida^7')
    end
  end
  -- aprendizado (client local + servidor, por modelo) SÓ com o lado VERIFICADO
  if flipou and ladoOk then
    local okM2, model2 = pcall(GetEntityModel, veh)
    if okM2 and model2 then
      wheelSpaceCalib[model2] = wheelSpaceCalib[model2] or {}
      if wheelSpaceCalib[model2][idx] ~= brkIdx then
        wheelSpaceCalib[model2][idx] = brkIdx
        print(('^3[VCS][roda] CALIBRADO (lado verificado): alvo %d -> índice %d'):format(idx, brkIdx))
      end
    end
    if netId then TriggerServerEvent('chop:server:wheelIdxLearn', netId, idx, brkIdx) end
  end
  -- ─── FALLBACK GARANTIDO ───
  -- Nada virou? A roda do marcador é ESCONDIDA (visual SOME — aperta [E],
  -- sai e some, vai pra mão). O desmanche NUNCA trava.
  if not flipou and not propObj then
    local mapaF = buildBonePhysicsMap(veh)
    local boneF = nil
    for _, wheel in ipairs(wheelList(veh, d.wheelIndices)) do
      if wheel.idx == idx then boneF = wheel.bone; break end
    end
    local natF = mapaF and boneF and mapaF[boneF]
    if natF then
      pcall(SetVehicleWheelRemoved, veh, natF, true)
      print(('^3[VCS][roda] FALLBACK HIDE: marcador %d -> índice %d escondido (etapa confirmada)'):format(idx, natF))
    end
  end
  -- fallback do teleporte (a roda já some inline quando o prop é detectado)
  CreateThread(function()
    local fallen = nil
    if propObj and DoesEntityExist(propObj) then fallen = propObj end
    local tf = GetGameTimer()
    while not fallen and GetGameTimer() - tf < 1200 do
      if wpos then
        local okP2, pool2 = pcall(GetGamePool, 'CObject')
        if okP2 and type(pool2) == 'table' then
          for _, obj in ipairs(pool2) do
            if not before[obj] and DoesEntityExist(obj)
              and not IsEntityAttached(obj) and #(GetEntityCoords(obj) - wpos) < 6.0 then
              fallen = obj
              break
            end
          end
        end
      end
      Wait(40)
    end
    if fallen and DoesEntityExist(fallen) then
      -- 3-4 metros abaixo do carro: invisível perto do desmanche
      SetEntityCoords(fallen, wpos.x, wpos.y, wpos.z - 4.0, false, false, false, false)
      FreezeEntityPosition(fallen, true)
    end
    -- ─── VISUAL NO LUGAR CERTO ───
    -- v2.3.6: com LADO ERRADO a roda já foi DEVOLVIDA (FixVehicleWheel) —
    -- nada de trocar visual/slot aqui: sai da thread sem mexer.
    if ladoErrado then return end
    -- FATOS ADD-ON (toros): a MALHA some por ÍNDICE DE ESTADO, e o modelo tem
    -- os bones dianteiros INEXISTENTES (s0.00 f0.00) e os traseiros CRUZADOS
    -- — o slot do estado NÃO é a roda que o player clicou. Some a malha do
    -- SLOT DO BONE do marcador (a roda DO LUGAR) e devolve a malha do
    -- índice físico (caso o hide a tenha pegado).
    if DoesEntityExist(veh) then
      -- v2.4.15 (prova do dono: 2 rodas sumindo juntas): o mapa de bones pode
      -- apontar o slot do LUGAR para o índice ERRADO — esconder A MALHA DO
      -- LUGAR além da que caiu apagava a TRASEIRA junto. Regra única: a malha
      -- que some é EXATAMENTE a do índice físico que caiu (brkIdx), nada mais.
      pcall(SetVehicleWheelRemoved, veh, brkIdx, true)
    end
    -- v2.4.14 AUDITORIA SEM DESMARQUE (decisão do dono, prova do infernus):
    -- a SESSÃO é a única verdade. A sonda (IsVehicleWheelBrokenOff/Removed)
    -- MENTE em add-ons — roda escondida por SetVehicleWheelRemoved lida como
    -- 'VIVA' — e a auditoria antiga DESMARCAVA o slot (placar 3/4 com 4 rodas
    -- no chão e motor travado). O único caminho de devolução real é o LADO
    -- ERRADO, que já desmarca pelo wheelRevert confiável do servidor. Aqui:
    -- só invalida o cache de posições.
    wheelCache[veh] = nil; wheelCacheT[veh] = nil
  end)
  -- ─── CALIBRAÇÃO AUTOMÁTICA (aprende por MODELO) ───
  -- O índice que flipou o estado BrokenOff é o VERDADEIRO para esta roda:
  -- gravamos por modelo (as próximas quebras acertam de primeira).
  CreateThread(function()
    Wait(350)
    if not DoesEntityExist(veh) then return end
    if achou or errado or saiuIdx then return end -- resolução já tratou e aprendeu
    local flipado = flipou or findFlippedWheel(veh, estadoAntes)
    if flipado then
      -- APRENDIZADO MOVIDO: só na RESOLUÇÃO, com LADO verificado (a prova
      -- contra a função travar na roda alternativa). Aqui fica só o ajuste
      -- visual quando o native agiu em índice diferente do tentado.
      if flipado ~= brkIdx then
        -- o native agiu em índice diferente do tentado: corrige o visual
        pcall(SetVehicleWheelRemoved, veh, flipado, true)
        pcall(SetVehicleWheelRemoved, veh, brkIdx, false)
      end
    else
      -- nenhum flip em nenhum candidato: roda alvo ainda no carro?
      if wheelPhysicallyPresent(veh, idx) then
        local okNW, nW = pcall(GetVehicleNumberOfWheels, veh)
        local estados = {}
        for i = 0, (nW or 4) - 1 do estados[#estados + 1] = i .. '=' .. (wheelPhysicallyPresent(veh, i) and 'P' or 'A') end
        print(('^1[VCS][roda] FALHOU: alvo %d, candidatos %s, estados[%s] — mande essa linha pro suporte'):format(idx, table.concat(cands, ','), table.concat(estados, ' ')))
      end
    end
  end)
  -- CALIBRAÇÃO (SÓ MOTOS add-on): se a roda ALVO continua no carro e a OUTRA
  -- saiu, o modelo responde com os índices TROCADOS — grava e a próxima
  -- tentativa usa o índice certo (a sessão se corrige pelo self-heal).
  if isBike then
    CreateThread(function()
      Wait(250)
      if not DoesEntityExist(veh) then return end
      local otherIdx = (idx == 1) and 0 or 1
      if wheelPhysicallyPresent(veh, idx) and not wheelPhysicallyPresent(veh, otherIdx) then
        wheelInverted[veh] = true
      end
    end)
  end
end)

-- roda na mão (prop_wheel_01) — segurada com os DOIS BRAÇOS
-- na altura do PEITO (deitada sobre os braços)
RegisterNetEvent('chop:client:wheelCarry', function(d)
  if not d or not d.player then return end
  if d.on and tonumber(d.netId) then visualSessionClosed[tonumber(d.netId)] = nil end
  -- O servidor envia este evento aos observadores próximos da operação;
  -- observadores não precisam participar para ver a roda/animação.
  local player = tonumber(d.player)
  if not player then return end
  local myId = GetPlayerServerId(PlayerId())
  local isMine = player == myId
  -- LIMPEZA PRIMEIRO (off): nunca deixa prop fantasma na mão
  if not (d and d.on) then
    if isMine then
      if wheelCarryObj and DoesEntityExist(wheelCarryObj) then DeleteEntity(wheelCarryObj) end
      wheelCarryObj = nil
      if heldWrench and DoesEntityExist(heldWrench) then SetEntityVisible(heldWrench, true, false) end
      -- SEM animação no depósito: só o som de armazenado (a peça some da mão)
      PlaySoundFrontend(-1, 'PICK_UP', 'HUD_FRONTEND_DEFAULT_SOUNDSET', true)
    end
    local pedOff = (isMine and PlayerPedId()) or authorPed(d and d.player)
    if pedOff then stopCarryAnim(pedOff) end
    -- a roda na mão do OUTRO player também some
    if not isMine then clearRemoteCarry(player, 'wheel', tonumber(d.netId)) end
    return
  end
  -- pose é do DONO da roda; para o próprio player usa o ped local (garantia)
  local ped = (isMine and PlayerPedId()) or authorPed(player)
  if not isMine then
    local ox, oy, oz, rx, ry, rz, scale = wheelCarryPose()
    attachRemoteCarry(player, 'wheel', 'prop_wheel_01', ox, oy, oz, rx, ry, rz, scale, tonumber(d.netId))
    return
  end
  if not ped then return end
  if isMine then
    if not wheelCarryObj or not DoesEntityExist(wheelCarryObj) then
      local ox, oy, oz, rx, ry, rz, scale = wheelCarryPose()
      wheelCarryObj = attachProp('prop_wheel_01', 60309, ox, oy, oz, rx, ry, rz, scale)
    end
    -- CHAVE SOME da mão enquanto carrega a roda (duas mãos)
    if heldWrench and DoesEntityExist(heldWrench) then SetEntityVisible(heldWrench, false, false) end
  end
  playCarryAnim(ped)
end)

-- peça some do carro e vira item nas mãos
RegisterNetEvent('chop:client:partBreak', function(d)
  if not d or type(d.netId) ~= 'number' then return end
  local veh = NetworkGetEntityFromNetworkId(d.netId)
  if not veh or veh == 0 or not DoesEntityExist(veh) then return end
  pcall(SetVehicleDoorBroken, veh, d.idx or 0, true)
end)

RegisterNetEvent('chop:client:partCarry', function(d)
  if not d or not d.player then return end
  if d.part and tonumber(d.netId) then visualSessionClosed[tonumber(d.netId)] = nil end
  -- Eventos visuais de peças são encaminhados pelo servidor para observadores
  -- próximos; o estado e as ações continuam restritos aos participantes.
  local player = tonumber(d.player)
  if not player then return end
  local myId = GetPlayerServerId(PlayerId())
  local isMine = player == myId
  if isMine then
    if partCarryObj and DoesEntityExist(partCarryObj) then DeleteEntity(partCarryObj) end
    partCarryObj = nil
  end
  -- LIMPEZA PRIMEIRO (off): nunca deixa prop fantasma na mão
  if not (d and d.part) then
    if isMine then
      -- FERRAMENTA VOLTA pra mão + som de armazenado (a peça some da mão)
      if heldTorch and DoesEntityExist(heldTorch) then SetEntityVisible(heldTorch, true, false) end
      if heldWrench and DoesEntityExist(heldWrench) then SetEntityVisible(heldWrench, true, false) end
      PlaySoundFrontend(-1, 'PICK_UP', 'HUD_FRONTEND_DEFAULT_SOUNDSET', true)
    end
    local pedOff = (isMine and PlayerPedId()) or authorPed(d and d.player)
    if pedOff then stopCarryAnim(pedOff) end
    -- a peça na mão do OUTRO player também some
    if not isMine then clearRemoteCarry(player, 'part', tonumber(d.netId)) end
    return
  end
  -- pose é do DONO da peça; para o próprio player usa o ped local (garantia)
  local ped = (isMine and PlayerPedId()) or authorPed(player)
  if not isMine then
    local poses = (SCfg and SCfg.partsPose) or (VCS.Defaults and VCS.Defaults.partsPose) or {}
    local poseKey = (d.part == 'd0' or d.part == 'd1' or d.part == 'd2' or d.part == 'd3') and 'porta' or d.part
    local pose = poses[d.part] or poses[poseKey] or poses.porta or {}
    local modelR = PART_PROPS[d.part] or 'prop_tool_box_04'
    if not pcall(IsModelValid, joaat(modelR)) then modelR = 'prop_tool_box_04' end
    attachRemoteCarry(player, 'part', modelR,
      pose.x or 0.42, pose.y or 0.08, pose.z or 0.12,
      pose.rx or 0.0, pose.ry or 0.0, pose.rz or 90.0, pose.sc or 0.85, tonumber(d.netId))
    return
  end
  if not ped then return end
  if isMine then
    local model = PART_PROPS[d.part] or 'prop_tool_box_04'
  if not pcall(IsModelValid, joaat(model)) then model = 'prop_tool_box_04' end
    -- pose POR PEÇA sincronizada do servidor (carry_box; afinadores in-game)
    partPoseKey = d.part
    local poses = (SCfg and SCfg.partsPose) or (VCS.Defaults and VCS.Defaults.partsPose) or {}
    local poseKey = (d.part == 'd0' or d.part == 'd1' or d.part == 'd2' or d.part == 'd3') and 'porta' or d.part
    local pose = poses[d.part] or poses[poseKey] or poses.porta or {}
    partCarryObj = attachProp(model, 60309,
      pose.x or 0.42, pose.y or 0.08, pose.z or 0.12,
      pose.rx or 0.0, pose.ry or 0.0, pose.rz or 90.0, pose.sc or 0.85)
    -- FERRAMENTA SOME da mão enquanto carrega (chave/maçarico)
    if heldTorch and DoesEntityExist(heldTorch) then SetEntityVisible(heldTorch, false, false) end
    if heldWrench and DoesEntityExist(heldWrench) then SetEntityVisible(heldWrench, false, false) end
  end
  playCarryAnim(ped) -- TODOS veem a pose de dois bracos
end)

-- CHAVE/MAÇARICO na mão de OUTROS players (todos veem a ferramenta do colega)
RegisterNetEvent('chop:client:toolCarry', function(d)
  local myId = GetPlayerServerId(PlayerId())
  if not d or not d.player then return end
  -- v2.4.59: o CLEAR (tool=nil) passa SEMPRE — o filtro de sessão
  -- engolia o clear no fim da sessão e a chave ficava presa na mão
  -- de quem só assistia (prova do print do dono)
  if d.netId and d.tool and localSessionNetId(d.player) ~= d.netId then return end
  if d.player == myId then
    if not d.tool then
      clearHeld() -- devolve em silêncio (sem aviso)
    end
    return -- a própria é desenhada pelo updateHeld
  end
  if not localSessionPlayer(d.player) then return end
  local old = toolCarryRemote[d.player]
  delProp(old)
  toolCarryRemote[d.player] = nil
  if not d.tool then return end
  local ped = authorPed(d.player)
  if not ped then return end
  if d.tool == 'wrench' then
    toolCarryRemote[d.player] = attachPropTo(ped, 'w_me_wrench', 57005, 0.10, 0.02, 0.0, -100.0, 0.0, -15.0)
  elseif d.tool == 'torch' then
    -- Mesma pose sincronizada usada na ferramenta local.
    local toff = currentTorchOffset()
    toolCarryRemote[d.player] = attachPropTo(ped, 'prop_tool_blowtorch', 28422,
      toff.x or 0.060, toff.y or -0.230, toff.z or -0.180,
      toff.rx or -62.0, toff.ry or 28.0, toff.rz or 372.0)
  end
end)

-- limpeza: player saiu → ferramenta/peça/roda da mão dele somem
AddEventHandler('playerDropped', function()
  local sid = GetPlayerServerId(source)
  for _, tbl in ipairs({ toolCarryRemote, partCarryRemote, wheelCarryRemote }) do
    local o = tbl[sid]
    if o and DoesEntityExist(o) then DeleteEntity(o) end
    tbl[sid] = nil
  end
end)

-- limpeza periódica: ped do dono não existe mais → prop remoto some
CreateThread(function()
  while true do
    Wait(3000)
    for key, obj in pairs(toolCarryRemote) do
      local ped = authorPed(key)
      if not ped then
        if DoesEntityExist(obj) then DeleteEntity(obj) end
        toolCarryRemote[key] = nil
      end
    end
  end
end)

-- MOTOR: sai do carro (prop no chão) → carregado NA MÃO (carry_box)
RegisterNetEvent('chop:client:engineOut', function(d)
  if not d or type(d.netId) ~= 'number' then return end
  visualSessionClosed[d.netId] = nil
  local netId = d.netId
  if steps[netId] and steps[netId].hasEngine == false then return end
  local engIdxOut = (steps[netId] and steps[netId].engineCur) or tonumber(d.engineCur) or 1
  -- CONFIRMAÇÃO VISUAL: só o client do ACTING confirma o motor no chão — se o
  -- prop não nascer, o servidor NÃO marca 'FORA' (sem motor fantasma)
  local euMesmo = (tonumber(d.player) == GetPlayerServerId(PlayerId()))
  local function confirmar(ok)
    if euMesmo then
      print(('^3[VCS][motor] confirmando ao servidor: prop %s (ok=%s)^7'):format(
        (enginePropObj[netId] and DoesEntityExist(enginePropObj[netId])) and 'NASCEU' or 'nao nasceu', tostring(ok)))
      TriggerServerEvent('chop:server:stepAct', netId, 'engineConfirm', nil, ok)
    end
  end
  engineByLocal[netId] = nil
  engineVisualGen[netId] = (engineVisualGen[netId] or 0) + 1
  local visualGen = engineVisualGen[netId]
  -- O evento pode chegar antes do primeiro stepSync ou da entidade de rede.
  -- Aguarda a entidade em vez de descartar o motor e deixar o [E] sem alvo.
  CreateThread(function()
    local veh = 0
    for _ = 1, 30 do
      veh = NetworkGetEntityFromNetworkId(netId)
      if veh and veh ~= 0 and DoesEntityExist(veh) then break end
      Wait(200)
    end
    if not veh or veh == 0 or not DoesEntityExist(veh) then confirmar(false) return end
    if engineVisualGen[netId] ~= visualGen or engineByLocal[netId] then confirmar(false) return end
    pcall(SetVehicleEngineOn, veh, false, true, true)
    local p = engineDropPos(veh, engIdxOut)
    if not p then confirmar(false) return end
    -- FATO: o bone 'engine' fica DENTRO do vano do motor — o prop nascia
    -- ESCONDIDO dentro da carroceria. Drop FORA do carro: 1.8m à frente,
    -- no chão (GetGroundZFor_3dCoord).
    local vcE = GetEntityCoords(veh)
    local fvec = GetEntityForwardVector(veh)
    local fwdX, fwdY = fvec.x, fvec.y
    local fl = math.sqrt(fwdX * fwdX + fwdY * fwdY)
    if fl > 0.001 then fwdX, fwdY = fwdX / fl, fwdY / fl end
    local drop = vector3(p.x + fwdX * 1.8, p.y + fwdY * 1.8, vcE.z)
    local okG, gz = pcall(GetGroundZFor_3dCoord, drop.x, drop.y, drop.z + 1.0, false)
    if okG and type(gz) == 'number' then drop = vector3(drop.x, drop.y, gz + 0.05) end
    -- v2.4.31: GUARDA DE CHÃO — em garagem/interior mapeado a sonda devolve
    -- o chão do MUNDO embaixo do prédio (prova do dono: prop nasceu em
    -- z=1.11 com o piso da oficina ~23). Referência real = osso da roda
    -- mais baixo - raio (0.35m). Se a sonda divergir > 3m do carro, corrige.
    do
      local minWZ = nil
      for _, wbn in ipairs({ 'wheel_lf', 'wheel_rf', 'wheel_lr', 'wheel_rr', 'wheel_lm', 'wheel_rm' }) do
        local wbi = GetEntityBoneIndexByName(veh, wbn)
        if wbi ~= -1 then
          local wp = GetWorldPositionOfEntityBone(veh, wbi)
          if wp and (not minWZ or wp.z < minWZ) then minWZ = wp.z end
        end
      end
      local groundRef = minWZ and (minWZ - 0.35) or (vcE.z - 1.0)
      if math.abs(drop.z - vcE.z) > 3.0 then
        drop = vector3(drop.x, drop.y, groundRef + 0.05)
        print(('^3[VCS][motor] chão da sonda rejeitado (%.2f) — usando altura das rodas (%.2f)^7'):format(gz or -1, groundRef))
      end
    end
    p = drop
    engineGroundPos[netId] = p
    local model = (SCfg and SCfg.engineModel)
      or (VCS.Defaults and VCS.Defaults.tools and VCS.Defaults.tools.engine and VCS.Defaults.tools.engine.model)
      or 'prop_car_engine_01'
    local hash = joaat(model)
    local loaded = loadModel(hash)
    if not loaded then
      hash = joaat('prop_car_engine_01')
      loaded = loadModel(hash)
    end
    if loaded then
      if engineVisualGen[netId] ~= visualGen or engineByLocal[netId] then
        SetModelAsNoLongerNeeded(hash)
        confirmar(false)
        return
      end
      local old = enginePropObj[netId]
      if old and DoesEntityExist(old) then DeleteEntity(old) end
      local obj = CreateObject(hash, p.x, p.y, p.z, false, false, false)
      if obj and obj ~= 0 then
        SetEntityHeading(obj, GetEntityHeading(veh))
        -- v2.4.36: SEM PlaceObjectOnGroundProperly — a sonda de chão dele
        -- afunda o prop async em garagem mapeada (prova do dono). O z que
        -- calculamos (osso da roda mais baixa - raio) É o chão real.
        pcall(SetEntityCoords, obj, p.x, p.y, p.z, false, false, false, false)
        -- GARANTIA VISUAL: nasce visível, opaco e na frente do player
        pcall(SetEntityVisible, obj, true, false)
        pcall(SetEntityAlpha, obj, 255, false)
        pcall(ResetEntityAlpha, obj)
        pcall(SetEntityLoadState, obj, true)
        FreezeEntityPosition(obj, true)
        pcall(SetEntityCollision, obj, false, false)
        enginePropObj[netId] = obj
        engineGroundPos[netId] = GetEntityCoords(obj)
        print(('^2[VCS][motor] prop NO CHÃO criado em %s^7'):format(tostring(GetEntityCoords(obj))))
      else
        print('^1[VCS][motor] CreateObject falhou para o motor no chão^7')
        confirmar(false)
      end
      SetModelAsNoLongerNeeded(hash)
    else
      confirmar(false) -- modelo nem carregou: o motor NÃO saiu
    end
    if enginePropObj[netId] and DoesEntityExist(enginePropObj[netId]) then
      confirmar(true) -- prop NASCEU: agora sim, motor FORA
    end
  end)
end)

-- motor NO CHÃO aguardando alguém pegar NA MÃO
RegisterNetEvent('chop:client:engineLoad', function(d)
  if not d or type(d.netId) ~= 'number' then return end
  -- motor fica no CHÃO até alguém pegar NA MÃO
end)

-- CARREGAR O MOTOR NA MÃO (todos veem)
RegisterNetEvent('chop:client:engineCarry', function(d)
  if not d or type(d.netId) ~= 'number' then return end
  visualSessionClosed[d.netId] = nil
  if steps[d.netId] and steps[d.netId].hasEngine == false then return end
  -- O evento já é enviado só aos participantes. Não dependa da ordem de stepSync
  -- nem do ped remoto estar carregado neste exato frame.
  local netId = d.netId
  engineVisualGen[netId] = (engineVisualGen[netId] or 0) + 1
  local visualGen = engineVisualGen[netId]
  engineByLocal[netId] = tonumber(d.player)
  if d.mode == 'hand' then
    CreateThread(function()
      local srcPed = 0
      for _ = 1, 40 do
        if tonumber(d.player) == GetPlayerServerId(PlayerId()) then
          srcPed = PlayerPedId()
        else
          srcPed = authorPed(d.player) or 0
        end
        if srcPed ~= 0 and DoesEntityExist(srcPed) then break end
        Wait(250)
      end
      if not srcPed or srcPed == 0 or not DoesEntityExist(srcPed)
        or engineVisualGen[netId] ~= visualGen then return end
      -- v2.4.47 (DICA DO DONO): usa O MESMO PROP que nasceu no chão —
      -- só MUDA pra mão (attach) e ele segue o player; ao entregar ele
      -- some (engineStored já o apaga). Sem criar prop novo = nunca mais
      -- invisível: o prop que VOCÊ VIU cair é o que fica na mão.
      local groundObj = enginePropObj[netId]
      local oldHand = engineHandObj[netId]
      if oldHand and DoesEntityExist(oldHand) and oldHand ~= groundObj then DeleteEntity(oldHand) end
      engineHandObj[netId] = nil
      local eh = (SCfg and SCfg.engineHandPose) or {}
      local handObj = nil
      if groundObj and DoesEntityExist(groundObj) and engineVisualGen[netId] == visualGen then
        FreezeEntityPosition(groundObj, false)
        pcall(SetEntityCollision, groundObj, false, false)
        SetEntityVisible(groundObj, true, false)
        pcall(ResetEntityAlpha, groundObj)
        handObj = attachExisting(groundObj, 60309,
          eh.x or 0.10, eh.y or 0.15, eh.z or 0.30, eh.rx or -135.0, eh.ry or 290.0, eh.rz or 0.0, nil, srcPed)
        if handObj then
          enginePropObj[netId] = nil
          engineGroundPos[netId] = nil
          engineHandObj[netId] = handObj
          print('^2[VCS][motor] MESMO prop do chão agora está NA MÃO (attach)^7')
        end
      end
      if not handObj then
        -- fallback: prop novo SÓ se o do chão se perdeu
        if groundObj and DoesEntityExist(groundObj) then DeleteEntity(groundObj) end
        enginePropObj[netId] = nil
        engineGroundPos[netId] = nil
        handObj = attachEngineCarryProp(srcPed, eh)
        if handObj and engineVisualGen[netId] == visualGen then
          engineHandObj[netId] = handObj
          print(('^2[VCS][motor] prop NA MÃO criado (%s)^7'):format(tostring((SCfg and SCfg.engineModel) or 'prop_car_engine_01')))
        elseif handObj and DoesEntityExist(handObj) then
          DeleteEntity(handObj)
        else
          print(('^1[VCS] Não foi possível criar o motor carregado (netId %s).^7'):format(tostring(netId)))
        end
      end
      playCarryAnim(srcPed)
    end)
  end
end)

-- motor armazenado: motor some
RegisterNetEvent('chop:client:engineStored', function(d)
  local netId = d and d.netId
  if not netId then return end
  engineVisualGen[netId] = (engineVisualGen[netId] or 0) + 1
  local groundObj = enginePropObj[netId]
  if groundObj and DoesEntityExist(groundObj) then DeleteEntity(groundObj) end
  enginePropObj[netId] = nil
  engineGroundPos[netId] = nil
  local handObj = engineHandObj[netId]
  if handObj and DoesEntityExist(handObj) then DeleteEntity(handObj) end
  engineHandObj[netId] = nil
  local oldOwner = engineByLocal[netId]
  local oldPed = oldOwner and authorPed(oldOwner)
  if oldPed and oldPed ~= 0 then stopCarryAnim(oldPed) end
  engineByLocal[netId] = nil
end)

-- CARRY pesado: bloqueia correr e pular enquanto tem peça/roda/motor na mão
CreateThread(function()
  while true do
    local carryingEngine = false
    for _, state in pairs(steps) do
      if state.carrying == 'engine' then carryingEngine = true; break end
    end
    local carryingProp = (wheelCarryObj and DoesEntityExist(wheelCarryObj))
      or (partCarryObj and DoesEntityExist(partCarryObj)) or carryingEngine
    if carryingProp then
      DisableControlAction(0, 21, true) -- Shift (correr)
      DisableControlAction(0, 22, true) -- Espaço (pular)
      DisableControlAction(0, 37, true) -- roda de armas
      DisableControlAction(0, 24, true) -- atacar
      DisableControlAction(0, 25, true) -- mirar
      -- AUTO-REPRENDIMENTO: qualquer prop carregado que se solte (colisão,
      -- teleport, resource stop) volta ao osso na hora
      local ped = PlayerPedId()
      if wheelCarryObj and DoesEntityExist(wheelCarryObj)
        and not IsEntityAttachedToEntity(wheelCarryObj, ped) then
        local ox, oy, oz, rx, ry, rz, sc = wheelCarryPose()
        attachExisting(wheelCarryObj, 60309, ox, oy, oz, rx, ry, rz, sc)
      end
      if partCarryObj and DoesEntityExist(partCarryObj) and partPoseKey
        and not IsEntityAttachedToEntity(partCarryObj, ped) then
        local poses = (SCfg and SCfg.partsPose) or (VCS.Defaults and VCS.Defaults.partsPose) or {}
        local poseKey = (partPoseKey == 'd0' or partPoseKey == 'd1' or partPoseKey == 'd2' or partPoseKey == 'd3') and 'porta' or partPoseKey
        local pose = poses[partPoseKey] or poses[poseKey] or {}
        attachExisting(partCarryObj, 60309,
          pose.x or 0.42, pose.y or 0.08, pose.z or 0.12,
          pose.rx or 0.0, pose.ry or 0.0, pose.rz or 90.0, pose.sc or 0.85)
      end
      for _, obj in pairs(engineHandObj) do
        -- v2.4.58: re-attach SEMPRE no ped de QUEM CARREGA (prova do dono:
        -- o player pegou o motor e ele apareceu NA MÃO de quem só assistia —
        -- o watchdog rouba o prop pra PlayerPedId() em cada tela)
        local meuSid = GetPlayerServerId(PlayerId())
        local carregaPed = (engineByLocal[_] == meuSid) and PlayerPedId()
          or (engineByLocal[_] and authorPed(engineByLocal[_])) or nil
        if obj and DoesEntityExist(obj) and carregaPed and DoesEntityExist(carregaPed)
          and not IsEntityAttachedToEntity(obj, carregaPed) then
          local eh = (SCfg and SCfg.engineHandPose) or {}
          -- v2.4.52: SEM escala aqui — resquício 'sc or 0.8' deste watchdog
          -- re-invisibilizava o motor no b3095 (scale<1 não renderiza)
          attachExisting(obj, 60309,
            eh.x or 0.10, eh.y or 0.15, eh.z or 0.30,
            eh.rx or -135.0, eh.ry or 290.0, eh.rz or 0.0, nil, carregaPed)
        end
      end
      Wait(0)
    else
      Wait(500)
    end
  end
end)

-- FIM da sessão: motor (e vestígios) SAEM DO MUNDO em todos os clients
-- v2.4.41 (pedido do dono, vídeo): SEM TELEPORTE no final — entregou,
-- fica ONDE ESTÁ. Só solta o congelamento do corte e limpa as tarefas;
-- nada de posição/heading novo.
RegisterNetEvent('chop:client:finalExit', function(d)
  local ped = PlayerPedId()
  if not ped or ped == 0 or not DoesEntityExist(ped) then return end
  ClearPedTasksImmediately(ped)
  FreezeEntityPosition(ped, false)
  SetEntityHeading(ped, GetEntityHeading(ped))
end)

RegisterNetEvent('chop:client:sessionVisualClear', function(d)
  local netId = d and d.netId
  if type(netId) ~= 'number' then return end
  visualSessionClosed[netId] = true
  boards[netId] = nil
  engineVisualGen[netId] = (engineVisualGen[netId] or 0) + 1
  local groundObj = enginePropObj[netId]
  if groundObj and DoesEntityExist(groundObj) then DeleteEntity(groundObj) end
  enginePropObj[netId] = nil
  engineGroundPos[netId] = nil
  local handObj = engineHandObj[netId]
  if handObj and DoesEntityExist(handObj) then DeleteEntity(handObj) end
  engineHandObj[netId] = nil
  engineByLocal[netId] = nil
  if clearRemoteSession then clearRemoteSession(netId) end
end)

RegisterNetEvent('chop:client:sessionClear', function(d)
  local netId = d and d.netId
  if not netId then return end
  visualSessionClosed[netId] = true
  if prep[netId] then prep[netId].phase = 'none' end
  steps[netId] = nil
  engineVisualGen[netId] = (engineVisualGen[netId] or 0) + 1
  local groundObj = enginePropObj[netId]
  if groundObj and DoesEntityExist(groundObj) then DeleteEntity(groundObj) end
  enginePropObj[netId] = nil
  engineGroundPos[netId] = nil
  local handObj = engineHandObj[netId]
  if handObj and DoesEntityExist(handObj) then DeleteEntity(handObj) end
  engineHandObj[netId] = nil
  engineByLocal[netId] = nil
  -- ferramenta continua na mão: NÃO limpar toolCarryRemote aqui
  if clearRemoteSession then clearRemoteSession(netId) end
end)

RegisterNetEvent('chop:client:carcassDespawn', function(d)
  if not d or type(d.netId) ~= 'number' then return end
  engineVisualGen[d.netId] = (engineVisualGen[d.netId] or 0) + 1
  local groundObj = enginePropObj[d.netId]
  if groundObj and DoesEntityExist(groundObj) then DeleteEntity(groundObj) end
  enginePropObj[d.netId] = nil
  engineGroundPos[d.netId] = nil
  clearCarry()
end)

AddEventHandler('onResourceStop', function(res)
  if res ~= RES then return end
  for netId in pairs(jackStandProps) do delJackStands(netId) end
  if cutGame and cutCleanup then cutCleanup(true) end
  if pendingCut then
    TriggerServerEvent('chop:server:cutRelease', pendingCut.netId, pendingCut.idx)
    pendingCut = nil
  end
  clearHeld()
  clearCarry()
  for netId, obj in pairs(enginePropObj) do
    if obj and DoesEntityExist(obj) then DeleteEntity(obj) end
    enginePropObj[netId] = nil
    engineGroundPos[netId] = nil
    engineVisualGen[netId] = (engineVisualGen[netId] or 0) + 1
  end
  for netId, obj in pairs(engineHandObj) do
    if obj and DoesEntityExist(obj) then DeleteEntity(obj) end
    engineHandObj[netId] = nil
  end
  if pendingCut then
    TriggerServerEvent('chop:server:cutRelease', pendingCut.netId, pendingCut.idx)
    pendingCut = nil
  end
  SetNuiFocus(false, false)
end)

AddEventHandler('onClientResourceStart', function(res)
  if res ~= RES then return end
  TriggerServerEvent('chop:server:stepRequest')
end)

-- ---------------------------------------------------------------
-- ÍCONES GIRANDO + STATUS SOBRE O CARRO (visível para TODOS)
-- ---------------------------------------------------------------
local iconsOn = false

local function countMap(m)
  local n = 0
  if m then for _, v in pairs(m) do if v then n = n + 1 end end end
  return n
end

-- ======= HUD DE DIAGNÓSTICO: mostra o estado das etapas NA TELA =======
-- HUD de diagnóstico — SÓ aparece com /chopdbg ligado (não polui a tela no normal)
local function drawStepsHud(veh, netId, s)
  if not chopDbg then return end
  local prD = prep[netId]
  local vehOk = veh and veh ~= 0 and DoesEntityExist(veh)
  local cutN, cutT = 0, (s.partsTotal or 0)
  for _, p in pairs(s.parts or {}) do if p then cutN = cutN + 1 end end
  local txt = ('ETAPAS: netId=%s · carro=%s · fase=%s · busy=%s · ferr=%s · carry=%s · cortadas=%d/%d'):
    format(netId, tostring(vehOk), tostring(prD and prD.phase), tostring(busy),
      tostring(s.toolHeld), tostring(s.carrying), cutN, cutT)
  SetTextFont(4); SetTextScale(0.30, 0.30); SetTextCentre(true)
  SetTextColour(255, 255, 120, 235); SetTextOutline()
  BeginTextCommandDisplayText('STRING')
  AddTextComponentSubstringPlayerName(txt)
  EndTextCommandDisplayText(0.5, 0.015)
  if dbgSteps then
    SetTextFont(4); SetTextScale(0.30, 0.30); SetTextCentre(true)
    SetTextColour(120, 220, 255, 235); SetTextOutline()
    BeginTextCommandDisplayText('STRING')
    AddTextComponentSubstringPlayerName(('PARTES: %s · discos=%d textos=%d'):format(dbgSteps, dbgDisc, dbgTxt))
    EndTextCommandDisplayText(0.5, 0.065)
  end
  if stepErrLast then
    SetTextFont(4); SetTextScale(0.30, 0.30); SetTextCentre(true)
    SetTextColour(255, 80, 80, 255); SetTextOutline()
    BeginTextCommandDisplayText('STRING')
    AddTextComponentSubstringPlayerName(('ERRO ETAPA: %s'):format(stepErrLast:sub(1, 90)))
    EndTextCommandDisplayText(0.5, 0.040)
  end
end

CreateThread(function()
  while true do
    local waitMs = 500
    local any = false
    local icons = nil
    local pc = GetEntityCoords(PlayerPedId())

    -- PREPARAÇÃO (todos recebem chop:client:prep)
    for netId, pr in pairs(prep) do
      if pr.phase == 'prep' then
        local veh = netVeh(netId)
        if veh and veh ~= 0 and DoesEntityExist(veh) then
          local vc = GetEntityCoords(veh)
          -- CONTAGEM AO VIVO: participantes + QUALQUER pessoa a até 4m do
          -- veículo acompanham a contagem em tempo real (fac vê de longe).
          local dvc = #(pc - vc)
          local near = dvc < 4.0
          if dvc < 80.0 and (near or myFacOk(pr.facId, netId)) then
            any = true
            -- v2.4.58: MESMO relógio do servidor (os.time = UNIX, sem fuso) —
            -- GetCloudTimeAsInt é o relógio da NUVEM Rockstar e pode estar
            -- adiantado/atrasado: a contagem mentia e a liberação parecia
            -- começar antes do tempo programado
            local remain = math.max(0, math.ceil(((pr.endTime or 0) - os.time() * 1000) / 1000))
            local bob = 0.08 * math.sin((GetGameTimer() % 1600) / 1600 * math.pi * 2)
            drawTxt3D(vc.x, vc.y, vc.z + 2.1 + bob,
              ('~y~DESMANCHE LIBERADO EM ~w~%ds~y~ · VALOR ESTIMADO ~w~$%s'):format(remain, tostring(pr.est or pr.base)), 0.52)
          end
        end
      end
    end

    -- SESSÕES ATIVAS: placa + ícones para todos
    for netId, b in pairs(boards) do
      local veh = netVeh(netId)
      if veh and veh ~= 0 and DoesEntityExist(veh) then
        local vc = GetEntityCoords(veh)
        -- Membro de sessão (inclusive passageiro não setado) acompanha o estado
        -- enquanto estiver numa distância útil do veículo.
        local maxD = 80.0
        if #(pc - vc) < maxD and myFacOk(b.facId, netId) then
          any = true
          -- PAINEL DE DEBUG (/chopdbg): estado ao vivo da sessão
          if chopDbg then
            local st = steps[netId]
            local prD = prep[netId]
            local mind = 999
            for _, def in ipairs(PART_DEFS) do
              if partExists(veh, def) and not ((b.parts or {})[def.key]) then
                local ap = partAnchor(veh, def)
                if ap then
                  local dA = #(pc - ap)
                  if dA < mind then mind = dA end
                end
              end
            end
            local Pd = (st and st.facPoints and next(st.facPoints)) and st.facPoints or (SCfg and SCfg.points)
            local bd = 'sem ponto'
            if Pd and Pd.bancada then bd = ('%.1fm'):format(#(pc - vector3(Pd.bancada.x, Pd.bancada.y, Pd.bancada.z))) end
            local dbgTxt = ('tool=%s | torch=%s | wrench=%s\ncarry=%s | busy=%s | prep=%s\npeça+proxima=%sm | rodas=%s\nbancada=%s'):
              format(tostring(st and st.toolHeld), tostring(st and st.torchHeld), tostring(st and st.wrenchHeld),
                tostring(st and st.carrying), tostring(busy), tostring(prD and prD.phase),
                mind < 900 and tostring(math.floor(mind + 0.5)) or '?', tostring(st and st.wheelCount), bd)
            local onD, sx, sy = World3dToScreen2d(vc.x, vc.y, vc.z + 3.1)
            if onD then
              local li = 0
              for ln in dbgTxt:gmatch('[^\n]+') do
                SetTextFont(4); SetTextScale(0.34, 0.34); SetTextCentre(true)
                SetTextColour(255, 255, 255, 255); SetTextOutline()
                SetTextEntry('STRING')
                AddTextComponentString(ln)
                DrawText(sx, sy + li * 0.028)
                li = li + 1
              end
            end
          end
          local bob = 0.08 * math.sin((GetGameTimer() % 1600) / 1600 * math.pi * 2)
          local wr = countMap(b.wheels)
          local prts = countMap(b.parts)
          -- v2.3.7 (decisão do dono): o quadro mostra APENAS CONTAGENS — os
          -- VALORES aparecem SÓ na linha VALOR ESTIMADO/GARANTIDO abaixo
          local motorTxt
          if b.hasEngine ~= false then
            local estTxt = b.engineOut and '~y~FORA' or '~w~NO VEICULO'
            if (b.engineCount or 1) > 1 then
              estTxt = ('%s ~w~(%d/%d)'):format(estTxt, b.enginesDone or 0, b.engineCount or 1)
            end
            motorTxt = ('~y~· MOTOR: %s'):format(estTxt)
          end
          local boardTxt = ('~y~RODAS ~w~%d/%d'):format(wr, b.wheelCount or 4)
          if (b.partsTotal or 0) > 0 then
            boardTxt = ('%s ~y~· ~o~PEÇAS ~w~%d/%d'):format(boardTxt, prts, b.partsTotal or 0)
          end
          if motorTxt then boardTxt = boardTxt .. motorTxt end
          drawTxt3D(vc.x, vc.y, vc.z + 2.1 + bob, boardTxt, 0.52)
          -- VALOR ESTIMADO (fim) + GARANTIDO (já depositado) — nada é pago antes do fim
          if b.est and b.est > 0 then
            drawTxt3D(vc.x, vc.y, vc.z + 1.62,
              ('~w~VALOR ESTIMADO ~y~$%s~w~ · GARANTIDO ~g~$%s'):format(tostring(b.est), tostring(b.earned or 0)), 0.44)
          end
          -- ícones sobre cada peça que ainda está no carro
          -- FILTRO pela ferramenta na MÃO: sem ferramenta = nenhum ícone
          -- CHAVE (wrench)  -> ícones das RODAS + MOTOR
          -- MAÇARICO (torch) -> ícones das PEÇAS (portas/capô/porta-mala)
          local myTool = steps[netId] and steps[netId].toolHeld or nil
          local showWrench = myTool == 'wrench' or b.wrenchActive == true
          local showTorch = myTool == 'torch' or b.torchActive == true
          if showWrench or showTorch then
            icons = icons or {}
            if showWrench then
              for _, w in ipairs(wheelList(veh, b.wheelIndices)) do
                if wheelPhysicallyPresent(veh, w.idx) then
                  local sc = toScreen(w.pos.x, w.pos.y, w.pos.z + 0.20)
                  -- v2.4.39: SÓ com linha de visão (atrás do carro = sem ícone)
                  if sc and losVisible(w.pos.x, w.pos.y, w.pos.z + 0.20) then icons[#icons + 1] = { t = 'wheel', x = sc.x, y = sc.y } end
                end
              end
              if b.hasEngine ~= false and not b.engineOut then
                local ep = engineDropPos(veh, b.engineCur or 1)
                if ep then
                  local sc = toScreen(ep.x, ep.y, ep.z + 0.50)
                  if sc and losVisible(ep.x, ep.y, ep.z + 0.50) then icons[#icons + 1] = { t = 'wrench', x = sc.x, y = sc.y } end
                end
              end
            end
            if showTorch and (b.partsTotal or 0) > 0 then
              for _, def in ipairs(PART_DEFS) do
                if not partExists(veh, def) then
                  -- porta inexistente: sem ícone
                elseif not ((b.parts or {})[def.key]) then
                  local ap = partAnchor(veh, def)
                  if ap then
                    local sc = toScreen(ap.x, ap.y, ap.z + 0.40)
                    if sc and losVisible(ap.x, ap.y, ap.z + 0.40) then icons[#icons + 1] = { t = 'torch', x = sc.x, y = sc.y } end
                  end
                end
              end
            end
          end
        end
      else
        boards[netId] = nil
      end
    end

    -- overlay NUI de ícones
    if icons then
      if not iconsOn then iconsOn = true end
      SendNUIMessage({ action = 'chopIcons', icons = icons })
    elseif iconsOn then
      iconsOn = false
      SendNUIMessage({ action = 'chopIcons', icons = {} })
    end

    Wait(any and 0 or 500)
  end
end)

-- ---------------------------------------------------------------
-- Thread de prompts (participantes; todas as tarefas em paralelo)
-- ---------------------------------------------------------------
local function pts()
  return SCfg and SCfg.points or nil
end

-- DEBUG: /chopdbg liga/desliga painel de diagnóstico sobre o carro
-- (a variável chopDbg é declarada 'local' no topo do arquivo)
RegisterCommand('chopdbg', function()
  chopDbg = not chopDbg
  _G.chopDbg = chopDbg -- compartilha com main.lua (logs de sondagem)
  TriggerEvent('chop:client:notify', chopDbg and '~y~[CHOP] Debug ON — painel sobre o carro' or '~y~[CHOP] Debug OFF')
end)

local function progress(pos, text, duration, scenario)
  busy = true
  local ped = PlayerPedId()
  -- PRENDE o player durante o cronômetro (não fica andando solto)
  FreezeEntityPosition(ped, true)
  if type(scenario) == 'string' then
    TaskStartScenarioInPlace(ped, scenario, 0, true)
  elseif type(scenario) == 'table' and scenario.dict then
    RequestAnimDict(scenario.dict)
    local at0 = GetGameTimer()
    while not HasAnimDictLoaded(scenario.dict) and GetGameTimer() - at0 < 3000 do Wait(10) end
    if HasAnimDictLoaded(scenario.dict) then
      TaskPlayAnim(ped, scenario.dict, scenario.clip or 'idle', 8.0, -8.0, -1, 1, 0, false, false, false)
    end
  end
  local sx, sy = pos.x, pos.y
  local t0 = GetGameTimer()
  while GetGameTimer() - t0 < duration do
    Wait(0)
    local p2 = GetEntityCoords(PlayerPedId())
    if #(p2 - vector3(sx, sy, p2.z)) > 2.5 then break end
    local frac = (GetGameTimer() - t0) / duration
    drawTxt3D(pos.x, pos.y, pos.z + 0.6, ('%s %d%%'):format(text, math.floor(frac * 100)), 0.48)
  end
  ClearPedTasks(ped)
  FreezeEntityPosition(ped, false)
  busy = false
  return #(GetEntityCoords(PlayerPedId()) - vector3(sx, sy, GetEntityCoords(PlayerPedId()).z)) <= 2.5
end

-- CORTE com soldagem: animação + faíscas + som de furadeira
-- v2.4.7 (decisão do dono): o cenário WORLD_HUMAN_WELDING spawna o PRÓPRIO
-- maçarico e o JOGO o abandona NO CHÃO quando a animação termina (os props
-- escuros espalhados pelo galpão). AGORA: o maçarico do CENÁRIO se esconde
-- durante a animação (e é APAGADO no fim) e o maçarico DA MÃO aparece.
local scenarioTorches = {}
local function cleanupGroundTorches(ped, delete)
  local okPool, pool = pcall(GetGamePool, 'CObject')
  if not okPool or type(pool) ~= 'table' then return end
  local pc = GetEntityCoords(ped)
  for _, obj in ipairs(pool) do
    if DoesEntityExist(obj) and not IsEntityAttached(obj) then
      if GetEntityModel(obj) == GetHashKey('prop_tool_blowtorch') then
        if #(GetEntityCoords(obj) - pc) < 3.0 then
          if delete then
            pcall(DeleteEntity, obj)
          else
            pcall(SetEntityVisible, obj, false, false)
          end
          scenarioTorches[obj] = true
        end
      end
    end
  end
end

local function torchHide()
  -- o maçarico DA MÃO APARECE durante a animação (decisão do dono);
  -- o do cenário se esconde (evita 2 maçaricos e não cai no chão)
  if heldTorch and DoesEntityExist(heldTorch) then
    SetEntityVisible(heldTorch, true, false)
  end
  cleanupGroundTorches(PlayerPedId(), false)
end

local function torchShow()
  if heldTorch and DoesEntityExist(heldTorch) then
    SetEntityVisible(heldTorch, true, false)
  end
  -- APAGA todo maçarico do cenário que tenha ficado pra trás
  for obj in pairs(scenarioTorches) do
    if DoesEntityExist(obj) then pcall(DeleteEntity, obj) end
  end
  scenarioTorches = {}
  cleanupGroundTorches(PlayerPedId(), true)
end

-- ================================================================
-- MINIGAME DE CORTE (NUI): qualidade 0–100 por peça, com tentativas
-- ================================================================
local cutOpened = false -- handshake: o painel de corte REALMENTE abriu?

cutCleanup = function(releaseReservation)
  if cutGame and cutGame.fx then fxStop(cutGame.fx) end
  if releaseReservation and cutGame and not cutGame.test then
    TriggerServerEvent('chop:server:cutRelease', cutGame.netId, cutGame.def.idx)
  end
  if not (cutGame and cutGame.test) then TriggerServerEvent('chop:server:pedAnimStop', cutGame and cutGame.netId or animNetId) end
  animNetId = nil
  -- v2.4.44: abortou o corte → a peça VOLTA a fechar (só abre em uso)
  if cutGame and cutGame.di then
    local vehC = NetworkGetEntityFromNetworkId(cutGame.netId)
    if vehC and vehC ~= 0 and DoesEntityExist(vehC) then pcall(SetVehicleDoorShut, vehC, cutGame.di, false) end
  end
  cutGame = nil
  cutOpened = false
  cutPoseOn = false -- v2.4.42: maçarico volta pra pose de SEGURAR
  local ped = PlayerPedId()
  ClearPedTasks(ped)
  FreezeEntityPosition(ped, false)
  torchShow() -- maçarico volta para a mão
  busy = false
end

local function cutBegin(netId, veh, def, pos)
  busy = true
  cutOpened = false
  local ped = PlayerPedId()
  -- SNAP: teleporta perto da peça, DE FRENTE para ela, e PRENDE durante o corte
  do
    local pcS = GetEntityCoords(ped)
    if (def.key == 'hood' or def.key == 'trunk') and veh and veh ~= 0 and DoesEntityExist(veh) then
      -- CAPÔ: corta EM PÉ na FRENTE do carro (no chão, fora do cofante)
      -- PORTA-MALA: corta EM PÉ ATRÁS do carro (no chão, fora da tampa)
      local okD, _min, maxD = pcall(GetModelDimensions, GetEntityModel(veh))
      local off = (tonumber(maxD and maxD.y) or 2.5) + 0.55
      if def.key == 'trunk' then off = -off end
      local sp = GetOffsetFromEntityInWorldCoords(veh, 0.0, off, 0.0)
      local gz = groundZAt(sp.x, sp.y, sp.z + 1.0)
      SetEntityCoords(ped, sp.x, sp.y, gz, false, false, false, false)
      local faceH = GetEntityHeading(veh) + (def.key == 'hood' and 180.0 or 0.0)
      SetEntityHeading(ped, faceH % 360.0)
    else
      local d = vector3(pcS.x - pos.x, pcS.y - pos.y, 0)
      local dl = #d
      if dl > 0.05 then d = d / dl end
      snapTo(vector3(pos.x + d.x * 0.9, pos.y + d.y * 0.9, pcS.z), pos)
    end
  end
  FreezeEntityPosition(ped, true)
  local cq = (SCfg and SCfg.corte) or { tentativas = 3, minQualidade = 40 }
  local dcfg = (type(cq) == 'table' and (cq[def.key] or cq.trunk)) or { len = 6.0, tol = 0.14 }
  -- TODAS as peças (portas/mala/capô): agachado com a solda — animação de MAÇARICO
  torchHide()
  cutPoseOn = true -- v2.4.42: maçarico entra na pose DE CORTE (nas duas mãos)
  TaskStartScenarioInPlace(ped, 'WORLD_HUMAN_WELDING', 0, true)
  -- os OUTROS players veem a anim agachado de solda (cenário não é sincronizado)
  animNetId = netId
  TriggerServerEvent('chop:server:pedAnim', 'amb@world_human_welding@male@base', 'base', -1, 1, netId)
  -- v2.4.44: abre SÓ a peça que está sendo cortada (0-3 portas · 4 capô · 5 mala)
  local di = (def.key == 'd0' and 0) or (def.key == 'd1' and 1) or (def.key == 'd2' and 2)
    or (def.key == 'd3' and 3) or (def.key == 'hood' and 4) or (def.key == 'trunk' and 5) or nil
  if di then pcall(SetVehicleDoorOpen, veh, di, false, false) end
  cutGame = { netId = netId, def = def, di = di, fx = fxStartOnBone(veh, def.bone), t0 = GetGameTimer() }
  -- CORTE DIRETO (sem minigame NUI): animação de maçarico → progresso → peça solta
  -- Som do maçarico durante o corte
  CreateThread(function()
    local myKey = def.key
    while cutGame and cutGame.def and cutGame.def.key == myKey do
      PlaySoundFrontend(-1, 'Drill', 'DLC_HEIST_FLEECA_SOUNDSET', true)
      torchSparksStart() -- v2.4.22: chama + faíscas saindo da ponta do maçarico
      Wait(320)
    end
    torchSparksStop()
  end)
  CreateThread(function()
    Wait(600) -- deixa o agachar com o maçarico aparecer primeiro
    if not (cutGame and cutGame.def and cutGame.def.key == def.key) then return end
    local dur = math.floor((tonumber(dcfg.len) or 6.0) * 1000)
    local okP = progress(pos, ('~y~CORTANDO %s…'):format(def.label), dur, nil)
    -- qualidade sem minigame: corte bom/irregular (dentro das faixas do config)
    local q = okP and (60 + math.random(0, 35)) or (tonumber(cq.minQualidade) or 40)
    local g = cutGame
    if not okP then
      cutCleanup(true)
      TriggerEvent('chop:client:notify', '~y~Corte cancelado; a peça foi liberada para outro participante.')
      return
    end
    cutCleanup()
    if g and not g.test then
      TriggerServerEvent('chop:server:stepAct', g.netId, 'cut', g.def.idx, q, GetGameTimer() - (g.t0 or GetGameTimer()))
    elseif g and g.test then
      TriggerEvent('chop:client:notify', ('~y~[TESTE] corte: qualidade ~w~%d%%'):format(q))
    end
  end)
end

RegisterNetEvent('chop:client:cutReserveResult', function(d)
  if type(d) ~= 'table' then return end
  local netId, idx = tonumber(d.netId), tonumber(d.idx)
  if not pendingCut or pendingCut.netId ~= netId or pendingCut.idx ~= idx then
    if d.granted == true and netId and idx then TriggerServerEvent('chop:server:cutRelease', netId, idx) end
    return
  end
  pendingCut = nil
  if d.granted ~= true then
    busy = false
    if d.reason then TriggerEvent('chop:client:notify', '~r~' .. tostring(d.reason)) end
    return
  end
  local def
  for _, candidate in ipairs(PART_DEFS) do
    if candidate.idx == idx then def = candidate; break end
  end
  local veh = netVeh(netId)
  local pos = (def and veh and veh ~= 0 and DoesEntityExist(veh)) and partAnchor(veh, def) or nil
  if not def or not pos then
    busy = false
    TriggerServerEvent('chop:server:cutRelease', netId, idx)
    TriggerEvent('chop:client:notify', '~r~Não foi possível localizar o bone desta peça; reserva liberada.')
    return
  end
  cutBegin(netId, veh, def, pos)
end)

RegisterNUICallback('chopCutOpen', function(_, cb)
  cb('ok')
  cutOpened = true
end)

-- callbacks do minigame do MOTOR (engine.html -> roteador -> chopEngineDone/Abort)
RegisterNUICallback('chopEngineDone', function(_, cb)
  cb('ok')
  SetNuiFocus(false, false)
  busy = false
  local ped = PlayerPedId()
  ClearPedTasks(ped)
  FreezeEntityPosition(ped, false)
  SendNUIMessage({ action = 'chopEngineClose' })
  if engineGame then
    local n = engineGame.netId
    engineGame = nil
    print('^3[VCS][motor] minigame completo -> pedindo ao servidor para soltar o motor^7')
    TriggerServerEvent('chop:server:stepAct', n, 'engine')
  end
end)

RegisterNUICallback('chopEngineAbort', function(_, cb)
  cb('ok')
  SetNuiFocus(false, false)
  busy = false
  local ped = PlayerPedId()
  ClearPedTasks(ped)
  FreezeEntityPosition(ped, false)
  SendNUIMessage({ action = 'chopEngineClose' })
  if engineGame then
    local n = engineGame.netId
    engineGame = nil
  end
end)

RegisterNUICallback('chopCutDone', function(d, cb)
  cb('ok')
  SetNuiFocus(false, false)
  local g = cutGame
  cutCleanup()
  if g and g.test then
    -- /testarcorte: só mostra o resultado (sem tocar a operação)
    local q = tonumber(d.quality) or 0
    if q > 0 then
      TriggerEvent('chop:client:notify', '~g~[TESTE] Corte concluído! Qualidade ~y~' .. q .. '%')
    else
      TriggerEvent('chop:client:notify', '~r~[TESTE] Corte danificado (tentativas esgotadas).')
    end
    return
  end
  if g then
    local ttime = GetGameTimer() - (g.t0 or GetGameTimer())
    TriggerServerEvent('chop:server:stepAct', g.netId, 'cut', g.def.idx, tonumber(d.quality) or 0, ttime)
  end
end)

RegisterNUICallback('chopCutAbort', function(_, cb)
  cb('ok')
  SetNuiFocus(false, false)
  cutCleanup(true)
end)

StepsOne = function(netId, s, ped, pc)
        local veh = netVeh(netId)
        local vehOk = veh and veh ~= 0 and DoesEntityExist(veh)
        local pr = prep[netId]
        if pr and pr.phase == 'cancel' then
          TriggerServerEvent('chop:server:stepCancel', netId)
          steps[netId] = nil
        elseif pr and pr.phase == 'active' and not busy then
          local P = (s.facPoints and next(s.facPoints)) and s.facPoints or pts()

          -- carro SEMPRE desligado durante o desmanche
          if vehOk then pcall(SetVehicleEngineOn, veh, false, true, false) end

          -- A ferramenta permanece no estado da sessão, mas sai da mão enquanto
          -- o participante carrega motor/roda/peça e volta ao guardar.
          updateHeld(not s.carrying and s.toolHeld or nil)

          -- ---- BANCADA: [E] abre a UI de escolha (chave / maçarico) ----
          if P and P.bancada and not s.carrying then
            local b = P.bancada
            local bp = vector3(b.x, b.y, b.z)
            local near = #(pc - bp) < 1.7
            discCircle('bancada', b.x, b.y, b.z, 0.55)
            drawPointer(b.x, b.y, b.z)
            if near then
              drawTxt3D(b.x, b.y, b.z + 1.0, '[E] BANCADA DE FERRAMENTAS', 0.45)
              if IsControlJustPressed(0, 38) then
                busy = true
                benchNetId = netId
                SetNuiFocus(true, true)
                SendNUIMessage({ action = 'chopBenchOpen', tool = s.toolHeld })
              end
            end
          end

          if vehOk then
            local vc = GetEntityCoords(veh)
            local wlist = wheelList(veh, s.wheelIndices)

            -- ---- RODAS (exige chave; minigame dos parafusos) ----
            local wrenchOk = s.wrenchHeld or s.toolHeld == 'wrench'
            local torchOk = s.torchHeld or s.toolHeld == 'torch'
            if wrenchOk and not s.carrying then
              -- v2.4.4 RODAS INDEPENDENTES (decisão do dono): TODA roda
              -- disponível tem o PRÓPRIO círculo e o PRÓPRIO [E] — 4 players
              -- podem trabalhar em rodas DIFERENTES na MESMA sessão; começar
              -- a minigame de UMA roda não 'buga' as outras.
              for _, w in ipairs(wlist) do
                -- FATO (toros): as sondas de estado MENTEM ("sempre presente")
                -- — A SESSÃO é a fonte da verdade: marcada = roda já desmontada.
                -- v2.4.6 (prova do dono, toros): a sonda de estado MENTE pra
                -- dianteira-direita (diz que não está presente) e o círculo/[E]
                -- nunca apareciam. A SESSÃO é a fonte da verdade — o servidor
                -- rejeita slot já marcado e a auditoria corrige o resto.
                -- v2.4.9 FIX OFF-BY-ONE (prova do dono): o servidor marca os
                -- slots como 1,2,3,4 (idx+1) — o círculo perguntava w.idx (0,1,2,3)
                -- e achava que a DIANTEIRA-DIREITA (idx 1) já tinha saído quando
                -- a DIANTEIRA-ESQUERDA (slot 1) saía. Agora pergunta o slot certo.
                if not (s.wheels or {})[w.idx + 1] then
                  local dd = #(pc - w.pos)
                  if dd < 15.0 then
                    discCircle('rodas', w.pos.x, w.pos.y, w.pos.z, 0.45, true)
                    if dd < 1.1 and not busy then
                      drawTxt3D(w.pos.x, w.pos.y, w.pos.z + 0.55, '[E] DESMONTAR A RODA', 0.45)
                      if IsControlJustPressed(0, 38) then
                        wheelGame = { netId = netId, idx = w.idx, phys = true }
                        busy = true
                        -- SNAP: teleporta a menos de 1m da roda, DE FRENTE para ela
                        do
                          local pcS = GetEntityCoords(PlayerPedId())
                          local wpos = w.pos
                    local d = vector3(pcS.x - wpos.x, pcS.y - wpos.y, 0)
                    local dl = #d
                    if dl > 0.05 then d = d / dl end
                    snapTo(vector3(wpos.x + d.x * 0.9, wpos.y + d.y * 0.9, pcS.z), wpos)
                  end
                  -- FLUXO: chega na roda → AGACHA (todos veem) → painel abre em 400ms
                  CreateThread(function()
                    local wgPed = PlayerPedId()
                    -- PÉS NO CHÃO: congela ANTES de animar (a anim não sobe o ped)
                    FreezeEntityPosition(wgPed, true)
                    -- MECÂNICO OFICIAL (crouchado mexendo na roda) — LOCAL + BROADCAST
                    RequestAnimDict('anim@amb@clubhouse@tutorial@bkr_tut_ig3@')
                    local wt0 = GetGameTimer()
                    while not HasAnimDictLoaded('anim@amb@clubhouse@tutorial@bkr_tut_ig3@') and GetGameTimer() - wt0 < 2500 do Wait(10) end
                    if HasAnimDictLoaded('anim@amb@clubhouse@tutorial@bkr_tut_ig3@') then
                      TaskPlayAnim(wgPed, 'anim@amb@clubhouse@tutorial@bkr_tut_ig3@', 'machinic_loop_mechandplayer', 2.0, -2.0, -1, 1, 0, false, false, false)
                    end
                    animNetId = netId
                    TriggerServerEvent('chop:server:pedAnim', 'anim@amb@clubhouse@tutorial@bkr_tut_ig3@', 'machinic_loop_mechandplayer', -1, 1, netId)
                    Wait(400) -- deixa o agachar aparecer ANTES do painel abrir
                    SetNuiFocus(true, true)
                    SendNUIMessage({ action = 'chopWheelGame', bolts = 5 })
                    -- v2.3.7 GUARDA: se a UI NÃO responder em 30s, LIBERA o
                    -- player (foco, congelamento, animação) — nunca mais
                    -- 'travou' (4ª roda do infernus travou sem resposta)
                    CreateThread(function()
                      local wd0 = GetGameTimer()
                      while GetGameTimer() - wd0 < 30000 and wheelGame do Wait(250) end
                      if wheelGame then
                        SetNuiFocus(false, false)
                        local wdPed = PlayerPedId()
                        ClearPedTasks(wdPed)
                        FreezeEntityPosition(wdPed, false)
                        TriggerServerEvent('chop:server:pedAnimStop', animNetId)
                        animNetId = nil
                        wheelGame = nil
                        TriggerEvent('chop:client:notify', '~r~Minigame não respondeu — aperte [E] na roda de novo.')
                      end
                    end)
                  end)
                  end
                end
              end
            end
            end

            -- ---- PEÇAS: cortar — movido para a THREAD PRÓPRIA (cortes diretos, sem minigame) ----
            -- (fica logo após a thread do DEPÓSITO no fim do arquivo)

            -- =============================================================
            -- MOTOR (v2.4.34 — decisão FINAL do dono)
            -- O motor é 100% VISUAL (sem bone) e é a ÚLTIMA função: SÓ libera
            -- com o carro TODO depenado — TODAS as RODAS + TODAS as PEÇAS +
            -- o PAINEL DE ACESSO (motor FRENTE = CAPÔ · motor TRASEIRO =
            -- PORTA-MALA) fora. Enquanto falta qualquer coisa, o círculo
            -- aparece NA POSIÇÃO do motor TRAVADO e o jogo DIZ o que falta
            -- (regra 16). Liberado = círculo azul + [E] + CHAVE na mão →
            -- minigame dos 8 parafusos (MANTIDO) → motor CAI NO CHÃO na
            -- FRENTE ou TRASEIRA do carro.
            -- =============================================================
            local engineReady = false
            local accessKey = s.engineRear and 'trunk' or 'hood'
            local apAcc = (s.estFull and s.estFull.availableParts and s.estFull.availableParts[accessKey])
            local painelOk = (not apAcc) or (s.parts and s.parts[accessKey] == true)
            local wt3, wn3 = 0, (s.wheelCount or 4)
            for _, w3 in pairs(s.wheels or {}) do if w3 then wt3 = wt3 + 1 end end
            local pt3, pn3 = 0, (s.partsTotal or 0)
            for _, p3 in pairs(s.parts or {}) do if p3 then pt3 = pt3 + 1 end end
            engineReady = (wt3 >= wn3) and (pt3 >= pn3) and painelOk
            local ep = enginePanelAnchor(veh, s.engineRear == true)
            if s.hasEngine ~= false and not s.engineOut and not s.carrying and ep and #(pc - GetEntityCoords(veh)) < 15.0 then
              -- DIAGNÓSTICO (1x/3s): prova do gate no F8 do dono
              if GetGameTimer() > (engDbgT or 0) then
                engDbgT = GetGameTimer() + 3000
                local wD, nD = 0, (s.wheelCount or 4)
                for _, wD2 in pairs(s.wheels or {}) do if wD2 then wD = wD + 1 end end
                local pD2, nD2 = 0, (s.partsTotal or 0)
                for _, pD3 in pairs(s.parts or {}) do if pD3 then pD2 = pD2 + 1 end end
                print(('^3[VCS][MOTOR] kr=%s tc=%s out=%s carry=%s painel=%s(%s) rodas=%s/%s pecas=%s/%s pronto=%s dPainel=%s dCarro=%s^7'):format(
                  tostring(wrenchOk), tostring(torchOk), tostring(s.engineOut), tostring(s.carrying),
                  tostring(accessKey), tostring(painelOk), tostring(wD), tostring(nD), tostring(pD2), tostring(nD2), tostring(engineReady),
                  string.format('%.1f', #(pc - ep)), string.format('%.1f', #(pc - GetEntityCoords(veh)))))
              end
              -- v2.4.34: TRAVADO mostra o PRIMEIRO que falta (rodas → peças → painel)
              if not painelOk then
                -- o painel de acesso (capô/porta-mala) ainda está no carro
                discCircle('motor', ep.x, ep.y, ep.z, 0.5, true)
                drawTxt3D(ep.x, ep.y, ep.z + 0.6,
                  s.engineRear and '~r~MOTOR TRAVADO: corte o ~y~PORTA-MALA~r~ com o maçarico'
                    or '~r~MOTOR TRAVADO: corte o ~y~CAPÔ~r~ com o maçarico', 0.42)
              elseif wt3 < wn3 then
                discCircle('motor', ep.x, ep.y, ep.z, 0.5, true)
                drawTxt3D(ep.x, ep.y, ep.z + 0.6,
                  ('~r~MOTOR TRAVADO: tire TODAS as RODAS ~w~(%d/%d)'):format(wt3, wn3), 0.42)
              elseif pt3 < pn3 then
                discCircle('motor', ep.x, ep.y, ep.z, 0.5, true)
                drawTxt3D(ep.x, ep.y, ep.z + 0.6,
                  ('~r~MOTOR TRAVADO: falta(m) ~y~%d peça(s)~r~ no carro'):format(pn3 - pt3), 0.42)
              elseif wrenchOk then
                -- LIBERADO: painel fora + CHAVE na mão → círculo azul + [E]
                discCircle('motor', ep.x, ep.y, ep.z, 0.5, true)
                local engLbl = ((s.engineCount or 1) > 1)
                  and ('[E] SOLTAR O MOTOR %d/%d'):format(s.engineCur or 1, s.engineCount or 1)
                  or '[E] SOLTAR O MOTOR'
                drawTxt3D(ep.x, ep.y, ep.z + 0.6, engLbl, 0.45)
                if #(pc - ep) < 2.5 and IsControlJustPressed(0, 38) then
                  -- SNAP: de frente para o motor
                  do
                    local pcS = GetEntityCoords(PlayerPedId())
                    local d = vector3(pcS.x - ep.x, pcS.y - ep.y, 0)
                    local dl = #d
                    if dl > 0.05 then d = d / dl end
                    snapTo(vector3(ep.x + d.x * 1.0, ep.y + d.y * 1.0, pcS.z), ep)
                  end
                  -- MINIGAME INSTANTÂNEO (MANTIDO): apertou [E], abriu — 8 parafusos
                  engineGame = { netId = netId }
                  do
                    local egPed = PlayerPedId()
                    FreezeEntityPosition(egPed, true)
                    RequestAnimDict('anim@amb@clubhouse@tutorial@bkr_tut_ig3@')
                    local et0 = GetGameTimer()
                    while not HasAnimDictLoaded('anim@amb@clubhouse@tutorial@bkr_tut_ig3@') and GetGameTimer() - et0 < 2500 do Wait(10) end
                    if HasAnimDictLoaded('anim@amb@clubhouse@tutorial@bkr_tut_ig3@') then
                      TaskPlayAnim(egPed, 'anim@amb@clubhouse@tutorial@bkr_tut_ig3@', 'machinic_loop_mechandplayer', 2.0, -2.0, -1, 1, 0, false, false, false)
                    end
                  end
                  SetNuiFocus(true, true)
                  SendNUIMessage({ action = 'chopEngineGame' })
                end
              else
                -- NUNCA silencioso (regra 16): liberado mas SEM A CHAVE na mão
                discCircle('motor', ep.x, ep.y, ep.z, 0.5, true)
                drawTxt3D(ep.x, ep.y, ep.z + 0.6, '~r~PEGUE A ~y~CHAVE DE RODA~r~ NA BANCADA para soltar o motor', 0.42)
              end
            end
            -- ---- MOTOR NO CHÃO: prompt de pegar NA MÃO ----
            local engineGroundObj = enginePropObj[netId]
            if s.hasEngine ~= false and s.engineOut and not s.engineStored then
              local ec = (engineGroundObj and DoesEntityExist(engineGroundObj)) and GetEntityCoords(engineGroundObj) or engineGroundPos[netId]
              if not ec then
                ec = engineDropPos(veh, s.engineCur or 1)
                engineGroundPos[netId] = ec
              end
              if ec and not s.carrying and not s.engineBy and #(pc - ec) < 4.0 then
                discCircle('motor', ec.x, ec.y, ec.z, 0.45, true)
                drawTxt3D(ec.x, ec.y, ec.z + 0.6, '[E] CARREGAR O MOTOR (na mão)', 0.45)
                if IsControlJustPressed(0, 38) and GetGameTimer() > (engHandCd or 0) then
                  engHandCd = GetGameTimer() + 1500
                  TriggerServerEvent('chop:server:stepAct', netId, 'engineHand')
                end
              end
            end

-- ---- rodas no chão (devolvidas por desconexão): carregar ----
            if (s.ground or 0) > 0 and not s.carrying and #(pc - vc) < 3.5 then
              drawTxt3D(vc.x, vc.y, vc.z + 1.4, ('[E] CARREGAR RODA (%d no chão)'):format(s.ground or 0), 0.45)
              if IsControlJustPressed(0, 38) then
                TriggerServerEvent('chop:server:stepAct', netId, 'pickup')
              end
            end
          end

          -- (depósito movido para thread PRÓPRIA no fim do arquivo — nunca trava)
        end
        end
end

CreateThread(function()
  while true do
    local waitMs = 1000
    if SCfg and next(steps) ~= nil then
      waitMs = 0
      local ped = PlayerPedId()
      local pc = GetEntityCoords(ped)
      -- BLINDAGEM: cada carro roda isolado; erro NÃO mata os prompts
      -- e é impresso no F8 (causa exata)
      for netId, s in pairs(steps) do
        local okB, errB = pcall(StepsOne, netId, s, ped, pc)
        if not okB then
          busy = false
          if GetGameTimer() - dbgLogT > 10000 then
            dbgLogT = GetGameTimer()
            print('^1[VCS] ERRO na etapa do carro ' .. netId .. ': ' .. tostring(errB) .. '^7')
          end
          stepErrLast = tostring(errB)
        if not stepErrShown then stepErrShown = true; TriggerEvent('chop:client:notify', '~r~[VCS] erro nas etapas: ' .. tostring(errB)) end
        end
        do local vehT = netVeh(netId); if vehT and vehT ~= 0 and DoesEntityExist(vehT) then drawStepsHud(vehT, netId, s) end end
      end
    end
    Wait(waitMs)
  end
end)


-- ===============================================================
-- DEPÓSITO NA ARMAZENAGEM (thread PRÓPRIA — roda/peça/motor)
--   · roda e peça  → ponto RODASSTORE
--   · motor        → ponto MOTORSTORE (fallback rodasStore)
-- ===============================================================
local function storagePointFor(carry, facPoints, cfgPoints)
  facPoints = type(facPoints) == 'table' and facPoints or {}
  cfgPoints = type(cfgPoints) == 'table' and cfgPoints or {}
  if carry == 'engine' then
    return facPoints.motorStore or facPoints.rodasStore
      or cfgPoints.motorStore or cfgPoints.rodasStore
  end
  return facPoints.rodasStore or cfgPoints.rodasStore
end

CreateThread(function()
  while true do
    local waitMs = 800
    if SCfg and next(steps) ~= nil then
      waitMs = 0
      local ped = PlayerPedId()
      local pc = GetEntityCoords(ped)
      for netId, s in pairs(steps) do
        local okD, errD = pcall(function()
          local carry = s.carrying
          if not carry then
            if storeBlip then RemoveBlip(storeBlip); storeBlip = nil end
            return
          end
          local rP = storagePointFor(carry, s.facPoints, SCfg and SCfg.points)
          if not rP then return end
          local bp = vector3(rP.x, rP.y, rP.z)
          -- BLIP de minimap enquanto carrega algo (só para quem carrega)
          if not storeBlip then
            storeBlip = AddBlipForCoord(bp.x, bp.y, bp.z)
            SetBlipSprite(storeBlip, 380)
            SetBlipColour(storeBlip, 2)
            SetBlipScale(storeBlip, 0.9)
            SetBlipAsShortRange(storeBlip, false)
            BeginTextCommandSetBlipName('STRING')
            AddTextComponentSubstringPlayerName('ARMAZENAGEM')
            EndTextCommandSetBlipName(storeBlip)
          else
            SetBlipCoords(storeBlip, bp.x, bp.y, bp.z)
          end
          if #(pc - bp) > 15.0 then return end -- círculo da armazenagem visível até 15m
          discCircle('store', bp.x, bp.y, bp.z, 0.55)
          -- SETA VERDE em cima do ponto (v2.4.40: triângulos em tela —
          -- o '▼' da fonte do GTA era um quadradinho vazio)
          drawPointer(bp.x, bp.y, bp.z, 90, 255, 120)
          if #(pc - bp) < 2.6 then
            drawTxt3D(bp.x, bp.y, bp.z + 0.8, '[E] ENTREGAR NA ARMAZENAGEM', 0.45)
            if IsControlJustPressed(0, 38) then
              if carry == 'wheel' then
                TriggerServerEvent('chop:server:stepAct', netId, 'store')
              elseif carry == 'engine' then
                TriggerServerEvent('chop:server:stepAct', netId, 'engineStore')
              else
                TriggerServerEvent('chop:server:stepAct', netId, 'partStore')
              end
            end
          end
        end)
        if not okD and GetGameTimer() - dbgGateT > 10000 then
          dbgGateT = GetGameTimer()
          print('^1[VCS] ERRO no depósito: ' .. tostring(errD) .. '^7')
        end
      end
    end
    Wait(waitMs)
  end
end)

-- ===============================================================
-- CORTES DIRETOS (thread PRÓPRIA — igual ao depósito, que funciona):
--   maçarico na mão → disco laranja na peça → [E] CORTAR
--   → animação de solda → progresso → peça SOLTA do carro e vira item na mão
--   → entrega na ARMAZENAGEM (disco verde) → soma e pagamento no final
-- ===============================================================
CreateThread(function()
  while true do
    local waitMs = 800
    if SCfg and next(steps) ~= nil then
      waitMs = 0
      local ped = PlayerPedId()
      local pc = GetEntityCoords(ped)
      for netId, s in pairs(steps) do
        local okC, errC = pcall(function()
          local pr = prep[netId]
          if not pr or pr.phase ~= 'active' then return end
          local veh = netVeh(netId)
          if not veh or veh == 0 or not DoesEntityExist(veh) then return end
          -- v2.4.13: só MAÇARICO corta peças (bateria removida do sistema)
          local torchOk = s.torchHeld or s.toolHeld == 'torch'
          if not torchOk or s.carrying or busy then return end
          if (s.partsTotal or 0) <= 0 then return end
          -- ─── ZONAS (v2.2.7): o carro no ponto é dividido por zona e o
          -- [E] responde pela peça DO LUGAR onde o player está encostado —
          -- a MAIS PRÓXIMA dentro da zona certa, nunca a primeira da lista ───
          local okDv, mnv, mxv = pcall(GetModelDimensions, GetEntityModel(veh))
          local halfLv = (okDv and mxv and tonumber(mxv.y)) or 2.1
          local lpPed = GetOffsetFromEntityGivenWorldCoords(veh, pc.x, pc.y, pc.z)
          local melhor, melhorD = nil, nil
          for _, def in ipairs(PART_DEFS) do
            if not partExists(veh, def) then
              -- porta inexistente (cupê): sem prompt
            elseif not (s.parts and s.parts[def.key]) and not (s.partLocks and s.partLocks[def.key]) then
              local ap = partAnchor(veh, def)
              if ap then
                local d = #(pc - ap)
                -- FERRAMENTA CERTA: MAÇARICO (v2.4.13: bateria removida)
                local toolOkC = torchOk
                -- v2.3.9 (decisão do dono): o CÍRCULO da peça só aparece com
                -- a FERRAMENTA CERTA na mão (maçarico)
                if toolOkC and d < 12.0 then
                  discCircle('lataria', ap.x, ap.y, ap.z, 0.45, true)
                end
                -- ZONA: capô = na FRENTE do eixo · mala = ATRÁS ·
                -- porta esq/dir = do LADO correspondente do carro
                local zonaOk
                local k2 = def.key
                if k2 == 'hood' then zonaOk = lpPed.y > halfLv * 0.20
                elseif k2 == 'trunk' then zonaOk = lpPed.y < -halfLv * 0.20
                elseif k2 == 'd0' or k2 == 'd2' then zonaOk = lpPed.x < -0.45
                else zonaOk = lpPed.x > 0.45 end
                -- CAPÔ/PORTA-MALA: o bone fica sobre a carroceria; do chão a
                -- distância é maior, então o [E] alcança de fora do carro
                local maxTouch = (def.key == 'hood' or def.key == 'trunk') and 2.4 or 1.1
                if toolOkC and zonaOk and d < maxTouch and (not melhorD or d < melhorD) then
                  melhor, melhorD = { def = def, ap = ap }, d
                end
              end
            end
          end
          if melhor then
            local def, ap = melhor.def, melhor.ap
            do
              drawTxt3D(ap.x, ap.y, ap.z + 0.6, ('[E] CORTAR %s'):format(def.label), 0.44)
              if IsControlJustPressed(0, 38) and not pendingCut then
                pendingCut = { netId = netId, idx = def.idx }
                busy = true
                TriggerServerEvent('chop:server:cutReserve', netId, def.idx)
                local request = pendingCut
                CreateThread(function()
                  Wait(10000)
                  if pendingCut == request then
                    pendingCut = nil
                    busy = false
                    TriggerServerEvent('chop:server:cutRelease', request.netId, request.idx)
                    TriggerEvent('chop:client:notify', '~r~Sem resposta do servidor; tente cortar novamente.')
                  end
                end)
              end
            end
          end
        end)
        if not okC and GetGameTimer() - dbgGateT > 10000 then
          dbgGateT = GetGameTimer()
          print('^1[VCS] ERRO no corte: ' .. tostring(errC) .. '^7')
        end
      end
    end
    Wait(waitMs)
  end
end)

-- ===============================================================
-- /testarcorte: abre o minigame de corte SEM carro (teste rápido)
-- ===============================================================
RegisterCommand('testarcorte', function()
  if cutGame then return end
  local ped = PlayerPedId()
  cutGame = { test = true, t0 = GetGameTimer() }
  TaskStartScenarioInPlace(ped, 'WORLD_HUMAN_WELDING', 0, true)
  SetNuiFocus(true, true)
  torchHide()
  cutPoseOn = true -- v2.4.42: pose de CORTE também no /testarcorte
  SendNUIMessage({ action = 'chopCutGame', len = 6.0, tol = 0.14, tentativas = 3, minQ = 40 })
  TriggerEvent('chop:client:notify', '~y~[TESTE] painel de corte aberto — ESC aborta')
  -- v2.4.18: faíscas também no teste do corte
  CreateThread(function()
    while cutGame and cutGame.test do
      torchSparksStart()
      Wait(320)
    end
    torchSparksStop()
  end)
end)

-- ===============================================================
-- /tocha: afinador da pose do maçarico na mão
--   /tocha x y z rx ry rz        → aplica tudo
--   /tocha x|y|z|rx|ry|rz <val>  → ajusta UM eixo (mantém o resto)
--   /tocha                        → mostra os valores atuais
-- (imprime a linha pronta pra colar em config.lua → tools.torch.offset)
-- ===============================================================
local tochaCfg = nil
local tochaMode = 'segurar' -- 'segurar' (pose na mão) · 'corte' (pose do corte)
-- throttle de broadcast de pose (~1,2s) para não floodar o servidor
local cfgSaveT = 0
local function cfgToolSaveTorch(tbl)
  local now = GetGameTimer()
  if now < cfgSaveT then return end
  cfgSaveT = now + 1200
  TriggerServerEvent('chop:server:cfgTool', tochaMode == 'corte' and 'torchCutOffset' or 'torchOffset',
    { x = tbl[1], y = tbl[2], z = tbl[3], rx = tbl[4], ry = tbl[5], rz = tbl[6] })
end
local function tochaApply(a)
  tochaCfg = a
  if heldTorch and DoesEntityExist(heldTorch) then DeleteEntity(heldTorch); heldTorch = nil end
  local ped = PlayerPedId()
  local pc = GetEntityCoords(ped)
  local hash = joaat('prop_tool_blowtorch')
  RequestModel(hash)
  local t0 = GetGameTimer()
  while not HasModelLoaded(hash) and GetGameTimer() - t0 < 3000 do Wait(10) end
  if not HasModelLoaded(hash) then return end
  heldTorch = CreateObject(hash, pc.x, pc.y, pc.z, false, true, false)
  AttachEntityToEntity(heldTorch, ped, GetPedBoneIndex(ped, 28422),
    a[1], a[2], a[3], a[4], a[5], a[6], true, false, false, true, 1, true)
  print(('config.lua ? torch.offset = { x = %.3f, y = %.3f, z = %.3f, rx = %.1f, ry = %.1f, rz = %.1f }')
    :format(a[1], a[2], a[3], a[4], a[5], a[6]))
end

RegisterCommand('tocha', function(_, args)
  if not tochaCfg then
    local toff = (VCS.Defaults and VCS.Defaults.tools and VCS.Defaults.tools.torch and VCS.Defaults.tools.torch.offset) or {}
    tochaCfg = { toff.x or 0.10, toff.y or 0.02, toff.z or -0.10, toff.rx or 0.0, toff.ry or 0.0, toff.rz or -30.0 }
  end
  local n = #args
  if n == 0 then
    print(('tocha atual: /tocha %.3f %.3f %.3f %.1f %.1f %.1f'):format(tochaCfg[1], tochaCfg[2], tochaCfg[3], tochaCfg[4], tochaCfg[5], tochaCfg[6]))
    return
  end
  if n == 2 then
    local axes = { x = 1, y = 2, z = 3, rx = 4, ry = 5, rz = 6 }
    local idx = axes[string.lower(args[1])]
    local v = tonumber(args[2])
    if idx and v then
      tochaCfg[idx] = v
      tochaApply(tochaCfg)
      cfgToolSaveTorch(tochaCfg)
      return
    end
  end
  if n >= 6 then
    for i = 1, 6 do tochaCfg[i] = tonumber(args[i]) or 0.0 end
    tochaApply(tochaCfg)
    cfgToolSaveTorch(tochaCfg)
    return
  end
  print('uso: /tocha x y z rx ry rz  ·  /tocha rx 45  ·  /tocha (mostra atual)')
end)

-- ===============================================================
-- /tochalive: gira o maçarico AO VIVO com a RODA DO MOUSE
--   RODA DO MOUSE → ajusta o eixo ativo (posição ±0.01 · ângulo ±2)
--   [Q] → troca o eixo (x → y → z → rx → ry → rz)
--   [F] → encerra (imprime a linha final pro config.lua)
-- ===============================================================
local tochaLive = false
local tochaAxis = 3 -- 1=x 2=y 3=z (posição) · 4=rx 5=ry 6=rz (rotação)

-- v2.4.56: TECLAS FINAIS do dono, IGUAIS em TODOS os afinadores:
-- PAGEUP/PAGEDOWN sobe/desce o VALOR · Q troca o eixo · F confirma/salva.
-- U/J/H/K e a RODA DO MOUSE saem (brigavam com outros scripts do dono).
local tunerBump, tunerAxisDir = 0, 0 -- sincronia comando -> thread do afinador
RegisterCommand('tochalive', function(_, args)
  -- v2.4.42: /tochalive (pose de SEGURAR) · /tochalive corte (pose do CORTE)
  local modo = (args[1] and string.lower(args[1]) == 'corte') and 'corte' or 'segurar'
  tochaLive = not tochaLive
  if tochaLive then
    tunerBump, tunerAxisDir = 0, 0 -- tecla apertada antes de abrir não conta
    if tochaMode ~= modo then
      tochaMode = modo
      tochaCfg = nil
    elseif not tochaMode then
      tochaMode = modo
    end
    if not tochaCfg then
      if tochaMode == 'corte' then
        local toff = currentTorchCutOffset()
        -- v2.4.46: torção -80° padrão (bico pra frente, eixo do prop)
        tochaCfg = { toff.x or -0.04, toff.y or 0.12, toff.z or 0.02, toff.rx or 0.0, toff.ry or 0.0, toff.rz or -80.0 }
      else
        local toff = (VCS.Defaults and VCS.Defaults.tools and VCS.Defaults.tools.torch and VCS.Defaults.tools.torch.offset) or {}
        tochaCfg = { toff.x or 0.10, toff.y or 0.02, toff.z or -0.10, toff.rx or 0.0, toff.ry or 0.0, toff.rz or 0.0 }
      end
    end
    tochaApply(tochaCfg)
    TriggerEvent('chop:client:notify', ('~y~Modo GIRAR (%s): ~w~roda do mouse gira · ~y~Q~w~ troca eixo · ~y~F~w~ encerra'):format(tochaMode))
  else
    print(('config.lua ? torch.%s = { x = %.3f, y = %.3f, z = %.3f, rx = %.2f, ry = %.2f, rz = %.2f }')
      :format(tochaMode == 'corte' and 'cutOffset' or 'offset', tochaCfg[1], tochaCfg[2], tochaCfg[3], tochaCfg[4], tochaCfg[5], tochaCfg[6]))
    TriggerEvent('chop:client:notify', '~g~Giro salvo no console (F8) — cole no config.lua')
  end
end)

CreateThread(function()
  local names = { [1] = 'x (lado)', [2] = 'y (frente)', [3] = 'z (altura)',
    [4] = 'rx (inclinar)', [5] = 'ry (torção)', [6] = 'rz (giro)' }
  while true do
    if tochaLive and tochaCfg then
      SetTextFont(4)
      SetTextScale(0.42, 0.42)
      SetTextColour(255, 255, 255, 220)
      SetTextCentre(true)
      BeginTextCommandDisplayText('STRING')
      AddTextComponentSubstringPlayerName(('~y~PAGEUP/PAGEDOWN~w~ valor %s (%.3f)  ·  ~y~Q~w~ troca eixo  ·  ~y~F~w~ encerra'):format(names[tochaAxis], tochaCfg[tochaAxis]))
      EndTextCommandDisplayText(0.5, 0.06)
      DisableControlAction(0, 37, true)  -- CAPITOL
      DisableControlAction(0, 99, true)  -- PUSHTODESK
      DisableControlAction(0, 14, true)  -- bloqueia troca de arma/item pela roda
      DisableControlAction(0, 15, true)
      if tunerAxisDir ~= 0 then
        tochaAxis = (tochaAxis % 6) + 1
        tunerAxisDir = 0
      end
      if tunerBump ~= 0 then
        tochaCfg[tochaAxis] = tochaCfg[tochaAxis] + tunerBump * (tochaAxis <= 3 and 0.01 or 2.0)
        tochaApply(tochaCfg)
        tunerBump = 0
      end
      if IsControlJustPressed(0, 23) then -- F (Enter)
        tochaLive = false
        print(('config.lua ? torch.%s = { x = %.3f, y = %.3f, z = %.3f, rx = %.2f, ry = %.2f, rz = %.2f }')
          :format(tochaMode == 'corte' and 'cutOffset' or 'offset', tochaCfg[1], tochaCfg[2], tochaCfg[3], tochaCfg[4], tochaCfg[5], tochaCfg[6]))
        TriggerServerEvent('chop:server:cfgTool', tochaMode == 'corte' and 'torchCutOffset' or 'torchOffset',
          { x = tochaCfg[1], y = tochaCfg[2], z = tochaCfg[3], rx = tochaCfg[4], ry = tochaCfg[5], rz = tochaCfg[6] })
        -- confirmação real vem do servidor após gravar no data.json
      end
      Wait(0)
    else
      Wait(500)
    end
  end
end)

-- ===============================================================
-- /partepos: afinador da PEÇA na mão
--   RODA DO MOUSE troca o eixo · SETAS ↑/↓ ajustam (x, y, z, rx, ry, rz, escala) · [F] salva
-- ===============================================================
local pPartLive = false
local pPartAxis = 2
local pPartVal = nil
local pPartLast = nil -- última pose conhecida: garante salvar mesmo se o preview morrer

-- COMANDOS TUNER: porta / portamala / capo / MOTOR NA MÃO
-- preview do prop REAL na mão (carry_box) · roda do mouse ajusta · Q troca eixo · [F] SALVA (data.json)
local function startPartTuner(key, label)
  pPartLive = true
  partPoseKey = key
  tunerBump, tunerAxisDir = 0, 0 -- tecla apertada antes de abrir não conta
  pPartVal = nil
  local ped = PlayerPedId()
  if partCarryObj and DoesEntityExist(partCarryObj) then DeleteEntity(partCarryObj); partCarryObj = nil end
  local vals
  if key == 'engineHand' then
    local eh = (SCfg and SCfg.engineHandPose) or {}
    -- v2.4.49: escala 1.0 SEMPRE (b3095 não renderiza prop atachado com scale<1)
    vals = { eh.x or 0.10, eh.y or 0.15, eh.z or 0.30, eh.rx or -135, eh.ry or 290, eh.rz or 0, eh.sc or 1.0 }
  else
    local poses = (SCfg and SCfg.partsPose) or (VCS.Defaults and VCS.Defaults.partsPose) or {}
    local poseKey = (key == 'd0' or key == 'd1' or key == 'd2' or key == 'd3') and 'porta' or key
    local pose = poses[key] or poses[poseKey] or {}
    vals = { pose.x or 0.42, pose.y or 0.08, pose.z or 0.12, pose.rx or 0, pose.ry or 0, pose.rz or 90, pose.sc or 0.85 }
  end
  pPartVal = vals
  pPartLast = vals
  local model = PART_PROPS[key] or 'prop_tool_box_04'
  if key == 'engineHand' then
    -- v2.4.49: já está carregando o motor DE VERDADE? o /motorpos ajusta ELE
    -- mesmo — não cria prop de preview em cima
    local realCarried = false
    for _, obj in pairs(engineHandObj) do
      if obj and DoesEntityExist(obj) then realCarried = true; break end
    end
    if not realCarried then
      partCarryObj = attachEngineCarryProp(ped, {
        x = vals[1], y = vals[2], z = vals[3], rx = vals[4], ry = vals[5], rz = vals[6], sc = vals[7],
      })
    end
  else
    partCarryObj = attachProp(model, 60309,
      vals[1], vals[2], vals[3], vals[4], vals[5], vals[6], vals[7])
  end
  if not partCarryObj or not DoesEntityExist(partCarryObj) then
    pPartLive = false
    partPoseKey = nil
    pPartVal = nil
    TriggerEvent('chop:client:notify', '~r~Não foi possível carregar o prop desta peça para ajustar.')
    return
  end
  playCarryAnim(ped)
  TriggerEvent('chop:client:notify', label)
end

local function stopPartTuner()
  pPartLive = false
  local vals = pPartVal or pPartLast
  if vals and partPoseKey then
    local payload = { key = partPoseKey, x = vals[1], y = vals[2], z = vals[3],
      rx = vals[4], ry = vals[5], rz = vals[6], sc = vals[7] }
    if partPoseKey == 'engineHand' then
      TriggerServerEvent('chop:server:cfgTool', 'engineHandPose', payload)
      -- aplica LOCAL na hora: reabrir o afinador já mostra a pose salva,
      -- sem depender do reenvio do servidor (que só chega em sessão ativa)
      SCfg = SCfg or {}
      SCfg.engineHandPose = { x = payload.x, y = payload.y, z = payload.z,
        rx = payload.rx, ry = payload.ry, rz = payload.rz, sc = payload.sc }
    elseif partPoseKey == 'd0' then
      payload.allDoors = true -- PORTA: aplica a MESMA pose em d0..d3
      TriggerServerEvent('chop:server:cfgTool', 'partsPose', payload)
      SCfg = SCfg or {}
      SCfg.partsPose = type(SCfg.partsPose) == 'table' and SCfg.partsPose or {}
      local poseOne = { x = payload.x, y = payload.y, z = payload.z,
        rx = payload.rx, ry = payload.ry, rz = payload.rz, sc = payload.sc }
      for _, dk in ipairs({ 'd0', 'd1', 'd2', 'd3' }) do SCfg.partsPose[dk] = poseOne end
    else
      TriggerServerEvent('chop:server:cfgTool', 'partsPose', payload)
      SCfg = SCfg or {}
      SCfg.partsPose = type(SCfg.partsPose) == 'table' and SCfg.partsPose or {}
      SCfg.partsPose[payload.key] = { x = payload.x, y = payload.y, z = payload.z,
        rx = payload.rx, ry = payload.ry, rz = payload.rz, sc = payload.sc }
    end
    -- confirmação real vem do servidor (chop:client:notify ao gravar no data.json)
    pPartVal = nil
    pPartLast = nil
  end
  if partCarryObj and DoesEntityExist(partCarryObj) then DeleteEntity(partCarryObj); partCarryObj = nil end
end

RegisterCommand('portapos', function()
  if pPartLive and partPoseKey == 'd0' then stopPartTuner() else startPartTuner('d0', '~y~PORTAPOS: ~w~scroll troca eixo · setas ajustam · ~y~F~w~ salva (vale d0..d3)') end
end)
RegisterCommand('doorpos', function()
  if pPartLive and partPoseKey == 'd0' then stopPartTuner() else startPartTuner('d0', '~y~DOORPOS: ~w~scroll troca eixo · setas ajustam · ~y~F~w~ salva (vale d0..d3)') end
end)
RegisterCommand('trunkpos', function()
  if pPartLive and partPoseKey == 'trunk' then stopPartTuner() else startPartTuner('trunk', '~y~TRUNKPOS: ~w~scroll troca eixo · setas ajustam · ~y~F~w~ salva') end
end)
-- v2.4.51: TECLAS DO DONO no afinador — U (eixo próximo) · J (eixo anterior) ·
-- H (diminui) · K (aumenta) · F encerra e salva. Letras precisam de comando+mapping.
RegisterCommand('vcs_tuner_up', function() tunerBump = 1 end, false)
RegisterCommand('vcs_tuner_down', function() tunerBump = -1 end, false)
RegisterCommand('vcs_tuner_axis', function() tunerAxisDir = 1 end, false)
RegisterKeyMapping('vcs_tuner_up', 'CHOPSHOP afinador: valor pra cima', 'keyboard', 'PAGEUP')
RegisterKeyMapping('vcs_tuner_down', 'CHOPSHOP afinador: valor pra baixo', 'keyboard', 'PAGEDOWN')
RegisterKeyMapping('vcs_tuner_axis', 'CHOPSHOP afinador: trocar eixo', 'keyboard', 'Q')
RegisterCommand('capopos', function()
  if pPartLive and partPoseKey == 'hood' then stopPartTuner() else startPartTuner('hood', '~y~CAPOPOS: ~w~Q troca eixo · PAGEUP/PAGEDOWN valor · setas ajustam · ~y~F~w~ salva') end
end)
RegisterCommand('motorpos', function()
  if pPartLive and partPoseKey == 'engineHand' then stopPartTuner() else startPartTuner('engineHand', '~y~MOTORPOS: ~w~Q troca eixo · PAGEUP/PAGEDOWN valor · F confirma (motor nos braços) · ~y~F~w~ salva') end
end)
RegisterCommand('rodapos', function()
  if pPartLive and partPoseKey == 'roda' then stopPartTuner() else startPartTuner('roda', '~y~RODAPOS: ~w~Q troca eixo · PAGEUP/PAGEDOWN valor · setas ajustam · ~y~F~w~ salva') end
end)

RegisterCommand('partepos', function()
  pPartLive = not pPartLive
  if pPartLive then
    pPartVal = nil
    playCarryAnim(PlayerPedId()) -- ANIM de carry (box_carry) enquanto ajusta
    TriggerEvent('chop:client:notify', '~y~Modo PEÇA: ~w~Q troca eixo · PAGEUP/PAGEDOWN valor · ~y~F~w~ salva')
  else
    if pPartVal and partPoseKey then
      print(('config.lua ? partsPose.%s = { x = %.3f, y = %.3f, z = %.3f, rx = %.2f, ry = %.2f, rz = %.2f, sc = %.2f }')
        :format(partPoseKey, pPartVal[1], pPartVal[2], pPartVal[3], pPartVal[4], pPartVal[5], pPartVal[6], pPartVal[7]))
      TriggerServerEvent('chop:server:cfgTool', 'partsPose',
        { key = partPoseKey, x = pPartVal[1], y = pPartVal[2], z = pPartVal[3],
          rx = pPartVal[4], ry = pPartVal[5], rz = pPartVal[6], sc = pPartVal[7] })
    end
  end
end)

CreateThread(function()
  local names = { [1] = 'x (lado)', [2] = 'y (frente)', [3] = 'z (altura)',
    [4] = 'rx', [5] = 'ry', [6] = 'rz', [7] = 'escala' }
  while true do
    -- v2.4.49: alvo do afinador — /motorpos no motor carregado DE VERDADE
    local alvo = partCarryObj
    if partPoseKey == 'engineHand' then
      for _, obj in pairs(engineHandObj) do
        if obj and DoesEntityExist(obj) then alvo = obj; break end
      end
    end
    if pPartLive and alvo and DoesEntityExist(alvo) and partPoseKey then
      if not pPartVal then
        if partPoseKey == 'engineHand' then
          local pose = (SCfg and SCfg.engineHandPose) or {}
          pPartVal = { pose.x or 0.10, pose.y or 0.15, pose.z or 0.30,
            pose.rx or -135.0, pose.ry or 290.0, pose.rz or 0.0, pose.sc or 1.0 }
        else
          local poses = (SCfg and SCfg.partsPose) or (VCS.Defaults and VCS.Defaults.partsPose) or {}
          local poseKey = (partPoseKey == 'd0' or partPoseKey == 'd1' or partPoseKey == 'd2' or partPoseKey == 'd3') and 'porta' or partPoseKey
          local pose = poses[partPoseKey] or poses[poseKey] or {}
          pPartVal = { pose.x or 0.42, pose.y or 0.08, pose.z or 0.12,
            pose.rx or 0.0, pose.ry or 0.0, pose.rz or 90.0, pose.sc or 0.85 }
        end
      end
      -- preview do afinador se soltou? reprende no player
      if not IsEntityAttachedToEntity(alvo, PlayerPedId()) then
        attachExisting(alvo, 60309,
          pPartVal[1], pPartVal[2], pPartVal[3], pPartVal[4], pPartVal[5], pPartVal[6],
          partPoseKey == 'engineHand' and nil or pPartVal[7])
      end
      SetTextFont(4)
      SetTextScale(0.42, 0.42)
      SetTextColour(255, 255, 255, 220)
      SetTextCentre(true)
      BeginTextCommandDisplayText('STRING')
      AddTextComponentSubstringPlayerName(('~y~Q~w~ troca eixo · ~y~PAGEUP/PAGEDOWN~w~ valor %s (%.3f) · ~y~F~w~ salva'):format(names[pPartAxis], pPartVal[pPartAxis]))
      EndTextCommandDisplayText(0.5, 0.06)
      DisableControlAction(0, 37, true)
      DisableControlAction(0, 99, true)
      DisableControlAction(0, 14, true) -- bloqueia troca de arma/item pela roda
      DisableControlAction(0, 15, true)
      DisableControlAction(2, 241, true) -- scroll troca o eixo ativo
      DisableControlAction(2, 242, true)
      DisableControlAction(0, 172, true) -- seta para cima ajusta o valor
      DisableControlAction(0, 173, true) -- seta para baixo ajusta o valor
      if tunerAxisDir ~= 0 then
        pPartAxis = (pPartAxis % 7) + 1
        tunerAxisDir = 0
      end

      local changed = false
      local step = pPartAxis <= 3 and 0.01 or (pPartAxis == 7 and 0.05 or 2.0)
      -- v2.4.51: U/J (eixo) e H/K (valor) chegam por RegisterKeyMapping (letras puras
      -- não existem como control do GTA) — os comandos setam a âncora abaixo
      if tunerBump ~= 0 then
        pPartVal[pPartAxis] = pPartVal[pPartAxis] + tunerBump * step
        tunerBump = 0
        changed = true
      end
      if IsDisabledControlJustPressed(0, 172) then
        pPartVal[pPartAxis] = pPartVal[pPartAxis] + step
        changed = true
      elseif IsDisabledControlJustPressed(0, 173) then
        pPartVal[pPartAxis] = pPartVal[pPartAxis] - step
        changed = true
      end
      if changed then
        pPartLast = { table.unpack(pPartVal) }
        if partPoseKey == 'engineHand' and alvo ~= partCarryObj then
          -- motor DE VERDADE em jogo: SÓ re-attach, nunca apagar o motor
          attachExisting(alvo, 60309,
            pPartVal[1], pPartVal[2], pPartVal[3], pPartVal[4], pPartVal[5], pPartVal[6], nil)
        elseif partPoseKey == 'engineHand' then
          DeleteEntity(partCarryObj)
          partCarryObj = attachEngineCarryProp(PlayerPedId(), {
            x = pPartVal[1], y = pPartVal[2], z = pPartVal[3],
            rx = pPartVal[4], ry = pPartVal[5], rz = pPartVal[6], sc = 1.0,
          })
        else
          local model = PART_PROPS[partPoseKey] or 'prop_tool_box_04'
          partCarryObj = attachProp(model, 60309,
            pPartVal[1], pPartVal[2], pPartVal[3],
            pPartVal[4], pPartVal[5], pPartVal[6], pPartVal[7])
        end
      end
      -- F também pode estar desabilitado por outro recurso: testa os dois caminhos
      if IsControlJustPressed(0, 23) or IsDisabledControlJustPressed(0, 23) then -- F
        stopPartTuner() -- SALVA no servidor (data.json) e encerra
      end
      Wait(0)
    elseif pPartLive and partPoseKey then
      -- preview morto (morte/limpeza de sessão): recria para o F continuar funcionando
      local vals = pPartVal or pPartLast
      if vals then
        if partPoseKey == 'engineHand' then
          partCarryObj = attachEngineCarryProp(PlayerPedId(), {
            x = vals[1], y = vals[2], z = vals[3], rx = vals[4], ry = vals[5], rz = vals[6], sc = 1.0,
          })
        else
          local model = PART_PROPS[partPoseKey] or 'prop_tool_box_04'
          partCarryObj = attachProp(model, 60309,
            vals[1], vals[2], vals[3], vals[4], vals[5], vals[6], vals[7])
        end
      end
      if not (partCarryObj and DoesEntityExist(partCarryObj)) then
        -- sem preview, o F ainda salva e encerra
        if IsControlJustPressed(0, 23) or IsDisabledControlJustPressed(0, 23) then stopPartTuner() end
        Wait(250)
      end
    else
      Wait(500)
    end
  end
end)
