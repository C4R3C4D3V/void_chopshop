-- =====================================================================
-- VOID CHOP SHOP — ANTI-DUPE (v2.3.2)
-- Adaptação NATIVA da lógica anti-dupe do CHOPSHOP (cópia
-- licenciada do dono, mecânica legível em plugins/server/custom.lua),
-- reconstruída para a bridge standalone do void_chopshop:
--   1) dono do veículo (ou alt da MESMA License) não pode iniciar
--   2) veículo detido/pátio (Arrest/PatioArrest) bloqueado
--   3) veículo de ALUGUEL (Rental futuro) bloqueado
--   4) cooldown por PLACA (persistente no data.json, 0 = desligado)
-- Degradação graciosa: sem oxmysql/creative as checagens de banco são
-- puladas (o desmanche continua funcionando — só sem as travas de DB).
-- =====================================================================
local AD = {
  blockSameAccount = true,   -- tratar mesma License como a mesma pessoa
  blockRental = true,        -- aluguel nunca é desmanchado
  plateCooldown = 0,         -- segundos pra desmanchar a MESMA placa de novo (0 = off, 86400 = 24h)
  logConsole = true,
}

VCS = VCS or {}
VCS.AntiDupe = {}

-- ── DB (oxmysql): acesso tolerante ─────────────────────────────────
local dbWarned = false
local function dbQuery(sql, params)
  local ok, ox = pcall(function() return exports.oxmysql end)
  if not ok or not ox then
    if not dbWarned then
      dbWarned = true
      if AD.logConsole then print('^3[VCS][ANTIDUPE] oxmysql indisponível — checagens de banco desligadas.^7') end
    end
    return nil
  end
  local okR, rows = pcall(function()
    if ox.executeSync then return ox:executeSync(sql, params) end
    if ox.execute then
      local done = nil
      ox:execute(sql, params, function(r) done = r end)
      local t0 = GetGameTimer()
      while done == nil and GetGameTimer() - t0 < 3000 do Wait(10) end
      return done
    end
  end)
  if okR and type(rows) == 'table' then return rows end
  return nil
end

local function formatPlate(plate)
  return tostring(plate or ''):gsub('%s+', ''):upper()
end

-- ── License (conta) do passaporte — online ou offline ──────────────
local licenseCache = {}
local function getLicense(passport)
  passport = tonumber(passport)
  if not passport then return nil end
  local cached = licenseCache[passport]
  if cached and cached.expire > os.time() then return cached.license end
  local license
  local ok, result = pcall(function() return vRP.License(passport) end)
  if ok and result and result ~= 0 and result ~= '' then license = tostring(result) end
  if not license then
    local rows = dbQuery('SELECT License FROM characters WHERE id = ? LIMIT 1;', { passport })
    local row = rows and rows[1]
    license = row and row.License and tostring(row.License) or nil
  end
  licenseCache[passport] = { license = license, expire = os.time() + 300 }
  return license
end

local function getPassport(src)
  local ok, id = pcall(function() return vRP.Passport(src) end)
  if ok and id then return tonumber(id) end
  -- fallback: bridge do próprio recurso
  if VCS.Framework and VCS.Framework.getUserId then
    local ok2, uid = pcall(VCS.Framework.getUserId, src)
    if ok2 and uid then return tonumber(uid) end
  end
  return nil
end

-- true quando os dois passaportes são a mesma pessoa (personagem ou conta)
local function isSamePerson(pa, pb)
  pa, pb = tonumber(pa), tonumber(pb)
  if not pa or not pb then return false end
  if pa == pb then return true, 'mesmo personagem' end
  if not AD.blockSameAccount then return false end
  local la, lb = getLicense(pa), getLicense(pb)
  if la and lb and la == lb then return true, 'mesma conta (alt)' end
  return false
end

-- ── Cooldown por placa (persistente) ───────────────────────────────
local function getCooldownMap()
  local cfg = VCS.Persist and VCS.Persist.load() or {}
  return (type(cfg.desmanchePlates) == 'table' and cfg.desmanchePlates) or {}
end

local function saveCooldownMap(map)
  local cfg = (VCS.Persist and VCS.Persist.load()) or {}
  cfg.desmanchePlates = map
  if VCS.Persist and VCS.Persist.save then pcall(VCS.Persist.save, cfg) end
end

local function getPlateCooldown(plate)
  if AD.plateCooldown <= 0 then return 0 end
  local choppedAt = tonumber(getCooldownMap()[formatPlate(plate)] or 0) or 0
  local remaining = (choppedAt + AD.plateCooldown) - os.time()
  return remaining > 0 and remaining or 0
