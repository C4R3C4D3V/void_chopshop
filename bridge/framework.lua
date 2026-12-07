--------------------------------------------------------------------
-- VOID CHOP SHOP v2.0.0 — detecção de framework (runtime, segura)
-- O núcleo NUNCA depende de uma framework; adaptadores são opcionais.
-- FASE 1: apenas o modo Standalone está operacional. As bases ESX,
-- QBCore, QBox e vRP são DETETADAS e reportadas, e entram nas fases
-- de integração (Fase 7) com adaptadores próprios.
--------------------------------------------------------------------

VCS.Framework = { mode = 'standalone', name = 'Standalone', detected = {} }

CreateThread(function()
  if GetResourceState('es_extended') == 'started' then
    VCS.Framework.detected[#VCS.Framework.detected + 1] = 'ESX'
    VCS.Framework.mode = 'standalone' -- integração chega na Fase 7
  end
  if GetResourceState('qb-core') == 'started' then
    VCS.Framework.detected[#VCS.Framework.detected + 1] = 'QBCore'
    VCS.Framework.mode = 'standalone'
  end
  if GetResourceState('qbx_core') == 'started' then
    VCS.Framework.detected[#VCS.Framework.detected + 1] = 'QBox'
    VCS.Framework.mode = 'standalone'
  end
  if GetResourceState('vrp') == 'started' then
    VCS.Framework.detected[#VCS.Framework.detected + 1] = 'vRP'
    VCS.Framework.mode = 'standalone'
  end
  if GetResourceState('creative') == 'started' or GetResourceState('creative_lib') == 'started' then
    VCS.Framework.detected[#VCS.Framework.detected + 1] = 'Creative'
    VCS.Framework.mode = 'standalone'
  end
  if #VCS.Framework.detected > 0 then
    print(('^3[VCS] Framework(s) detectada(s): %s - adaptadores de emprego/gang/pagamento ATIVOS.^7')
      :format(table.concat(VCS.Framework.detected, ', ')))
  end
end)

-- Adaptador de economia: Standalone usa contas internas do servidor.
-- Frameworks substituem apenas este módulo (Fase 7).
-- PAGAMENTO REAL (Fase 6): se o QBCore estiver ativo, paga na conta real;
-- caso contrário, registra em um livro-caixa interno (data/money.json).
function VCS.pay(src, amount, method, configuredDirtyItem)
  -- client-side stub; server defines the real implementation below
  return false, 'server-only'
end

if IsDuplicityVersion() then
  local moneyPath = GetResourcePath(GetCurrentResourceName()) .. '/data/money.json'

  local function ledgerLoad()
    local f = io.open(moneyPath, 'r')
    if not f then return {} end
    local body = f:read('*a'); f:close()
    local ok, d = pcall(json.decode, body)
    return (ok and type(d) == 'table') and d or {}
  end
  local function ledgerSave(ledger)
    local ok, body = pcall(json.encode, ledger)
    if not ok then return end
    local f = io.open(moneyPath, 'w+')
    if f then f:write(body); f:close() end
  end

  function VCS.pay(src, amount, method, configuredDirtyItem)
    amount = math.max(0, math.floor(tonumber(amount) or 0))
    if amount <= 0 then return false, 'valor inválido' end
    method = (method == 'bank' or method == 'dirty') and method or 'cash'
    local defaults = VCS.Defaults or {}
    local econ = defaults.economy or {}
    local dirtyItem = tostring(configuredDirtyItem or econ.dirtyMoneyItem or 'markedbills')
    dirtyItem = dirtyItem:match('^%s*([%w_%-]+)%s*$') or 'markedbills'
    if #dirtyItem > 64 then dirtyItem = 'markedbills' end

    if type(VCS.Hooks) == 'table' and type(VCS.Hooks.recompensa) == 'function' then
      local okH, handled = pcall(VCS.Hooks.recompensa, src, amount, method, dirtyItem)
      if not okH then
        print('^1[VCS] erro no Hook recompensa: ' .. tostring(handled) .. '^7')
      elseif handled then
        return true, 'hook'
      end
    end
    -- 1) QBCore
    local ok, QBCore = pcall(function() return exports['qb-core']:GetCoreObject() end)
    if ok and GetResourceState('qbx_core') ~= 'started'
      and type(QBCore) == 'table' and QBCore.Functions and QBCore.Functions.GetPlayer then
      local Player = QBCore.Functions.GetPlayer(src)
      if Player and Player.Functions and Player.Functions.AddMoney then
        if method == 'dirty' then
          local itemDef = QBCore.Shared and QBCore.Shared.Items and QBCore.Shared.Items[dirtyItem]
          if not itemDef or not Player.Functions.AddItem then return false, 'item de dinheiro sujo não configurado no QBCore' end
          local info = { worth = amount, description = ('$%s em dinheiro sujo'):format(amount) }
          local okAdd, added = pcall(Player.Functions.AddItem, dirtyItem, 1, false, info, 'VOID CHOP SHOP')
          if not okAdd then return false, 'falha ao adicionar item de dinheiro sujo: ' .. tostring(added) end
          if added == false then return false, 'inventário sem espaço para o dinheiro sujo' end
          if QBCore.Shared and QBCore.Shared.Items and QBCore.Shared.Items[dirtyItem] and QBCore.Shared.Items[dirtyItem].name then
            TriggerClientEvent('inventory:client:ItemBox', src, QBCore.Shared.Items[dirtyItem], 'add')
          end
          return true, method
        end
        local okPay, result = pcall(Player.Functions.AddMoney, method, amount, 'VOID CHOP SHOP')
        if not okPay or result == false then return false, 'falha ao creditar dinheiro na carteira QBCore' end
        return true, method
      end
    end
    -- 2) Qbox
    local okX, qbx = pcall(function() return exports['qbx_core']:GetPlayer(src) end)
    if okX and type(qbx) == 'table' and qbx.Functions and qbx.Functions.AddMoney then
      if method == 'dirty' then
        local info = { worth = amount, description = ('$%s em dinheiro sujo'):format(amount) }
        local added, handled = nil, false
        if type(qbx.Functions.AddItem) == 'function' then
          local okAdd, result = pcall(qbx.Functions.AddItem, dirtyItem, 1, nil, info, 'VOID CHOP SHOP')
          if okAdd then added, handled = result, true end
        end
        if not handled and GetResourceState('ox_inventory') == 'started' then
          local okAdd, result, reason = pcall(function() return exports.ox_inventory:AddItem(src, dirtyItem, 1, info) end)
          if okAdd then added, handled = result, true; if not result then added = false end end
          if handled and not added then return false, tostring(reason or 'inventário sem espaço ou item inválido') end
        end
        if not handled and GetResourceState('qb-inventory') == 'started' then
          local okAdd, result = pcall(function() return exports['qb-inventory']:AddItem(src, dirtyItem, 1, nil, info, 'VOID CHOP SHOP') end)
          if okAdd then added, handled = result, true end
        end
        if not handled then return false, 'item de dinheiro sujo não configurado no Qbox/inventário' end
        if added == false then return false, 'inventário sem espaço ou item inválido para dinheiro sujo' end
      else
        local okPay, result = pcall(qbx.Functions.AddMoney, method, amount, 'VOID CHOP SHOP')
        if not okPay or result == false then return false, 'falha ao creditar dinheiro na carteira Qbox' end
      end
      return true, method
    end
    -- 3) ESX
    local okE, ESX = pcall(function() return exports['es_extended']:getSharedObject() end)
    if okE and type(ESX) == 'table' and ESX.GetPlayerFromId then
      local xP = ESX.GetPlayerFromId(src)
      if xP then
        local okPay, result
        if (method == 'bank' or method == 'dirty') and xP.addAccountMoney then
          okPay, result = pcall(xP.addAccountMoney, method == 'dirty' and 'black_money' or 'bank', amount)
        elseif method == 'cash' and xP.addMoney then
          okPay, result = pcall(xP.addMoney, amount)
        else
          return false, 'conta de pagamento não disponível'
        end
        if not okPay or result == false then return false, 'falha ao creditar a conta ESX' end
        return true, method
      end
    end
    -- 4) vRP / Creative: carteira via giveMoney; sujo como item configurável
    -- (quantidade em unidades monetárias), cobrindo as APIs usuais dessas bases.
    local vrpApi = type(vRP) == 'table' and vRP or nil
    local okProxy, proxyApi = pcall(function() return Proxy and Proxy.getInterface and Proxy.getInterface('vRP') end)
    if not vrpApi and okProxy and type(proxyApi) == 'table' then vrpApi = proxyApi end
    local uid, creativeResource = nil, nil
    for _, res in ipairs({ 'vrp', 'creative', 'creative_lib' }) do
      if GetResourceState(res) == 'started' then
        local okId, id = pcall(function() return exports[res]:getUserId(src) end)
        if okId and id then uid, creativeResource = id, res; break end
      end
    end
    if not uid and vrpApi and type(vrpApi.getUserId) == 'function' then
      local okId, id = pcall(vrpApi.getUserId, src)
      if okId then uid = id end
    end
    -- Creative/vRP2: identificador é o PASSAPORTE (vRP.Passport(source))
    if not uid and vrpApi and type(vrpApi.Passport) == 'function' then
      local okId, id = pcall(vrpApi.Passport, src)
      if okId and id then uid = id end
    end
    if uid then
      if method == 'dirty' then
        local itemMethods = { 'giveInventoryItem', 'generateItem', 'GenerateItem' }
        if vrpApi then
          for _, name in ipairs(itemMethods) do
            if type(vrpApi[name]) == 'function' then
              local okGive, result = pcall(vrpApi[name], uid, dirtyItem, amount, true)
              if okGive then
                if result == false then return false, 'inventário sem espaço ou item inválido para dinheiro sujo' end
                return true, method
              end
            end
          end
        end
        for _, res in ipairs({ creativeResource, 'creative', 'creative_lib', 'vrp' }) do
          if res and GetResourceState(res) == 'started' then
            for _, name in ipairs(itemMethods) do
              local okGive, result = pcall(function() return exports[res][name](uid, dirtyItem, amount, true) end)
              if okGive then
                if result == false then return false, 'inventário sem espaço ou item inválido para dinheiro sujo' end
                return true, method
              end
            end
          end
        end
        -- v2.4.47: FALLBACK de item sujo — configurado → markedbills → dollars
        -- (o pagamento não pode falhar por nome de item; a base varia)
        for _, item in ipairs({ dirtyItem, 'markedbills', 'dollars' }) do
          if item and item ~= '' then
            if vrpApi then
              for _, name in ipairs(itemMethods) do
                if type(vrpApi[name]) == 'function' then
                  local okF, resF = pcall(vrpApi[name], uid, item, amount, true)
                  if okF then
                    if resF == false then return false, 'inventário sem espaço para o dinheiro sujo' end
                    return true, method
                  end
                end
              end
            end
            for _, res in ipairs({ creativeResource, 'creative', 'creative_lib', 'vrp' }) do
              if res and GetResourceState(res) == 'started' then
                for _, name in ipairs(itemMethods) do
                  local okF, resF = pcall(function() return exports[res][name](uid, item, amount, true) end)
                  if okF then
                    if resF == false then return false, 'inventário sem espaço para o dinheiro sujo' end
                    return true, method
                  end
                end
              end
            end
          end
        end
        return false, 'API de item sujo não disponível; configure giveInventoryItem/generateItem ou o hook recompensa'
      elseif method == 'bank' then
        if vrpApi and type(vrpApi.giveBankMoney) == 'function' then
          local okGive, result = pcall(vrpApi.giveBankMoney, uid, amount)
          if okGive and result ~= false then return true, 'vrp-bank' end
        end
        -- base Creative/vRP2: GiveBank(Passport, Amount)
        if vrpApi and type(vrpApi.GiveBank) == 'function' then
          local okGive, result = pcall(vrpApi.GiveBank, uid, amount)
          if okGive and result ~= false then return true, 'vrp-bank' end
        end
      elseif vrpApi and type(vrpApi.GiveItem) == 'function' then
        -- base Creative/vRP2: dinheiro em papel = item 'dollars' (inventario)
        local okFull, full = pcall(vrpApi.InventoryFull, uid)
        if not okFull or not full then
          local okGive = pcall(vrpApi.GiveItem, uid, 'dollars', amount, true)
          if okGive then return true, 'vrp-dollars' end
        end
        return false, 'inventário cheio para receber o pagamento'
      elseif vrpApi and type(vrpApi.giveMoney) == 'function' then
        local okGive, result = pcall(vrpApi.giveMoney, uid, amount)
        if okGive and result ~= false then return true, 'vrp' end
      end
    end
    -- Nunca reporta pagamento se uma framework foi detectada mas nenhum adaptador
    -- daquela base conseguiu creditar o jogador.
    if VCS.Framework and type(VCS.Framework.detected) == 'table' and #VCS.Framework.detected > 0 then
      return false, ('adaptador de pagamento indisponível para %s'):format(table.concat(VCS.Framework.detected, ', '))
    end
    -- Dinheiro sujo não pode cair silenciosamente em cash/bank ou no livro-caixa.
    if method == 'dirty' then return false, 'dinheiro sujo requer item/conta configurado para a base ou hook recompensa' end
    -- 5) Standalone: livro-caixa interno por identificador
    local ident = 'id' .. tostring(src)
    local okI, ident2 = pcall(GetPlayerIdentifierByType, src, 'license')
    if okI and type(ident2) == 'string' and ident2 ~= '' then ident = ident2 end
    local ledger = ledgerLoad()
    ledger[ident] = (tonumber(ledger[ident]) or 0) + amount
    ledgerSave(ledger)
    return true, 'conta interna'
  end
