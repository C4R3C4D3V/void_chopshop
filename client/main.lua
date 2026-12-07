--------------------------------------------------------------------
-- VOID CHOP SHOP v2.0.0 — cliente: ciclo de vida + marcadores de
-- pré-visualização (Fase 1). Recurso independente do VOID-Cassino.
--------------------------------------------------------------------
local previewPoint = nil   -- {coords = vector3, untilT = tempo}
local admOpen = false
local zones = {}           -- lista de FACS: {id,name,pos,radius,posAir,radiusAir,allowed}
local chopZones = zones    -- global: steps.lua usa (bancada etc. por fac)
local zoneAllowed = false  -- o player é membro de alguma fac?
_G.chopZones = chopZones
local prep = {}            -- [netId] = {phase='prep'|'active', endTime, base}
joinAsked = {}             -- [netId] = true após pedir adesão automática (GLOBAL: steps.lua também reseta)

-- ---------------------------------------------------------------
-- Comando administrativo (permissão validada no servidor)
-- ---------------------------------------------------------------
RegisterCommand('chopadmin', function()
  if admOpen then return end
  TriggerServerEvent('chop:server:adminOpen')
  SetTimeout(3000, function()
    if not admOpen then
      print('^3[VCS] O painel não abriu — sem resposta do servidor (permissão ACE?).^7')
    end
  end)
end, false)

