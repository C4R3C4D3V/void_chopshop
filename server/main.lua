--------------------------------------------------------------------
-- VOID CHOP SHOP v2.0.0 — servidor (FASE 1: admin + persistência)
-- Eventos: chop:* · Permissões validadas SEMPRE no servidor.
-- O cliente nunca decide quem é admin nem envia valores confiáveis.
--------------------------------------------------------------------
local RES = GetCurrentResourceName()
local Persist = VCS_PERSIST -- definido em server/persistence.lua (carregado antes)

local Cfg = nil
local lastSave = {}
local broadcastZone -- forward-decl (definida mais abaixo)

-- ---------------------------------------------------------------
-- Permissões (validação no SERVIDOR)
-- ---------------------------------------------------------------
local function isAdmin(src)
  if src <= 0 then return true end -- console
  -- Cfg pode ainda não ter carregado (evento antes do boot): usa os padrões
  local perms = (Cfg and Cfg.permissions) or (VCS.Defaults and VCS.Defaults.permissions)
    or { ace = VCS.ACE, allowedIds = {}, adminIds = { 1, 42 } }
  -- IDs de server com acesso total (ex.: 1 e 42)
  local adminIds = perms.adminIds
  if type(adminIds) == 'table' then
    local sid = tonumber(src)
    for _, aid in ipairs(adminIds) do
      if tonumber(aid) == sid then return true end
    end
  end
  -- NÍVEL DE STAFF (nomes configuráveis — adapta ao VOID RP: SUP/MOD/ADM/DIRETOR/DEV/CEO)
  local groups = perms.staffGroups
  if groups and #groups > 0 then
    local wanted = {}
    for _, g in ipairs(groups) do wanted[tostring(g):lower()] = true end
    -- QBCore / Qbox: permissões internas mod/admin/god
    local okQ, QBCore = pcall(function() return exports['qb-core']:GetCoreObject() end)
    if okQ and type(QBCore) == 'table' and QBCore.Functions and QBCore.Functions.HasPermission then
      for _, name in ipairs({ 'mod', 'admin', 'god' }) do
        if wanted[name] then
          local ok, has = pcall(QBCore.Functions.HasPermission, src, name)
          if ok and has then return true end
        end
      end
    end
    -- ESX
    local okE, ESX = pcall(function() return exports['es_extended']:getSharedObject() end)
    if okE and type(ESX) == 'table' and ESX.GetPlayerFromId then
      local x = ESX.GetPlayerFromId(src)
      if x and x.group and wanted[tostring(x.group):lower()] then return true end
    end
    -- vRP (VOID RP)
    local okV, uid = pcall(function() return exports['vrp']:getUserId(src) end)
    if (not okV or not uid) and vRP and vRP.getUserId then pcall(function() uid = vRP.getUserId(src) end) end
    if uid then
      local okG, grp = pcall(function() return exports['vrp']:getUserGroup(uid) end)
      if (not okG or not grp) and vRP and vRP.getUserGroup then pcall(function() grp = vRP.getUserGroup(uid) end) end
      if grp and wanted[tostring(grp):lower()] then return true end
    end
  end
  -- ACE DO RESOURCE SEMPRE ACEITO (imune a save antigo do painel sobrescrever o data.json):
  -- void.chopshop.admin já tem add_ace group.admin no server.cfg
  local ace = tostring(perms.ace or VCS.ACE) .. ';' .. tostring(VCS.ACE or 'void.chopshop.admin')
  -- aceita múltiplos ACEs separados por ; , ou espaço (ex.: "adminlevel1;admlevel1")
  local aceOk = false
  for a in ace:gmatch('[^;,%s]+') do
    if a ~= '' and IsPlayerAceAllowed(src, a) then aceOk = true; break end
  end
  if aceOk then return true end
  for _, id in ipairs(perms.allowedIds or {}) do
    for _, ident in ipairs(GetPlayerIdentifiers(src)) do
      if ident == id then return true end
    end
  end
  return false
end

local function logSuspicious(src, what)
  if Cfg and Cfg.general.logs then
    print(('^3[VCS] Tentativa não autorizada: %s · %s (id %s)^7'):format(what, GetPlayerName(src) or '?', src))
  end
end

local function saveThrottled(src)
  local now = GetGameTimer()
  if lastSave[src] and now - lastSave[src] < 250 then return true end
  lastSave[src] = now
  return false
end

-- ================= LOG DE ATIVIDADES (aba LOGS do chopadmin) =================
-- Tudo que acontece fica registrado com HORA/DIA + NOME + ID + o que fez.
-- Fica em memória (anel de LOG_MAX) e é gravado no data.json com debounce.
local LOG_MAX = 1000
local logDirty, logTimer = false, nil
function VCS.logEvent(src, text)
  if not Cfg then return end
  src = tonumber(src) or 0
  local entry = {
    t = os.date('%d/%m %H:%M:%S'),
    name = (src > 0 and GetPlayerName(src)) or 'CONSOLE',
    id = src,
    ev = tostring(text or ''),
  }
  Cfg.logsArr = type(Cfg.logsArr) == 'table' and Cfg.logsArr or {}
  Cfg.logsArr[#Cfg.logsArr + 1] = entry
  if #Cfg.logsArr > LOG_MAX then
    for _ = 1, #Cfg.logsArr - LOG_MAX do table.remove(Cfg.logsArr, 1) end
  end
  if Cfg.general and Cfg.general.logs then
    print(('^3[VCS] %s · %s (%d): %s^7'):format(entry.t, entry.name, entry.id, entry.ev))
  end
  logDirty = true
  if not logTimer then
    logTimer = SetTimeout(30000, function()
      logTimer = nil
      if logDirty then logDirty = false; pcall(Persist.save, Cfg) end
    end)
  end
end

-- ---------------------------------------------------------------
-- Validação de seções recebidas da NUI
-- ---------------------------------------------------------------
local function clampNum(v, lo, hi, def)
  v = tonumber(v)
  if not v then return def end
  v = math.floor(v)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

local function validWorld(p)
  if type(p) ~= 'table' then return nil end
  local x, y, z = tonumber(p.x), tonumber(p.y), tonumber(p.z)
  if not x or not y or not z then return nil end
  if math.abs(x) > 10000 or math.abs(y) > 10000 or math.abs(z) > 5000 then return nil end
  return { x = x + 0.0, y = y + 0.0, z = z + 0.0, h = (tonumber(p.h) or 0.0) + 0.0 }
end

local function validOffset(p)
  if type(p) ~= 'table' then return nil end
  local x, y, z = tonumber(p.ox), tonumber(p.oy), tonumber(p.oz)
  if not x or not y or not z then return nil end
  if math.abs(x) > 10 or math.abs(y) > 10 or math.abs(z) > 10 then return nil end
  return { ox = x + 0.0, oy = y + 0.0, oz = z + 0.0 }
end

local KINDS = {}
for _, d in ipairs(VCS.POINTS) do KINDS[d.id] = d.kind end

-- Migração de versões anteriores (pontos renomeados/removidos)
local function migrate()
  -- novas tabelas de economia (data.json antigo ganha os defaults)
  local E = Cfg.economy
  if E then
    E.valCarro = E.valCarro or { pct = 0.12, min = 3000, max = 60000 }
    E.valClasse = E.valClasse or { compacts = 0.9, sedans = 1.1, suvs = 1.1, coupes = 1.2, muscle = 1.3,
      sportsclassics = 1.5, sports = 1.6, super = 2.6, motorcycles = 0.8, offroad = 1.0,
      industrial = 0.9, utility = 0.9, vans = 0.9, cycles = 0.2, boats = 1.8,
      helicopters = 2.8, planes = 3.2, trains = 0.8, commercial = 1.0, service = 1.0,
      emergency = 1.2, military = 1.4, openwheel = 2.0 }
    E.valRodas = E.valRodas or { original = 400, tunadaPadrao = 1000, tunada = { [0] = 900, [7] = 1500 } }
    E.valPecas = E.valPecas or { porta = 350, trunk = 300, hood = 450 }
    E.valMotor = E.valMotor or { base = 2500, modPct = 0.15, turbo = 1500 }
    E.corte = E.corte or { tentativas = 3, minQualidade = 40, limpa = 90, irregular = 60 }
    -- v2.4.35 (pedido do dono): 30 NÍVEIS balanceados — níveis 1-10 idênticos
    -- aos antigos; total até o 30 = 711.505 EXP (solo); bônus teto +35%
    E.xp = E.xp or { req = { 25, 60, 150, 240, 360, 500, 770, 900, 1300, 1700, 2100, 2600, 3250, 4050, 5000, 6300, 7900, 9850, 12300, 15400, 19250, 24000, 30000, 37500, 47000, 58500, 73000, 91000, 114000, 142500 }, growth = 1.35, bonusPorLevel = 0.01, xpPerChop = 1 }
    E.xp.xpPerChop, E.xp.bonusPorLevel = 1, 0.01
    -- Compatibilidade: estes campos antigos não participam mais do cálculo de EXP.
    E.xp.gainFactor, E.xp.xpBonusFast, E.xp.xpBonusFav, E.xp.fastSec, E.xp.xpBonusCart = nil, nil, nil, nil, nil
    -- v2.4.47 (dono: 3 formas de pagar): mão · banco · sujo — 'bank' não é
    -- mais convertido em silêncio para cash
    if E.payoutMethod ~= 'dirty' and E.payoutMethod ~= 'bank' then E.payoutMethod = 'cash' end
    E.motorShare = tonumber(E.motorShare) or 60 -- motor = % do valor do veículo
  end
  local p = Cfg.points
  if p.pneusStore and not p.rodasStore then p.rodasStore = p.pneusStore end
  p.carrinhoPick, p.pneusRecolha = nil, nil
  p.pneusRecolha, p.pneusStore, p.entrada, p.caixa, p.torchPick, p.wrenchMotor, p.cargaCarroceria, p.descarteAgua, p.desmontagem, p.motorArea = nil, nil, nil, nil, nil, nil, nil, nil, nil, nil
  for i = 1, 4 do p['tenda' .. i] = nil end
  local st = Cfg.storage
  if st.tyresCapacity and st.wheelsCapacity == nil then st.wheelsCapacity = st.tyresCapacity end
  st.tyresCapacity = nil
  -- ferramentas antigas → novas chaves
  if Cfg.tools.toolbox then
    if not Cfg.tools.bench or Cfg.tools.bench.model == '' then Cfg.tools.bench = Cfg.tools.toolbox end
    Cfg.tools.toolbox = nil
  end
  -- valor antigo da tenda/single offset
  -- migração da tenda: offsets antigos → coordenadas fixas dos 4 pontos
  if Cfg.structure and Cfg.structure.walls == nil then
    Cfg.structure.walls = deepMerge(VCS.Defaults.structure.walls, {})
  end
  if Cfg.structure and type(Cfg.structure.walls) == 'table' then
    for _, key in ipairs({ 'w1', 'w2', 'w3', 'w4' }) do
      local w = Cfg.structure.walls[key]
      if type(w) ~= 'table' or w.x == nil or w.y == nil then
        Cfg.structure.walls[key] = deepMerge(VCS.Defaults.structure.walls[key], {})
      end
    end
  end
  if Cfg.structure and (Cfg.structure.gap == nil or ({ w1 = true, w2 = true, w3 = true, w4 = true })[Cfg.structure.gap] ~= true) then
    Cfg.structure.gap = VCS.Defaults.structure.gap
  end
  if Cfg.structure.model == '' then
    Cfg.structure.model = VCS.Defaults.structure.model -- rig de luz definido pelo responsável
  end
  if Cfg.general.zoneRadius == 6.0 or Cfg.general.zoneRadius == 5.0 then Cfg.general.zoneRadius = 4.0 end -- raio antigo: diminuir
  Cfg.structure.ox, Cfg.structure.oy, Cfg.structure.oz, Cfg.structure.orot = nil, nil, nil, nil
end

-- ---------------------------------------------------------------
-- FACS: cada fac tem seus PRÓPRIOS pontos (um desmanche por fac)
-- ---------------------------------------------------------------
local function facPtsTable(facId)
  facId = (VCS.canonFacId and VCS.canonFacId(facId)) or facId
  local f = facId and Cfg.facs and Cfg.facs[facId]
  local out = {}
  if f and type(f.points) == 'table' then
    for k, v in pairs(f.points) do
      if type(v) == 'table' and v.x then out[k] = { x = v.x, y = v.y, z = v.z, h = v.h or 0 } end
    end
  end
  return out
end

-- ponto de uma fac (com fallback nos pontos legados, para compatibilidade)
VCS.facPts = function(facId, key)
  facId = (VCS.canonFacId and VCS.canonFacId(facId)) or facId
  local f = facId and Cfg.facs and Cfg.facs[facId]
  local p = f and f.points and f.points[key]
  if not (p and p.x) then p = Cfg.points and Cfg.points[key] end
  return p
end

-- a fac é do JOBJ do player? (admin vê/usufrui de todas)
-- identificadores do player (para a lista de MEMBROS por fac)
VCS.playerIdents = function(src)
  local out = {}
  src = tonumber(src)
  if not src or src <= 0 then return out end
  for _, t in ipairs({ 'license', 'license2', 'steam', 'discord' }) do
    local ok, v = pcall(GetPlayerIdentifierByType, src, t)
    if ok and type(v) == 'string' and v ~= '' then out[#out + 1] = v end
  end
  local okQ, QBCore = pcall(function() return exports['qb-core']:GetCoreObject() end)
  if okQ and type(QBCore) == 'table' and QBCore.Functions and QBCore.Functions.GetPlayer then
    local okP, Player = pcall(QBCore.Functions.GetPlayer, src)
    if okP and Player and Player.PlayerData and Player.PlayerData.citizenid then
      out[#out + 1] = 'citizenid:' .. Player.PlayerData.citizenid
    end
  end
  local okX, qbx = pcall(function() return exports['qbx_core']:GetPlayer(src) end)
  if okX and type(qbx) == 'table' and qbx.PlayerData and qbx.PlayerData.citizenid then
    out[#out + 1] = 'citizenid:' .. qbx.PlayerData.citizenid
  end
  return out
end

-- normaliza id de fac: desmanche6 -> Desmanche6 (D maiúsculo)
local function canonFacId(id)
  if type(id) ~= 'string' then return id end
  local n = id:match('^[Dd]esmanche(%d+)$')
  if n then return 'Desmanche' .. n end
  return id
end
VCS.canonFacId = canonFacId

local warnedGang = false
VCS.facMember = function(src, facId)
  facId = canonFacId(facId)
  local f = facId and Cfg.facs and Cfg.facs[facId]
  if not f then return false end

  local job, _, jfw = VCS.job(src)
  local fj = (f.job or ''):lower()
  local fg = (f.gang or ''):lower()
  local members = f.members or {}
  local hasMembers = next(members) ~= nil

  -- 1) JOB da fac bate? Acesso imediato.
  if fj ~= '' and jfw and job and job:lower() == fj then
    return true
  end

  -- 2) GANG bate? (base com gang legível)
  if fg ~= '' and VCS.gang then
    local gang, _, gfw = VCS.gang(src)
    if gfw and gang and gang:lower() == fg then
      return true
    end
  end

  -- 3) MEMBROS explícitos (chopadmin) — funciona em qualquer modo
  if hasMembers then
    local pIdents = VCS.playerIdents(src)
    local sid = tonumber(src)
    for _, m in pairs(members) do
      if type(m) == 'table' then
        if sid and tonumber(m.id) == sid then return true end
        if type(m.idents) == 'table' then
          for _, mi in ipairs(m.idents) do
            for _, pi in ipairs(pIdents) do
              if mi == pi then return true end
            end
          end
        end
      elseif type(m) == 'string' then
        for _, pi in ipairs(pIdents) do
          if m == pi then return true end
        end
      end
    end
  end

  -- 4) Nenhum gate configurado = fac aberta
  if fj == '' and fg == '' and not hasMembers then return true end

  -- 5) Sem framework legível (standalone puro), sem match: libera
  if not jfw then return true end

  return false
