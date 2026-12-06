--------------------------------------------------------------------
-- VOID CHOP SHOP v2.0.0 — persistência (server): data/data.json
-- Escrita segura, backup .bak antes de sobrescrever, validação,
-- valores padrão e recuperação de JSON inválido.
--------------------------------------------------------------------
local RES = GetCurrentResourceName()
VCS_PERSIST = VCS_PERSIST or {} -- global: carregado antes de server/main.lua via fxmanifest

-- proteção: se o arquivo salvo tem uma LISTA onde o padrão é um OBJETO
-- (ex.: points virou [] por um save ruim), mantém os padrões
local function isArray(t)
  if type(t) ~= 'table' then return false end
  local n = 0
  for k in pairs(t) do
    if type(k) ~= 'number' then return false end
    n = n + 1
  end
  return n == #t
end

local function deepMerge(base, over)
  if type(over) ~= 'table' then return base end
  local out = {}
  for k, v in pairs(base) do out[k] = v end
  for k, v in pairs(over) do
    if type(v) == 'table' and type(base[k]) == 'table' then
      if isArray(v) and not isArray(base[k]) then
        out[k] = base[k] -- lista no lugar de objeto: descarta o salvo ruim
      else
        out[k] = deepMerge(base[k], v)
      end
    else out[k] = v end
  end
  return out
end

-- Carrega o ficheiro; inválido/inexistente → padrões (não sobrescreve dados válidos)
-- INVÁLIDO: o conteúdo é GUARDADO em data.json.corrupt (nada é perdido de novo)
local LAST_LOAD_OK = true -- runtime: o boot não regrava por cima de arquivo válido
function VCS_PERSIST.load()
  local raw = LoadResourceFile(RES, 'data/data.json')
  if raw and raw ~= '' then
    local ok, data = pcall(json.decode, raw)
    if ok and type(data) == 'table' then
      LAST_LOAD_OK = true
      -- migração simples de versões: chaves novas ganham valor padrão
      local merged = deepMerge(VCS.Defaults, data)
      -- Migra XP individual legado para um único total compartilhado por fac.
      -- A soma representa a contribuição histórica dos membros e só ocorre
      -- quando ainda não existe um total compartilhado salvo para aquela chave.
      merged.facXp = type(merged.facXp) == 'table' and merged.facXp or {}
      local migratedFacXp = false
      for facKey, players in pairs(type(merged.facPlayerXp) == 'table' and merged.facPlayerXp or {}) do
        if merged.facXp[facKey] == nil then
          local total = 0
          if type(players) == 'table' then
            for _, rawXp in pairs(players) do
              local xp = tonumber(rawXp)
              if xp and xp > 0 then total = total + math.floor(xp) end
            end
          end
          merged.facXp[facKey] = total
          migratedFacXp = true
        end
      end
      -- Persiste a migração uma vez, sem sobrescrever dados legados; uma falha de gravação
      -- não impede o carregamento do valor migrado em memória.
      if migratedFacXp and type(VCS_PERSIST.save) == 'function' then
        local saveOk, saved = pcall(VCS_PERSIST.save, merged)
        if not saveOk or saved ~= true then
          print('^1[VCS] Falha ao persistir migração de XP; valores mantidos em memória.^7')
        end
      end
      return merged
    end
    -- CORROMPIDO: guarda o conteúdo para recuperação (nunca perde)
    pcall(function()
      local stamp = tostring(os.time())
      SaveResourceFile(RES, 'data/data.json.corrupt-' .. stamp, raw, -1)
      SaveResourceFile(RES, 'data/data.json.corrupt', raw, -1)
    end)
    LAST_LOAD_OK = false
    print('^1[VCS] data/data.json inválido — usando padrões. Conteúdo salvo em data.json.corrupt (recuperável).^7')
  else
    LAST_LOAD_OK = true
  end
  return deepMerge(VCS.Defaults, {})
end

function VCS_PERSIST.loadedOk() return LAST_LOAD_OK end

function VCS_PERSIST.save(cfg)
  local hadSync = cfg.catalogSync -- campo de runtime: nunca persistido
  cfg.catalogSync = nil
  cfg.savedAt = os.date('%d/%m/%Y %H:%M:%S')
  local encodeOk, body = pcall(json.encode, cfg)
  cfg.catalogSync = hadSync
  if not encodeOk or type(body) ~= 'string' then
    print('^1[VCS] Falha ao serializar data/data.json; configuração preservada.^7')
    return false
  end

  -- backup ÚNICO: data.json.bak é sempre SOBRESCRITO (nunca acumula arquivos)
  local prev = LoadResourceFile(RES, 'data/data.json')
  if prev and prev ~= '' then
    SaveResourceFile(RES, 'data/data.json.bak', prev, -1)
    pcall(function()
      local dir = GetResourcePath(RES) .. '/data/'
      for _, b in ipairs({ 'data.json.bak1', 'data.json.bak2', 'data.json.bak3' }) do
        os.remove(dir .. b)
      end
    end)
  end
  if not SaveResourceFile(RES, 'data/data.json', body, -1) then
    print('^1[VCS] Falha ao gravar data/data.json (verificar permissões).^7')
    return false
  end
  return true
end

return PERSIST