RegisterNetEvent('chop:client:adminData', function(data)
  -- v2.4.2: valida os modelos IMPORTADOS (addon=true) — os que não existem
  -- na imagem do jogo (nome morto/typo) são removidos do catálogo pelo server
  CreateThread(function()
    local vals = (type(data) == 'table' and data.vehicles and data.vehicles.values) or {}
    local bad = {}
    for nm, v in pairs(vals) do
      if type(nm) == 'string' and type(v) == 'table' and v.addon == true then
        local h = joaat(nm)
        if not (IsModelInCdimage(h) and IsModelAVehicle(h)) then bad[#bad + 1] = nm end
      end
    end
    if #bad > 0 then TriggerServerEvent('chop:server:catalogPrune', bad) end
  end)
  if admOpen then
    -- painel já aberto: atualiza sem reabrir (mantém a seção atual)
    SendNUIMessage({ action = 'chopAdminUpdate', data = data })
    return
  end
  admOpen = true
  SetNuiFocus(true, true)
  SendNUIMessage({ action = 'chopAdmin', data = data })
end)

RegisterNetEvent('chop:client:adminResult', function(ok, msg)
  SendNUIMessage({ action = 'chopResult', ok = ok, msg = msg })
end)

-- Teste de vida da NUI: se esta mensagem aparecer como toast, a interface carregou
AddEventHandler('onClientResourceStart', function(res)
  if res ~= GetCurrentResourceName() then return end
end)

-- ---------------------------------------------------------------
-- Utilitários do editor de coordenadas (uso exclusivo do painel)
-- ---------------------------------------------------------------
-- Captura posição + direção atuais do personagem
-- VOID DESMANCHE (recurso separado): ponte de dados para o chopadmin
RegisterNUICallback('chopGetPos', function(_, cb)
  cb('ok')
  local ped = PlayerPedId()
  local c = GetEntityCoords(ped)
  SendNUIMessage({
    action = 'chopCurPos',
    pos = { x = c.x, y = c.y, z = c.z },
    h = math.floor(GetEntityHeading(ped) + 0.5) % 360,
    aim = false
  })
end)

-- Captura o local apontado pela MIRA (raycast da câmera até 60 m)
RegisterNUICallback('chopGetAim', function(_, cb)
  cb('ok')
  local ped = PlayerPedId()
  local cam = GetGameplayCamCoord()
  local rot = GetGameplayCamRot(2)
  local rx, rz = math.rad(rot.x), math.rad(rot.z)
  local dx = -math.sin(rz) * math.cos(rx)
  local dy = math.cos(rz) * math.cos(rx)
  local dz = math.sin(rx)
  local dest = vector3(cam.x + dx * 60.0, cam.y + dy * 60.0, cam.z + dz * 60.0)
  local ray = StartExpensiveSynchronousShapeTestLosProbe(
    cam.x, cam.y, cam.z, dest.x, dest.y, dest.z, -1, ped, 4)
  local _, hit, coords = GetShapeTestResult(ray)
  if not hit then
    SendNUIMessage({ action = 'chopResult', ok = false, msg = 'Mira não atingiu nenhuma superfície (até 60 m).' })
    return
  end
  local hCam = math.floor((rot.z + 360.0) % 360.0 + 0.5) % 360
  SendNUIMessage({
    action = 'chopCurPos',
    pos = { x = coords.x, y = coords.y, z = coords.z },
    h = hCam,
    aim = true
  })
end)


-- ---------------------------------------------------------------
-- Pré-visualização de marcador temporário no mundo (15 s)
RegisterNUICallback('chopPreview', function(d, cb)
  cb('ok')
  local p = d and d.pos or nil
  if not p or not p.x or not p.y or not p.z then return end
  previewPoint = { coords = vector3(p.x + 0.0, p.y + 0.0, p.z + 0.0), untilT = GetGameTimer() + 15000 }
end)

-- Teste: teleporta o administrador até o ponto (client-side, admin já autenticado)
RegisterNUICallback('chopTp', function(d, cb)
  cb('ok')
  local p = d and d.pos or nil
  if not p or not p.x or not p.y or not p.z then return end
  DoScreenFadeOut(250)
  Wait(300)
  SetEntityCoords(PlayerPedId(), p.x + 0.0, p.y + 0.0, p.z + 0.0, false, false, false, false)
  Wait(100)
  DoScreenFadeIn(250)
end)

RegisterNUICallback('chopRefresh', function(_, cb)
  cb('ok')
  TriggerServerEvent('chop:server:adminOpen')
end)

RegisterNUICallback('chopClose', function(_, cb)
  cb('ok')
  admOpen = false
  SetNuiFocus(false, false)
  SendNUIMessage({ action = 'chopAdminHide' })
end)

RegisterNUICallback('chopSave', function(d, cb)
  cb('ok')
  TriggerServerEvent('chop:server:adminSave', d.section, d.data)
end)

RegisterNUICallback('chopToggle', function(_, cb)
  cb('ok')
  TriggerServerEvent('chop:server:adminToggle')
end)

RegisterNUICallback('chopRestoreCatalog', function(_, cb)
  cb('ok')
  TriggerServerEvent('chop:server:catalogRestore')
end)

RegisterNUICallback('chopSetFacXp', function(d, cb)
  cb('ok')
  TriggerServerEvent('chop:server:adminSetFacXp', d.facId, d.xp)
end)

RegisterNUICallback('chopClearLogs', function(_, cb)
  cb('ok')
  TriggerServerEvent('chop:server:clearLogs')
end)

RegisterNUICallback('chopCatalogAdd', function(d, cb)
  cb('ok')
  TriggerServerEvent('chop:server:catalogAdd', d.name, d.value)
end)

-- BUSCA DE MODELOS no servidor inteiro (ADDONS INCLUÍDOS): lista TODOS os veículos
-- que a base conhece (GetAllVehicleModels), filtra pelo texto e informa a CATEGORIA
local vModelList, vModelListT = nil, 0
RegisterNUICallback('chopModelSearch', function(d, cb)
  local q = tostring(d and d.q or ''):lower():gsub('[^%w_%-]', '')
  if #q < 2 then cb(json.encode({})); return end
  if not vModelList or GetGameTimer() > vModelListT then
    vModelList = {}
    local okL, all = pcall(GetAllVehicleModels)
    if okL and type(all) == 'table' then
      for _, nm in ipairs(all) do
        if type(nm) == 'string' and #nm >= 2 then vModelList[#vModelList + 1] = nm:lower() end
      end
    end
    vModelListT = GetGameTimer() + 60000
  end
  local out = {}
  for _, nm in ipairs(vModelList) do
    if nm:find(q, 1, true) then
      local cls = 0
      pcall(function() cls = GetVehicleClassFromName(joaat(nm)) or 0 end)
      out[#out + 1] = { n = nm, c = cls }
      if #out >= 80 then break end
    end
  end
  table.sort(out, function(a, b) return a.n < b.n end)
  cb(json.encode(out))
end)

-- [DUPLICATA REMOVIDA] chopModelSearch estava registrado 2x

-- PROBE de modelo (painel ADICIONAR): confirma que EXISTE e qual a categoria real
RegisterNUICallback('chopFacMemAdd', function(d, cb)
  cb('ok')
  TriggerServerEvent('chop:server:facMemAdd', d.facId, d.playerId, d.memberName or d.ident, d.role)
end)

RegisterNUICallback('chopFacMemSetRole', function(d, cb)
  cb('ok')
  TriggerServerEvent('chop:server:facMemSetRole', d.facId, d.playerId, d.role)
end)

RegisterNUICallback('chopFacMemDel', function(d, cb)
  cb('ok')
  TriggerServerEvent('chop:server:facMemDel', d.facId, d.ident)
end)

RegisterNetEvent('chop:client:modelProbe', function(d)
  local name = d and d.name
  if type(name) ~= 'string' then return end
  local hash = joaat(name)
  local exists = IsModelInCdimage(hash) and IsModelAVehicle(hash)
  local cls = -1
  if exists then
    RequestModel(hash)
    local t0 = GetGameTimer()
    while not HasModelLoaded(hash) and GetGameTimer() - t0 < 5000 do Wait(10) end
    if HasModelLoaded(hash) then
      local pp = GetEntityCoords(PlayerPedId())
      local veh = CreateVehicle(hash, pp.x + 2.0, pp.y + 2.0, pp.z + 60.0, 0.0, false, false)
      if veh and veh ~= 0 then
        SetEntityVisible(veh, false, false)
        SetEntityCollision(veh, false, false)
        FreezeEntityPosition(veh, true)
        cls = GetVehicleClass(veh)
        DeleteEntity(veh)
      end
      SetModelAsNoLongerNeeded(hash)
    end
  end
  TriggerServerEvent('chop:server:catalogProbe', { name = name, value = d.value, exists = exists, class = cls })
end)

-- ---------------------------------------------------------------
-- Thread de pré-visualização (só desenha quando ativa; custo zero fora)
-- ---------------------------------------------------------------
CreateThread(function()
  while true do
    if previewPoint and GetGameTimer() < previewPoint.untilT then
      local c = previewPoint.coords
      local _, gz = GetGroundZFor_3dCoord(c.x, c.y, c.z + 0.5)
      local dz = (gz and gz > 0.0) and (gz + 0.05) or (c.z - 0.97)
      DrawMarker(1, c.x, c.y, dz, 0, 0, 0, 0, 0, 0, 1.8, 1.8, 0.9,
        168, 85, 247, 130, false, false, 2, false, nil, nil, false)
      Wait(0)
    elseif holoAlive then
      Wait(0)
    else
      Wait(500)
    end
  end
end)

-- ---------------------------------------------------------------
-- Círculo da zona de desmanche (grande, no chão, visível para todos)
-- ---------------------------------------------------------------
-- ---------------------------------------------------------------
-- Círculo da zona + interação [E] + contagem da sessão (Fase 2)
-- ---------------------------------------------------------------
-- v2.4.33 (pedido do dono): mensagens SIMPLES na posição de MINIMAPA ATIVO —
-- a feed nativa afunda quando o minimapa está escondido. Fila própria:
-- blocos pretos empilhados ACIMA de onde o minimapa ficaria (base y 0.775),
-- texto esquerda, cores ~ do jogo funcionam, 7s de vida com fade.
local notifyQ = {}
RegisterNetEvent('chop:client:notify', function(msg)
  msg = tostring(msg or '')
  local per, lines = 34, 0
  for line in msg:gmatch('[^\n]+') do
    lines = lines + math.max(1, math.ceil(#line / per))
  end
  notifyQ[#notifyQ + 1] = { msg = msg, t0 = GetGameTimer(), lines = math.max(1, lines) }
  if #notifyQ > 4 then table.remove(notifyQ, 1) end
end)
CreateThread(function()
  while true do
    if #notifyQ == 0 then Wait(400)
    else
      Wait(0)
      local now = GetGameTimer()
      for i = #notifyQ, 1, -1 do
        if now - notifyQ[i].t0 > 7000 then table.remove(notifyQ, i) end
      end
      local yBottom = 0.775 -- onde o bloco mais novo TERMINA (em cima do minimapa)
      for i = #notifyQ, 1, -1 do
        local n = notifyQ[i]
        local age = now - n.t0
        local alpha = (age > 6200) and math.max(0, math.floor(255 * (7000 - age) / 800)) or 255
        if alpha > 0 then
          local boxH = n.lines * 0.028 + 0.016
          DrawRect(0.135, yBottom - boxH / 2, 0.246, boxH, 0, 0, 0, math.floor(160 * alpha / 255))
          SetTextFont(4)
          SetTextScale(0.34, 0.34)
          SetTextColour(255, 255, 255, alpha)
          SetTextJustification(1)
          SetTextWrap(0.018, 0.252)
          BeginTextCommandDisplayText('STRING')
          AddTextComponentSubstringPlayerName(n.msg)
          EndTextCommandDisplayText(0.018, yBottom - boxH + 0.010)
          yBottom = yBottom - boxH - 0.008
        end
      end
    end
  end
end)

-- (handler de chop:client:prep consolidado em client/steps.lua — antes ficava
--  DUPLICADO aqui e lá, e os dois rodavam a cada broadcast)

local function drawTxt3D(x, y, z, text, scale)
  local on, _x, _y = World3dToScreen2d(x, y, z)
  if not on then return end
  SetTextScale(scale or 0.42, scale or 0.42)
  SetTextFont(4)
  SetTextColour(255, 212, 71, 235)
  SetTextCentre(true)
  SetTextOutline()
  BeginTextCommandDisplayText('STRING')
  AddTextComponentSubstringPlayerName(text)
  EndTextCommandDisplayText(_x, _y)
end

-- disco no chão via polígonos projetados (visível de QUALQUER distância,
-- o DrawMarker nativo some além de ~100 m)
local function drawGroundDisc(x, y, z, radius, rr, gg, bb, aa)
  local okc, cx, cy = World3dToScreen2d(x, y, z)
  if not okc then return end
  local seg = 32
  local px, py = {}, {}
  for i = 0, seg - 1 do
    local ang = (i / seg) * (math.pi * 2)
    local ok, sx, sy = World3dToScreen2d(x + math.cos(ang) * radius, y + math.sin(ang) * radius, z)
    if not ok then return end
    px[i], py[i] = sx, sy
  end
  for i = 0, seg - 1 do
    local j = (i + 1) % seg
    DrawPoly(cx, cy, px[i], py[i], px[j], py[j], rr, gg, bb, aa)
  end
end

-- FACS: cada fac manda a PRÓPRIA zona; o player só vê/usa a DELE (admin vê todas)
RegisterNetEvent('chop:client:zones', function(data)
  zones = {}
  for _, f in ipairs((data and data.facs) or {}) do
    if f.pos and f.pos.x then
      zones[#zones + 1] = {
        id = f.id, name = f.name or f.id,
        pos = vector3(f.pos.x + 0.0, f.pos.y + 0.0, f.pos.z + 0.0),
        radius = f.radius or 4.0,
        posAir = (f.posAir and f.posAir.x) and vector3(f.posAir.x + 0.0, f.posAir.y + 0.0, f.posAir.z + 0.0) or nil,
        radiusAir = f.radiusAir or 12.0,
        allowed = f.allowed == true,
      }
    end
  end
  chopZones = zones
  _G.chopZones = chopZones
  zoneAllowed = false
  for _, z in ipairs(zones) do
    if z.allowed then zoneAllowed = true break end
  end
  chopIsJob = zoneAllowed -- global: steps.lua usa pra limitar visibilidade (6m para não-job)
end)

-- compat: evento antigo de zona única (ignora, a lista de facs manda)
RegisterNetEvent('chop:client:zone', function() end)

CreateThread(function()
  TriggerServerEvent('chop:server:zoneRequest')
  -- VOID-TestServer: o job pode ser setado DEPOIS do primeiro pedido —
  -- re-pede a zona no load do jogador, a cada troca de emprego e
  -- periodicamente enquanto ainda não tem acesso (vRP não avisa mudanças)
  RegisterNetEvent('QBCore:Client:OnPlayerLoaded', function()
    TriggerServerEvent('chop:server:zoneRequest')
  end)
  RegisterNetEvent('QBCore:Client:OnJobUpdate', function()
    TriggerServerEvent('chop:server:zoneRequest')
  end)
  RegisterNetEvent('QBCore:Client:OnDutyUpdate', function()
    TriggerServerEvent('chop:server:zoneRequest')
  end)
  while true do
    Wait(15000)
    -- re-pede periodicamente: cobre job setado depois, fac nova, membro adicionado
    TriggerServerEvent('chop:server:zoneRequest')
  end
end)

CreateThread(function()
  while true do
    local ped = PlayerPedId()
    local c = GetEntityCoords(ped)
    local inVeh = IsPedInAnyVehicle(ped, false)
    local nearVeh = false
    if not inVeh then
      local ok, all = pcall(function() return GetGamePool('CVehicle') end)
      if ok and type(all) == 'table' then
        for _, v in ipairs(all) do
          if DoesEntityExist(v) and #(GetEntityCoords(v) - c) < 20.0 then nearVeh = true; break end
        end
      end
    end
    -- DOURADO = ONDE desmanchar, pela CATEGORIA do veículo:
    --   carro/moto -> zona TERRESTRE · helicóptero/avião (classes 15/16) -> zona AÉREA
    -- ROXO = só para quem está SETADO no job CHOP SHOP
    local vehZ = GetVehiclePedIsIn(ped, false)
    if vehZ ~= 0 then
      local vcls = GetVehicleClass(vehZ)
      local isAirV = (vcls == 15 or vcls == 16)
    for _, z in ipairs(zones) do
      if z then
        local zpos = isAirV and (z.posAir or z.pos) or z.pos
        local zrad = isAirV and z.radiusAir or z.radius
        local distZone = #(c - zpos)
        if distZone < 60.0 then
          local r = zrad
          -- A ZONA SÓ EXISTE para a FAC ILEGAL dona do desmanche:
          -- ninguém "setado em nada" vê círculo nenhum
          if z.allowed then
            DrawMarker(1, zpos.x, zpos.y, zpos.z - 1.00, 0, 0, 0, 0, 0, 0,
              r, r, 0.10, 255, 212, 71, 170, false, false, 2, false, nil, nil, false)
            DrawMarker(1, zpos.x, zpos.y, zpos.z - 0.99, 0, 0, 0, 0, 0, 0,
              r + 0.2, r + 0.2, 0.10, 168, 85, 247, 150, false, false, 2, false, nil, nil, false)
          end
          -- interação: só da FAC DELE, dentro da zona, no veículo
          if z.allowed and distZone < r + 5.0 then
            local veh = GetVehiclePedIsIn(ped, false)
            if veh ~= 0 and DoesEntityExist(veh) then
              local top = GetEntityCoords(veh)
              local h = GetModelDimensions(GetEntityModel(veh))
              local bz = top.z + 1.1
              local netId = NetworkGetNetworkIdFromEntity(veh)
              local p = VCS_prepMirror and VCS_prepMirror[netId]
              if p == nil then
                -- Iniciar é exclusivo do piloto no assento P1.
                if distZone < r and GetPedInVehicleSeat(veh, -1) == ped then
                  drawTxt3D(top.x, top.y, bz, '[E] INICIAR DESMANCHE', 0.46)
                  if IsControlJustPressed(0, 38) then
                    -- servidor descobre o veículo sozinho + NOME/CLASSE reais (aprende ADD-ON)
                    local vehP = GetVehiclePedIsIn(PlayerPedId(), false)
                    local vn, vc = nil, -1
                    local mods = nil
                    if vehP and vehP ~= 0 then
                      vn = GetDisplayNameFromVehicleModel(GetEntityModel(vehP))
                      vc = GetVehicleClass(vehP)
                      -- MODS: o client só INFORMA — o servidor RECALCULA e valida
                      local availableParts = {}
                      local doorCount = 0
                      -- v2.3.4 FIX: vehicleCoords declarado ANTES de todos os
                      -- usos (o bloco de motores da v2.3.0 vinha antes da
                      -- declaracao e caia no global nil -> erro no [E])
                      local vehicleCoords = GetEntityCoords(vehP)
                      for _, part in ipairs({
                        { key = 'd0', bone = 'door_dside_f' },
                        { key = 'd1', bone = 'door_pside_f' },
                        { key = 'd2', bone = 'door_dside_r' },
                        { key = 'd3', bone = 'door_pside_r' },
                        { key = 'hood', bone = 'bonnet' },
                        { key = 'trunk', bone = 'boot' },
                      }) do
                        local exists = GetEntityBoneIndexByName(vehP, part.bone) ~= -1
                        -- v2.4.4 PLACAR VERDADEIRO (prova do dono, infernus):
                        -- bone FANTASMA (nasce no CENTRO do carro — FATO add-on
                        -- já provado) NÃO é peça — o placar contava peça que o
                        -- carro não tem (3/4 eterno) e o motor nunca liberava.
                        if exists then
                          local wpP = GetWorldPositionOfEntityBone(vehP, GetEntityBoneIndexByName(vehP, part.bone))
                          if wpP then
                            local lpP = GetOffsetFromEntityGivenWorldCoords(vehP, wpP.x, wpP.y, wpP.z)
                            local kP = part.key
                            if (kP == 'd0' or kP == 'd2') and lpP.x > -0.35 then exists = false
                            elseif (kP == 'd1' or kP == 'd3') and lpP.x < 0.35 then exists = false
                            elseif kP == 'hood' and lpP.y < 0.5 then exists = false
                            elseif kP == 'trunk' and lpP.y > -0.5 then exists = false end
                          else
                            exists = false
                          end
                        end
                        -- v2.4.8: peça que o MODELO NÃO TEM (ex.: toros sem
                        -- porta-mala) NÃO entra no placar
                        if exists then
                          local naoTemP = (SCfg and SCfg.pecasNaoTem) or (VCS.Defaults and VCS.Defaults.pecasNaoTem) or nil
                          local listaP = naoTemP and vn and naoTemP[string.lower(vn)] or nil
                          if listaP then
                            for _, nk in ipairs(listaP) do if nk == part.key then exists = false end end
                          end
                        end
                        availableParts[part.key] = exists
                        if exists and part.key:sub(1, 1) == 'd' then doorCount = doorCount + 1 end
                      end
                      do
                        local lpe = {}
                        for k5, v5 in pairs(availableParts) do if v5 then lpe[#lpe + 1] = k5 end end
                        table.sort(lpe)
                        print(('^3[VCS][PECAS] %s · contadas: %s (%d)^7'):format(tostring(vn or '?'), table.concat(lpe, ' '), #lpe))
                      end
                      -- v2.3.0 CLASSES (modelo do dono): inventário de MOTORES —
                      -- terrestre 1 · náutico 2-4 · aéreo 2-6 · demais any.
                      -- Bones candidatos dedupados por POSIÇÃO (fantasma no
                      -- centro não conta, igual às rodas).
                      local ENGINE_BONES = {
                        'engine', 'engine_l', 'engine_r', 'engine_f', 'engine_b',
                        'engine_1', 'engine_2', 'engine_3', 'engine_4',
                        'engine_l1', 'engine_r1', 'engine_l2', 'engine_r2',
                        'eng_sf', 'eng_sr', 'eng_pf', 'eng_pr',
                        'eng_l', 'eng_r', 'eng_f', 'eng_b',
                      }
                      local engineBones, engineSeen = {}, {}
                      for _, ebn in ipairs(ENGINE_BONES) do
                        local ebi = GetEntityBoneIndexByName(vehP, ebn)
                        if ebi ~= -1 then
                          local epos = GetWorldPositionOfEntityBone(vehP, ebi)
                          if epos then
                            local edx, edy = epos.x - vehicleCoords.x, epos.y - vehicleCoords.y
                            if math.sqrt(edx * edx + edy * edy) > 0.5 then
                              local ekey = string.format('%.1f_%.1f', epos.x, epos.y)
                              if not engineSeen[ekey] then
                                engineSeen[ekey] = true
                                engineBones[#engineBones + 1] = ebn
                              end
                            end
                          end
                        end
                      end
                      local engineCount = math.max(1, #engineBones)
                      -- v2.3.7 MOTOR TRASEIRO: o ACESSO depende de onde o
                      -- bone REAL do motor está — FRENTE (capô) ou TRASEIRA
                      -- (porta-mala, ex.: infernus e motores centrais)
                      local engineRear = false
                      if #engineBones > 0 then
                        local eb0 = GetEntityBoneIndexByName(vehP, engineBones[1])
                        if eb0 ~= -1 then
                          local ep0 = GetWorldPositionOfEntityBone(vehP, eb0)
                          if ep0 then
                            local fv0 = GetEntityForwardVector(vehP)
                            -- v2.4.25: SINAL PULO (não mais metade da dimensão do
                            -- modelo, que quebra em addon com bound inflado)
                            local proj0 = (ep0.x - vehicleCoords.x) * fv0.x + (ep0.y - vehicleCoords.y) * fv0.y
                            engineRear = proj0 < -0.5
                          end
                        end
                      end
                      -- v2.4.26/27 (decisão do dono: TODOS os motores são 100%
                      -- VISUAIS, sem bone): a decisão vem SÓ da LISTA DE
                      -- MOTORES TRASEIROS (config_motores.lua, editável pelo dono).
                      if VCS_ENGINE_IS_REAR then engineRear = VCS_ENGINE_IS_REAR(vehP) end
                      print(('^3[VCS][MOTOR] %s -> %s (lista visual, sem bone)%s^7'):format(
                        tostring(vn or '?'),
                        engineRear and 'TRASEIRO (trunk)' or 'FRENTE (hood)',
                        engineRear and '' or ' — se este modelo tem motor ATRÁS, me diz o nome q eu adiciono na lista'))
                      local hasEngineBone = GetEntityBoneIndexByName(vehP, 'engine') ~= -1
                      local wheelBones = {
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
                      -- Mesmo espaco de indice do native (doc Cfx): 0..NumWheels-1,
                      -- ordem por POSIÇÃO real: pares (esq,dir) da frente para trás.
                      local wheelSet = {}
                      local okNW, numWheels = pcall(GetVehicleNumberOfWheels, vehP)
                      if not okNW or not numWheels or numWheels < 1 then numWheels = 4 end
                      local fvec = GetEntityForwardVector(vehP)
                      -- GetEntityRightVector nao existe nesta runtime; right = forward girado 90 graus
                      local rvec = vector3(fvec.y, -fvec.x, 0.0)
                      local cands, seenPos = {}, {}
                      for _, wb in ipairs(wheelBones) do
                        local boneIdx = GetEntityBoneIndexByName(vehP, wb[1])
                        if boneIdx ~= -1 then
                          local pos = GetWorldPositionOfEntityBone(vehP, boneIdx)
                          if pos then
                            local dx, dy = pos.x - vehicleCoords.x, pos.y - vehicleCoords.y
                            local distance = math.sqrt(dx * dx + dy * dy)
                            if distance > 0.5 then
                              local posKey = string.format('%.1f_%.1f_%.1f', pos.x, pos.y, pos.z)
                              if not seenPos[posKey] then
                                seenPos[posKey] = true
                                cands[#cands + 1] = {
                                  fwd = dx * fvec.x + dy * fvec.y,
                                  side = dx * rvec.x + dy * rvec.y,
                                }
                              end
                            end
                          end
                        end
                      end
                      if numWheels == 2 then
                        for _, c in ipairs(cands) do
                          wheelSet[(c.fwd > 0) and 0 or 1] = true
                        end
                      else
                        local lefts, rights, centers = {}, {}, {}
                        for _, c in ipairs(cands) do
                          if c.side < -0.15 then lefts[#lefts + 1] = c
                          elseif c.side > 0.15 then rights[#rights + 1] = c
                          else centers[#centers + 1] = c end
                        end
                        local function byFwdDesc(a, b) return a.fwd > b.fwd end
                        table.sort(lefts, byFwdDesc)
                        table.sort(rights, byFwdDesc)
                        for i, c in ipairs(lefts) do
                          local idx = i * 2 - 2
                          if idx <= numWheels - 2 then wheelSet[idx] = true end
                        end
                        for i, c in ipairs(rights) do
                          local idx = i * 2 - 1
                          if idx <= numWheels - 1 then wheelSet[idx] = true end
                        end
                        for _, c in ipairs(centers) do
                          wheelSet[numWheels - 1] = true
                        end
                      end
                      local availableWheels = {}
                      for wheelIdx = 0, 7 do
                        if wheelSet[wheelIdx] then availableWheels[#availableWheels + 1] = wheelIdx end
                      end
                      -- LOG POR VEÍCULO (F8 do piloto): sondagem dos bones reais
                      if _G.chopDbg then
                      print(('^3[VCS] %s: rodas=%d · portas=%d · capo=%s · mala=%s · motor=%s · classe=%d^7'):format(
                        tostring(vn or '?'), #availableWheels, doorCount,
                        availableParts.hood and 'sim' or 'nao',
                        availableParts.trunk and 'sim' or 'nao',
                        hasEngineBone and 'sim' or 'nao', vc))
                      end
                      -- v2.4.30 PROVA DAS MEDIDAS: GetModelDimensions deste
                      -- addon devolve comprimento INFLADO (~24m) — era ele que
                      -- mandava o ponto de queda do motor 20m+ longe (a queda
                      -- agora usa os bones das rodas; este print só prova).
                      do
                        local okMd, mnMd, mxMd = pcall(GetModelDimensions, GetEntityModel(vehP))
                        local fD = GetEntityForwardVector(vehP)
                        local maxP = 0.0
                        for _, wbn in ipairs({ 'wheel_lf', 'wheel_rf', 'wheel_lr', 'wheel_rr' }) do
                          local bi2 = GetEntityBoneIndexByName(vehP, wbn)
                          if bi2 ~= -1 then
                            local w2 = GetWorldPositionOfEntityBone(vehP, bi2)
                            if w2 then
                              local a2 = math.abs((w2.x - vehicleCoords.x) * fD.x + (w2.y - vehicleCoords.y) * fD.y)
                              if a2 > maxP then maxP = a2 end
                            end
                          end
                        end
                        print(('^3[VCS][MEDIDAS] %s · dims mn.y=%s mx.y=%s · halfL por rodas=%.2f^7'):format(
                          tostring(vn or '?'), okMd and tostring(mnMd and mnMd.y) or 'erro', okMd and tostring(mxMd and mxMd.y) or 'erro', maxP))
                      end
                      -- v2.4.43 (regra do dono): RECONHECIMENTO DO CARRO INTEIRO
                      -- no início da contagem — aéreo, TERRESTRE ou NÁUTICO:
                      -- todas as peças INSTALADAS da LSC (slots 0–49 + toggles)
                      -- vão pro servidor valer a estimativa no tuning REAL.
                      SetVehicleModKit(vehP, 0)
                      local fullMods = {}
                      for mt = 0, 49 do
                        if mt < 17 or mt > 22 then -- 17–22 são liga/desliga
                          local mi = GetVehicleMod(vehP, mt)
                          if mi and mi >= 0 then fullMods[tostring(mt)] = mi end
                        end
                      end
                      mods = {
                        wheelMod = GetVehicleMod(vehP, 23),   -- roda escolhida na LSC (tuning do GTA)
                        wheelType = GetVehicleWheelType(vehP), -- categoria da roda (Sport/Muscle/Highend...)
                        engineMod = GetVehicleMod(vehP, 11),  -- nível do motor (LSC)
                        brakes = GetVehicleMod(vehP, 12),       -- freios (nível LSC)
                        transmission = GetVehicleMod(vehP, 13), -- transmissão (nível LSC)
                        suspension = GetVehicleMod(vehP, 15),   -- suspensão (nível LSC)
                        armor = GetVehicleMod(vehP, 16),        -- blindagem (nível LSC)
                        turbo = (IsToggleModOn(vehP, 18) == true), -- turbo (LSC)
                        smoke = (IsToggleModOn(vehP, 20) == true), -- fumaça de pneu
                        xenon = (IsToggleModOn(vehP, 22) == true), -- farol xenon
                        windowTint = GetVehicleWindowTint(vehP),
                        fullMods = fullMods, -- TODAS as peças instaladas (slot → índice)
                        doorCount = doorCount,
                        hasEngineBone = hasEngineBone,
                        -- v2.4.13 (decisão do dono): SISTEMA DE BATERIA REMOVIDO
                        availableParts = availableParts,
                        engineCount = engineCount,
                        engineRear = engineRear,
                        engineBones = engineBones,
                        availableWheels = availableWheels,
                      }
                    end
                    TriggerServerEvent('chop:server:startPrep', (vn and vn ~= '' and vn:lower()) or nil, vc, mods, z.id)
                  end
                end
              elseif p.phase == 'prep' then
                -- Só entra durante a preparação; o timer do servidor não reinicia.
                if not joinAsked[netId] and GetPedInVehicleSeat(veh, -1) ~= ped then
                  joinAsked[netId] = true
                  TriggerServerEvent('chop:server:joinPrep', netId)
                end
              end
            end
          end
        end
      end
    end
    end
    if #zones > 0 then
      Wait(0)
    else
      Wait(1000)
    end
  end
end)

AddEventHandler('onResourceStop', function(res)
  if res ~= GetCurrentResourceName() then return end
  if admOpen then SetNuiFocus(false, false) end
end)

-- ══ v2.4.1: PAGAMENTO ANIMADO (estilo GTA HEIST) ══
-- 'DESMANCHADO!' + o valor SUBINDO no formato do take do GTA (fonte
-- Pricedown/fonte 7). As peças vão somando, e o TOTAL fecha com flash.
RegisterNetEvent('chop:client:payTicker', function(d)
  CreateThread(function()
    local items = (type(d) == 'table' and d.items) or {}
    local bonuses = (type(d) == 'table' and d.bonuses) or {}
    local total = math.max(0, math.floor(tonumber(type(d) == 'table' and d.total or 0) or 0))
    local bp = {}
    for _, b in ipairs(bonuses) do
      local pv = math.floor((tonumber(b.p) or 0) * 10) / 10
      if pv ~= 0 then bp[#bp + 1] = ('%s +%.1f%%'):format(b.l or '?', pv) end
    end
    local bonusTxt = table.concat(bp, ' · ')
    -- Segmentos: cada item soma no acumulado (o 90% base + bônus já
    -- estão no total — o contador sobe até ele).
    local segs, run = {}, 0
    for _, it in ipairs(items) do
      local v = math.floor(tonumber(it.v) or 0)
      if v > 0 then run = run + v; segs[#segs + 1] = { l = it.l or '?', v = run } end
    end
    local segDur = 850.0
    local riseDur = math.max(1200.0, segDur * math.max(1, #segs))
    local holdDur = 2600.0
    local t0 = GetGameTimer()
    local finalShown = false
    local function fmtN(n)
      local s = tostring(math.floor(n))
      s = s:reverse():gsub('(%d%d%d)', '%1.'):reverse()
      s = s:gsub('^%.', '')
      return s
    end
    while true do
      local now = GetGameTimer() - t0
      if now > riseDur + holdDur then break end
      if IsPauseMenuActive() then break end
      local shown, sub
      local final = now > riseDur
      if not final then
        local pr = math.min(1.0, now / riseDur)
        local e = 1.0 - math.pow(1.0 - pr, 3.0)
        shown = math.floor(total * 0.999 * e)
        local idx = math.min(#segs, math.max(1, math.floor(now / segDur) + 1))
        sub = segs[idx] and ('somando ' .. segs[idx].l .. ' ...') or ''
        if segs[idx] and not segs[idx].snd and now >= (idx - 1) * segDur then
          segs[idx].snd = true
          PlaySoundFrontend(-1, 'CHECKPOINT_PERFECT', 'HUD_MINI_GAME_SOUNDSET', true)
        end
      else
        shown, sub = total, ''
      end
      -- TÍTULO (era POTENTIAL TAKE — agora DESMANCHADO!)
      SetTextFont(7); SetTextProportional(1); SetTextScale(1.05, 1.05)
      SetTextColour(255, 255, 255, 230); SetTextDropShadow(0, 0, 0, 0, 255)
      SetTextEdge(2, 0, 0, 0, 200); SetTextCentre(true); SetTextEntry('STRING')
      AddTextComponentString('DESMANCHADO!')
      DrawText(0.5, 0.10)
      -- VALOR SUBINDO ($XX.XXX.XXX gigante)
      SetTextFont(7); SetTextProportional(1); SetTextScale(1.55, 1.55)
      if final then SetTextColour(114, 204, 71, 255) else SetTextColour(255, 255, 255, 255) end
      SetTextDropShadow(0, 0, 0, 0, 255); SetTextEdge(3, 0, 0, 0, 220)
      SetTextCentre(true); SetTextEntry('STRING')
      AddTextComponentString('$' .. fmtN(shown))
      DrawText(0.5, 0.155)
      -- subtítulo (a peça sendo somada) + linha de bônus no final
      SetTextFont(4); SetTextProportional(1); SetTextScale(0.42, 0.42)
      SetTextColour(255, 255, 255, 220); SetTextOutline()
      SetTextCentre(true); SetTextEntry('STRING')
      local saldoN = math.max(0, math.floor(tonumber(type(d) == 'table' and d.saldo or 0) or 0))
      local credN = math.max(0, math.floor(tonumber(type(d) == 'table' and d.credited or 0) or 0))
      AddTextComponentString(final and ('bônus: %s · saldo $%s · já creditado $%s'):format(
        bonusTxt ~= '' and bonusTxt or '—', fmtN(saldoN), fmtN(credN)) or sub)
      DrawText(0.5, 0.26)
      if final and not finalShown then
        finalShown = true
        PlaySoundFrontend(-1, 'MEDAL_BRONZE', 'HUD_MINI_GAME_SOUNDSET', true)
      end
      Wait(0)
    end
  end)
end)