end

-- o player é membro de ALGUMA fac? (visibilidade 60m das placas)
VCS.isChopper = function(src)
  -- membro de alguma fac (job da fac + gang/membros)?
  for id in pairs(Cfg.facs or {}) do
    if VCS.facMember(src, id) then return true end
  end
  local job, _, jfw = VCS.job(src)
  if not jfw then return true end -- standalone puro (sem framework): liberado
  return false -- com framework: acesso SO por fac (admin e so no painel)
end


-- nomes de facs para o adaptador de GANG de vRP/Creative (grupo = nome da fac)
-- inclui o id e o gang (setagem) de cada fac, sem duplicar
VCS.FacNames = {}
local function updateFacNames()
  local list, seen = {}, {}
  for id, f in pairs(Cfg.facs or {}) do
    local g = (type(f) == 'table' and f.gang and f.gang ~= '') and tostring(f.gang) or id
    for _, n in ipairs({ g, id }) do
      local k = tostring(n):lower()
      if not seen[k] then seen[k] = true; list[#list + 1] = tostring(n) end
    end
  end
  VCS.FacNames = list
end

-- primeira criação: Desmanche 6 (JOMC) herda os pontos legados + Desmanche 1..5 livres
-- "setagem"/gang = DesmancheN (D maiúsculo) — é o nome da facção no painel da base (qg)
local function migrateFacs()
  if type(Cfg.facs) ~= 'table' then Cfg.facs = {} end
  -- migra chaves antigas desmancheN -> DesmancheN
  local renamed = false
  for k, v in pairs(Cfg.facs) do
    local nk = canonFacId(k)
    if nk ~= k then
      if Cfg.facs[nk] == nil then Cfg.facs[nk] = v else
        -- mescla: mantém o que já existe no novo, preenche faltas do antigo
        for pk, pv in pairs(v.points or {}) do
          Cfg.facs[nk].points = Cfg.facs[nk].points or {}
          if Cfg.facs[nk].points[pk] == nil then Cfg.facs[nk].points[pk] = pv end
        end
        if (Cfg.facs[nk].gang or '') == '' then Cfg.facs[nk].gang = v.gang end
      end
      Cfg.facs[k] = nil
      renamed = true
    end
  end
  if renamed then Persist.save(Cfg) end

  if next(Cfg.facs) == nil then
    local facs = {}
    facs['Desmanche6'] = { name = 'Desmanche 6 (JOMC-ChopShop)', job = 'chopshop', gang = 'Desmanche6', members = {}, points = facPtsTable(nil) }
    do
      local pts = facs['Desmanche6'].points
      for k in pairs(KINDS) do
        local p = Cfg.points and Cfg.points[k]
        if p and p.x then pts[k] = { x = p.x, y = p.y, z = p.z, h = p.h or 0 } end
      end
    end
    for i = 1, 5 do
      local id = 'Desmanche' .. i
      facs[id] = { name = 'Desmanche ' .. i, job = 'chopshop', gang = 'Desmanche' .. i, members = {}, points = {} }
    end
    Cfg.facs = facs
    Persist.save(Cfg)
    print('^2[VCS] FACS criadas: Desmanche 6 (JOMC-ChopShop) com os pontos atuais + Desmanche 1..5 livres.^7')
  end
  -- AUDITORIA: ids de PONTO (bancada, rodasStore, motorStore,
  -- posVeiculo, posVeiculoAir) NUNCA são facs — poluição antiga do painel.
  -- Remove na carga e persiste (não volta mais).
  do
    local removedPts = false
    for k in pairs(Cfg.facs) do
      if KINDS[k] then Cfg.facs[k] = nil; removedPts = true end
    end
    if removedPts then
      Persist.save(Cfg)
      print('^2[VCS] FACS inválidas removidas (eram ids de PONTO, não facs).^7')
    end
  end
  -- garante gang com D maiúsculo mesmo em facs já existentes
  local changed = false
  for k, f in pairs(Cfg.facs) do
    local want = canonFacId(k)
    if want ~= k then -- ainda sobrou chave velha
      Cfg.facs[want] = f; Cfg.facs[k] = nil; k = want; f = Cfg.facs[k]; changed = true
    end
    if type(f) == 'table' then
      local gg = canonFacId(f.gang or '')
      if gg ~= (f.gang or '') and gg:match('^Desmanche%d+$') then f.gang = gg; changed = true end
      if (f.job or '') == '' then f.job = 'chopshop'; changed = true end
    end
  end
  if changed then Persist.save(Cfg) end
  updateFacNames()
end

-- lista de zonas que o player PODE ver/usar (cada fac com seu flag allowed)
-- Também auto-cura: se o server id atual bate com um membro salvo, atualiza os idents
-- dele (cobre reconexão — o id muda, mas o ident license/citizenid é estável).
local function buildFacsFor(src)
  local list = {}
  local sid = tonumber(src)
  local pIdents = (sid and VCS.playerIdents) and VCS.playerIdents(src) or {}
  for id, f in pairs(Cfg.facs or {}) do
    -- auto-heal: refresh idents do membro que bate pelo id de sessão atual
    if sid and type(f.members) == 'table' and #pIdents > 0 then
      for _, m in pairs(f.members) do
        if type(m) == 'table' and tonumber(m.id) == sid then
          m.idents = pIdents
        end
      end
    end
    local z = f.points and f.points.posVeiculo
    if z and z.x then
      list[#list + 1] = {
        id = id, name = f.name or id, gang = f.gang or '', pos = { x = z.x, y = z.y, z = z.z },
        radius = Cfg.general.zoneRadius or 4.0,
        posAir = (f.points and f.points.posVeiculoAir and f.points.posVeiculoAir.x)
          and { x = f.points.posVeiculoAir.x, y = f.points.posVeiculoAir.y, z = f.points.posVeiculoAir.z } or nil,
        radiusAir = Cfg.general.zoneRadiusAir or 12.0,
        allowed = VCS.facMember(src, id),
      }
    end
  end
  return list
end

-- ---------------------------------------------------------------
-- Catálogo
-- ---------------------------------------------------------------
local function seedCatalog()
  if next(Cfg.vehicles.values) == nil then
    for m, v in pairs(VCS.Defaults.vehicles.seed) do
      Cfg.vehicles.values[m] = { value = v, enabled = true, cat = VCS.Defaults.vehicles.seedCat[m] or '' }
    end
  end
end

-- classe GTA (número) -> categoria do catálogo (mesmas chaves do painel)
local CLASS_CAT = {
  [0] = 'compacts', [1] = 'sedans', [2] = 'suvs', [3] = 'coupes', [4] = 'muscle',
  [5] = 'sportsclassics', [6] = 'sports', [7] = 'super', [8] = 'motorcycles',
  [9] = 'offroad', [10] = 'industrial', [11] = 'utility', [12] = 'vans',
  [13] = 'cycles', [14] = 'boats', [15] = 'helicopters', [16] = 'planes',
  [17] = 'service', [18] = 'emergency', [19] = 'military', [20] = 'commercial',
  [21] = 'trains', [22] = 'openwheel',
}

-- v2.4.2 CATÁLOGO COMPLETO: importador do arquivo gerado (config_catalogo.lua)
-- — TODOS os modelos da concessionária (vrp/config/Vehicle.lua) + os achados
-- no scan dos vehicles.meta dos recursos (addons: JOMC, WRM POL etc.).
-- · NUNCA sobrescreve o que já existe no catálogo (valores/ajustes do admin)
-- · addon=true marca para a VALIDAÇÃO client (prune de modelos inexistentes)
-- · disabled=true = modelo conhecido por CRASHAR (ex.: IRONJOMC) — desativado
local function importCatalogoFixo()
  local raw = LoadResourceFile(RES, 'config_catalogo.lua')
  if not raw then return 0 end
  local fn, err = load(raw, '@config_catalogo.lua')
  if not fn then return 0 end
  local okT, list = pcall(fn)
  if not okT or type(list) ~= 'table' then return 0 end
  local n = 0
  for _, it in ipairs(list) do
    local nm = type(it) == 'table' and tostring(it.name or '') or ''
    if nm:match('^[%w_%-]+$') then
      local key = nm:lower()
      local cur = Cfg.vehicles.values[key] or Cfg.vehicles.values[nm]
      if not cur then
        Cfg.vehicles.values[key] = {
          value = tonumber(it.value) or Cfg.vehicles.default,
          enabled = it.disabled == true and false or true,
          cat = tostring(it.cat or ''),
          auto = true, addon = true,
        }
        n = n + 1
      elseif it.disabled == true then
        -- modelo conhecido por crashar: garante DESATIVADO no catálogo
        cur.enabled = false
        cur.disabledKnown = true
      end
    end
  end
  if n > 0 then Persist.save(Cfg) end
  return n
end

-- ---------------------------------------------------------------
-- VALOR ESTIMADO (carro + rodas + peças + motor) — servidor decide
-- ---------------------------------------------------------------
local function clampn(v, mn, mx, dv)
  v = tonumber(v)
  if not v then return dv end
  if mn and v < mn then return mn end
  if mx and v > mx then return mx end
  return v
end

-- Config de XP efetiva: por FAC (se existir) ou global (economy.xp)
local function xpConfigForFac(facId)
  local econ = Cfg.economy or {}
  local base = econ.xp or {}
  local reqs = base.req or { 25, 60, 150, 240, 360, 500, 770, 900, 1300, 1700, 2100, 2600, 3250, 4050, 5000, 6300, 7900, 9850, 12300, 15400, 19250, 24000, 30000, 37500, 47000, 58500, 73000, 91000, 114000, 142500 }
  local growth = tonumber(base.growth) or 1.35
  local bonus = 0.01 -- fixo: +1% do pagamento-base por nível da fac
  if facId and Cfg.facs and Cfg.facs[facId] and type(Cfg.facs[facId].xp) == 'table' then
    local fx = Cfg.facs[facId].xp
    if type(fx.req) == 'table' and #fx.req > 0 then reqs = fx.req end
    if fx.growth ~= nil then growth = tonumber(fx.growth) or growth end
  end
  -- REQUISITOS DA FAC = tabela base x QUANTIDADE de membros setados
  -- (5 membros = 5x25 no nivel 1; 10 membros = 10x25... e assim vai).
  local memberScale = 0
  if facId and Cfg.facs and Cfg.facs[facId] and type(Cfg.facs[facId].members) == 'table' then
    for _ in pairs(Cfg.facs[facId].members) do memberScale = memberScale + 1 end
  end
  if memberScale < 1 then memberScale = 1 end
  local scaled = {}
  for i, r in ipairs(reqs) do scaled[i] = math.max(1, math.floor(tonumber(r) * memberScale + 0.5)) end
  return { req = scaled, growth = growth, bonusPorLevel = bonus, xpPerChop = 1, memberScale = memberScale }
end
VCS.xpConfigForFac = xpConfigForFac

-- nível de XP (0–30, TETO v2.4.35) a partir do total de exp (requisitos crescentes)
local function levelFromExp(expTotal, facId)
  local xp = xpConfigForFac(facId)
  local reqs = xp.req or { 25, 60, 150, 240, 360, 500, 770, 900, 1300, 1700, 2100, 2600, 3250, 4050, 5000, 6300, 7900, 9850, 12300, 15400, 19250, 24000, 30000, 37500, 47000, 58500, 73000, 91000, 114000, 142500 }
  local growth = tonumber(xp.growth) or 1.35
  local lvl, rest, req = 0, tonumber(expTotal) or 0, tonumber(reqs[1]) or 25
  -- v2.4.35: TETO = nível 30 (XP além disso não perde: rest congela)
  while lvl < 30 and rest >= req do
    rest = rest - req
    lvl = lvl + 1
    local nxt = tonumber(reqs[lvl + 1])
    if nxt then
      req = nxt
    else
      req = math.min(math.floor(req * growth + 0.5), 1e12) * (xp.memberScale or 1)
    end
  end
  return lvl, rest, req, (xp.memberScale or 1)
end

VCS.levelFromExp = levelFromExp

-- CURVA DE BONUS (pessoal E da fac — mesma tabela) — v2.4.35, teto no n30:
--   niveis 1-5   -> +1% por nivel        (nivel 5  = 5%)
--   niveis 6-10  -> +2% por nivel        (nivel 10 = 15%)
--   niveis 11-20 -> +1.5% por nivel      (nivel 20 = 30%)
--   niveis 21-30 -> +0.5% por nivel      (nivel 30 = 35% — TETO)
local function bonusPctForLevel(lvl)
  lvl = math.max(0, math.floor(tonumber(lvl) or 0))
  if lvl <= 5 then return lvl end
  if lvl <= 10 then return 5 + (lvl - 5) * 2 end
  if lvl <= 20 then return 15 + (lvl - 10) * 1.5 end
  if lvl <= 30 then return 30 + (lvl - 20) * 0.5 end
  return 35 -- teto (nível 30 é o máximo)
end
VCS.bonusPctForLevel = bonusPctForLevel

local function calcEstimate(veh, name, cat, wc, mods, hasEngine)
  local econ = Cfg.economy or {}
  local entry = Cfg.vehicles.values[name]
  local price = (entry and tonumber(entry.value)) or (tonumber(Cfg.vehicles.default) or 0)
  local clsMul = ((econ.valClasse or {})[cat] or 1.0)

  -- RODAS (mods validados: o client só INFORMA; servidor recalcula)
  -- v2.3.8 BALANCE DO DONO: pagamento = METADE do valor de LOJA da roda
  -- (LSCustoms, tunagem padrão GTA V). PADRÃO do carro = $1.000; TUNADA
  -- sobe por nível do mod (8 faixas) até MAX $10.000 (loja $20.000).
  mods = type(mods) == 'table' and mods or {}
  local wheelMod = clampn(mods.wheelMod, -1, 200, -1)
  local perWheel
  if wheelMod and wheelMod >= 0 then
    perWheel = math.floor(1000 + (wheelMod % 8) * 1250) -- 1000 ... 9750
  else
    perWheel = 1000 -- roda PADRÃO do carro
  end
  local wheelv = math.floor(perWheel * (wc or 4))

  -- Bicicletas/cycles não têm motor para remover nem valor de motor.
  -- v2.3.0 CLASSES: motor MÚLTIPLO (náutico 2-4 · aéreo 2-6) — cada motor
  -- vale o valor cheio; o total escala com a contagem REAL dos bones.
  local engineCount = clampn(type(mods) == 'table' and tonumber(mods.engineCount) or 1, 1, 6, 1)
  local enginev = 0
  if hasEngine ~= false then
    -- v2.3.8 BALANCE DO DONO: pelo NÍVEL da tunagem LSCustoms —
    -- N1 $6.000 · N2 $12.000 · N3 $18.000 · N4 $24.000 (sem tuning = N1)
    local lvl = clampn(mods.engineMod, 0, 3, 0)
    enginev = 6000 + lvl * 6000
    enginev = enginev * engineCount
  end

  -- PEÇAS disponíveis por bone: não cobra portas/capô/porta-malas inexistentes.
  -- O cliente inicial detecta os bones; se for um cliente antigo, usa o padrão legado.
  -- v2.3.8 BALANCE DO DONO: PORTAS $1.500 cada · CAPÔ $2.000 · PORTA-MALA $2.000
  -- v2.4.1: valores do DONO são AUTORITÁRIOS (painel/legacy não sobrescrevem)
  -- v2.4.4 RECALCULO GERAL (decisão do dono): TODAS as peças viram % do
  -- valor de LOJA do carro, DENTRO do mínimo (valores base do dono) e do
  -- máximo — nada exorbitante, nada ridiculo, escala com o carro:
  --   PORTA   2,0% do carro (min $1.500 · max $15.000)
  --   CAPÔ    2,5% do carro (min $2.000 · max $20.000)
  --   MALA    2,5% do carro (min $2.000 · max $20.000)
  -- v2.4.13: BATERIA REMOVIDA DO SISTEMA (decisão do dono)
  -- Rodas (metade da loja LSC: 1.000→10.000) e motor (N1–N4: 6k→24k)
  -- seguem a fórmula exata do dono.
  -- v2.4.43 (regra 15 do dono): CLAMPS MÁXIMOS REMOVIDOS — o % puro
  -- escala com o carro; pisos mínimos do dono mantidos. Sem tuning =
  -- valor BAIXO (roda padrão $1k + motor N1 $6k); tunado sobe por nível.
  local pricePc = math.max(0, math.floor(price * clsMul))
  local vp = {
    porta   = math.max(1500, math.floor(pricePc * 0.020)),
    hood    = math.max(2000, math.floor(pricePc * 0.025)),
    trunk   = math.max(2000, math.floor(pricePc * 0.025)),
  }
  -- VIDA REAL: pecasShare = % do preço do veículo por peça (porta/capô/mala);
  -- capô vale 20% mais e porta-mala 10% menos (do tamanho/valor real).
  local pecasShare = tonumber(econ.pecasShare)
  if pecasShare and pecasShare > 0 then
    local base = math.floor(price * clsMul * pecasShare / 100.0)
    vp = { porta = base, trunk = math.floor(base * 0.9), hood = math.floor(base * 1.2) }
  end
  local dc = clampn(type(mods) == 'table' and mods.doorCount or 4, 0, 4, 4)
  local availableParts = {}
  local reportedParts = type(mods.availableParts) == 'table' and mods.availableParts or nil
  local partKeys = { 'd0', 'd1', 'd2', 'd3', 'hood', 'trunk' }
  for i, key in ipairs(partKeys) do
    if reportedParts then
      availableParts[key] = reportedParts[key] == true
    elseif i <= 4 then
      availableParts[key] = dc >= i
    else
      availableParts[key] = true
    end
  end
  if (wc or 4) > 0 and (wc or 4) <= 2 then
    for _, key in ipairs(partKeys) do availableParts[key] = false end -- moto: sem peças de corte
    dc = 0
  end
  local partValues = {
    d0 = tonumber(vp.porta) or 350, d1 = tonumber(vp.porta) or 350,
    d2 = tonumber(vp.porta) or 350, d3 = tonumber(vp.porta) or 350,
    hood = tonumber(vp.hood) or 450, trunk = tonumber(vp.trunk) or 300,
  }
  -- v2.4.12 (decisão do dono): o PLACAR de peças conta EXATAMENTE as peças do
  -- modelo — portas + capô + porta-mala (infernus = 3 · toros = 5).
  local partsFull, partsSum, partsTotal = {}, 0, 0
  for _, key in ipairs(partKeys) do
    local value = availableParts[key] and (partValues[key] or 0) or 0
    partsFull[key] = value
    if availableParts[key] then partsSum = partsSum + value; partsTotal = partsTotal + 1 end
  end

  -- v2.4.43: TUNING VALE DINHEIRO (regra do dono: carro tunado é CARO,
  -- sem tuning é BAIXO; aéreo/terrestre/náutico). Cada peça INSTALADA da
  -- LSC entra: performance por NÍVEL (freio/trans/susp/blindagem),
  -- toggles (turbo/xenon/fumaça) e visuais (aerofólio, escapamento,
  -- parachoques... slot por slot). Valores via econ.tuning (editáveis).
  local eT = type(econ.tuning) == 'table' and econ.tuning or {}
  local perfVal = {
    [12] = tonumber(eT.freios) or 2000,
    [13] = tonumber(eT.transmissao) or 2500,
    [15] = tonumber(eT.suspensao) or 2000,
    [16] = tonumber(eT.blindagem) or 1500,
  }
  local tunVal, tunCount = 0, 0
  local fullMods = type(mods) == 'table' and mods.fullMods or nil
  if type(fullMods) == 'table' then
    for mt = 0, 49 do
      if mt < 17 or mt > 22 then
        -- 11 (motor) e 23/24 (rodas) já têm fórmula própria do dono — fora daqui
        if mt ~= 11 and mt ~= 23 and mt ~= 24 then
          local mi = tonumber(fullMods[tostring(mt)])
          if mi and mi >= 0 then
            tunVal = tunVal + ((perfVal[mt] or math.max(500, math.floor(pricePc * 0.005))) * (mi + 1))
            tunCount = tunCount + 1
          end
        end
      end
    end
  end
  -- Toggles (18 turbo · 20 fumaça · 22 xenon) — fora do scan acima
  if type(mods) == 'table' and mods.turbo == true then tunVal = tunVal + (tonumber(eT.turbo) or 5000) end
  if type(mods) == 'table' and mods.xenon == true then tunVal = tunVal + (tonumber(eT.xenon) or 1500) end
  if type(mods) == 'table' and mods.smoke == true then tunVal = tunVal + (tonumber(eT.smoke) or 1000) end

  -- v2.4.43 REBALANCE (REGRAS 15 do dono): a SOMA DAS PEÇAS (rodas + peças
  -- + motor + tuning) = 90% DO VALOR ESTIMADO; a carcaça é o RESTO (1/9
  -- das peças), clamp $150–$2.500.000 mantido.
  local piecesAll = wheelv + partsSum + enginev + tunVal
  local carv = clampn(math.floor(piecesAll / 9), 150, 2500000, 150)

  return {
    car = carv, wheels = wheelv, engine = enginev, tuning = tunVal, tuningCount = tunCount,
    partsFull = partsFull, partsSum = partsSum, availableParts = availableParts,
    partsTotal = partsTotal,
    total = carv + wheelv + partsSum + enginev,
    doorCount = dc,
  }
end

-- ---------------------------------------------------------------
-- Aplicação de seções (cada uma validada individualmente)
-- ---------------------------------------------------------------
local function applySave(section, d)
  if section == 'general' then
    Cfg.enabled = d.enabled and true or false
    Cfg.general.prepTimeSec = clampNum(d.prepTimeSec, 5, 120, 15)
    Cfg.general.maxParticipants = clampNum(d.maxParticipants, 1, 8, 4)
    Cfg.general.interactDist = clampNum(d.interactDist, 1, 10, 2)
    Cfg.general.stepTimeoutSec = clampNum(d.stepTimeoutSec, 30, 3600, 300)
    -- TRABALHO do desmanche (adaptável ao framework: job/grupo)
    if type(d.chopJob) == 'string' then
      local j = d.chopJob:match('^%s*(%S+)%s*$')
      if j and #j <= 32 and j:match('^[%w_%-]+$') then Cfg.general.chopJob = j end
    end
    Cfg.general.blips = d.blips and true or false
    Cfg.general.notifications = d.notifications and true or false
    Cfg.general.logs = d.logs and true or false
    -- v2.4.1: bloqueios DONO/FAC e GRINGO (botões LIGA/DESLIGA no chopadmin)
    if d.ownerBlock ~= nil then Cfg.general.ownerBlock = (d.ownerBlock == true) end
    if d.npcBlock ~= nil then Cfg.general.npcBlock = (d.npcBlock == true) end
    if d.language == 'pt-BR' then Cfg.general.language = 'pt-BR' end

  elseif section == 'permissions' then
    if type(d.ace) == 'string' and #d.ace > 0 and #d.ace < 96 then
      Cfg.permissions.ace = d.ace:match('^%S+$') and d.ace or Cfg.permissions.ace
    end
    local ids = {}
    if type(d.allowedIds) == 'string' then
      for line in d.allowedIds:gmatch('[^\r\n]+') do
        line = line:match('^%s*(.-)%s*$')
        if line ~= '' then ids[#ids + 1] = line end
      end
    end
    Cfg.permissions.allowedIds = ids
    -- grupos de staff por nível (vRP VOID RP: SUP/MOD/ADM/DIRETOR/DEV/CEO etc.)
    local gs = {}
    if type(d.staffGroups) == 'string' then
      for g in d.staffGroups:gmatch('[^,\r\n]+') do
        g = g:match('^%s*(.-)%s*$')
        if g ~= '' then gs[#gs + 1] = g end
      end
    end
    Cfg.permissions.staffGroups = gs
    -- IDs de server com acesso total ao chopadmin (ex.: 1, 42)
    local aIds = {}
    if type(d.adminIds) == 'string' then
      for v in d.adminIds:gmatch('[^,\r\n%s]+') do
        local n = tonumber(v)
        if n and n > 0 then aIds[#aIds + 1] = math.floor(n) end
      end
    elseif type(d.adminIds) == 'table' then
      for _, v in ipairs(d.adminIds) do
        local n = tonumber(v)
        if n and n > 0 then aIds[#aIds + 1] = math.floor(n) end
      end
    end
    -- se o cliente não mandou adminIds (painel antigo), preserva
    if d.adminIds ~= nil or type(Cfg.permissions.adminIds) ~= 'table' then
      if #aIds > 0 or d.adminIds ~= nil then Cfg.permissions.adminIds = aIds end
    end

  elseif section == 'facs' then
    -- ADITIVO E BLINDADO: nunca apaga o que não veio no payload.
    --  · fac ausente no payload  → preservada
    --  · ponto ausente na fac    → preservado
    --  · ponto com x:''          → remoção EXPLÍCITA
    --  · facs em d.del           → remoção EXPLÍCITA da fac
    local list = type(d.facs) == 'table' and d.facs or nil
    if not list then return false, 'Sem dados de facs.' end
    local out = {}
    for id, f in pairs(Cfg.facs or {}) do out[id] = f end
    if type(d.del) == 'table' then
      for _, id in ipairs(d.del) do
        if type(id) == 'string' then out[canonFacId(id)] = nil; out[id] = nil end
      end
    end
    local n = 0
    for rawId, f in pairs(list) do
      local id = canonFacId(rawId)
      if type(f) == 'table' and type(id) == 'string' and #id <= 32 and id:match('^[%w_%-]+$') then
        -- remove chave velha se mudou
        if rawId ~= id then out[rawId] = nil end
        local base = (type(Cfg.facs) == 'table' and Cfg.facs[id] and type(Cfg.facs[id].points) == 'table') and Cfg.facs[id].points or {}
        local pts = {}
        for k in pairs(KINDS) do
          local p0 = base[k]
          if p0 and p0.x then pts[k] = p0 end
        end
        if type(f.points) == 'table' then
          for k in pairs(KINDS) do
            local np = f.points[k]
            if type(np) == 'table' then
              if np.x == '' or np.x == 'rem' then
                pts[k] = nil
              elseif np.x then
                local v = validWorld(np)
                if v then pts[k] = v end
              end
            end
          end
        end
        local nm = tostring(f.name or id)
        if #nm > 48 then nm = nm:sub(1, 48) end
        local jb = tostring(f.job or ''):match('^%s*(%S*)%s*$') or ''
        if #jb > 32 then jb = jb:sub(1, 32) end
        local gg = tostring(f.gang or ''):match('^%s*(%S*)%s*$') or ''
        if #gg > 32 then gg = gg:sub(1, 32) end
        -- MEMBROS (aditivo): lista presente = substitui; ausente = preserva a atual
        local cur = Cfg.facs and Cfg.facs[id]
        local mb, seenId = {}, {}
        local function pushMem(mv)
          if type(mv) == 'table' then
            local pid = tonumber(mv.id)
            local nm2 = tostring(mv.name or ''):gsub('^%s+', ''):gsub('%s+$', '')
            if pid and pid > 0 and not seenId[pid] then
              seenId[pid] = true
              local idents = {}
              if type(mv.idents) == 'table' then
                for _, iv in ipairs(mv.idents) do
                  iv = tostring(iv):gsub('%s', '')
                  if #iv > 0 and #iv <= 128 then idents[#idents + 1] = iv end
                end
              end
              if #nm2 > 48 then nm2 = nm2:sub(1, 48) end
              if nm2 == '' then nm2 = 'Jogador ' .. tostring(pid) end
              mb[#mb + 1] = { name = nm2, id = math.floor(pid), idents = idents }
            end
          elseif type(mv) == 'string' then
            -- formato antigo (identifier string) - preserva como objeto mínimo
            local ms = tostring(mv):gsub('%s', '')
            if #ms > 0 and #ms <= 128 and not seenId[ms] then
              seenId[ms] = true
              mb[#mb + 1] = { name = ms, id = 0, idents = { ms } }
            end
          end
        end
        if type(f.members) == 'table' then
          for _, m in pairs(f.members) do pushMem(m) end
        elseif cur and type(cur.members) == 'table' then
          for _, m in pairs(cur.members) do pushMem(m) end
        end
        -- XP por FAC (config separado; ausente = preserva; __reset = volta ao global)
        local xpCfg = (cur and type(cur.xp) == 'table') and cur.xp or nil
        if type(f.xp) == 'table' then
          if f.xp.__reset then
            xpCfg = nil
          else
            local nxp = { xpPerChop = 1 }
            if f.xp.growth ~= nil then nxp.growth = clampNum(tonumber(f.xp.growth) or 1.35, 1.0, 3.0, 1.35) end
            if type(f.xp.req) == 'table' then
              local req = {}
              for i = 1, math.min(#f.xp.req, 30) do
                local rv = tonumber(f.xp.req[i])
                if rv and rv > 0 and rv < 100000000 then req[#req+1] = math.floor(rv) end
              end
              if #req > 0 then nxp.req = req end
            end
            if next(nxp) ~= nil then xpCfg = nxp end
            -- tabela vazia sem __reset: preserva atual (seguro)
          end
        end
        out[id] = { name = nm, job = jb, gang = gg, members = mb, points = pts, xp = xpCfg }
        n = n + 1
      end
    end
    local delN = 0
    if type(d.del) == 'table' then delN = #d.del end
    if n == 0 and delN == 0 then return false, 'Nenhuma fac válida no payload.' end
    Cfg.facs = out
    updateFacNames()
    Persist.save(Cfg)
    broadcastZone()
    return true

  elseif section == 'points' then
    if d.zoneRadius ~= nil then
      local zr = tonumber(d.zoneRadius)
      if zr and zr >= 2 and zr <= 40 then Cfg.general.zoneRadius = zr + 0.0 end
    end
    if d.zoneRadiusAir ~= nil then
      local zr = tonumber(d.zoneRadiusAir)
      if zr and zr >= 4 and zr <= 60 then Cfg.general.zoneRadiusAir = zr + 0.0 end
    end
    local pts = type(d.points) == 'table' and d.points or {}
    -- proteção: sem pontos válidos no pedido, não apaga o que já está salvo
    local anyPoint = false
    for _ in pairs(pts) do anyPoint = true break end
    if not anyPoint then pts = nil end
    if pts then
    for k, kind in pairs(KINDS) do
      local np = pts[k]
      if np == nil then
        -- BLINDADO: ponto AUSENTE no payload NÃO é apagado (o painel pode
        -- enviar só parte dos pontos — apagar zerava o desmanche inteiro)
      else
        local v
        if kind == 'offset' then v = validOffset(np) else v = validWorld(np) end
        Cfg.points[k] = v -- presente-e-inválido continua limpo (remoção explícita)
      end
    end
    end -- pts

  elseif section == 'tools' then
    if type(d.tools) == 'table' then
      local function modelOk(m) return m == '' or (type(m) == 'string' and m:match('^[%w_%-]+$') ~= nil) end
      for k, t in pairs(Cfg.tools) do
        local nt = d.tools[k]
        if type(nt) == 'table' then
          if modelOk(nt.model or '') then t.model = nt.model or '' end
          if type(nt.anim) == 'string' then t.anim = nt.anim end
          if type(nt.animClip) == 'string' then t.animClip = nt.animClip end
          -- OFFSET AFINADO in-game (/tocha): persiste O QUE VIER no payload
          if type(nt.offset) == 'table' then
            local off = {}
            for ak, av in pairs(nt.offset) do
              local nv = tonumber(av)
              if nv then off[ak] = nv end
            end
            if next(off) ~= nil then t.offset = off end
          end
        end
      end
      -- POSES DAS PEÇAS (/partepos): persiste junto
      if type(d.partsPose) == 'table' then
        local pp = {}
        for pk, pv in pairs(d.partsPose) do
          if type(pv) == 'table' then pp[pk] = { x = tonumber(pv.x) or 0, y = tonumber(pv.y) or 0, z = tonumber(pv.z) or 0, rx = tonumber(pv.rx) or 0, ry = tonumber(pv.ry) or 0, rz = tonumber(pv.rz) or 0, sc = tonumber(pv.sc) or 0.85 } end
        end
        if next(pp) ~= nil then Cfg.partsPose = pp end
      end
    end

  elseif section == 'vehicles' then
    Cfg.vehicles.default = clampNum(d.default, 1, 1500000, Cfg.vehicles.default)
    if type(d.values) == 'table' then
      local vals = {}
      for m, e in pairs(d.values) do
        m = tostring(m):lower()
        if m:match('^[%w_%-]+$') and type(e) == 'table' then
          local n = tonumber(e.value)
          if n and n >= 1 and n <= 1500000 then
            local cur = Cfg.vehicles.values[m]
            vals[m] = { value = math.floor(n), enabled = e.enabled and true or false, cat = cur and cur.cat or '' }
          end
        end
      end
      Cfg.vehicles.values = vals
    end

  elseif section == 'storage' then
    Cfg.storage.wheelsCapacity = clampNum(d.wheelsCapacity, 1, 10, 4)
    Cfg.storage.motorsCapacity = clampNum(d.motorsCapacity, 1, 5, 1)
    Cfg.storage.requireToolReturn = d.requireToolReturn and true or false

  elseif section == 'economy' then
    -- VALOR ESTIMADO + pagamento ÚNICO no fim (piloto)
    local vc = Cfg.economy.valCarro or { pct = 0.12, min = 3000, max = 60000 }
    if type(d.valCarro) == 'table' then
      vc.pct = clampNum(tonumber(d.valCarro.pct) or 0.12, 0, 1, 0.12)
      vc.min = clampNum(tonumber(d.valCarro.min) or 3000, 0, 10000000, 3000)
      vc.max = clampNum(tonumber(d.valCarro.max) or 60000, 0, 10000000, 60000)
      if vc.max < vc.min then vc.max = vc.min end
    end
    Cfg.economy.valCarro = vc
    if type(d.valPecas) == 'table' then
      Cfg.economy.valPecas = {
        porta = clampNum(tonumber(d.valPecas.porta) or 350, 0, 1000000, 350),
        trunk = clampNum(tonumber(d.valPecas.trunk) or 300, 0, 1000000, 300),
        hood = clampNum(tonumber(d.valPecas.hood) or 450, 0, 1000000, 450),
      }
    end
    if type(d.valRodas) == 'table' then
      Cfg.economy.valRodas = {
        original = clampNum(tonumber(d.valRodas.original) or 400, 0, 1000000, 400),
        tunadaPadrao = clampNum(tonumber(d.valRodas.tunadaPadrao) or 1000, 0, 1000000, 1000),
      }
    end
    if type(d.valMotor) == 'table' then
      Cfg.economy.valMotor = {
        base = clampNum(tonumber(d.valMotor.base) or 2500, 0, 1000000, 2500),
        modPct = clampNum(tonumber(d.valMotor.modPct) or 0.15, 0, 1, 0.15),
        turbo = clampNum(tonumber(d.valMotor.turbo) or 1500, 0, 1000000, 1500),
      }
    end
    if type(d.corte) == 'table' then
      local c0 = Cfg.economy.corte or {}
      if d.corte.tentativas ~= nil then c0.tentativas = clampNum(tonumber(d.corte.tentativas) or c0.tentativas or 3, 1, 10, 3) end
      if d.corte.minQualidade ~= nil then c0.minQualidade = clampNum(tonumber(d.corte.minQualidade) or c0.minQualidade or 40, 0, 100, 40) end
      if d.corte.limpa ~= nil then c0.limpa = clampNum(tonumber(d.corte.limpa) or c0.limpa or 90, 0, 100, 90) end
      if d.corte.irregular ~= nil then c0.irregular = clampNum(tonumber(d.corte.irregular) or c0.irregular or 60, 0, 100, 60) end
      Cfg.economy.corte = c0
    end
    if type(d.xp) == 'table' then
      local x0 = Cfg.economy.xp or { req = { 25, 60, 150, 240, 360, 500, 770, 900, 1300 } }
      x0.growth = clampNum(tonumber(d.xp.growth) or 1.35, 1.0, 3.0, 1.35)
      x0.bonusPorLevel, x0.xpPerChop = 0.01, 1
      if type(d.xp.req) == 'table' then
        local req = {}
        for i = 1, math.min(#d.xp.req, 30) do
          local rv = tonumber(d.xp.req[i])
          if rv and rv > 0 and rv < 100000000 then req[#req + 1] = math.floor(rv) end
        end
        if #req > 0 then x0.req = req end
      end
      x0.gainFactor, x0.xpBonusFast, x0.xpBonusFav, x0.fastSec = nil, nil, nil, nil
      Cfg.economy.xp = x0
      -- se veio config por FAC, armazena tambem (opcional)
      if type(d.facXp) == 'table' then
        -- Cfg.facs pode ser nil ou inexistente; garantir estrutura
        Cfg.facs = Cfg.facs or {}
        for facId, fx in pairs(d.facXp) do
          if type(facId) == 'string' and facId:match('^[%w_%-]+$') and #facId <= 32 then
            Cfg.facs[facId] = Cfg.facs[facId] or {}
            Cfg.facs[facId].xp = { req = fx.req or Cfg.economy.xp.req, growth = fx.growth or Cfg.economy.xp.growth, xpPerChop = 1 }
          end
        end
      end
    end
    if d.motorShare ~= nil then Cfg.economy.motorShare = clampNum(tonumber(d.motorShare), 20, 90, 60) end
    Cfg.economy.minPayout = clampNum(d.minPayout, 0, 10000000, 5000)
    Cfg.economy.maxPayout = clampNum(d.maxPayout, 0, 10000000, 250000)
    if Cfg.economy.maxPayout < Cfg.economy.minPayout then Cfg.economy.maxPayout = Cfg.economy.minPayout end
    if d.payoutMethod == 'cash' or d.payoutMethod == 'dirty' then Cfg.economy.payoutMethod = d.payoutMethod end
    if d.dirtyMoneyItem ~= nil then
      local item = tostring(d.dirtyMoneyItem):match('^%s*([%w_%-]+)%s*$')
      if item and #item <= 64 then Cfg.economy.dirtyMoneyItem = item end
    end
    -- CAVALETE OBRIGATÓRIO (rodas)
    if d.exigeCavalete == nil then
      -- mantém o atual quando o campo não vem
    else
      Cfg.economy.exigeCavalete = (d.exigeCavalete == true)
    end
    if d.distCavalete ~= nil then
      Cfg.economy.distCavalete = clampNum(tonumber(d.distCavalete) or 3.5, 0, 30, 3.5)
    end

  else
    return false, 'Seção desconhecida.'
  end
  return Persist.save(Cfg), nil
end

-- ---------------------------------------------------------------
-- Eventos administrativos
-- ---------------------------------------------------------------
RegisterNetEvent('chop:server:adminOpen', function()
  local src = source
  local auth = isAdmin(src)
  print(('[VCS] adminOpen de %s (id %s) — %s'):format(GetPlayerName(src) or '?', src, auth and 'AUTORIZADO' or 'NEGADO (falta add_ace group.admin ' .. (Cfg.permissions.ace or VCS.ACE) .. ' — lê-se apenas no boot do servidor)'))
  if not auth then
    logSuspicious(src, 'abrir painel')
    TriggerClientEvent('chop:client:adminResult', src, false, 'VOID CHOP SHOP: sem permissão para /chopadmin. Reinicie o SERVIDOR inteiro para carregar o add_ace.')
    return
  end
  local fresh = Persist.load()
  Cfg.facXp = type(fresh.facXp) == 'table' and fresh.facXp or (Cfg.facXp or {})
  Cfg.playerXp = type(fresh.playerXp) == 'table' and fresh.playerXp or (Cfg.playerXp or {})
  TriggerClientEvent('chop:client:adminData', src, Cfg)
end)

-- =========================================================
-- FASE 2 — sessões de desmanche (inicio: zona + contagem 20s)
-- Server-authoritative: sessão, valor congelado, participantes.
-- =========================================================
local sessions = {} -- [netId] = sessão
VCS.sessions = sessions -- ponte: server/steps.lua lê est/pilot daqui

-- categorias NÃO terrestres (validação por categoria do catálogo —
-- GetVehicleClass não existe server-side nesta build)
local NON_GROUND = { boats = true, helicopters = true, planes = true, trains = true }
local modelNameByHash = {} -- preenchido no boot (GetHashKey server-side)
local function buildModelHashIndex()
  for m in pairs(Cfg.vehicles.values) do
    local ok, h = pcall(GetHashKey, m)
    if ok and h then modelNameByHash[h] = m end
  end
end
local function modelHashName(hash)
  local n = modelNameByHash[hash]
  if not n then
    local ok, dn = pcall(GetDisplayNameFromVehicleModel, hash)
    if ok and type(dn) == 'string' and dn ~= '' and dn ~= 'CARNOTFOUND' then n = dn:lower() end
  end
  return n
end

local function notify(src, msg)
  TriggerClientEvent('chop:client:notify', src, msg)
end

-- LOG #logs (v2.3.3 - formato do canal HASH registrado pelo dono). WEBHOOK
-- por CONVAR void_webhook_chopshop (config.cfg) - nunca dentro do resource.
local function chopWebhookLog(text)
  local url = GetConvar('void_webhook_chopshop', '')
  if url == '' then return end
  PerformHttpRequest(url, function() end, 'POST',
    json.encode({ content = text }), { ['Content-Type'] = 'application/json' })
end

local function logChopStart(src, veh, netId, name)
  local hash = GetEntityModel(veh) or 0
  local plate = ''
  pcall(function() plate = GetVehicleNumberPlateText(veh) or '' end)
  local cls = -1
  pcall(function() cls = tonumber(GetVehicleClass(veh)) or -1 end)
  local parts = {}
  local s = sessions[netId]
  if s then
    for p2 in pairs(s.participants or {}) do parts[#parts + 1] = tostring(p2) end
  end
  local est = (s and s.est and s.est.total) or 0
  local cap = (name or '?'):upper()
  local mod = (name or '?'):sub(1, 1):upper() .. (name or '?'):sub(2)
  chopWebhookLog(('Carro:'
    .. ('\n[VEICULO]: %d'):format(netId or 0)
    .. ('\n[NOME CARRO]: %s'):format(cap)
    .. ('\n[MODELO CARRO]: %s'):format(mod)
    .. ('\n[PLACA]: %s'):format(plate)
    .. ('\n[CLASSE]: %d'):format(cls)
    .. ('\n[HASH]: %d'):format(hash)
    .. ('\n[DESMANCHE]: INICIADO')
    .. ('\n[LIDER]: %s'):format(tostring(src))
    .. ('\n[PARTICIPANTES]: %s'):format(table.concat(parts, ', '))
    .. ('\n[VALOR ESTIMADO]: $%d'):format(math.floor(tonumber(est) or 0))))
end

local function facTargets(facId)
  local out, seen = {}, {}
  for _, id in ipairs(GetPlayers()) do
    local dst = tonumber(id)
    if dst and not seen[dst] and (not facId or VCS.facMember(dst, facId)) then
      seen[dst] = true
      out[#out + 1] = dst
    end
  end
  return out
end

local function sessionTargets(s)
  local out, seen = {}, {}
  if s and s.pilot and GetPlayerName(s.pilot) then out[#out + 1] = s.pilot; seen[s.pilot] = true end
  for p in pairs(s and s.participants or {}) do
    if not seen[p] and GetPlayerName(p) then out[#out + 1] = p; seen[p] = true end
  end
  return out
end

local function alreadyInSession(src)
  for _, session in pairs(sessions) do
    if session.participants and session.participants[src] then return true end
  end
  return false
end

-- Registra automaticamente qualquer passageiro presente durante a preparação.
-- A permissão vem do assento ocupado na sessão ativa, não do job/fac do passageiro.
local function addVehiclePassengers(s, veh, netId)
  if not s or not veh or veh == 0 or not DoesEntityExist(veh) then return end
  local maxP = tonumber(Cfg.general.maxParticipants) or 4
  local count = 0
  for _ in pairs(s.participants or {}) do count = count + 1 end
  if count >= maxP then return end
  for _, pid in ipairs(GetPlayers()) do
    if count >= maxP then break end
    local member = tonumber(pid)
    local memberPed = member and GetPlayerPed(member) or 0
    if member and member ~= s.pilot and memberPed and memberPed ~= 0
      and not (s.participants and s.participants[member]) and not alreadyInSession(member) then
      local inSeat = false
      for seat = 0, 8 do
        if GetPedInVehicleSeat(veh, seat) == memberPed then inSeat = true; break end
      end
      if inSeat then
        s.participants[member] = true
        count = count + 1
        TriggerClientEvent('chop:client:prep', member, {
          netId = netId, phase = s.phase, endTime = s.endTime or 0,
          base = s.base or 0, pilot = s.pilot, facId = s.facId,
          est = s.est and s.est.total or 0,
        })
      end
    end
  end
end

local function broadcastPrep(netId, phase)
  local s = sessions[netId]
  local payload = {
    netId = netId, phase = phase, endTime = s and s.endTime or 0, base = s and s.base or 0, pilot = s and s.pilot or nil,
    facId = s and s.facId or nil,
    est = s and s.est and s.est.total or 0
  }
  -- Status de todas as fases visível à fac, inclusive o encerramento para limpar placas/HUDs.
  local statusTargets
  if s and s.facId then
    statusTargets = facTargets(s.facId)
  else
    statusTargets = sessionTargets(s)
  end
  for _, dst in ipairs(statusTargets) do
    TriggerClientEvent('chop:client:prepStatus', dst, payload)
  end
  for _, dst in ipairs(sessionTargets(s)) do
    TriggerClientEvent('chop:client:prep', dst, payload)
  end
end

local function endSession(netId, phase)
  local s = sessions[netId]
  if not s then return end
  s.phase = phase
  local veh = NetworkGetEntityFromNetworkId(netId)
  if veh and veh ~= 0 and DoesEntityExist(veh) then
    pcall(FreezeEntityPosition, veh, false)
    pcall(SetVehicleUndriveable, veh, false)
    if phase == 'cancel' then pcall(SetVehicleEngineOn, veh, true, true, false) end
  end
  broadcastPrep(netId, phase)
  sessions[netId] = nil
end

VCS.cancelSession = function(netId) endSession(netId, 'cancel') end
VCS.finishSession = function(netId) endSession(netId, 'none') end

-- encontra o veículo que o jogador está ocupando, descobrindo server-side
-- (GetAllVehicles) — sem depender de netId do cliente. Retorna o veículo e
-- a zona em que ele está: 'ground' (terrestre) ou 'air' (helicópteros/aviões)
local function findSessionVehicle(src, facId)
  local ped = GetPlayerPed(src)
  local g = VCS.facPts(facId, 'posVeiculo')
  local a = VCS.facPts(facId, 'posVeiculoAir')
  if not g and not a then return nil end
  local gMax = (Cfg.general.zoneRadius or 4.0) + 4.0
  local aMax = (Cfg.general.zoneRadiusAir or 12.0) + 6.0
  local best, bestKey, bestD
  local ok, all = pcall(function() return GetAllVehicles() end)
  if ok and type(all) == 'table' then
    for _, veh in ipairs(all) do
      if veh and veh ~= 0 and GetEntityType(veh) == 2 then
        for seat = -1, 8 do
          if GetPedInVehicleSeat(veh, seat) == ped then
            local d = GetEntityCoords(veh)
            local dg = g and #(d - vector3(g.x, g.y, g.z)) or nil
            local da = a and #(d - vector3(a.x, a.y, a.z)) or nil
            local key, dist
            if dg and dg <= gMax and (da == nil or da > aMax or dg <= da) then
              key, dist = 'ground', dg
            elseif da and da <= aMax and (dg == nil or dg > gMax) then
              key, dist = 'air', da
            end
            if key and (not bestD or dist < bestD) then best, bestKey, bestD = veh, key, dist end
            break
          end
        end
      end
    end
  end
  return best, bestKey
end

RegisterNetEvent('chop:server:startPrep', function(vname, vclass, mods, facId)
  local src = source
  -- TRABALHO: só membro de alguma fac (ou admin) pode desmanchar
  if not VCS.isChopper(src) then
    notify(src, '~r~Você não é do trabalho CHOP SHOP. Fale com um administrador para ser setado.')
    return
  end
  if type(mods) ~= 'table' then mods = {} end
  if alreadyInSession(src) then
    notify(src, '~r~Você já participa de outra operação de desmanche.')
    return
  end
  -- FACS: o desmanche é da FAC cujo ponto o player usou — e SÓ dela
  if type(facId) == 'string' then facId = canonFacId(facId) end
  if type(facId) ~= 'string' or not (Cfg.facs and Cfg.facs[facId]) then
    notify(src, '~r~Facção de desmanche inválida ou não configurada.')
    return
  end
  if facId and not VCS.facMember(src, facId) then
    notify(src, '~r~Este desmanche não é da sua FAC.')
    return
  end
  -- descobre o veículo server-side (o cliente não manda netId obrigatório)
  local veh, zoneKey = findSessionVehicle(src, facId)
  if not veh then notify(src, '~r~Veículo não encontrado em nenhuma zona. Reentre no veículo e tente de novo.'); return end
  if GetPedInVehicleSeat(veh, -1) ~= GetPlayerPed(src) then
    notify(src, '~r~Somente o piloto (assento P1) pode iniciar o desmanche.')
    return
  end
  local netId = NetworkGetNetworkIdFromEntity(veh)
  if not netId or netId == 0 then notify(src, '~r~Veículo não sincronizado.'); return end
  if sessions[netId] then notify(src, '~r~Este veículo já tem uma operação em andamento.'); return end
  local name = modelHashName(GetEntityModel(veh))
  -- fallback: nome vindo do CLIENTE (GetDisplayNameFromVehicleModel), validado pelo hash
  if (not name or not name:match('^[%w_%-]+$')) and type(vname) == 'string' then
    local vn = vname:lower():match('^%s*([%w_%-]+)%s*$')
    if vn and joaat(vn) == GetEntityModel(veh) then name = vn end
  end
  if not name or not name:match('^[%w_%-]+$') then notify(src, '~r~Modelo inválido.'); return end
  -- AUTO-LEARN: modelo fora do catálogo ENTRA sozinho (categoria real do veículo)
  if not Cfg.vehicles.values[name] then
    local cls = tonumber(vclass) or -1
    Cfg.vehicles.values[name] = { value = Cfg.vehicles.default, enabled = true, cat = CLASS_CAT[cls] or '', auto = true }
    Persist.save(Cfg)
    if Cfg.general.logs then
      print(('^2[VCS] ADD-ON aprendido: %s (classe %s) — já está no painel para configurar o valor.^7'):format(name, tostring(cls)))
    end
  end
  local entry0 = Cfg.vehicles.values[name]
  local cat = entry0 and entry0.cat or ''
  -- v2.3.2 (modelo de CLASSES do dono): NÁUTICO agora é desmanchável
  -- (motores múltiplos 2-4 — a v2.3.0 já tem o fluxo iterativo de motores)
  if cat == 'trains' then
    notify(src, '~r~Trens não podem ser desmanchados.'); return
  end
  -- ANTI-DUPE (v2.3.2): dono/alt · detido ·
  -- aluguel · cooldown por placa — validado ANTES de criar a sessão
  do
    local plateAD = nil
    pcall(function() plateAD = GetVehicleNumberPlateText(veh) end)
    if VCS.AntiDupe and VCS.AntiDupe.validateStart and plateAD then
      local okAD, msgAD = VCS.AntiDupe.validateStart(src, plateAD)
      if not okAD then
        notify(src, msgAD or '~r~Desmanche bloqueado pelo sistema anti-dupe.')
        return
      end
      if VCS.AntiDupe.markChopped then pcall(VCS.AntiDupe.markChopped, plateAD) end
    end
  end
  -- helicópteros e aviões: desmanche AÉREO, na zona aérea própria
  local isAir = (cat == 'helicopters' or cat == 'planes')
  if isAir then
    if zoneKey ~= 'air' then notify(src, '~r~Leve o veículo aéreo até a ZONA AÉREA de desmanche.'); return end
  elseif zoneKey ~= 'ground' then
    notify(src, '~r~Posicione o veículo DENTRO da zona de desmanche.'); return
  end
  local entry = Cfg.vehicles.values[name]
  local base
  if entry then
    if entry.enabled == false then notify(src, '~r~Este modelo está desativado pelo administrador.'); return end
    base = entry.value
  else
    base = Cfg.vehicles.default -- fora do catálogo: valor padrão (registrado)
    if Cfg.general.logs then print(('^3[VCS] Modelo %s fora do catálogo — usando valor padrão %d^7'):format(name, base)) end
  end
  -- RODAS disponíveis: usa os bones reais do modelo (inclui eixo central de caminhões).
  -- O native GetVehicleNumberOfWheels não é confiável para alguns add-ons e motos.
  local availableWheels, wheelSet = {}, {}
  local vehicleClass = tonumber(vclass) or -1
  pcall(function() vehicleClass = tonumber(GetVehicleClass(veh)) or vehicleClass end)
  if type(mods.availableWheels) == 'table' then
    for _, rawIdx in pairs(mods.availableWheels) do
      local wheelIdx = tonumber(rawIdx)
      if wheelIdx and wheelIdx == math.floor(wheelIdx)
        and wheelIdx >= 0 and (wheelIdx <= 7 or wheelIdx == 45 or wheelIdx == 47) then
        wheelSet[wheelIdx] = true
      end
    end
  end
  -- Motos dependem dos bones reais (dianteira=0, traseira=1 no espaco do native 0..N-1).
  for wheelIdx = 0, 7 do
    if wheelSet[wheelIdx] then availableWheels[#availableWheels + 1] = wheelIdx end
  end
  -- Não presume rodas pelo native nem inventa índices quando faltam bones reais.
  local wcSrv = #availableWheels
  mods.availableWheels = availableWheels
  -- Motor desmontável exige a categoria motorizada e o bone real informado pelo veículo.
  -- v2.3.8 MOTOR SEMPRE VISUAL (decisão do dono): NÃO depende do bone —
  -- todo veículo motorizado (exceto bikes/trens) tem motor pra arrancar
  local hasEngine = cat ~= 'cycles' and vehicleClass ~= 13
  -- Regra de duas rodas SOMENTE para motos/bikes (classe real).
  -- Carros pequenos com 2 rodas detectadas (ex.: Panto) mantêm as PEÇAS dos
  -- bones reais: portas/capô/mala são detectados um a um no client.
  local isTwoWheelVehicle = vehicleClass == 8 or vehicleClass == 13
  if isTwoWheelVehicle then
    mods.availableParts = type(mods.availableParts) == 'table' and mods.availableParts or {}
    for _, key in ipairs({ 'd0', 'd1', 'd2', 'd3', 'hood', 'trunk' }) do
      mods.availableParts[key] = false
    end
    mods.doorCount = 0
  end
  mods.doorCount = clampn(mods.doorCount, 0, 4, 4)
  local est = calcEstimate(veh, name, cat, wcSrv, mods, hasEngine)
  -- LOG POR VEÍCULO: sondagem dos bones reais, para conferir um a um
  do
    local ap = mods.availableParts or {}
    local function yn(v) return v == true and 'sim' or 'nao' end
    local parts = {}
    for _, key in ipairs({ 'd0', 'd1', 'd2', 'd3', 'hood', 'trunk' }) do
      if ap[key] == true then parts[#parts + 1] = key end
    end
    if Cfg.general.logs then
      print(('^2[VCS] %s: rodas=%d · portas=%d · capô=%s · mala=%s · motor=%s · peças=%d (%s)^7'):format(
        tostring(name or '?'), wcSrv, mods.doorCount or 0,
        yn(ap.hood), yn(ap.trunk), yn(hasEngine), #parts, table.concat(parts, ',')))
    end
  end
  -- O piloto autorizado inicia; ocupantes do mesmo veículo podem ajudar, mesmo
  -- sem job/fac. A lista de participantes segue limitada ao número configurado.
  local participants = { [src] = true }
  sessions[netId] = {
    id = ('vcs-%d-%s'):format(netId, tostring(os.time())),
    netId = netId, model = name, base = base, -- valor CONGELADO no início
    pilot = src, -- PAGAMENTO FINAL vai para o PILOTO
    est = est,
    wheelCount = wcSrv,
    wheelIndices = availableWheels,
    hasEngine = hasEngine,
    engineCount = engineCount,
    -- v2.3.7 MOTOR TRASEIRO: bone do motor na TRASEIRA → acesso pela MALA
    -- (infernus etc.); na FRENTE → capô (fluxo atual)
    engineRear = (type(mods) == 'table' and mods.engineRear == true) or false,
    -- v2.3.9 BÔNUS POR TUNAGEM (decisão do dono): +0,5% no pagamento por
    -- nível de tuning (motor LSC 0-3 + roda LSC 0-7) — cresce com o tuning
    tuningLvl = (clampn(mods.engineMod, 0, 3, 0) or 0)
      + (((tonumber(mods.wheelMod) or -1) >= 0) and (math.floor(clampn(tonumber(mods.wheelMod) or 0, 0, 200, 0)) % 8) or 0),
    qual = {}, attempts = {}, earned = 0,
    participants = participants, phase = 'prep', zoneAir = isAir, facId = facId, t0 = os.time(),
    endTime = (os.time() + (Cfg.general.prepTimeSec or 15)) * 1000,
  }
  addVehiclePassengers(sessions[netId], veh, netId)
  broadcastPrep(netId, 'prep')
  pcall(logChopStart, src, veh, netId, name) -- LOG #logs (v2.3.3)
  -- trava o veículo no lugar para não quebrar o desmanche
  pcall(FreezeEntityPosition, veh, true)
  -- motor desliga automaticamente ao iniciar a sessão
  pcall(SetVehicleEngineOn, veh, false, true, false)
  -- (sem notificação: a placa sobre o carro já mostra VALOR ESTIMADO + contagem)
  -- O piloto precisa permanecer no assento P1 durante toda a contagem.
  -- Os demais participantes saem normalmente quando a preparação termina.
  CreateThread(function()
    while true do
      Wait(250)
      local s = sessions[netId]
      if not s or s.phase ~= 'prep' then return end
      local currentVeh = NetworkGetEntityFromNetworkId(netId)
      local pilotPed = s.pilot and GetPlayerName(s.pilot) and GetPlayerPed(s.pilot) or 0
      if not currentVeh or currentVeh == 0 or not DoesEntityExist(currentVeh)
        or not pilotPed or pilotPed == 0
        or GetPedInVehicleSeat(currentVeh, -1) ~= pilotPed then
        if Cfg.general.logs then
          print(('^3[VCS] Preparação cancelada: piloto %s saiu do assento P1 (netId %s).^7'):format(tostring(s.pilot), tostring(netId)))
        end
        VCS.cancelSession(netId)
        return
      end
      addVehiclePassengers(s, currentVeh, netId)
    end
  end)

  SetTimeout((Cfg.general.prepTimeSec or 15) * 1000, function()
    local s = sessions[netId]
    if not s or s.phase ~= 'prep' then return end
    s.phase = 'active'
    broadcastPrep(netId, 'active')
    for p in pairs(s.participants) do
      notify(p, ('~g~Operação iniciada · ~y~%d~g~ participante(s). Siga as etapas indicadas no rodapé da tela.'):format((function() local n=0 for _ in pairs(s.participants) do n=n+1 end return n end)()))
    end
  end)
end)

RegisterNetEvent('chop:server:joinPrep', function(netId)
  local src = source
  local s = type(netId) == 'number' and sessions[netId] or nil
  if not s or s.phase ~= 'prep' then return end
  -- Passageiros podem ajudar sem job/facção: a adesão só vale para esta
  -- sessão e exige ocupação física do veículo durante a preparação.
  -- o participante precisa estar em um assento do veículo da sessão
  local veh = NetworkGetEntityFromNetworkId(netId)
  if not veh or veh == 0 or GetEntityType(veh) ~= 2 then return end
  local ped = GetPlayerPed(src)
  local inSeat = false
  for seat = -1, 8 do
    if GetPedInVehicleSeat(veh, seat) == ped then inSeat = true; break end
  end
  if not inSeat then
    notify(src, '~r~Entre no veículo da operação para participar.'); return
  end
  local maxP = Cfg.general.maxParticipants or 4
  local count = (function() local n = 0 for _ in pairs(s.participants) do n = n + 1 end return n end)()
  if s.participants[src] then return end
  if alreadyInSession(src) then
    notify(src, '~r~Você já participa de outra operação de desmanche.')
    return
  end
  if count >= maxP then notify(src, '~r~A operação já está cheia (' .. maxP .. ' participantes).'); return end
  s.participants[src] = true
  -- O novo membro recebe o estado já em andamento; o relógio é sempre o original do servidor.
  TriggerClientEvent('chop:client:prep', src, {
    netId = netId, phase = 'prep', endTime = s.endTime or 0, base = s.base or 0,
    pilot = s.pilot, facId = s.facId, est = s.est and s.est.total or 0
  })
  -- (sem notificação de entrada)
end)

-- participantes da sessão (para steps/phases enviarem o HUD só a quem desmancha)
function VCS.participants(netId)
  local s = sessions[netId]
  return s and s.participants or nil
end

-- desconexão: remove participante; sessão de preparação sem ninguém é cancelada
AddEventHandler('playerDropped', function()
  local src = source
  for netId, s in pairs(sessions) do
    if s.participants[src] then s.participants[src] = nil end
    local n = 0; for _ in pairs(s.participants) do n = n + 1 end
    if s.pilot == src or n == 0 then
      local v = NetworkGetEntityFromNetworkId(netId)
      if v and v ~= 0 then
        pcall(FreezeEntityPosition, v, false)
        pcall(SetVehicleUndriveable, v, false)
        pcall(SetVehicleEngineOn, v, true, true, false)
      end
      VCS.cancelSession(netId)
    end
  end
end)

-- parada do recurso: destrava todos os veículos de sessão
AddEventHandler('onResourceStop', function(res)
  if res ~= GetCurrentResourceName() then return end
  -- salva config antes de parar (evita perda de dados)
  if Cfg and Persist and Persist.save then pcall(Persist.save, Cfg) end
  for netId in pairs(sessions) do
    local v = NetworkGetEntityFromNetworkId(netId)
    if v and v ~= 0 then pcall(FreezeEntityPosition, v, false) end
  end
end)

-- ---------------------------------------------------------------
-- Zona de início: círculo grande no chão para todos os jogadores
-- ---------------------------------------------------------------
broadcastZone = function() -- forward-declarada acima (chamada em applySave 'facs' antes daqui)
  -- TRABALHO: cada jogador recebe as facs com o próprio flag 'allowed'
  for _, id in ipairs(GetPlayers()) do
    local src = tonumber(id)
    if src then
      TriggerClientEvent('chop:client:zones', src, { facs = buildFacsFor(src) })
    end
  end
end
RegisterNetEvent('chop:server:zoneRequest', function()
  local src = source
  TriggerClientEvent('chop:client:zones', src, { facs = buildFacsFor(src) })
end)

RegisterNetEvent('chop:server:adminSave', function(section, data)
  local src = source
  if not isAdmin(src) then logSuspicious(src, 'salvar ' .. tostring(section)); return end
  -- (sem throttle: o painel envia vários saves seguidos — ex. SALVAR AJUSTES
  --  grava general + economy — e o throttle descartava o 2º em silêncio)
  local ok, err = applySave(section, data)
  if ok then
    if section == 'points' then broadcastZone() end -- atualiza o círculo para todos
    VCS.logEvent(src, 'SALVOU configuração: ' .. tostring(section))
    TriggerClientEvent('chop:client:adminData', src, Cfg)
    TriggerClientEvent('chop:client:adminResult', src, true, 'Configuração salva (' .. tostring(section) .. ').')
  else
    TriggerClientEvent('chop:client:adminResult', src, false, err or 'Falha ao gravar.')
  end
end)

-- Cargos do desmanche (standalone, sincroniza com o que estiver setado no painel)
local FAC_ROLES = { 'Dono', 'Presidente', 'Vice-Presidente', 'Gerencia', 'Elite', 'Membro', 'Novato' }
local FAC_ROLE_SET = {}
for _, r in ipairs(FAC_ROLES) do FAC_ROLE_SET[r:lower()] = r end
local function normRole(r)
  local k = tostring(r or ''):lower():gsub('^%s+',''):gsub('%s+$','')
  return FAC_ROLE_SET[k] or 'Membro'
end

-- MEMBROS por fac (chopadmin): nome do personagem + ID fixo (idents guardados escondidos)
RegisterNetEvent('chop:server:facMemAdd', function(facId, playerId, memberName, role)
  local src = source
  if not isAdmin(src) then logSuspicious(src, 'membro de fac'); return end
  facId = canonFacId(facId)
  local f = facId and Cfg.facs and Cfg.facs[facId]
  if not f then return end
  f.members = type(f.members) == 'table' and f.members or {}

  local pid = tonumber(playerId)
  if not pid or pid <= 0 then
    TriggerClientEvent('chop:client:adminResult', src, false, 'ID inválido.')
    return
  end

  -- nome: o que o admin digitou, ou nome do player online, ou fallback
  local pname = tostring(memberName or ''):gsub('^%s+', ''):gsub('%s+$', '')
  if pname == '' and GetPlayerName(pid) then
    pname = GetPlayerName(pid)
  end
  if pname == '' then pname = 'Jogador ' .. tostring(pid) end
  if #pname > 48 then pname = pname:sub(1, 48) end
  local prole = normRole(role)

  -- idents escondidos (para validação interna), só se o player estiver online
  local hiddenIdents = {}
  if GetPlayerName(pid) then
    hiddenIdents = VCS.playerIdents(pid) or {}
  end

  -- atualizar se já existe (mesmo ID), senão adicionar
  local exists = false
  for _, existing in pairs(f.members) do
    if type(existing) == 'table' and tonumber(existing.id) == pid then
      exists = true
      existing.name = pname
      existing.role = prole
      if #hiddenIdents > 0 then existing.idents = hiddenIdents end
      break
    elseif type(existing) == 'string' then
      -- migração de formato antigo: não dá pra casar por ID, ignora
    end
  end
  if not exists then
    table.insert(f.members, { name = pname, id = pid, role = prole, idents = hiddenIdents })
  end

  Persist.save(Cfg)
  TriggerClientEvent('chop:client:adminData', src, Cfg)
  TriggerClientEvent('chop:client:adminResult', src, true, ('%s (ID %s, %s) adicionado em %s.'):format(pname, tostring(pid), prole, tostring(facId)))
  broadcastZone()
end)

RegisterNetEvent('chop:server:facMemSetRole', function(facId, playerId, role)
  local src = source
  if not isAdmin(src) then logSuspicious(src, 'cargo de membro'); return end
  facId = canonFacId(facId)
  local f = facId and Cfg.facs and Cfg.facs[facId]
  if not f or type(f.members) ~= 'table' then return end
  local pid = tonumber(playerId)
  local prole = normRole(role)
  local changed = false
  for _, m in pairs(f.members) do
    if type(m) == 'table' and tonumber(m.id) == pid then
      m.role = prole
      changed = true
      break
    end
  end
  if changed then
    Persist.save(Cfg)
    TriggerClientEvent('chop:client:adminData', src, Cfg)
    TriggerClientEvent('chop:client:adminResult', src, true, ('Cargo atualizado: ID %s -> %s (%s).'):format(tostring(pid), prole, tostring(facId)))
    broadcastZone()
  end
end)

RegisterNetEvent('chop:server:facMemDel', function(facId, ident)
  local src = source
  if not isAdmin(src) then logSuspicious(src, 'membro de fac'); return end
  facId = canonFacId(facId)
  local f = facId and Cfg.facs and Cfg.facs[facId]
  if not f or type(f.members) ~= 'table' then return end
  local id_to_remove = tonumber(ident)
  local out, removed = {}, 0
  for _, m in pairs(f.members) do
    if type(m) == 'table' and m.id and m.id ~= id_to_remove then
      out[#out + 1] = m
    elseif type(m) == 'table' and m.id and m.id == id_to_remove then
      removed = removed + 1
    else
      -- membro antigo formato string: comparar por ID se tiver como extrair
      local mid = tonumber(m)
      if mid and mid ~= id_to_remove then out[#out + 1] = m
      elseif not mid then -- string antiga: remover se for o mesmo (não temos como comparar ID, então remover por posição)
        removed = removed + 1
      else
        out[#out + 1] = m
      end
    end
  end
  f.members = out
  if removed > 0 then Persist.save(Cfg) end
  TriggerClientEvent('chop:client:adminData', src, Cfg)
  TriggerClientEvent('chop:client:adminResult', src, true, ('MEMBROS de %s: %d removido(s).'):format(tostring(facId), removed))
  broadcastZone()
end)

RegisterNetEvent('chop:server:adminToggle', function()
  local src = source
  if not isAdmin(src) then logSuspicious(src, 'toggle recurso'); return end
  -- (sem throttle: o painel envia vários saves seguidos — ex. SALVAR AJUSTES
  --  grava general + economy — e o throttle descartava o 2º em silêncio)
  Cfg.enabled = not (Cfg.enabled == true)
  Persist.save(Cfg)
  TriggerClientEvent('chop:client:adminData', src, Cfg)
  TriggerClientEvent('chop:client:adminResult', src, true,
    ('VOID CHOP SHOP: %s.'):format(Cfg.enabled and 'ATIVO' or 'INATIVO'))
end)

-- ADICIONAR modelo manualmente (painel): valida existência + categoria REAL via client
-- ---------------------------------------------------------------
-- Identifica a fac para /rankchop pela identidade salva, gang ou sessão ativa.
-- Job só é usado quando determina uma única fac, pois vários desmanches podem
-- compartilhar o mesmo job genérico (ex.: chopshop).
-- ---------------------------------------------------------------
local function facOfIdent(ident)
  if type(ident) ~= 'string' or ident == '' then return nil end
  for fid, f in pairs(Cfg.facs or {}) do
    local mb = f.members
    if type(mb) == 'table' then
      if type(mb[ident]) ~= 'nil' then return fid end
      for _, m in ipairs(mb) do
        local mi = (type(m) == 'table') and (m.ident or m.id) or nil
        if mi == ident then return fid end
        if type(m) == 'table' and type(m.idents) == 'table' then
          for _, savedIdent in ipairs(m.idents) do
            if savedIdent == ident then return fid end
          end
        end
      end
    end
  end
  return nil
end

local function facForPlayer(src, ident)
  local saved = facOfIdent(ident)
  if saved then return saved end
  for _, session in pairs(VCS.sessions or {}) do
    if session.participants and session.participants[src] and session.facId then return session.facId end
  end
  local gang = VCS.gang and select(1, VCS.gang(src)) or nil
  if gang then
    for fid, f in pairs(Cfg.facs or {}) do
      if tostring(f.gang or ''):lower() == tostring(gang):lower()
        or tostring(fid):lower() == tostring(gang):lower() then return fid end
    end
  end
  local job = VCS.job and select(1, VCS.job(src)) or nil
  local match, count = nil, 0
  if job then
    for fid, f in pairs(Cfg.facs or {}) do
      if tostring(f.job or ''):lower() == tostring(job):lower() then
        match, count = fid, count + 1
      end
    end
  end
  return count == 1 and match or nil
end

RegisterNetEvent('chop:server:adminSetFacXp', function(facId, xp)
  local src = source
  if not isAdmin(src) then logSuspicious(src, 'definir XP compartilhada da fac'); return end
  -- (sem throttle: o painel envia vários saves seguidos — ex. SALVAR AJUSTES
  --  grava general + economy — e o throttle descartava o 2º em silêncio)
  facId = tostring(facId or '')
  local value = tonumber(xp)
  if not Cfg.facs[facId] or not value or value < 0 or value > 1000000000000 then
    TriggerClientEvent('chop:client:adminResult', src, false, 'Fac ou EXP compartilhada inválida.')
    return
  end
  Cfg.facXp = type(Cfg.facXp) == 'table' and Cfg.facXp or {}
  local previousXp = Cfg.facXp[facId]
  Cfg.facXp[facId] = math.floor(value)
  local saveCallOk, saved = pcall(Persist.save, Cfg)
  if not saveCallOk or saved ~= true then
    Cfg.facXp[facId] = previousXp
    TriggerClientEvent('chop:client:adminResult', src, false, 'Não foi possível salvar a EXP compartilhada da fac.')
    return
  end
  VCS.logEvent(src, ('AJUSTOU EXP da fac %s: %d -> %d'):format(tostring(facId), tonumber(previousXp) or 0, math.floor(value)))
  TriggerClientEvent('chop:client:adminData', src, Cfg)
  TriggerClientEvent('chop:client:adminResult', src, true, ('EXP compartilhada da fac definida: %d'):format(Cfg.facXp[facId]))
end)

-- /rankchop [perto] — mostra o nível compartilhado da fac
RegisterNetEvent('chop:server:clearLogs', function()
  local src = source
  if not isAdmin(src) then logSuspicious(src, 'limpar logs'); return end
  Cfg.logsArr = {}
  pcall(Persist.save, Cfg)
  VCS.logEvent(src, 'LIMPOU os logs de atividades')
  TriggerClientEvent('chop:client:adminData', src, Cfg)
  TriggerClientEvent('chop:client:adminResult', src, true, 'Logs limpos.')
end)

RegisterCommand('rankchop', function(src, args)
  if src == 0 then return end
  local ident = (GetPlayerIdentifierByType and GetPlayerIdentifierByType(src, 'license')) or GetPlayerIdentifier(src, 0)
  ident = ident or ('src:' .. tostring(src))
  local facId = facForPlayer(src, ident)
  if not facId then
    TriggerClientEvent('chat:addMessage', src, { args = { '', '^1[RANKCHOP] Não consegui identificar sua fac. Configure o membro/gang da fac ou use o comando durante uma operação.' } })
    return
  end
  local fresh = Persist.load()
  Cfg.facXp = type(fresh.facXp) == 'table' and fresh.facXp or (Cfg.facXp or {})
  local exp = math.max(0, math.floor(tonumber(Cfg.facXp[facId]) or 0))
  local lvl, rest, req = 0, exp, 1
  if VCS.levelFromExp then lvl, rest, req = VCS.levelFromExp(exp, facId) end
  local facName = (facId and Cfg.facs[facId] and (Cfg.facs[facId].name or facId)) or 'Sem fac'
  local who = GetPlayerName(src) or 'Player'
  local pExp = math.max(0, math.floor(tonumber(Cfg.playerXp and Cfg.playerXp[ident]) or 0))
  local pLvl, pRest, pReq = 0, pExp, 1
  if VCS.levelFromExp then pLvl, pRest, pReq = VCS.levelFromExp(pExp, nil) end
  local pPct = VCS.bonusPctForLevel and VCS.bonusPctForLevel(pLvl) or pLvl
  local fPct = VCS.bonusPctForLevel and VCS.bonusPctForLevel(lvl) or lvl
  local nMem = 0
  if Cfg.facs and Cfg.facs[facId] and type(Cfg.facs[facId].members) == 'table' then
    for _ in pairs(Cfg.facs[facId].members) do nMem = nMem + 1 end
  end
  if nMem < 1 then nMem = 1 end
  local lines = {
    ('^4[RANKCHOP]^7 %s · %s^7'):format(who, facName),
    ('^7PESSOAL: nível ^2%d^7 · EXP ^2%d^7 · bônus ^2+%d%%^7'):format(pLvl, pExp, pPct),
    ('^7Progresso pessoal: ^2%d^7 / ^2%d^7 EXP (nível ^2%d^7)'):format(pRest, pReq, pLvl + 1),
    ('^7FAC: nível ^2%d^7 · EXP ^2%d^7 (%d membros setados) · bônus ^2+%d%%^7 para TODOS'):format(lvl, exp, nMem, fPct),
    ('^7Progresso da fac: ^2%d^7 / ^2%d^7 EXP · no total você soma ^2+%d%%^7 no pagamento'):format(rest, req, pPct + fPct),
  }
  local sendTo = { [src] = true }
  local mode = tostring(args[1] or ''):lower()
  if mode:match('^perto') or mode:match('^all') then
    local pc = GetEntityCoords(GetPlayerPed(src))
    for _, pid in ipairs(GetPlayers()) do
      local p2 = tonumber(pid)
      if p2 and p2 ~= src then
        local ped2 = GetPlayerPed(p2)
        if ped2 and ped2 ~= 0 and #(GetEntityCoords(ped2) - pc) < 15.0 then sendTo[p2] = true end
      end
    end
  end
  for t in pairs(sendTo) do
    for _, l in ipairs(lines) do
      TriggerClientEvent('chat:addMessage', t, { args = { '', l } })
    end
  end
end, false)

-- v2.4.2: PRUNE de catálogo — remove modelos IMPORTADOS (addon=true) que o
-- client validou NÃO existirem na imagem do jogo (nomes mortos/typo). Só admin.
RegisterNetEvent('chop:server:catalogPrune', function(invalid)
  local src = source
  if not isAdmin(src) then return end
  if type(invalid) ~= 'table' then return end
  local n = 0
  for _, nm in ipairs(invalid) do
    nm = tostring(nm or ''):lower()
    local e = nm ~= '' and Cfg.vehicles.values[nm] or nil
    if e and e.addon == true then Cfg.vehicles.values[nm] = nil; n = n + 1 end
  end
  if n > 0 then
    Persist.save(Cfg)
    Cfg.catalogSync = syncCatalog()
    TriggerClientEvent('chop:client:adminResult', src, true, ('Catálogo limpo: %d modelo(s) inexistente(s) removido(s).'):format(n))
  end
end)

RegisterNetEvent('chop:server:catalogAdd', function(name, value)
  local src = source
  if not isAdmin(src) then logSuspicious(src, 'adicionar modelo'); return end
  -- SEM throttle aqui: este evento NÃO grava nada; o save real acontece no
  -- catalogProbe (com seu próprio throttle). O throttle duplo descartava o
  -- probe (~200ms depois) em silêncio — por isso o ADICIONAR "não fazia nada".
  local nm = tostring(name or ''):lower():match('^%s*([%w_%-]+)%s*$')
  local v = tonumber(value)
  -- valor OPCIONAL: vazio/inválido usa o valor padrão (definido no catalogProbe)
  if not nm or #nm < 2 or (v and (v < 0 or v > 10000000)) then
    TriggerClientEvent('chop:client:adminResult', src, false, 'Informe um spawn name válido.')
    return
  end
  v = v and math.floor(v) or nil
  if Cfg.vehicles.values[nm] then
    TriggerClientEvent('chop:client:adminResult', src, false, ('%s já está no catálogo — edite o valor na lista.'):format(nm))
    return
  end
  TriggerClientEvent('chop:client:modelProbe', src, { name = nm, value = v })
end)

RegisterNetEvent('chop:server:catalogProbe', function(d)
  local src = source
  if not isAdmin(src) then return end
  -- (sem throttle: o painel envia vários saves seguidos — ex. SALVAR AJUSTES
  --  grava general + economy — e o throttle descartava o 2º em silêncio)
  local nm = d and d.name
  if type(nm) ~= 'string' or not nm:match('^[%w_%-]+$') then return end
  if not d.exists then
    TriggerClientEvent('chop:client:adminResult', src, false, ('Modelo %s NÃO existe neste servidor (confira o spawn name).'):format(nm))
    return
  end
  local cls = tonumber(d.class) or -1
  -- VALOR PADRÃO POR CATEGORIA (faixa 1–1.500.000): modelo novo entra com valor
  -- coerente com a classe dele (tabela abaixo), ou o padrão se desconhecido
  local VALUE_BY_CLASS = {
    [0] = 35000, [1] = 30000, [2] = 40000, [3] = 35000, [4] = 38000,  -- compacto/sedan/suv/cupê/músculo
    [5] = 45000, [6] = 42000, [7] = 300000, [8] = 15000,             -- clássico/esportivo/super/moto
    [9] = 45000, [10] = 50000, [11] = 40000, [12] = 35000,           -- offroad/industrial/utility/van
    [13] = 4000, [14] = 120000, [15] = 400000, [16] = 600000,        -- bicicleta/barco/helicóptero/avião
    [17] = 25000, [18] = 0, [19] = 0, [20] = 30000,                  -- serviço/emergência/militar/comercial
    [21] = 0, [22] = 200000,                                         -- trem/fórmula
  }
  local baseDef = (cls >= 0 and VALUE_BY_CLASS[cls]) or tonumber(Cfg.vehicles.default) or 25000
  local v = clampNum(tonumber(d.value) or baseDef, 1, 1500000, baseDef)
  Cfg.vehicles.values[nm] = { value = math.floor(v), enabled = true, cat = CLASS_CAT[cls] or '', auto = true }
  Persist.save(Cfg)
  VCS.logEvent(src, ('ADICIONOU veículo ao catálogo: %s · categoria %s · valor $%d'):format(nm, CLASS_CAT[cls] or 'outros', math.floor(v)))
  TriggerClientEvent('chop:client:adminData', src, Cfg)
  TriggerClientEvent('chop:client:adminResult', src, true,
    ('%s adicionado · categoria %s · $%d'):format(nm, CLASS_CAT[cls] or 'outros', math.floor(v)))
end)

-- AFINADORES in-game (/tocha, /tochalive, /partepos): salvam no data.json
RegisterNetEvent('chop:server:cfgTool', function(what, payload)
  local src = source
  if not isAdmin(src) then
    logSuspicious(src, 'salvar pose (' .. tostring(what) .. ')')
    notify(src, '~r~Sem permissão para salvar poses do desmanche.')
    return
  end
  -- (sem throttle: o painel envia vários saves seguidos — ex. SALVAR AJUSTES
  --  grava general + economy — e o throttle descartava o 2º em silêncio)
  local num = function(v, def) local n = tonumber(v); return n or def end
  if what == 'torchOffset' and type(payload) == 'table' then
    Cfg.tools = type(Cfg.tools) == 'table' and Cfg.tools or {}
    Cfg.tools.torch = type(Cfg.tools.torch) == 'table' and Cfg.tools.torch or {}
    Cfg.tools.torch.offset = { x = num(payload.x, 0.06), y = num(payload.y, -0.23), z = num(payload.z, -0.18),
      rx = num(payload.rx, -62), ry = num(payload.ry, 28), rz = num(payload.rz, 372) }
    notify(src, '~g~Pose do MAÇARICO salva!')
  elseif what == 'torchCutOffset' and type(payload) == 'table' then
    -- v2.4.42: pose do maçarico DURANTE o corte (nas duas mãos, bico pra frente)
    Cfg.tools = type(Cfg.tools) == 'table' and Cfg.tools or {}
    Cfg.tools.torch = type(Cfg.tools.torch) == 'table' and Cfg.tools.torch or {}
    Cfg.tools.torch.cutOffset = { x = num(payload.x, -0.04), y = num(payload.y, 0.12), z = num(payload.z, 0.02),
      rx = num(payload.rx, 0), ry = num(payload.ry, 0), rz = num(payload.rz, 0) }
    notify(src, '~g~Pose do MAÇARICO NO CORTE salva!')
  elseif what == 'partsPose' and type(payload) == 'table' and payload.key then
    Cfg.partsPose = type(Cfg.partsPose) == 'table' and Cfg.partsPose or {}
    local poseOne = {
      x = num(payload.x, 0.42), y = num(payload.y, 0.08), z = num(payload.z, 0.12),
      rx = num(payload.rx, 0), ry = num(payload.ry, 0), rz = num(payload.rz, 90), sc = num(payload.sc, 0.85) }
    Cfg.partsPose[payload.key] = poseOne
    if payload.allDoors then
      -- PORTA: mesma pose para as 4 portas
      for _, dk in ipairs({ 'd0', 'd1', 'd2', 'd3' }) do Cfg.partsPose[dk] = poseOne end
    end
    notify(src, ('~g~Pose da PEÇA (%s) salva!'):format(payload.key))
  elseif what == 'engineHandPose' and type(payload) == 'table' then
    -- pose do MOTOR NA MÃO (carry_box)
    Cfg.engineHandPose = {
      x = num(payload.x, 0.10), y = num(payload.y, 0.15), z = num(payload.z, 0.30),
      rx = num(payload.rx, -135), ry = num(payload.ry, 290), rz = num(payload.rz, 0), sc = num(payload.sc, 0.8) }
    notify(src, '~g~Pose do MOTOR NA MÃO salva!')
  elseif what == 'wheelAxleSwap' and type(payload) == 'table' and type(payload.model) == 'string' then
    -- v2.4.53: troca de EIXO meio<->traseira por modelo (/rodaxle do dono)
    local mdl = payload.model:match('^%s*([%w_%-]+)%s*$')
    if mdl and #mdl <= 64 then
      Cfg.wheelAxleSwap = type(Cfg.wheelAxleSwap) == 'table' and Cfg.wheelAxleSwap or {}
      local key = mdl:lower()
      if payload.on then Cfg.wheelAxleSwap[key] = true else Cfg.wheelAxleSwap[key] = nil end
      if payload.on then
        notify(src, ('~g~EIXO MEIO<->TRASEIRA trocado para %s!'):format(key))
      else
        notify(src, ('~y~Troca de eixo APAGADA para %s'):format(key))
      end
    end
  else
    return
  end
  local saveOk, saved = pcall(Persist.save, Cfg)
  if not saveOk or saved ~= true then
    notify(src, '~r~Falha ao gravar a pose no data.json; avise um administrador.')
    print(('^1[VCS] cfgTool(%s): falha ao gravar data/data.json (pedido por %s).^7'):format(tostring(what), GetPlayerName(src) or '?'))
    return
  end
  VCS.logEvent(src, 'SALVOU pose in-game: ' .. tostring(what))
  -- Poses são GLOBAIS: envia para todos os players online (sem isso, quem ajusta
  -- fora de sessão continua lendo a pose antiga ao reabrir o afinador).
  local toolsCfg = { partsPose = Cfg.partsPose, engineHandPose = Cfg.engineHandPose,
    torchOffset = (Cfg.tools and Cfg.tools.torch and Cfg.tools.torch.offset) or nil,
    torchCutOffset = (Cfg.tools and Cfg.tools.torch and Cfg.tools.torch.cutOffset) or nil }
  for _, playerId in ipairs(GetPlayers()) do
    local pid = tonumber(playerId)
    if pid then TriggerClientEvent('chop:client:stepCfg', pid, { toolsCfg = toolsCfg }) end
  end
end)

RegisterNetEvent('chop:server:catalogRestore', function()
  local src = source
  if not isAdmin(src) then logSuspicious(src, 'restaurar catálogo'); return end
  -- (sem throttle: o painel envia vários saves seguidos — ex. SALVAR AJUSTES
  --  grava general + economy — e o throttle descartava o 2º em silêncio)
  Cfg.vehicles.values = {}
  seedCatalog()
  Persist.save(Cfg)
  TriggerClientEvent('chop:client:adminData', src, Cfg)
  TriggerClientEvent('chop:client:adminResult', src, true, 'Catálogo restaurado para os valores iniciais.')
end)

-- ---------------------------------------------------------------
-- Catálogo automático + CATEGORIAS. Adaptável à base do servidor — ordem de fontes:
--   1) QBCore  (exports qb-core: GetCoreObject().Shared.Vehicles)
--   2) Qbox    (exports qbx-core: GetCoreObject/GetQBXObject/GetSharedObject)
--   3) ESX     (exports es-extended: getSharedObject + GetVehicles, se existir)
--   4) ESX     (arquivo esx_vehicleshop config/vehicles.lua, fallback clássico)
--   5) vRP     (arquivos cfg/*vehicle* do recurso vrp — varredura best-effort)
--   6) GetAllVehicleModels (se a native existir nesta build)
--   7) lista semente + adição manual
-- ---------------------------------------------------------------
local function runLuaFile(res, path)
  local ok, src = pcall(LoadResourceFile, res, path)
  if not ok or type(src) ~= 'string' or src == '' then return nil end
  -- sandbox: chamadas desconhecidas viram no-op, para parsear config de terceiros
  local env = setmetatable({ Config = {} }, { __index = function() return function() end end })
  local fn = load(src, '@' .. res .. ':' .. path, 't', env)
  if not fn then return nil end
  pcall(fn)
  return env
end

local function collectQbShared(obj, label)
  local V = type(obj) == 'table' and obj.Shared or nil
  V = type(V) == 'table' and V.Vehicles or nil
  if type(V) ~= 'table' then return nil end
  local out = {}
  for model, data in pairs(V) do
    local m = tostring(model):lower()
    if m:match('^[%w_%-]+$') then
      out[m] = {
        price = (type(data) == 'table' and tonumber(data.price)) or nil,
        cat = (type(data) == 'table' and tostring(data.category or ''):lower()) or '',
      }
    end
  end
  if next(out) == nil then return nil end
  return out, label
end

local function applyList(list, label)
  local added = 0
  for m, info in pairs(list) do
    if m:match('^[%w_%-]+$') then
      local cur = Cfg.vehicles.values[m]
      if not cur then
        Cfg.vehicles.values[m] = { value = math.floor(info.price or Cfg.vehicles.default), enabled = true, cat = info.cat or '' }
        added = added + 1
      elseif cur.cat == nil or cur.cat == '' then
        cur.cat = info.cat or cur.cat -- categoriza modelos cadastrados sem categoria
      end
    end
  end
  local total = 0
  for _ in pairs(Cfg.vehicles.values) do total = total + 1 end
  Persist.save(Cfg)
  print(('^2[VCS] Catálogo sincronizado via %s: %d novos · total %d (com categorias)^7'):format(label, added, total))
  return true
end

local function syncCatalog()
  -- 1) QBCore
  local ok, obj = pcall(function() return exports['qb-core']:GetCoreObject() end)
  local list, label
  if ok and type(obj) == 'table' then list, label = collectQbShared(obj, 'QBCore (qb-core)') end
  -- 2) Qbox
  if not list then
    for _, fn in ipairs({ 'GetCoreObject', 'GetQBXObject', 'GetSharedObject' }) do
      local ok2, obj2 = pcall(function() return exports['qbx_core'][fn]() end)
      if ok2 and type(obj2) == 'table' then
        list, label = collectQbShared(obj2, 'Qbox (qbx_core)')
        if list then break end
      end
    end
  end
  -- 3) ESX via shared object
  if not list then
    local ok3, esx = pcall(function() return exports['es_extended']:getSharedObject() end)
    if ok3 and type(esx) == 'table' and type(esx.GetVehicles) == 'function' then
      local ok4, vl = pcall(esx.GetVehicles, esx)
      if ok4 and type(vl) == 'table' then
        local out = {}
        for _, v in ipairs(vl) do
          if type(v) == 'table' and type(v.model) == 'string' then
            out[v.model:lower()] = { price = tonumber(v.price), cat = v.category and tostring(v.category):lower() or '' }
          end
        end
        if next(out) then list, label = out, 'ESX (es_extended)' end
      end
    end
  end
  -- 4) ESX clássico via arquivo do vehicleshop
  if not list then
    local env = runLuaFile('esx_vehicleshop', 'config/vehicles.lua')
    local V = env and env.Config and env.Config.Vehicles
    if type(V) == 'table' then
      local out = {}
      for _, v in ipairs(V) do
        if type(v) == 'table' and type(v.model) == 'string' then
          out[v.model:lower()] = { price = tonumber(v.price), cat = v.category and tostring(v.category):lower() or '' }
        end
      end
      if next(out) then list, label = out, 'ESX (esx_vehicleshop)' end
    end
  end
  -- 5) vRP: varredura best-effort nos cfg de veículos
  if not list then
    for _, res in ipairs({ 'vrp', 'vrpex' }) do
      for _, path in ipairs({ 'cfg/vehicles.lua', 'cfg/vehicle_shop.lua', 'cfg/veh_shop.lua', 'modules/vehicle_shop.lua' }) do
        local env = runLuaFile(res, path)
        if env then
          local out = {}
          for _, t in pairs(env) do
            if type(t) == 'table' then
              for k, v in pairs(t) do
                if type(k) == 'string' and k:match('^[%w_%-]+$') and #k >= 2 then
                  local price = (type(v) == 'table' and (tonumber(v.price) or tonumber(v[1]))) or (type(v) == 'number' and v or nil)
                  out[k:lower()] = { price = price, cat = '' }
                end
              end
            end
          end
          if next(out) then list, label = out, res .. ' (' .. path .. ')'; break end
        end
      end
      if list then break end
    end
  end
  if list then return applyList(list, label) end

  -- 6) GetAllVehicleModels (última enumeração nativa)
  local ok2, all = pcall(function() return GetAllVehicleModels() end)
  if not ok2 or type(all) ~= 'table' or #all == 0 then
    print('^3[VCS] Sem fonte de enumeração nesta build (QBCore ausente e GetAllVehicleModels indisponível) — catálogo mantém lista atual; adicione modelos manualmente no painel.^7')
    return false
  end
  local seen, added, removed = {}, 0, 0
  for _, name in ipairs(all) do
    name = tostring(name):lower()
    if name ~= '' and not seen[name] then
      seen[name] = true
      local cls = GetVehicleClassFromName and GetVehicleClassFromName(name) or -1
      -- exclui aeronaves (15/16), embarcações (14) e trens (21): fluxo terrestre
      if cls ~= 14 and cls ~= 15 and cls ~= 16 and cls ~= 21 then
        if not Cfg.vehicles.values[name] then
          Cfg.vehicles.values[name] = { value = Cfg.vehicles.default, enabled = true } -- valor de exemplo
          added = added + 1
        end
      end
    end
  end
  for m in pairs(Cfg.vehicles.values) do
    if not seen[m] then Cfg.vehicles.values[m] = nil; removed = removed + 1 end
  end
  if added > 0 or removed > 0 then
    Persist.save(Cfg)
    print(('^2[VCS] Catálogo sincronizado: %d novos veículos (valor de exemplo %s) · %d removidos · total %d^7')
      :format(added, tostring(Cfg.vehicles.default), removed, (function() local n=0 for _ in pairs(Cfg.vehicles.values) do n=n+1 end return n end)()))
  end
  return true
end

-- ---------------------------------------------------------------
-- ADD-ONS: varredura de veículos (nativos + recursos do servidor)
-- - GetAllVehicleModels: captura modelos registrados (inclui addons iniciados)
-- - Scan de stream/: lê .yft/.ydr dos resources para estimar complexidade (tamanho)
-- - Valor heurístico: base por classe GTA + fator pelo tamanho do modelo 3D
-- - Sem spam de arquivos: só atualiza data/data.json (único arquivo)
-- ---------------------------------------------------------------
local _streamSizeCache = {} -- [modelName] = bytes (maior yft/ydr encontrado)
local _streamScanAt = 0

local CLASS_BASE_VALUE = {
  [0]=12000,[1]=15000,[2]=20000,[3]=25000,[4]=22000,[5]=35000,[6]=45000,[7]=80000,
  [8]=15000,[9]=18000,[10]=15000,[11]=12000,[12]=14000,[13]=2000,[17]=20000,[18]=20000,[19]=30000,[20]=18000,
}

local function estimateVehicleValue(cls, sizeBytes, fallback)
  local base = CLASS_BASE_VALUE[tonumber(cls) or -1] or tonumber(fallback) or (Cfg.vehicles.default or 25000)
  local sz = tonumber(sizeBytes) or 0
  if sz > 0 then
    -- fator por tamanho do modelo (proxy de complexidade 3D): 1.0 até 2MB, cresce suave até ~2.2x
    local mb = sz / (1024 * 1024)
    local factor = 1.0
    if mb > 2 then factor = 1.0 + math.min(1.2, (mb - 2) * 0.04) end
    base = math.floor(base * factor)
  end
  -- arredonda para 500
  base = math.floor((base + 250) / 500) * 500
  if base < 500 then base = 500 end
  if base > 5000000 then base = 5000000 end
  return base
end

local function scanResourceStreamFiles(force)
  local now = os.time()
  if not force and (now - _streamScanAt) < 600 then return _streamSizeCache end
  _streamScanAt = now
  local cache = {}
  local num = (type(GetNumResources) == 'function') and GetNumResources() or 0
  for i = 0, num - 1 do
    local okR, resName = pcall(GetResourceByFindIndex, i)
    if okR and type(resName) == 'string' and resName ~= '' then
      local okS, state = pcall(GetResourceState, resName)
      if okS and state == 'started' then
        local okP, resPath = pcall(GetResourcePath, resName)
        if okP and type(resPath) == 'string' and resPath ~= '' then
          local streamDir = resPath .. '/stream'
          -- Windows: dir /b /s; Linux: find
          local cmd = nil
          local sep = package.config:sub(1,1)
          if sep == '\\' then
            cmd = 'dir /b /s "' .. streamDir:gsub('/', '\\') .. '\\*.yft" "' .. streamDir:gsub('/', '\\') .. '\\*.ydr" 2>nul'
          else
            cmd = 'find "' .. streamDir .. '" -type f \\( -iname "*.yft" -o -iname "*.ydr" \\) 2>/dev/null'
          end
          local okPop, pipe = pcall(io.popen, cmd)
          if okPop and pipe then
            for line in pipe:lines() do
              if type(line) == 'string' and line ~= '' then
                local fname = line:match('([^\\/]+)$') or line
                local model = fname:match('^(.-)%.yft$') or fname:match('^(.-)%.ydr$')
                if model and #model >= 2 then
                  model = model:lower():gsub('%+hi$', ''):gsub('_hi$', '')
                  if model:match('^[%w_%-]+$') then
                    local sz = 0
                    local okF, f = pcall(io.open, line, 'rb')
                    if okF and f then
                      local okSz, szz = pcall(function() return f:seek('end') end)
                      if okSz and type(szz) == 'number' then sz = szz end
                      pcall(f.close, f)
                    end
                    if sz > (cache[model] or 0) then cache[model] = sz end
                  end
                end
              end
            end
            pcall(pipe.close, pipe)
          end
        end
      end
    end
  end
  _streamSizeCache = cache
  local n = 0; for _ in pairs(cache) do n = n + 1 end
  print(('^2[VCS] Scan de addons: %d modelos de stream encontrados (heurística 3D por tamanho).^7'):format(n))
  return cache
end

local function mergeEnumeration()
  if not Cfg or not Cfg.vehicles or not Cfg.vehicles.values then return 0 end
  local ok2, all = pcall(GetAllVehicleModels)
  if not ok2 or type(all) ~= 'table' or #all == 0 then return 0 end
  local sizeCache = _streamSizeCache
  local seen, added, repriced = {}, 0, 0
  for _, nm in ipairs(all) do
    nm = tostring(nm):lower()
    if nm ~= '' and not seen[nm] then
      seen[nm] = true
      local cls = -1
      if GetVehicleClassFromName then
        pcall(function() cls = GetVehicleClassFromName(nm) or -1 end)
      end
      if cls ~= 14 and cls ~= 15 and cls ~= 16 and cls ~= 21 then
        local sz = sizeCache[nm]
        if not Cfg.vehicles.values[nm] then
          local val = estimateVehicleValue(cls, sz, Cfg.vehicles.default)
          Cfg.vehicles.values[nm] = { value = val, enabled = true, cat = CLASS_CAT[cls] or '', auto = true }
          added = added + 1
        else
          local cur = Cfg.vehicles.values[nm]
          -- atualiza valor heurístico só para entradas auto que ainda estão no default
          if cur.auto and tonumber(cur.value) == tonumber(Cfg.vehicles.default) and sz then
            local val = estimateVehicleValue(cls, sz, Cfg.vehicles.default)
            if val ~= cur.value then cur.value = val; repriced = repriced + 1 end
          end
          if (cur.cat == nil or cur.cat == '') and CLASS_CAT[cls] then cur.cat = CLASS_CAT[cls] end
        end
      end
    end
  end
  if added > 0 or repriced > 0 then
    Persist.save(Cfg)
    print(('^2[VCS] ADD-ONS/veículos: %d novos, %d reprecificados (heurística classe+tamanho 3D) · total %d^7')
      :format(added, repriced, (function() local n=0 for _ in pairs(Cfg.vehicles.values) do n=n+1 end return n end)()))
  end
  return added
end

-- ---------------------------------------------------------------
-- Boot
-- ---------------------------------------------------------------
AddEventHandler('onResourceStart', function(res)
  if res ~= RES then return end
  Cfg = Persist.load()
  Cfg.logsArr = type(Cfg.logsArr) == 'table' and Cfg.logsArr or {}
  migrate()
  migrateFacs()
  seedCatalog()
  Cfg.catalogSync = syncCatalog() -- runtime: indicador para o painel
  mergeEnumeration() -- ADD-ONs: captura TAMBÉM quando há QBCore/ESX
  pcall(scanResourceStreamFiles, true) -- scan stream/ para heurística de valor por tamanho 3D
  mergeEnumeration() -- reaplica valores com o cache de tamanho
  buildModelHashIndex() -- índice hash→nome para validação server-side
  -- v2.4.2 CATÁLOGO COMPLETO: importa os 1900+ modelos da concessionária +
  -- addons (config_catalogo.lua). Nunca sobrescreve o que o admin já ajustou.
  do
    local okI, nImp = pcall(importCatalogoFixo)
    if okI and (tonumber(nImp) or 0) > 0 then
      Cfg.catalogSync = syncCatalog()
      print(('^2[VCS] Catálogo completo importado: +%d modelos (total %d).^7'):format(nImp, (function() local c=0 for _ in pairs(Cfg.vehicles.values) do c=c+1 end return c end)()))
    end
  end
  -- SÓ REGRAVA se o arquivo estava ausente/inválido: nunca clobber um
  -- data.json VÁLIDO no boot (evita perder config em corrida de escrita)
  if not Persist.loadedOk() or LoadResourceFile(RES, 'data/data.json') == nil then
    Persist.save(Cfg) -- primeira execução / arquivo corrompido
  end
  local nPoints, nModels = 0, 0
  for _, d in ipairs(VCS.POINTS) do if Cfg.points[d.id] then nPoints = nPoints + 1 end end
  for _ in pairs(Cfg.vehicles.values) do nModels = nModels + 1 end
  print(('^2[VCS] VOID CHOP SHOP v2.0.0 · modo %s · pontos %d/%d · veículos %d · recurso %s^7'):format(
    VCS.Framework.mode, nPoints, #VCS.POINTS, nModels, Cfg.enabled and 'ATIVO' or 'INATIVO'))
end)

-- ADD-ONs podem streamar DEPOIS do boot (packs de veículos) — varre sempre
CreateThread(function()
  local tick = 0
  while true do
    Wait(30000)
    tick = tick + 1
    if Cfg and Cfg.vehicles and next(Cfg.vehicles.values) ~= nil then
      if tick % 20 == 0 then pcall(scanResourceStreamFiles, true) end -- ~10 min
      pcall(mergeEnumeration)
    end
  end
end)

-- Salvamento diário às 16:50 (10 min antes do restart 17:00) — arquivo único, sem spam
CreateThread(function()
  local lastDay = nil
  while true do
    Wait(20000)
    if Cfg and Persist and Persist.save then
      local t = os.date('*t')
      local dayKey = string.format('%04d-%02d-%02d', t.year, t.month, t.day)
      if t.hour == 16 and t.min == 50 and lastDay ~= dayKey then
        local ok, err = pcall(Persist.save, Cfg)
        if ok then
          lastDay = dayKey
          print('^2[VCS] Salvamento automático 16:50 executado (data/data.json).^7')
        else
          print('^1[VCS] Falha no salvamento 16:50: ' .. tostring(err) .. '^7')
        end
      end
    end
  end
end)

-- Quando um player entra/recarrega o job, garante que recebe as zonas atualizadas
-- (cobre quem se conectou depois do admin adicionar membros, ou reconectou).
AddEventHandler('QBCore:Server:PlayerLoaded', function()
  local src = tonumber(source)
  if src then TriggerClientEvent('chop:client:zones', src, { facs = buildFacsFor(src) }) end
end)

AddEventHandler('QBCore:Server:JobUpdate', function(src)
  src = tonumber(src)
  if src then TriggerClientEvent('chop:client:zones', src, { facs = buildFacsFor(src) }) end
end)

AddEventHandler('QBCore:Server:DutyUpdate', function(src)
  src = tonumber(src)
  if src then TriggerClientEvent('chop:client:zones', src, { facs = buildFacsFor(src) }) end
end)

-- DEBUG temporário: /chopdebug — mostra idents e status de membro por fac
RegisterCommand('chopdebug', function(src)
  if src <= 0 then return end
  local lines = {}
  local pIdents = VCS.playerIdents(src)
  local job, jlabel, jfw = VCS.job(src)
  local gang, glabel, gfw = nil, nil, nil
  if VCS.gang then gang, glabel, gfw = VCS.gang(src) end
  lines[#lines+1] = ('src=%s'):format(tostring(src))
  lines[#lines+1] = ('job=%s (%s) fw=%s'):format(tostring(job), tostring(jlabel), tostring(jfw))
  lines[#lines+1] = ('gang=%s (%s) fw=%s'):format(tostring(gang), tostring(glabel), tostring(gfw))
  for _, idt in ipairs(pIdents) do
    lines[#lines+1] = ('ident: %s'):format(tostring(idt))
  end
  for fid, f in pairs(Cfg.facs or {}) do
    local ok = VCS.facMember(src, fid)
    lines[#lines+1] = ('fac=%s allowed=%s job=%s gang=%s members=%s'):format(
      tostring(fid), tostring(ok), tostring(f.job), tostring(f.gang),
      tostring(type(f.members)=='table' and #f.members or 0))
  end
  local out = table.concat(lines, '\n')
  -- salva em temp (fácil de acessar) e no data do resource
  local f1 = io.open('C:/Users/skate/AppData/Local/Temp/chopdebug.txt', 'w')
  if f1 then f1:write(out .. '\n'); f1:close() end
  local resPath = GetResourcePath(GetCurrentResourceName())
  local fpath = resPath .. '/data/chopdebug.txt'
  local f2 = io.open(fpath, 'w')
  if f2 then f2:write(out .. '\n'); f2:close() end
  print('^3[CHOP DEBUG]\n' .. out .. '^7')
  print('^3[CHOP DEBUG] salvo em: C:/Users/skate/AppData/Local/Temp/chopdebug.txt e ' .. tostring(fpath) .. '^7')
  TriggerClientEvent('chat:addMessage', src, { args = { '^3[CHOP DEBUG]', 'Salvo. Me avisa que eu leio.' } })
end, false)