end

-- ---------------------------------------------------------------
-- TRABALHO CHOP SHOP — adaptável ao FRAMEWORK do servidor:
--   QBCore: job 'chopshop' (/setjob <id> chopshop 0)
--   Qbox:   job 'chopshop'
--   ESX:    job 'chopshop' (/setjob)
--   vRP:    grupo 'chopshop'
--   Sem framework (standalone puro): todos podem
-- O nome do trabalho é configurável no painel (GERAL → Job do desmanche).
-- ---------------------------------------------------------------
local function chopJobName()
  local name = VCS.Defaults and VCS.Defaults.general and VCS.Defaults.general.chopJob or 'chopshop'
  local ok, d = pcall(function()
    if VCS_PERSIST and VCS_PERSIST.load then
      local c = VCS_PERSIST.load()
      return c and c.general and c.general.chopJob or nil
    end
  end)
  if ok and type(d) == 'string' and d ~= '' then name = d end
  return name
end

VCS.job = function(src)
  -- 1) QBCore
  local okQ, QBCore = pcall(function() return exports['qb-core']:GetCoreObject() end)
  if okQ and type(QBCore) == 'table' and QBCore.Functions and QBCore.Functions.GetPlayer then
    local Player = QBCore.Functions.GetPlayer(src)
    if Player and Player.PlayerData and Player.PlayerData.job then
      return Player.PlayerData.job.name, Player.PlayerData.job.label, 'qbcore'
    end
  end
  -- 2) Qbox
  local okX, qbx = pcall(function() return exports['qbx_core']:GetPlayer(src) end)
  if okX and type(qbx) == 'table' and qbx.PlayerData and qbx.PlayerData.job then
    return qbx.PlayerData.job.name, qbx.PlayerData.job.label, 'qbox'
  end
  -- 3) ESX
  local okE, ESX = pcall(function() return exports['es_extended']:getSharedObject() end)
  if okE and type(ESX) == 'table' and ESX.GetPlayerFromId then
    local x = ESX.GetPlayerFromId(src)
    if x and x.job then return x.job.name, x.job.label, 'esx' end
  end
  -- 4) vRP (base Creative/vRP2): grupo via Passport + HasGroup (APIs reais desta base)
  local okV, grp = pcall(function()
    if not (vRP and type(vRP.Passport) == 'function') then return nil end
    local uid = vRP.Passport(src)
    if not uid then return nil end
    local name = chopJobName()
    if type(vRP.HasGroup) == 'function' then
      if vRP.HasGroup(uid, name) then return name, name, 'vrp' end
    end
    return nil
  end)
  if okV and grp ~= nil and grp ~= false then return grp, grp, 'vrp' end
  -- 5) Creative (CreativeNetwork): grupo interno, se exposto
  local okC, cj = pcall(function()
    local uid = nil
    if exports['creative'] and exports['creative'].getUserId then uid = exports['creative']:getUserId(src) end
    if uid and exports['creative'] and exports['creative'].getUserGroup then
      return exports['creative']:getUserGroup(uid, chopJobName())
    end
    return nil
  end)
  if okC and cj ~= nil and cj ~= false and cj ~= '' then return cj, cj, 'creative' end
  return nil, nil, nil -- nenhum framework legível
