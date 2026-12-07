-- VOID CHOP SHOP — MOTORES (v2.4.26)
-- Decisão do DONO: o motor é 100% VISUAL (não é bone físico). O que o
-- sistema precisa saber é só ONDE o motor está: FRENTE ou TRASEIRA —
-- o círculo azul + [E] nascem no lugar certo e o minigame de 8 parafusos
-- segue igual. O pagamento continua pelo NÍVEL DE TUNING da LSC
-- (padrão GTA V: motor 0-3).
--
-- MOTORES TRASEIROS: modelos cujo motor VISUAL fica na TRASEIRA
-- (o [E] nasce ATRÁS do carro, acesso pelo PORTA-MALA).
-- NOME = nome de spawn do carro (minúsculo). Adicione/remova à mão.
-- Qualquer modelo fora da lista (sem bone de motor na frente) = FRENTE.
VCS_MOTORES_TRASEIROS = {
  infernus = true, bullet = true, cheetah = true, entityxf = true,
  vacca = true, zentorno = true, t20 = true, osiris = true,
  banshee2 = true, tempesta = true, fmj = true, x80proto = true,
  nero = true, nero2 = true, italigtb = true, italigtb2 = true,
  cyclone = true, penetrator = true, emerus = true, krieger = true,
  thrax = true, furia = true, tezeract = true, xa21 = true,
}

-- Decide se o motor VISUAL deste veículo é TRASEIRO.
-- 1) Lista do dono acima (nome de spawn/display) — fonte primária.
-- 2) Reforço: bone 'engine' claramente ATRÁS do centro (proj < -0.5m),
--    só quando o modelo TEM o bone (a maioria não tem).
-- 3) Padrão: FRENTE (capô).
function VCS_ENGINE_IS_REAR(veh)
  if not veh or veh == 0 or not DoesEntityExist(veh) then return false end
  local okD, dn = pcall(GetDisplayNameFromVehicleModel, GetEntityModel(veh))
  dn = okD and string.lower(tostring(dn or '')) or ''
  if VCS_MOTORES_TRASEIROS[dn] ~= nil then return VCS_MOTORES_TRASEIROS[dn] == true end
  local okB, bi = pcall(GetEntityBoneIndexByName, veh, 'engine')
  if okB and bi and bi ~= -1 then
    local okP, p = pcall(GetWorldPositionOfEntityBone, veh, bi)
    if okP and p then
      local f = GetEntityForwardVector(veh)
      local vc = GetEntityCoords(veh)
      local proj = (p.x - vc.x) * f.x + (p.y - vc.y) * f.y
      if proj < -0.5 then return true end
      if proj > 0.5 then return false end
    end
  end
  return false
end