end

local function setPlateCooldown(plate)
  if AD.plateCooldown <= 0 then return end
  local map = getCooldownMap()
  for p, t in pairs(map) do
    if (tonumber(t) or 0) + AD.plateCooldown < os.time() then map[p] = nil end
  end
  map[formatPlate(plate)] = os.time()
  saveCooldownMap(map)
end

-- ── VALIDAÇÃO DE INÍCIO (chamada pelo startPrep) ───────────────────
-- retorno: ok (bool), mensagem (string, nil quando ok)
function VCS.AntiDupe.validateStart(src, plate)
  plate = formatPlate(plate)
  if plate == '' then return true end
  local passport = getPassport(src)
  local rows = dbQuery('SELECT * FROM vehicles WHERE Plate = ? LIMIT 1;', { plate })
  local row = rows and rows[1]
  local owner = row and tonumber(row.Passport) or nil

  -- 1) detido/pátio/aluguel (só para veículo registrado)
  if row then
    local arrest = tonumber(row.Arrest) or 0
    local patio = tonumber(row.PatioArrest) or 0
    if arrest > 0 or patio > 0 then
      return false, '~r~Este veículo está DETIDO e não pode ser desmanchado!'
    end
    local rental = tonumber(row.Rental) or 0
    if AD.blockRental and rental > os.time() then
      return false, '~r~Este veículo é ALUGADO e não pode ser desmanchado!'
    end
  end

  -- 2) cooldown da placa
  local remaining = getPlateCooldown(plate)
  if remaining > 0 then
    return false, ('~r~Esse veículo já foi desmanchado. Aguarde ~w~%d~r~ minutos.'):format(math.ceil(remaining / 60))
  end

  -- v2.4.1: BOTÕES LIGA/DESLIGA no chopadmin (general.ownerBlock /
  -- general.npcBlock) — DESLIGADO mantém aluguel/cooldown, mas deixa
  -- dono/FAC/GRINGO serem desmanchados
  do
    local gCfg = VCS.Persist and VCS.Persist.load() or {}
    local gT = (type(gCfg) == 'table' and gCfg.general) or {}
    if gT.ownerBlock == false and gT.npcBlock ~= true then return true end
  end
  -- 3) o dono (ou alt) não inicia o desmanche do próprio carro
  if owner and passport and isSamePerson(passport, owner) then
    if AD.logConsole then
      print(('^3[VCS][ANTIDUPE] %s (passaporte %s) bloqueado: desmanche do PRÓPRIO veículo (placa %s, dono %s)^7')
        :format(GetPlayerName(src) or '?', tostring(passport), plate, tostring(owner)))
    end
    return false, '~r~Você não pode desmanchar um veículo da sua própria conta.'
  end
  -- 4) v2.4.1 (decisão do dono): veículo da FAC (work='true' na tabela
  -- vehicles) JAMAIS é desmanchado — é o carro de trabalho da fac
  local workCol = tostring((row and row.work) or ''):lower()
  if workCol == 'true' then
    if AD.logConsole then
      print(('^3[VCS][ANTIDUPE] %s bloqueado: veículo da FAC/TRABALHO (placa %s)^7')
        :format(GetPlayerName(src) or '?', plate))
    end
    return false, '~r~Este veículo é da FAC — não pode ser desmanchado.'
  end
  -- 5) v2.4.1 (decisão do dono): BLOQUEIO DE GRINGO (NPC do GTA V) —
  -- placa SEM dono na tabela vehicles = veículo de NPC; botão no chopadmin
  if not row then
    local gCfg2 = VCS.Persist and VCS.Persist.load() or {}
    local gT2 = (type(gCfg2) == 'table' and gCfg2.general) or {}
    if gT2.npcBlock == true then
      if AD.logConsole then
        print(('^3[VCS][ANTIDUPE] %s bloqueado: veículo de GRINGO/NPC (placa %s)^7')
          :format(GetPlayerName(src) or '?', plate))
      end
      return false, '~r~Veículo de GRINGO (NPC) — desmanche bloqueado pelo admin.'
    end
  end

  return true
end

-- marca o cooldown quando o desmanche é AUTORIZADO (início da sessão)
function VCS.AntiDupe.markChopped(plate)
  setPlateCooldown(plate)
end

if AD.logConsole then print('^2[VCS] ANTI-DUPE carregado (dono/alt · detido · aluguel · cooldown por placa)^7') end