end

-- GANG do jogador (QBCore/QBox: motoclubs, facções) — nil se não houver
VCS.gang = function(src)
  local okQ, QBCore = pcall(function() return exports['qb-core']:GetCoreObject() end)
  if okQ and type(QBCore) == 'table' and QBCore.Functions and QBCore.Functions.GetPlayer then
    local Player = QBCore.Functions.GetPlayer(src)
    if Player and Player.PlayerData and Player.PlayerData.gang then
      return Player.PlayerData.gang.name, Player.PlayerData.gang.label or Player.PlayerData.gang.name, 'qbcore'
    end
    return nil, nil, 'qbcore'
  end
  local okX, qbx = pcall(function() return exports['qbx_core']:GetPlayer(src) end)
  if okX and type(qbx) == 'table' and qbx.PlayerData and qbx.PlayerData.gang then
    return qbx.PlayerData.gang.name, qbx.PlayerData.gang.label or qbx.PlayerData.gang.name, 'qbox'
  end
  -- vRP / Creative: facção = grupo com o nome da fac (ex: desmanche6)
  local facNames = {}
  if VCS.FacNames and type(VCS.FacNames) == 'table' then facNames = VCS.FacNames end
  -- vRP global (base Creative/vRP2): Passport + HasGroup (APIs reais desta base)
  do
    local okV, vfac = pcall(function()
      if not (vRP and type(vRP.Passport) == 'function') then return nil end
      local pid = vRP.Passport(src)
      if not pid then return nil end
      for _, facName in ipairs(facNames) do
        if type(vRP.HasGroup) == 'function' and vRP.HasGroup(pid, facName) then return facName, 'vrp' end
      end
      return nil
    end)
    if okV and vfac then return vfac, vfac, 'vrp' end
  end
  local triedRes = nil
  for _, res in ipairs({ 'vrp', 'creative' }) do
    if GetResourceState(res) == 'started' then
      triedRes = res
      for _, facName in ipairs(facNames) do
        local okG, g = pcall(function()
          if exports[res] and exports[res].getUserId and exports[res].getUserGroup then
            local uid = exports[res]:getUserId(src)
            if uid then return exports[res]:getUserGroup(uid, facName) end
          end
          -- Creative Network (v3/v4/v5): Passport + HasGroup/HasPermission
          if exports[res] and exports[res].Passport then
            local pid = exports[res]:Passport(src)
            if pid then
              if exports[res].HasGroup and exports[res]:HasGroup(pid, facName) then return facName end
              if exports[res].HasPermission and exports[res]:HasPermission(pid, facName) then return facName end
            end
          end
          return nil
        end)
        if okG and g and g ~= '' and g ~= false then return facName, facName, res end
      end
    end
  end
  -- Framework presente mas player não está em nenhum grupo de fac conhecido
  if triedRes then return nil, nil, triedRes end
  return nil, nil, nil
end

VCS.isChopper = function(src)
  -- nenhuma fac configurada = acesso aberto (evita travar TODOS os jogadores)
  if not next(Cfg.facs or {}) then return true end
  local name = chopJobName()
  local job, _, fw = VCS.job(src)
  if fw then
    return job == name or job == 'desmanche'
  end
  -- framework presente mas job ilegível: negado (evita vazamento)
  if VCS.Framework.detected and #VCS.Framework.detected > 0 then return false end
  -- standalone puro (sem framework): liberado
  return true
end
