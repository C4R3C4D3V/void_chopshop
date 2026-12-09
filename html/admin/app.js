/* VOID CHOP SHOP — CHOPADMIN v2.1 (autoral, standalone) */
(function () {
  'use strict';
  const res = (typeof GetParentResourceName === 'function') ? GetParentResourceName() : 'void_chopshop';
  const post = (name, data) => fetch(`https://${res}/${name}`, {
    method: 'POST', headers: { 'Content-Type': 'application/json; charset=UTF-8' },
    body: JSON.stringify(data || {})
  });
  const save = (section, data) => post('chopSave', { section, data });

  let D = null, tab = 'geral', curSearch = '', curCat = 'todos';
  let selFac = null, facCapTarget = null;
  const $ = (s) => document.querySelector(s);
  const esc = (s) => String(s == null ? '' : s).replace(/[&<>"']/g, c => ({ '&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;' }[c]));
  const fmt = (n) => '$ ' + Number(n || 0).toLocaleString('pt-BR');
  const num = (v, def) => { const n = parseFloat(v); return Number.isFinite(n) ? n : def; };

  const POINTS_DEFS = [
    { id: 'posVeiculo',    label: 'Zona de início (veículo terrestre)', icon: '🚗' },
    { id: 'posVeiculoAir', label: 'Zona aérea (helicópteros/aviões)',  icon: '🚁' },
    { id: 'bancada',       label: 'Bancada de ferramentas',            icon: '🧰' },
    { id: 'rodasStore',    label: 'Armazenamento de rodas e peças',    icon: '🛞' },
    { id: 'motorStore',    label: 'Armazenamento de motor',            icon: '⚙️' }
  ];

  const TABS = [
    { id: 'geral',       label: 'VISÃO GERAL' },
    { id: 'facs',        label: 'DESMANCHES (FACS)' },
    { id: 'experiencia', label: 'EXPERIÊNCIA' },
    { id: 'veiculos',    label: 'VEÍCULOS E VALORES' },
    { id: 'ajustes',     label: 'AJUSTES' },
    { id: 'perm',        label: 'PERMISSÕES' },
    { id: 'logs',        label: 'LOGS' }
  ];

  function facList() {
    const o = {};
    const reserved = new Set(POINTS_DEFS.map(p => p.id));
    for (const k in (D.facs || {})) { if (!reserved.has(k)) o[k] = D.facs[k]; }
    return o;
  }
  function facCountPts(f) { let n = 0; for (const p of POINTS_DEFS) if (f.points && f.points[p.id] && f.points[p.id].x !== undefined) n++; return n; }
  function facsPayload() {
    const out = {};
    for (const id in facList()) {
      const f = D.facs[id];
      const xpVal = (f.xp === null) ? { __reset: true } : (f.xp && typeof f.xp === 'object' && Object.keys(f.xp).length ? f.xp : undefined);
      out[id] = { name: f.name || id, job: f.job || '', gang: f.gang || '', members: Array.isArray(f.members) ? f.members : [], points: {} };
      if (xpVal !== undefined) out[id].xp = xpVal;
      for (const p of POINTS_DEFS) {
        const v = f.points && f.points[p.id];
        if (v && v.x !== undefined && v.x !== '') out[id].points[p.id] = { x: Number(v.x), y: Number(v.y), z: Number(v.z), h: Number(v.h || 0) };
      }
    }
    return out;
  }
  function ensureSelFac() {
    const facs = facList();
    const ids = Object.keys(facs);
    if (!selFac || !facs[selFac]) selFac = ids[0] || null;
    return { facs, ids, f: selFac ? facs[selFac] : null };
  }

  const CAT_LABEL = { compacts:'COMPACTO', sedans:'SEDAN', suvs:'SUV', coupes:'CUPÊ', muscle:'MÚSCULO', sportsclassics:'CLÁSSICO', sports:'ESPORTIVO', super:'SUPER', motorcycles:'MOTO', offroad:'OFF-ROAD', industrial:'INDUSTRIAL', utility:'UTILITÁRIO', vans:'VAN', cycles:'BICICLETA', boats:'BARCO', helicopters:'HELICÓPTERO', planes:'AVIÃO', service:'SERVIÇO', emergency:'EMERGÊNCIA', military:'MILITAR', commercial:'COMERCIAL', trains:'TREM', openwheel:'FÓRMULA' };
  const CAT_GROUPS = { carros:['compacts','sedans','suvs','coupes','muscle','sportsclassics','sports','super','offroad','industrial','utility','vans','commercial','service','emergency','military','openwheel'], motos:['motorcycles','cycles'], helic:['helicopters'], avioes:['planes'], barcos:['boats'], trens:['trains'] };
  function groupOf(cat) { for (const g in CAT_GROUPS) if (CAT_GROUPS[g].includes(cat)) return g; return 'outros'; }
  function catCount() { return Object.keys(D.vehicles.values || {}).length; }
  function catEnabled() { let n=0; for (const m in (D.vehicles.values||{})) if (D.vehicles.values[m].enabled !== false) n++; return n; }
  const fmtP = (p) => p && p.x !== undefined ? `${Number(p.x).toFixed(2)}, ${Number(p.y).toFixed(2)}, ${Number(p.z).toFixed(2)} · ${Number(p.h||0).toFixed(0)}°` : '—';

  function toast(ok, msg) {
    const t = document.createElement('div');
    t.className = 'chop-toast ' + (ok ? 'ok' : 'bad');
    t.textContent = msg;
    const ex = document.querySelectorAll('.chop-toast');
    t.style.bottom = (36 + ex.length * 46) + 'px';
    document.body.appendChild(t);
    setTimeout(() => t.remove(), 4000);
  }
  function confirmBox(text, onYes) {
    const wrap = document.createElement('div');
    wrap.className = 'chop-confirm';
    wrap.innerHTML = `<div class="box"><p>${text}</p><div class="btns"><button class="chop-btn ghost" data-x="n">CANCELAR</button><button class="chop-btn" data-x="y">CONFIRMAR</button></div></div>`;
    document.body.appendChild(wrap);
    wrap.addEventListener('click', (e) => { const x = e.target.getAttribute('data-x'); if (x === 'y') onYes(); if (x) wrap.remove(); });
  }

  function renderTabs() {
    $('#chop-tabs').innerHTML = TABS.map(t => `<div class="chop-tab ${t.id===tab?'on':''}" data-tab="${t.id}"><span>${t.label}</span></div>`).join('');
    document.querySelectorAll('.chop-tab').forEach(el => el.addEventListener('click', () => { tab = el.dataset.tab; renderTabs(); render(); }));
  }
  function render() {
    const c = $('#chop-content');
    const views = { geral: vGeral, facs: vFacs, experiencia: vExperiencia, veiculos: vVeiculos, ajustes: vAjustes, perm: vPerm, logs: vLogs };
    c.innerHTML = (views[tab] || vGeral)();
    wire();
  }

  function xpOfFac(f) {
    const g = D.economy?.xp || {};
    const fx = (f && f.xp) ? f.xp : {};
    return {
      bonusPorLevel: 0.01,
      growth: (fx.growth ?? g.growth ?? 1.35),
      req: Array.isArray(fx.req) && fx.req.length ? fx.req : (g.req || [25,60,150,240,360,500,770,900,1300]),
      xpPerChop: 1
    };
  }

  // espelho do cálculo de nível do servidor (requisitos cumulativos de XP)
  function lvlFromXp(xp, cfg) {
    let lvl = 0, rest = Math.max(0, xp || 0);
    let req = (Array.isArray(cfg.req) && cfg.req[0]) || 25;
    const growth = cfg.growth || 1.35;
    while (rest >= req && lvl < 999) {
      rest -= req; lvl++;
      const nr = (Array.isArray(cfg.req) && cfg.req[lvl]) || Math.min(Math.floor(req * growth + 0.5), 999999999);
      req = nr;
    }
    return { lvl, rest, req };
  }

  // valor sugerido por CATEGORIA GTA (1–1.500.000) — espelho do servidor
  const CLASS_VALUE = { 0:35000, 1:30000, 2:40000, 3:35000, 4:38000, 5:45000, 6:42000, 7:300000, 8:15000, 9:45000, 10:50000, 11:40000, 12:35000, 13:4000, 14:120000, 15:400000, 16:600000, 17:25000, 18:5000, 19:8000, 20:30000, 21:5000, 22:200000 };
  const CLASS_LABEL = { 0:'Compactos', 1:'Sedans', 2:'SUVs', 3:'Cupês', 4:'Muscle', 5:'Clássicos', 6:'Esportivos', 7:'Super', 8:'Motos', 9:'Off-road', 10:'Industrial', 11:'Utility', 12:'Vans', 13:'Bicicletas', 14:'Barcos', 15:'Helicópteros', 16:'Aviões', 17:'Serviço', 18:'Emergência', 19:'Militar', 20:'Comercial', 21:'Trens', 22:'Fórmula' };

  /* ---------- VISÃO GERAL ---------- */
  function vGeral() {
    const facs = facList();
    const ids = Object.keys(facs);
    const full = ids.filter(id => facCountPts(facs[id]) === POINTS_DEFS.length).length;
    const alertas = [];
    if (full === 0) alertas.push(`<div class="chop-alert warn"><div><b>Nenhum desmanche completo.</b> Configure os ${POINTS_DEFS.length} pontos de cada fac em <b>DESMANCHES (FACS)</b>.</div></div>`);
    if (catEnabled() === 0) alertas.push(`<div class="chop-alert warn"><div><b>Catálogo vazio/desativado.</b> Cadastre veículos em <b>VEÍCULOS E VALORES</b>.</div></div>`);
    if (!D.enabled) alertas.push(`<div class="chop-alert bad"><div><b>Recurso desativado.</b> Jogadores não conseguem iniciar desmanche.</div></div>`);
    if (!alertas.length) alertas.push(`<div class="chop-alert ok"><div><b>Sistema pronto.</b> Sem avisos críticos de configuração.</div></div>`);

    const facRows = ids.map(id => {
      const f = facs[id], n = facCountPts(f);
      const xp = xpOfFac(f);
      return `<tr><td class="chop-mono">${esc(id)}</td><td>${esc(f.name||id)}</td><td class="chop-mono">${esc(f.job||'—')}</td><td>${n===POINTS_DEFS.length?`<span class="chop-pill ok">${n}/${POINTS_DEFS.length}</span>`:`<span class="chop-pill ${n?'warn':'bad'}">${n}/${POINTS_DEFS.length}</span>`}</td><td>${xp.xpPerChop} EXP/desmanche · +1% por nível</td></tr>`;
    }).join('');

    return `<h2 class="chop-h">Visão geral</h2>
      <div class="chop-cards">
        <div class="chop-card"><div class="k">Estado</div><div class="v ${D.enabled?'ok':'bad'}">${D.enabled?'ATIVO':'INATIVO'}</div><div class="note">Fluxo ${D.enabled?'liberado':'bloqueado'} para jogadores</div></div>
        <div class="chop-card"><div class="k">Modo</div><div class="v gold">STANDALONE</div><div class="note">QBCore · QBox · ESX · vRP · Creative</div></div>
        <div class="chop-card"><div class="k">Desmanches completos</div><div class="v ${full>0?'ok':'gold'}">${full} / ${ids.length || 0}</div><div class="note">Cada fac tem locais próprios</div></div>
        <div class="chop-card"><div class="k">Veículos ativos</div><div class="v gold">${catEnabled()}</div><div class="note">${catCount()} cadastrados no catálogo</div></div>
      </div>
      <div class="chop-sect" style="margin-top:14px"><h3>Status</h3>${alertas.join('')}</div>
      <div class="chop-sect"><h3>Resumo por FAC</h3>
        <table class="chop-tbl"><thead><tr><th>ID</th><th>NOME</th><th>JOB/GANG</th><th>PONTOS</th><th>EXPERIÊNCIA (XP)</th></tr></thead>
        <tbody>${facRows || '<tr><td colspan="5" style="color:var(--muted)">Nenhuma fac cadastrada.</td></tr>'}</tbody></table>
      </div>
      <div class="chop-sect"><h3>Controle rápido</h3>
        <div class="chop-tgrow"><div class="chop-tgl ${D.enabled?'on':''}" id="tgl-enabled"></div><div><div>Recurso ativo</div><div class="sub">Desativa o desmanche sem apagar configurações.</div></div></div>
        <div class="chop-btnrow" style="margin-top:12px"><button class="chop-btn ghost small" data-do="reload">RECARREGAR DO SERVIDOR</button></div>
      </div>`;
  }

  /* ---------- DESMANCHES (FACS) ---------- */
  function vFacs() {
    const { facs, ids, f } = ensureSelFac();
    const rows = ids.map(id => {
      const fx = facs[id], n = facCountPts(fx);
      return `<tr class="${id===selFac?'on':''}" style="cursor:pointer" data-do="facSel" data-id="${esc(id)}">
        <td class="chop-mono">${esc(id)}</td><td>${esc(fx.name||id)}</td>
        <td class="chop-mono">${esc(fx.job||'—')}${fx.gang?` · ${esc(fx.gang)}`:''}</td>
        <td>${n===POINTS_DEFS.length?`<span class="chop-pill ok">${n}/${POINTS_DEFS.length}</span>`:`<span class="chop-pill ${n?'warn':'bad'}">${n}/${POINTS_DEFS.length}</span>`}</td>
        <td style="text-align:right"><button class="chop-btn ghost small" data-do="facSel" data-id="${esc(id)}">EDITAR</button>
        <button class="chop-btn ghost small" data-do="facDel" data-id="${esc(id)}">REMOVER</button></td></tr>`;
    }).join('');

    let editor = `<div class="chop-note">Selecione uma fac para editar, ou crie uma nova.</div>`;
    if (f) {
      const ptsRows = POINTS_DEFS.map(p => {
        const v = f.points && f.points[p.id];
        return `<tr><td>${p.icon} ${esc(p.label)}</td>
          <td>${v && v.x!==undefined ? '<span class="chop-pill ok">OK</span>' : '<span class="chop-pill bad">FALTA</span>'}</td>
          <td class="chop-mono">${v && v.x!==undefined ? fmtP(v) : '—'}</td>
          <td style="text-align:right;white-space:nowrap">
            <button class="chop-btn small" data-do="facCap" data-key="${p.id}">CAPTURAR</button>
            <button class="chop-btn ghost small" data-do="facCapAim" data-key="${p.id}">MIRA</button>
            <button class="chop-btn ghost small" data-do="facClear" data-key="${p.id}">LIMPAR</button></td></tr>`;
      }).join('');

      const members = Array.isArray(f.members) ? f.members : [];
      const FAC_ROLES = ['Dono','Presidente','Vice-Presidente','Gerencia','Elite','Membro','Novato'];
      const memRows = members.map(mm => {
        const isObj = mm && typeof mm === 'object';
        const mName = isObj ? (mm.name||'Sem nome') : String(mm);
        const mId = isObj ? (mm.id ?? '') : '';
        const mRole = (isObj && mm.role) ? mm.role : 'Membro';
        const opts = FAC_ROLES.map(r => `<option value="${r}" ${r===mRole?'selected':''}>${r}</option>`).join('');
        return `<tr><td>${esc(mName)}</td><td class="chop-mono">ID ${esc(String(mId))}</td>
          <td><select class="mem-role-sel" data-mid="${esc(String(mId))}" style="background:#111827;color:#e5e7eb;border:1px solid #374151;border-radius:6px;padding:4px 6px;font-size:11px">${opts}</select></td>
          <td style="text-align:right;white-space:nowrap">
            <button class="chop-btn ghost small" data-do="memSetRole" data-id="${esc(String(mId))}">SALVAR</button>
            <button class="chop-btn ghost small" data-do="memDel" data-ident="${esc(String(mId))}">REMOVER</button></td></tr>`;
      }).join('');

      editor = `<div class="chop-sect"><h3>Fac: ${esc(f.name||selFac)} <span class="chop-mono" style="color:var(--muted);font-size:11px">(${esc(selFac)})</span></h3>
        <div class="chop-note" style="margin-bottom:10px">Cada fac é independente: tem seus próprios locais, membros e experiência. Configure tudo aqui.</div>
        <div class="chop-tgrow">
          <div class="chop-field" style="flex:1"><label>Nome da fac</label><input id="fac-name" value="${esc(f.name||'')}"></div>
          <div class="chop-field" style="flex:1"><label>Job (framework)</label><input id="fac-job" value="${esc(f.job||'')}" placeholder="ex: ballas"></div>
          <div class="chop-field" style="flex:1"><label>Gang (opcional)</label><input id="fac-gang" value="${esc(f.gang||'')}" placeholder="ex: ballas"></div>
        </div>
        <div class="chop-btnrow" style="margin-top:10px"><button class="chop-btn" data-do="facSaveMeta">SALVAR DADOS DA FAC</button></div>
      </div>

      <div class="chop-sect"><h3>Locais da fac (${facCountPts(f)}/${POINTS_DEFS.length})</h3>
        <div class="chop-note" style="margin-bottom:8px">Fique no lugar (ou aponte com a mira) e clique CAPTURAR. O ponto é salvo na hora para esta fac.</div>
        <table class="chop-tbl"><thead><tr><th>LOCAL</th><th>STATUS</th><th>COORDENADAS</th><th></th></tr></thead><tbody>${ptsRows}</tbody></table>
      </div>

      <div class="chop-sect"><h3>Membros da fac (${members.length})</h3>
        <div class="chop-note" style="margin-bottom:8px">Membros listados aqui entram neste desmanche (standalone). Cargos são salvos no painel.</div>
        <table class="chop-tbl"><thead><tr><th>NOME</th><th>ID</th><th>CARGO</th><th></th></tr></thead>
          ${memRows ? `<tbody>${memRows}</tbody>` : '<tbody><tr><td colspan="4" style="color:var(--muted)">Nenhum membro cadastrado.</td></tr></tbody>'}
        </table>
        <div class="chop-tgrow" style="margin-top:10px">
          <div class="chop-field" style="flex:1"><label>Nome do personagem</label><input id="mem-name" placeholder="ex: João Silva"></div>
          <div class="chop-field" style="flex:0 0 140px"><label>ID do player</label><input id="mem-id" type="number" min="1" placeholder="ex: 1"></div>
          <div class="chop-field" style="flex:0 0 170px"><label>Cargo</label><select id="mem-role"><option>Dono</option><option>Presidente</option><option>Vice-Presidente</option><option>Gerencia</option><option>Elite</option><option selected>Membro</option><option>Novato</option></select></div>
        </div>
        <div class="chop-btnrow" style="margin-top:8px"><button class="chop-btn small" data-do="memAddPlayer">ADICIONAR MEMBRO</button></div>
      </div>`;
    }

    return `<h2 class="chop-h">Desmanches por FAC</h2>
      <div class="chop-alert"><div><b>Cada fac tem seu próprio desmanche.</b> Locais, membros e experiência são separados por fac. Um jogador só acessa o desmanche da fac dele.</div></div>
      <div class="chop-sect"><h3>Facs cadastradas (${ids.length})</h3>
        <table class="chop-tbl"><thead><tr><th>ID</th><th>NOME</th><th>JOB/GANG</th><th>PONTOS</th><th></th></tr></thead>
        <tbody>${rows || '<tr><td colspan="5" style="color:var(--muted)">Nenhuma fac. Adicione uma abaixo.</td></tr>'}</tbody></table>
        <div class="chop-btnrow" style="margin-top:10px">
          <input id="fac-new-id" placeholder="id da nova fac (ex: ballas)" style="flex:0 0 260px">
          <button class="chop-btn" data-do="facAdd">ADICIONAR FAC</button>
        </div>
      </div>
      ${editor}`;
  }

  /* ---------- EXPERIÊNCIA (por FAC) ---------- */
  // CURVA DE BONUS (v2.4.35, teto no n30): +1% ate n5 · +2% n6-10 · +1.5% n11-20 · +0.5% n21-30 (35% teto)
  const xpPct = l => { l = Math.max(0, Math.floor(l || 0)); if (l <= 5) return l; if (l <= 10) return 5 + (l - 5) * 2; if (l <= 20) return 15 + (l - 10) * 1.5; if (l <= 30) return 30 + (l - 20) * 0.5; return 35; };
  const XP_REQS_30 = [25, 60, 150, 240, 360, 500, 770, 900, 1300, 1700, 2100, 2600, 3250, 4050, 5000, 6300, 7900, 9850, 12300, 15400, 19250, 24000, 30000, 37500, 47000, 58500, 73000, 91000, 114000, 142500];

  function vExperiencia() {
    const { facs, ids, f } = ensureSelFac();
    const facOpts = ids.map(id => `<option value="${esc(id)}" ${id===selFac?'selected':''}>${esc(facs[id].name||id)} (${esc(id)})</option>`).join('');
    if (!f) {
      return `<h2 class="chop-h">Experiência</h2>
        <div class="chop-alert warn"><div><b>Nenhuma fac cadastrada.</b> Crie uma fac em <b>DESMANCHES (FACS)</b> para configurar a experiência dela.</div></div>`;
    }
    const xp = xpOfFac(f);
    const gxp = D.economy?.xp || {};
    const reqStr = (xp.req || []).join(', ');
    const facExp = Math.max(0, Number(D.facXp?.[selFac] || 0));
    const facLevel = lvlFromXp(facExp, xp);

    // preview de níveis (XP)
    let preview = '';
    {
      let cum = facExp, r = xp.req[0] || 25;
      const rows = [];
      for (let i = 0; i < 10; i++) {
        const ri = xp.req[i] || Math.min(Math.floor(r * (xp.growth||1.35) + 0.5), 999999999);
        const cur = (i === facLevel.lvl);
        rows.push(`<tr${cur ? ' class="xp-cur"' : ''}><td>${i}${cur ? ' <span class="chop-pill ok">ATUAL</span>' : ''}</td><td class="chop-mono">${ri.toLocaleString('pt-BR')}</td><td class="chop-mono">${cum.toLocaleString('pt-BR')}</td><td>+${xpPct(i)}%</td></tr>`);
        cum += ri; r = ri;
      }
      preview = rows.join('');
    }

    return `<h2 class="chop-h">Experiência</h2>
      <div class="chop-alert"><div><b>XP DUPLA:</b> cada desmanche dá <b>+1 EXP PESSOAL</b> a cada participante <b>e +1 EXP à FAC</b>. Nível pessoal = bônus só seu quando você pilota. Nível da fac = requisitos escalados pelos membros setados; o bônus vale para <b>todos</b>. Curva (pessoal e fac): <b>+1%</b> até o n5 · <b>+2%</b> do n6 ao n10 · <b>+1,5%</b> do n11 ao n20 · <b>+0,5%</b> do n21 ao n30 — TETO <b>+35%</b> no nível 30 (máximo). Os dois bônus <b>SOMAM</b> no pagamento final.</div></div>

      <div class="chop-sect"><h3>Selecionar fac</h3>
        <div class="chop-rows"><div class="chop-field"><label>Fac</label><select id="xp-fac-sel">${facOpts}</select></div></div>
      </div>

      <div class="chop-sect"><h3>Configuração de XP — ${esc(f.name||selFac)}</h3>
        <div class="chop-note" style="margin-bottom:10px">Vale apenas para <b style="color:var(--gold)">${esc(f.name||selFac)}</b>. Campos vazios/inválidos usam o padrão global. <b>Requisitos EFETIVOS = valor abaixo × nº de membros setados da fac</b> (5 membros = 5×25 no nível 1). O bônus do nível da fac vale para TODOS os membros.</div>
        <div class="chop-rows">
          <div class="chop-field"><label>EXP por desmanche concluído</label><input value="1" disabled><div class="chop-note">Fixo para todos os veículos e participantes.</div></div>
          <div class="chop-field"><label>Bônus por nível da fac</label><input value="1% por nível" disabled><div class="chop-note">Aplicado ao pagamento final-base de 90% da estimativa.</div></div>
          <div class="chop-field"><label>Crescimento após tabela (x)</label><input id="xp-growth" type="number" min="1" max="3" step="0.01" value="${xp.growth}"><div class="chop-note">Multiplicador aplicado após o último requisito configurado.</div></div>
          <div class="chop-field" style="grid-column:1/-1"><label>Requisitos por nível (XP por nível, separados por vírgula)</label>
            <input id="xp-req" value="${esc(reqStr)}" placeholder="2000, 6000, 15000, 35000, 70000, 120000, 200000, 320000, 480000">
            <div class="chop-note">Pontos de XP acumulados para subir cada nível. Depois da lista, usa o crescimento.</div></div>
        </div>
        <div class="chop-btnrow" style="margin-top:12px">
          <button class="chop-btn" data-do="saveFacXp">SALVAR PROGRESSÃO DA FAC</button>
          <button class="chop-btn ghost" data-do="resetFacXp">USAR PADRÃO GLOBAL</button>
        </div>
      </div>

      <div class="chop-sect"><h3>Progresso compartilhado — ${esc(f.name||selFac)}</h3>
        <div class="xp-hero">
          <div class="xp-hero-main">
            <div class="xp-lvl">NÍVEL ${facLevel.lvl}</div>
            <div class="xp-bonus">+${xpPct(facLevel.lvl)}% no pagamento final-base (todos os membros)</div>
          </div>
          <div class="xp-hero-side">
            <div class="xp-total">${facExp.toLocaleString('pt-BR')} <span>EXP</span></div>
            <div class="xp-next">faltam ${Math.max(0, facLevel.req - facLevel.rest).toLocaleString('pt-BR')} para o nível ${facLevel.lvl + 1}</div>
          </div>
        </div>
        <div class="xp-bar"><div class="xp-fill" style="width:${Math.max(0, Math.min(100, facLevel.req > 0 ? (facLevel.rest / facLevel.req) * 100 : 100)).toFixed(1)}%"></div>
          <span class="xp-bar-txt">${facLevel.rest.toLocaleString('pt-BR')} / ${facLevel.req.toLocaleString('pt-BR')} EXP</span></div>
        <div class="chop-rows" style="margin-top:10px">
          <div class="chop-field"><label>EXP total da fac (ajuste direto do ADM)</label><input id="fac-xp-total" type="number" min="0" step="1" value="${facExp}"></div>
        </div>
        <div class="chop-btnrow" style="margin-top:10px"><button class="chop-btn ghost" data-do="setFacXp">APLICAR EXP TOTAL (ADM)</button></div>
      </div>

      <div class="chop-sect"><h3>Prévia de níveis (atualiza enquanto você digita)</h3>
        <div class="chop-note" style="margin-bottom:8px">Cada desmanche concluído = 1 EXP. Salve com <b>SALVAR PROGRESSÃO DA FAC</b>.</div>
        <table class="chop-tbl"><thead><tr><th>NÍVEL</th><th>XP DO NÍVEL</th><th>XP ACUMULADA</th><th>BÔNUS FINAL</th></tr></thead><tbody id="xp-preview">${preview}</tbody></table>
      </div>

      <div class="chop-sect"><h3>Padrão global (fallback)</h3>
        <div class="chop-note">Usado quando a fac não tem progressão própria configurada. A recompensa e o bônus continuam fixos.</div>
        <div class="chop-rows" style="margin-top:10px">
          <div class="chop-field"><label>EXP por desmanche</label><input value="1" disabled></div>
          <div class="chop-field"><label>Bônus por nível</label><input value="1%" disabled></div>
          <div class="chop-field"><label>Crescimento global (x)</label><input id="xp-g-growth" type="number" min="1" max="3" step="0.01" value="${gxp.growth ?? 1.35}"></div>
          <div class="chop-field" style="grid-column:1/-1"><label>Requisitos globais (EXP por nível, vírgula)</label><input id="xp-g-req" value="${esc((gxp.req||[25,60,150,240,360,500,770,900,1300]).join(', '))}"></div>
        </div>
        <div class="chop-btnrow" style="margin-top:10px"><button class="chop-btn ghost" data-do="saveGlobalXp">SALVAR PADRÃO GLOBAL</button></div>
      </div>`;
  }

  /* ---------- VEÍCULOS E VALORES ---------- */
  function vVeiculos() {
    const all = Object.entries(D.vehicles.values || {});
    // contagem por grupo (para as abas)
    const grpCount = { todos: all.length, carros: 0, motos: 0, helic: 0, avioes: 0, barcos: 0, trens: 0, outros: 0 };
    for (const [,e] of all) { const g = groupOf(((e.cat||'').toLowerCase())); grpCount[g] = (grpCount[g] || 0) + 1; }
    const GRP_TABS = [
      { id: 'todos', label: 'TODAS' }, { id: 'carros', label: 'CARROS' }, { id: 'motos', label: 'MOTOS' },
      { id: 'helic', label: 'HELICÓPTEROS' }, { id: 'avioes', label: 'AVIÕES' },
      { id: 'barcos', label: 'BARCOS' }, { id: 'trens', label: 'TRENS' }, { id: 'outros', label: 'OUTROS' }
    ];
    const grpTabs = `<div style="display:flex;flex-wrap:wrap;gap:6px;margin-bottom:10px">
      ${GRP_TABS.map(g => `<button class="chop-btn ${curCat===g.id?'':'ghost'} small" data-cat-tab="${g.id}" style="padding:5px 12px">${g.label} <span style="opacity:.65">(${grpCount[g.id]||0})</span></button>`).join('')}
    </div>`;
    const entries = all
      .sort((a,b) => a[0].localeCompare(b[0]))
      .filter(([m,e]) => m.includes(curSearch) && (curCat === 'todos' || groupOf(((e.cat||'').toLowerCase())) === curCat));
    const rows = entries.map(([m,e]) => `<tr>
      <td class="chop-mono" style="color:var(--gold)">${esc(m)}</td>
      <td>${e.cat ? `<span class="chop-pill" style="background:rgba(168,85,247,.12);color:var(--purple)">${esc(CAT_LABEL[e.cat]||e.cat.toUpperCase())}</span>` : '<span class="chop-pill off">—</span>'}</td>
      <td><input class="cat-val" data-m="${esc(m)}" value="${e.value}" style="width:120px;background:#0e0917;border:1px solid var(--line);border-radius:6px;color:var(--txt);padding:6px 8px;font-size:12px;text-align:right"></td>
      <td><div class="chop-tgl ${e.enabled!==false?'on':''}" data-ct="${esc(m)}"></div></td>
      <td>${e.enabled!==false?'<span class="chop-pill ok">ATIVO</span>':'<span class="chop-pill off">OFF</span>'}</td>
      <td><button class="chop-btn ghost small" data-do="delModel" data-m="${esc(m)}">REMOVER</button></td></tr>`).join('');

    return `<h2 class="chop-h">Veículos e valores</h2>
      <div class="chop-sect"><h3>Catálogo</h3>
        <div class="chop-note" style="margin-bottom:10px">Carros e motos usam a zona terrestre. Helicópteros e aviões usam a <b style="color:var(--gold)">zona aérea</b> da fac. Barcos e trens ficam no catálogo, mas não entram no fluxo de desmanche.</div>
        ${grpTabs}
        <div class="chop-search" style="margin-bottom:8px">
          <input id="cat-search" placeholder="Pesquisar modelo (ex: sultan)..." value="${esc(curSearch)}">
        </div>
        <table class="chop-tbl"><thead><tr><th>MODELO</th><th>CATEGORIA</th><th>VALOR BASE</th><th>ATIVO</th><th>STATUS</th><th></th></tr></thead>
          <tbody>${rows || '<tr><td colspan="6" style="color:var(--muted)">Nenhum modelo nesta busca.</td></tr>'}</tbody></table>
        <div class="chop-btnrow" style="margin-top:12px">
          <button class="chop-btn" data-do="saveCatalog">SALVAR CATÁLOGO</button>
          <button class="chop-btn ghost" data-do="restoreCatalog">RESTAURAR PADRÃO</button>
        </div>
      </div>

      <div class="chop-sect"><h3>Adicionar / padrão</h3>
        <div class="chop-rows">
          <div class="chop-field"><label>Valor padrão para modelos novos</label>
            <div style="display:flex;gap:6px"><input id="cat-default" type="number" step="100" value="${D.vehicles.default}" style="width:140px;background:#0e0917;border:1px solid var(--line);border-radius:6px;color:var(--txt);padding:6px 8px;text-align:right"><button class="chop-btn purple small" data-do="saveDefault">APLICAR</button></div></div>
        </div>
        <div class="chop-field" style="margin-top:10px"><label>Buscar modelos do servidor (ADDONS incluídos) — por spawn name</label>
          <div class="chop-search" style="display:flex;gap:6px;flex-wrap:wrap;align-items:center">
            <input id="cat-search2" placeholder="buscar… ex: infer, adder, 190z" style="flex:1;min-width:200px;background:#0e0917;border:1px solid var(--line);border-radius:6px;color:var(--txt);padding:6px 8px;font-size:12px;font-family:Consolas,monospace">
            <button class="chop-btn purple small" data-do="searchModels">BUSCAR MODELOS</button>
          </div>
          <div id="cat-search-out" style="margin-top:8px"></div>
          <div class="chop-note" style="margin-top:6px">Valor sugerido pela CATEGORIA (mín. 1 · máx. 1.500.000) — ajuste na linha antes de adicionar.</div>
        </div>
        <div class="chop-field" style="margin-top:6px"><label>Adicionar manual (spawn name)</label>
          <div style="display:flex;gap:6px;flex-wrap:wrap">
            <input id="cat-new" placeholder="ex: sultan" style="flex:1;min-width:160px;background:#0e0917;border:1px solid var(--line);border-radius:6px;color:var(--txt);padding:6px 8px;font-size:12px;font-family:Consolas,monospace">
            <input id="cat-new-val" type="number" placeholder="valor" style="width:120px;background:#0e0917;border:1px solid var(--line);border-radius:6px;color:var(--txt);padding:6px 8px;text-align:right">
            <button class="chop-btn purple small" data-do="addModel">ADICIONAR</button>
          </div>
          <div class="chop-note" style="margin-top:6px">O servidor valida se o modelo existe e detecta a categoria automaticamente.</div>
        </div>
      </div>`;
  }


  /* ---------- LOGS (atividade de tudo: hora/dia, nome, id, o que fez) ---------- */
  function vLogs() {
    const arr = Array.isArray(D.logsArr) ? D.logsArr : [];
    const rows = arr.slice().reverse().map(l =>
      `<tr><td class="chop-mono">${esc(l.t||'')}</td><td>${esc(l.name||'?')}</td><td class="chop-mono">${esc(String(l.id??''))}</td><td>${esc(l.ev||'')}</td></tr>`).join('');
    return `<h2 class="chop-h">Logs de atividades</h2>
      <div class="chop-note" style="margin-bottom:10px">Últimos ${(arr||[]).length} eventos (máx. 1000) · cada registro tem HORA/DIA · NOME · ID · O QUE FEZ. Gravado no data.json.</div>
      <div class="chop-field" style="margin-bottom:10px"><label>Filtrar (nome, id ou texto)</label>
        <input id="logs-filter" placeholder="ex: Desmanche4, desmontou, 12" style="width:100%;background:#0e0917;border:1px solid var(--line);border-radius:6px;color:var(--txt);padding:6px 8px;font-size:12px"></div>
      <table class="chop-tbl" id="logs-table"><thead><tr><th>QUANDO</th><th>NOME</th><th>ID</th><th>O QUE FEZ</th></tr></thead><tbody>
        ${rows || '<tr><td colspan="4" style="color:var(--muted)">Nenhum evento registrado ainda.</td></tr>'}
      </tbody></table>
      <div class="chop-btnrow" style="margin-top:12px"><button class="chop-btn ghost" data-do="clearLogs">LIMPAR LOGS</button></div>`;
  }

  /* ---------- AJUSTES (ferramentas + armazenamento + geral/economia + diagnóstico) ---------- */
  function vAjustes() {
    const g = D.general, e = D.economy, s = D.storage;
    const missFacs = Object.keys(facList()).filter(id => facCountPts(facList()[id]) < POINTS_DEFS.length);
    const toolsOff = Object.entries(D.tools||{}).filter(([,t]) => !t.model).map(([k])=>k);
    const toolRow = (k, label, hasAnim) => `<tr><td>${label}</td>
      <td><input class="t-model" data-k="${k}" value="${esc(D.tools[k]?.model||'')}" style="width:100%;background:#0e0917;border:1px solid var(--line);border-radius:6px;color:var(--txt);padding:6px 8px;font-size:12px;font-family:Consolas,monospace"></td>
      <td><input class="t-anim" data-k="${k}" value="${esc(D.tools[k]?.anim||'')}" ${hasAnim?'':'disabled'} style="width:100%;background:#0e0917;border:1px solid var(--line);border-radius:6px;color:var(--txt);padding:6px 8px;font-size:11px"></td>
      <td><input class="t-clip" data-k="${k}" value="${esc(D.tools[k]?.animClip||'')}" ${hasAnim?'':'disabled'} style="width:100%;background:#0e0917;border:1px solid var(--line);border-radius:6px;color:var(--txt);padding:6px 8px;font-size:11px"></td></tr>`;

    return `<h2 class="chop-h">Ajustes</h2>

      <div class="chop-sect"><h3>Fluxo e economia</h3>
        <div class="chop-rows">
          <div class="chop-field"><label>Preparação (s)</label><input id="gn-prep" type="number" min="5" max="120" value="${g.prepTimeSec}"></div>
          <div class="chop-field"><label>Máx. participantes</label><input id="gn-maxp" type="number" min="1" max="8" value="${g.maxParticipants}"></div>
          <div class="chop-field"><label>Distância interação (m)</label><input id="gn-dist" type="number" min="1" max="10" step="0.5" value="${g.interactDist}"></div>
          <div class="chop-field"><label>Tempo máx. por etapa (s)</label><input id="gn-step" type="number" min="30" max="3600" step="10" value="${g.stepTimeoutSec}"></div>
          <div class="chop-field"><label>Job do desmanche (framework)</label><input id="gn-chopjob" value="${esc(g.chopJob||'chopshop')}" style="font-family:Consolas,monospace"></div>
          <div class="chop-field" style="grid-column:1/-1"><label>Bloqueio DONO/FAC (anti-desmanche do próprio carro e da fac)</label><button id="gn-ownerblock" data-act="toggleOwnerBlock" data-on="${g.ownerBlock===false?'0':'1'}" style="width:100%;padding:8px;border-radius:6px;border:1px solid var(--line);background:${g.ownerBlock===false?'#3a1220':'#123a22'};color:var(--txt);font-size:11px;font-weight:700;cursor:pointer">${g.ownerBlock===false?'DESLIGADO — dono/FAC PODE desmanchar':'LIGADO — dono/FAC NÃO pode desmanchar'}</button></div>
          <div class="chop-field" style="grid-column:1/-1"><label>Bloqueio de GRINGO (veículos de NPC padrão do GTA V)</label><button id="gn-npcblock" data-act="toggleNpcBlock" data-on="${g.npcBlock===true?'1':'0'}" style="width:100%;padding:8px;border-radius:6px;border:1px solid var(--line);background:${g.npcBlock===true?'#123a22':'#3a1220'};color:var(--txt);font-size:11px;font-weight:700;cursor:pointer">${g.npcBlock===true?'LIGADO — GRINGO NÃO pode desmanchar':'DESLIGADO — GRINGO PODE desmanchar'}</button></div>
          <div class="chop-field"><label>Método de pagamento</label><select id="ec-method"><option value="cash" ${e.payoutMethod==='cash'?'selected':''}>Dinheiro em mãos</option><option value="bank" ${e.payoutMethod==='bank'?'selected':''}>Banco</option><option value="dirty" ${e.payoutMethod==='dirty'?'selected':''}>Dinheiro sujo</option></select></div>
          <div class="chop-field"><label>Item de dinheiro sujo (vRP/Creative/QBCore/Qbox)</label><input id="ec-dirtyitem" value="${esc(e.dirtyMoneyItem||'markedbills')}" maxlength="64" style="font-family:Consolas,monospace"></div>
          <div class="chop-field"><label>Carro: % catálogo</label><input id="ec-carpct" type="number" min="0" max="100" step="0.5" value="${((e.valCarro?.pct ?? 0.12)*100).toFixed(1)}"></div>
          <div class="chop-field"><label>Carro: mín / máx ($)</label><div style="display:flex;gap:6px"><input id="ec-carmin" type="number" step="100" value="${e.valCarro?.min ?? 3000}" style="width:100px;background:#0e0917;border:1px solid var(--line);border-radius:6px;color:var(--txt);padding:6px 8px;text-align:right"><input id="ec-carmax" type="number" step="100" value="${e.valCarro?.max ?? 60000}" style="width:100px;background:#0e0917;border:1px solid var(--line);border-radius:6px;color:var(--txt);padding:6px 8px;text-align:right"></div></div>
          <div class="chop-field"><label>Roda original / tunada ($)</label><div style="display:flex;gap:6px"><input id="ec-rodo" type="number" step="50" value="${e.valRodas?.original ?? 400}" style="width:100px;background:#0e0917;border:1px solid var(--line);border-radius:6px;color:var(--txt);padding:6px 8px;text-align:right"><input id="ec-rodt" type="number" step="50" value="${e.valRodas?.tunadaPadrao ?? 1000}" style="width:100px;background:#0e0917;border:1px solid var(--line);border-radius:6px;color:var(--txt);padding:6px 8px;text-align:right"></div></div>
          <div class="chop-field"><label>Porta / Porta-malas / Capô ($)</label><div style="display:flex;gap:6px"><input id="ec-porta" type="number" step="50" value="${e.valPecas?.porta ?? 350}" style="width:80px;background:#0e0917;border:1px solid var(--line);border-radius:6px;color:var(--txt);padding:6px 8px;text-align:right"><input id="ec-trunk" type="number" step="50" value="${e.valPecas?.trunk ?? 300}" style="width:80px;background:#0e0917;border:1px solid var(--line);border-radius:6px;color:var(--txt);padding:6px 8px;text-align:right"><input id="ec-hood" type="number" step="50" value="${e.valPecas?.hood ?? 450}" style="width:80px;background:#0e0917;border:1px solid var(--line);border-radius:6px;color:var(--txt);padding:6px 8px;text-align:right"></div></div>
          <div class="chop-field"><label>Motor: base / %nível / turbo ($)</label><div style="display:flex;gap:6px"><input id="ec-motbase" type="number" step="100" value="${e.valMotor?.base ?? 2500}" style="width:90px;background:#0e0917;border:1px solid var(--line);border-radius:6px;color:var(--txt);padding:6px 8px;text-align:right"><input id="ec-motpct" type="number" min="0" max="100" step="1" value="${((e.valMotor?.modPct ?? 0.15)*100).toFixed(0)}" style="width:70px;background:#0e0917;border:1px solid var(--line);border-radius:6px;color:var(--txt);padding:6px 8px;text-align:right"><input id="ec-motturbo" type="number" step="100" value="${e.valMotor?.turbo ?? 1500}" style="width:90px;background:#0e0917;border:1px solid var(--line);border-radius:6px;color:var(--txt);padding:6px 8px;text-align:right"></div></div>
          <div class="chop-field"><label>Corte: tentativas / qualidade mín (%)</label><div style="display:flex;gap:6px"><input id="ec-tent" type="number" min="1" max="10" value="${e.corte?.tentativas ?? 3}" style="width:70px;background:#0e0917;border:1px solid var(--line);border-radius:6px;color:var(--txt);padding:6px 8px;text-align:right"><input id="ec-minq" type="number" min="0" max="100" value="${e.corte?.minQualidade ?? 40}" style="width:70px;background:#0e0917;border:1px solid var(--line);border-radius:6px;color:var(--txt);padding:6px 8px;text-align:right"></div></div>
          <div class="chop-field"><label>Pagamento final</label><div class="chop-note">90% da soma estimada + 1% por nível da fac</div></div>
          <div class="chop-field"><label>Exigir cavalete para rodas</label><select id="ec-cavreq"><option value="1" ${e.exigeCavalete?'selected':''}>Sim</option><option value="0" ${!e.exigeCavalete?'selected':''}>Não</option></select></div>
          <div class="chop-field"><label>Distância do cavalete (m)</label><input id="ec-cavdist" type="number" min="0" max="30" step="0.5" value="${e.distCavalete ?? 3.5}"></div>
        </div>
        <div class="chop-note" style="margin-top:10px">O pagamento ocorre uma única vez ao concluir o veículo: 90% da soma estimada, acrescida do bônus compartilhado de 1% por nível da fac. No ESX, dinheiro sujo usa <code>black_money</code>; QBCore/Qbox usam o item configurado com metadado de valor; vRP/Creative usam esse item em quantidade equivalente ao valor (confirme que a base tem o item e que cada unidade vale $1).</div>
        <div class="chop-btnrow" style="margin-top:12px"><button class="chop-btn" data-do="saveGeneral">SALVAR AJUSTES</button></div>
      </div>

      <div class="chop-sect"><h3>Ferramentas e props</h3>
        <table class="chop-tbl"><thead><tr><th>FERRAMENTA</th><th>MODELO (PROP)</th><th>ANIMAÇÃO (DICT)</th><th>CLIP</th></tr></thead><tbody>
          ${toolRow('wrench','Pneumática',true)}
          ${toolRow('torch','Maçarico',true)}
          ${toolRow('bench','Bancada',false)}
          ${toolRow('engine','Motor (peça)',false)}
        </tbody></table>
        <div class="chop-btnrow" style="margin-top:12px"><button class="chop-btn ghost" data-do="saveTools">SALVAR FERRAMENTAS</button></div>
      </div>

      <div class="chop-sect"><h3>Armazenamento</h3>
        <div class="chop-rows">
          <div class="chop-field"><label>Capacidade de rodas por operação</label><input id="as-wheels" type="number" min="1" max="10" value="${s.wheelsCapacity}"></div>
          <div class="chop-field"><label>Capacidade de motores por operação</label><input id="as-motors" type="number" min="1" max="5" value="${s.motorsCapacity}"></div>
        </div>
        <div class="chop-tgrow" style="margin-top:10px"><div class="chop-tgl ${s.requireToolReturn?'on':''}" data-g="requireToolReturn"></div><div><div>Exigir devolução da ferramenta</div><div class="sub">A etapa só conclui quando a ferramenta volta à bancada.</div></div></div>
        <div class="chop-note" style="margin-top:10px">Os locais de armazenamento são configurados por fac em <b style="color:var(--gold)">DESMANCHES (FACS)</b>. Veículos com 6 rodas são suportados automaticamente (o sistema detecta a contagem real do veículo).</div>
        <div class="chop-btnrow" style="margin-top:12px"><button class="chop-btn ghost" data-do="saveStorage">SALVAR ARMAZENAMENTO</button></div>
      </div>

      <div class="chop-sect"><h3>Visual e feedback</h3>
        <div class="chop-tgrow"><div class="chop-tgl ${g.blips?'on':''}" data-g="blips"></div><div><div>Blips no mapa</div><div class="sub">Marcador da zona no radar.</div></div></div>
        <div class="chop-tgrow"><div class="chop-tgl ${g.notifications?'on':''}" data-g="notifications"></div><div><div>Notificações</div><div class="sub">Avisos durante o fluxo.</div></div></div>
        <div class="chop-tgrow"><div class="chop-tgl ${g.logs?'on':''}" data-g="logs"></div><div><div>Logs e diagnóstico</div><div class="sub">Registra sessões e tentativas não autorizadas.</div></div></div>
      </div>

      <div class="chop-sect"><h3>Diagnóstico rápido</h3>
        <div style="display:flex;gap:8px;flex-wrap:wrap;margin-bottom:10px">
          <span class="chop-pill ${missFacs.length===0?'ok':'warn'}">${missFacs.length===0?`Todas as facs com ${POINTS_DEFS.length}/${POINTS_DEFS.length} pontos`:'Facs incompletas: '+missFacs.length}</span>
          <span class="chop-pill ${toolsOff.length===0?'ok':'warn'}">${toolsOff.length===0?'Ferramentas configuradas':'Ferramentas sem prop: '+toolsOff.length}</span>
          <span class="chop-pill ${catEnabled()>0?'ok':'bad'}">${catEnabled()} veículos ativos</span>
          <span class="chop-pill ok">Persistência: data/data.json</span>
        </div>
        <div class="chop-note">O recurso é <b style="color:var(--gold)">standalone</b> e se adapta a QBCore, QBox, ESX, vRP e Creative. Permissões, dinheiro e itens usam os adaptadores do servidor quando disponíveis.</div>
      </div>`;
  }

  /* ---------- PERMISSÕES ---------- */
  function vPerm() {
    const p = D.permissions || {};
    return `<h2 class="chop-h">Permissões</h2>
      <div class="chop-sect"><h3>Acesso ao CHOPADMIN</h3>
        <div class="chop-note" style="margin-bottom:12px">A validação é sempre <b style="color:var(--gold)">server-side</b>. O recurso é standalone e também aceita permissões de framework (ACE, grupos, identifiers).</div>
        <div class="chop-rows">
          <div class="chop-field" style="grid-column:1/-1"><label>Permissão ACE</label><input id="perm-ace" value="${esc(p.ace||'void.chop.admin')}"><div class="chop-note">Exemplo no server.cfg: <b>add_ace group.admin ${esc(p.ace||'void.chop.admin')} allow</b></div></div>
          <div class="chop-field" style="grid-column:1/-1"><label>Identificadores autorizados (um por linha)</label><textarea id="perm-ids" placeholder="license:xxxxxxxx&#10;discord:123456">${esc((p.allowedIds||[]).join('\n'))}</textarea></div>
          <div class="chop-field" style="grid-column:1/-1"><label>Grupos de staff (vírgula)</label><input id="perm-staff" placeholder="mod, admin, god, sup" value="${esc((p.staffGroups||[]).join(', '))}"><div class="chop-note">Compatível com nomes de grupo dos frameworks (QBCore/Qbox/ESX/vRP/Creative). Adapte ao seu servidor.</div></div>
          <div class="chop-field" style="grid-column:1/-1"><label>IDs de servidor com acesso total (vírgula)</label><input id="perm-adminids" placeholder="1, 2" value="${esc((p.adminIds||[]).join(', '))}"></div>
        </div>
        <div class="chop-btnrow" style="margin-top:14px"><button class="chop-btn" data-do="savePerm">SALVAR PERMISSÕES</button></div>
      </div>
      <div class="chop-sect"><h3>Standalone / adaptável</h3>
        <div class="chop-note">O void_chopshop não depende de um framework específico. Ele detecta automaticamente QBCore, QBox, ESX, vRP e Creative no servidor e usa adaptadores para dinheiro, itens, jobs/grupos e notificações. Se nada for detectado, roda em modo standalone.</div>
      </div>`;
  }

  /* ---------- Wiring ---------- */
  function localToggle(key) {
    if (key === 'requireToolReturn') D.storage.requireToolReturn = !D.storage.requireToolReturn;
    else if (key === 'blips') D.general.blips = !D.general.blips;
    else if (key === 'notifications') D.general.notifications = !D.general.notifications;
    else if (key === 'logs') D.general.logs = !D.general.logs;
  }

  function wire() {
    const c = $('#chop-content');

    c.querySelectorAll('[data-do]').forEach(b => b.addEventListener('click', () => {
      const act = b.dataset.do;
      const btnEl = b; // v2.4.47: o botão clicado (pra achar o input vizinho)
      try {
        if (act === 'reload') { post('chopRefresh'); return; }

        // ---- FACs ----
        if (act === 'facSel') { selFac = b.dataset.id; render(); return; }
        if (act === 'facAdd') {
          const id = (($('#fac-new-id')?.value)||'').trim().toLowerCase().replace(/[^a-z0-9_-]/g, '');
          if (!id) { toast(false, 'Digite um id válido (letras, números, - ou _).'); return; }
          if (POINTS_DEFS.some(p => p.id.toLowerCase() === id)) { toast(false, 'Esse id é reservado.'); return; }
          D.facs = D.facs && !Array.isArray(D.facs) ? D.facs : {};
          if (D.facs[id]) { toast(false, 'Já existe uma fac com esse id.'); return; }
          D.facs[id] = { name: id, job: id, gang: '', members: [], points: {}, xp: {} };
          selFac = id;
          save('facs', { facs: facsPayload() });
          toast(true, 'Fac adicionada: ' + id);
          render(); return;
        }
        if (act === 'facDel') {
          const id = b.dataset.id;
          confirmBox('Remover a fac "' + esc(id) + '" e todos os dados dela?', () => {
            delete D.facs[id];
            if (selFac === id) selFac = Object.keys(facList())[0] || null;
            save('facs', { facs: facsPayload(), del: [id] });
            toast(true, 'Fac removida: ' + id);
            render();
          });
          return;
        }
        if (act === 'facSaveMeta') {
          const f = D.facs[selFac]; if (!f) return;
          f.name = ($('#fac-name').value||'').trim().slice(0,48) || selFac;
          f.job  = ($('#fac-job').value||'').trim().slice(0,32);
          f.gang = ($('#fac-gang').value||'').trim().slice(0,32);
          save('facs', { facs: facsPayload() });
          toast(true, 'Dados da fac salvos.');
          render(); return;
        }
        if (act === 'facCap') { facCapTarget = { fac: selFac, key: b.dataset.key }; post('chopGetPos'); return; }
        if (act === 'facCapAim') { facCapTarget = { fac: selFac, key: b.dataset.key, aim: true }; post('chopGetAim'); return; }
        if (act === 'facClear') {
          const f = D.facs[selFac]; if (!f || !f.points) return;
          delete f.points[b.dataset.key];
          save('facs', { facs: facsPayload() });
          toast(true, 'Ponto removido.');
          render(); return;
        }

        // ---- Membros ----
        if (act === 'memAddPlayer') {
          const pid = parseInt($('#mem-id').value, 10);
          const pname = ($('#mem-name').value||'').trim();
          const prole = $('#mem-role') ? $('#mem-role').value : 'Membro';
          if (!pid) { toast(false, 'Informe o ID do player.'); return; }
          if (!pname) { toast(false, 'Informe o nome do personagem.'); return; }
          post('chopFacMemAdd', { facId: selFac, playerId: pid, memberName: pname, role: prole });
          toast(true, 'Adicionando ' + pname + ' (ID ' + pid + ')...');
          return;
        }
        if (act === 'memSetRole') {
          const mid = b.dataset.id;
          const sel = document.querySelector('.mem-role-sel[data-mid="' + mid + '"]');
          const role = sel ? sel.value : 'Membro';
          post('chopFacMemSetRole', { facId: selFac, playerId: parseInt(mid,10), role });
          toast(true, 'Cargo atualizado: ID ' + mid + ' → ' + role);
          return;
        }
        if (act === 'memDel') {
          post('chopFacMemDel', { facId: selFac, ident: b.dataset.ident });
          return;
        }

        // ---- Experiência ----
        if (act === 'saveFacXp') {
          const f = D.facs[selFac]; if (!f) return;
          const req = ($('#xp-req').value||'').split(',').map(s=>parseInt(s.trim(),10)).filter(n=>Number.isFinite(n)&&n>0&&n<100000000).slice(0,30);
          f.xp = {
            bonusPorLevel: 0.01,
            xpPerChop: 1,
            growth: Math.max(1, Math.min(3, num($('#xp-growth').value, 1.35))),
            req: req.length ? req : (D.economy?.xp?.req || XP_REQS_30)
          };
          save('facs', { facs: facsPayload() });
          toast(true, 'Progressão compartilhada da fac salva.');
          render(); return;
        }
        if (act === 'setFacXp') {
          const value = num($('#fac-xp-total').value, NaN);
          if (!Number.isFinite(value) || value < 0) { toast(false, 'Informe uma EXP total válida.'); return; }
          // O resultado só é mostrado quando o servidor confirmar a persistência
          // via chop:client:adminResult -> NUI action chopResult.
          post('chopSetFacXp', { facId: selFac, xp: Math.floor(value) });
          return;
        }
        if (act === 'resetFacXp') {
          const f = D.facs[selFac]; if (!f) return;
          f.xp = null;
          save('facs', { facs: facsPayload() });
          toast(true, 'Fac agora usa o padrão global de progressão.');
          render(); return;
        }
        if (act === 'saveGlobalXp') {
          const req = ($('#xp-g-req').value||'').split(',').map(s=>parseInt(s.trim(),10)).filter(n=>Number.isFinite(n)&&n>0&&n<100000000).slice(0,30);
          save('economy', {
            ...D.economy,
            xp: {
              ...(D.economy?.xp || {}),
              bonusPorLevel: 0.01,
              xpPerChop: 1,
              growth: Math.max(1, Math.min(3, num($('#xp-g-growth').value, 1.35))),
              req: req.length ? req : (D.economy?.xp?.req || XP_REQS_30)
            }
          });
          toast(true, 'Padrão global de XP salvo.');
          return;
        }

        // ---- Veículos ----
        if (act === 'saveCatalog') {
          const values = {};
          for (const m in D.vehicles.values) values[m] = { value: D.vehicles.values[m].value, enabled: D.vehicles.values[m].enabled !== false };
          c.querySelectorAll('.cat-val').forEach(i => { const m = i.dataset.m; if (values[m]) values[m].value = num(i.value, values[m].value); });
          save('vehicles', { default: D.vehicles.default, values });
          return;
        }
        if (act === 'saveDefault') { save('vehicles', { default: num($('#cat-default').value, D.vehicles.default), values: D.vehicles.values }); return; }
        if (act === 'searchModels') {
          // v2.4.47: HAVIA 2 inputs com o MESMO id (um em cada aba) — o JS
          // lia só o PRIMEIRO (vazio) e acusava '2 letras' mesmo com texto
          // digitado (prova do dono: 'nissan' recusado). Agora lê o input
          // VIZINHO ao botão clicado.
          const wrapSearch = btnEl.closest('.chop-search');
          const inp = (wrapSearch && wrapSearch.querySelector('input')) || $('#cat-search2');
          const q = ((inp && inp.value) || '').trim().toLowerCase();
          if (q.length < 2) { toast(false, 'Digite pelo menos 2 letras para buscar.'); return; }
          const out = $('#cat-search-out');
          out.innerHTML = '<div class="chop-note">Buscando no servidor…</div>';
          post('chopModelSearch', { q }).then(r => {
            let list = [];
            try { list = (typeof r === 'string') ? JSON.parse(r) : (r || []); } catch (e) { list = []; }
            if (!Array.isArray(list) || !list.length) { out.innerHTML = `<div class="chop-note">Nada encontrado para "${esc(q)}".</div>`; return; }
            out.innerHTML = '<table class="chop-tbl"><thead><tr><th>SPAWN NAME</th><th>CATEGORIA</th><th>VALOR SUGERIDO</th><th></th></tr></thead><tbody>'
              + list.map(m => `<tr><td class="chop-mono">${esc(m.n)}</td><td>${esc(CLASS_LABEL[m.c] ?? '?')}</td><td><input class="cs-val" data-m="${esc(m.n)}" type="number" min="1" max="1500000" value="${CLASS_VALUE[m.c] ?? 25000}" style="width:120px;background:#0e0917;border:1px solid var(--line);border-radius:6px;color:var(--txt);padding:4px 6px;text-align:right"></td><td><button class="chop-btn small" data-do="addSearchModel" data-m="${esc(m.n)}">ADICIONAR</button></td></tr>`).join('')
              + '</tbody></table>';
          }).catch(() => { out.innerHTML = '<div class="chop-note">Falha na busca.</div>'; });
          return;
        }
        if (act === 'addSearchModel') {
          const m = b.dataset.m;
          const inp = c.querySelector(`.cs-val[data-m="${m}"]`);
          const v = inp ? num(inp.value, NaN) : NaN;
          post('chopCatalogAdd', { name: m, value: Number.isFinite(v) ? Math.max(1, Math.min(1500000, Math.floor(v))) : null });
          return;
        }
        if (act === 'addModel') {
          const m = ($('#cat-new').value||'').trim().toLowerCase();
          const rawV = ($('#cat-new-val').value||'').trim();
          const v = rawV === '' ? null : num(rawV, NaN);
          if (!m || !/^[a-z0-9_-]+$/.test(m) || (v !== null && !Number.isFinite(v))) { toast(false, 'Informe um spawn name válido (valor é opcional — vazio usa o padrão).'); return; }
          post('chopCatalogAdd', { name: m, value: v });
          return;
        }
        if (act === 'clearLogs') {
          confirmBox('Limpar TODOS os logs de atividades?', () => post('chopClearLogs'));
          return;
        }
        if (act === 'delModel') {
          const m = b.dataset.m;
          confirmBox(`Remover <b>${esc(m)}</b> do catálogo?`, () => { delete D.vehicles.values[m]; save('vehicles', { default: D.vehicles.default, values: D.vehicles.values }); });
          return;
        }
        if (act === 'restoreCatalog') { confirmBox('Restaurar o catálogo para os valores padrão?', () => post('chopRestoreCatalog')); return; }

        // ---- Ajustes ----
        if (act === 'saveTools') {
          const tools = {};
          for (const k in D.tools) tools[k] = { model: '', anim: '', animClip: '' };
          c.querySelectorAll('.t-model').forEach(i => { if (tools[i.dataset.k]) tools[i.dataset.k].model = i.value.trim(); });
          c.querySelectorAll('.t-anim').forEach(i => { if (tools[i.dataset.k]) tools[i.dataset.k].anim = i.value.trim(); });
          c.querySelectorAll('.t-clip').forEach(i => { if (tools[i.dataset.k]) tools[i.dataset.k].animClip = i.value.trim(); });
          save('tools', { tools }); return;
        }
        if (act === 'saveStorage') {
          save('storage', { wheelsCapacity: num($('#as-wheels').value, 4), motorsCapacity: num($('#as-motors').value, 1), requireToolReturn: D.storage.requireToolReturn });
          return;
        }
        if (act === 'toggleOwnerBlock') {
          const b = $('#gn-ownerblock');
          const on = b.dataset.on === '1';
          b.dataset.on = on ? '0' : '1';
          b.textContent = on ? 'DESLIGADO — dono/FAC PODE desmanchar' : 'LIGADO — dono/FAC NÃO pode desmanchar';
          b.style.background = on ? '#3a1220' : '#123a22';
          return;
        }
        if (act === 'toggleNpcBlock') {
          const b = $('#gn-npcblock');
          const on = b.dataset.on === '1';
          b.dataset.on = on ? '0' : '1';
          b.textContent = on ? 'DESLIGADO — GRINGO PODE desmanchar' : 'LIGADO — GRINGO NÃO pode desmanchar';
          b.style.background = on ? '#123a22' : '#3a1220';
          return;
        }
        if (act === 'saveGeneral') {
          save('general', {
            enabled: D.enabled,
            prepTimeSec: num($('#gn-prep').value, D.general.prepTimeSec || 15),
            maxParticipants: num($('#gn-maxp').value, 4),
            interactDist: num($('#gn-dist').value, 2),
            stepTimeoutSec: num($('#gn-step').value, 300),
            chopJob: ($('#gn-chopjob') ? $('#gn-chopjob').value.trim() : (D.general.chopJob || 'chopshop')) || 'chopshop',
            blips: D.general.blips, notifications: D.general.notifications, logs: D.general.logs, language: D.general.language,
            ownerBlock: ($('#gn-ownerblock') ? ($('#gn-ownerblock').dataset.on === '1') : (D.general.ownerBlock !== false)),
            npcBlock: ($('#gn-npcblock') ? ($('#gn-npcblock').dataset.on === '1') : (D.general.npcBlock === true))
          });
          save('economy', {
            minPayout: D.economy.minPayout, maxPayout: D.economy.maxPayout,
            payoutMethod: $('#ec-method').value,
            dirtyMoneyItem: ($('#ec-dirtyitem').value || 'markedbills').trim(),
            valCarro: { pct: num($('#ec-carpct').value, 12) / 100, min: num($('#ec-carmin').value, 150), max: num($('#ec-carmax').value, 2500000) },
            valRodas: { original: num($('#ec-rodo').value, 400), tunadaPadrao: num($('#ec-rodt').value, 1000) },
            valPecas: { porta: num($('#ec-porta').value, 1500), trunk: num($('#ec-trunk').value, 2000), hood: num($('#ec-hood').value, 2000) },
            valMotor: { base: num($('#ec-motbase').value, 2500), modPct: num($('#ec-motpct').value, 15) / 100, turbo: num($('#ec-motturbo').value, 1500) },
            corte: { tentativas: num($('#ec-tent').value, 3), minQualidade: num($('#ec-minq').value, 40) },
            exigeCavalete: $('#ec-cavreq').value === '1',
            distCavalete: num($('#ec-cavdist').value, 3.5),
            xp: D.economy.xp || {}
          });
          return;
        }
        if (act === 'savePerm') {
          save('permissions', { ace: ($('#perm-ace').value||'').trim(), allowedIds: $('#perm-ids').value, staffGroups: $('#perm-staff') ? $('#perm-staff').value : '', adminIds: $('#perm-adminids') ? $('#perm-adminids').value : '' });
          return;
        }
      } catch (err) {
        console.error('[CHOPADMIN]', err);
        toast(false, 'Erro na ação: ' + (err && err.message ? err.message : act));
      }
    }));

    c.querySelectorAll('[data-g]').forEach(t => t.addEventListener('click', () => { localToggle(t.dataset.g); t.classList.toggle('on'); }));
    const tgl = c.querySelector('#tgl-enabled');
    if (tgl) tgl.addEventListener('click', () => post('chopToggle'));

    c.querySelectorAll('[data-ct]').forEach(t => t.addEventListener('click', () => {
      const m = t.dataset.ct;
      const e = D.vehicles.values[m]; e.enabled = !(e.enabled !== false);
      t.classList.toggle('on', e.enabled !== false);
      const row = t.closest('tr').querySelector('td:nth-child(5)');
      if (row) row.innerHTML = e.enabled !== false ? '<span class="chop-pill ok">ATIVO</span>' : '<span class="chop-pill off">OFF</span>';
    }));

    const cs = c.querySelector('#cat-search');
    if (cs) {
      cs.addEventListener('input', () => { curSearch = cs.value.toLowerCase(); render(); const s2 = $('#cat-search'); if (s2){ s2.focus(); s2.setSelectionRange(s2.value.length, s2.value.length); } });
      cs.addEventListener('keydown', (e) => e.stopPropagation());
    }
    // abas de categoria do catálogo — clicar troca a lista da aba
    c.querySelectorAll('[data-cat-tab]').forEach(b => b.addEventListener('click', () => {
      curCat = b.dataset.catTab;
      curSearch = '';
      render();
      const s3 = $('#cat-search'); if (s3) s3.focus();
    }));

    const xsel = c.querySelector('#xp-fac-sel');
    if (xsel) xsel.addEventListener('change', () => { selFac = xsel.value; render(); });

    // PRÉVIA AO VIVO da experiência: recalcula a tabela conforme digita (antes de salvar)
    const xpLive = () => {
      const tb = c.querySelector('#xp-preview');
      if (!tb) return;
      const growth = Math.max(1, Math.min(3, num(($('#xp-growth')||{}).value, 1.35)));
      const req = (($('#xp-req')||{}).value||'').split(',').map(s => parseInt(s.trim(), 10)).filter(n => Number.isFinite(n) && n > 0 && n < 100000).slice(0, 30);
      const facNow = Math.max(0, Number(D.facXp?.[selFac] || 0));
      const fl = lvlFromXp(facNow, { req, growth });
      let cum = facNow, r = req[0] || 25;
      const rows = [];
      for (let i = 0; i < 15; i++) {
        const ri = req[i] || Math.min(Math.floor(r * growth + 0.5), 999999);
        rows.push(`<tr${i === fl.lvl ? ' class="xp-cur"' : ''}><td>${i}${i === fl.lvl ? ' <span class="chop-pill ok">ATUAL</span>' : ''}</td><td>${ri.toLocaleString('pt-BR')}</td><td class="chop-mono">${cum.toLocaleString('pt-BR')}</td><td>+${xpPct(i)}%</td></tr>`);
        cum += ri; r = ri;
      }
      tb.innerHTML = rows.join('');
    };
    // filtro dos LOGS (esconde linhas que não batem)
    const lf = c.querySelector('#logs-filter');
    if (lf) {
      lf.addEventListener('input', () => {
        const q = lf.value.trim().toLowerCase();
        c.querySelectorAll('#logs-table tbody tr').forEach(tr => {
          tr.style.display = (!q || tr.textContent.toLowerCase().includes(q)) ? '' : 'none';
        });
      });
      lf.addEventListener('keydown', e => e.stopPropagation());
    }

    ['#xp-growth', '#xp-req'].forEach(sel => {
      const el = c.querySelector(sel);
      if (el) { el.addEventListener('input', xpLive); el.addEventListener('change', xpLive); }
    });

    c.querySelectorAll('input,textarea,select').forEach(i => i.addEventListener('keydown', (e) => e.stopPropagation()));
  }

  /* ---------- NUI / Init ---------- */
  function open(data) {
    data.points = Object.assign({}, data.points || {});
    data.facs = (data.facs && !Array.isArray(data.facs)) ? data.facs : {};
    for (const fk in data.facs) { if (!Array.isArray(data.facs[fk].members)) data.facs[fk].members = []; }
    D = data; tab = 'geral';
    ensureSelFac();
    $('#chop').classList.remove('hidden');
    renderTabs(); render();
  }
  function hide() { $('#chop').classList.add('hidden'); }

  // ---- páginas NUI hospedadas em iframes (roda, ícones, bancada) ----
  const mgFrames = {
    wheel: { el: document.getElementById('mg-frame'), ready: false, pending: null },
    cut: { el: document.getElementById('cut-frame'), ready: false, pending: null },
    icons: { el: document.getElementById('icons-frame'), ready: false, pending: null },
    bench: { el: document.getElementById('bench-frame'), ready: false, pending: null },
    engine: { el: document.getElementById('engine-frame'), ready: false, pending: null },
  };

  function frameBySource(source) {
    for (const k in mgFrames) {
      const f = mgFrames[k];
      if (f.el && source === f.el.contentWindow) return f;
    }
    return null;
  }
  function sendFrame(name, action, extra) {
    const f = mgFrames[name];
    if (!f || !f.el || !f.el.contentWindow) return;
    if (!f.ready) { f.pending = { action, extra }; return; }
    f.el.contentWindow.postMessage(Object.assign({ action }, extra || {}), '*');
  }
  function nuiCallback(cb, hideFrame, data) {
    fetch(`https://${res}/${cb}`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(data || {}) })
      .finally(() => { if (hideFrame && hideFrame.el) hideFrame.el.style.display = 'none'; });
  }

  window.addEventListener('message', (e) => {
    const m = e.data || {};
    // handshake e respostas dos iframes
    const srcFrame = e.source && frameBySource(e.source);
    if (srcFrame) {
      if (m.action === 'mgReady') {
        srcFrame.ready = true;
        if (srcFrame.pending) { sendFrame(Object.keys(mgFrames).find(k => mgFrames[k] === srcFrame), srcFrame.pending.action, srcFrame.pending.extra); srcFrame.pending = null; }
        return;
      }
      if (m.action === 'chopWheelDone') { nuiCallback('chopWheelDone', mgFrames.wheel); return; }
      if (m.action === 'chopWheelAbort') { nuiCallback('chopWheelAbort', mgFrames.wheel); return; }
      if (m.action === 'chopCutDone') { nuiCallback('chopCutDone', mgFrames.cut, { quality: m.quality, time: m.time }); return; }
      if (m.action === 'chopCutAbort') { nuiCallback('chopCutAbort', mgFrames.cut); return; }
      if (m.action === 'chopCutOpen') { nuiCallback('chopCutOpen', null); return; }
      if (m.action === 'chopBenchPick') { nuiCallback('chopBenchPick', mgFrames.bench, { tool: m.tool }); return; }
      if (m.action === 'chopBenchClose') { nuiCallback('chopBenchClose', mgFrames.bench); return; }
      if (m.action === 'chopEngineDone') { nuiCallback('chopEngineDone', mgFrames.engine); return; }
      if (m.action === 'chopEngineAbort') { nuiCallback('chopEngineAbort', mgFrames.engine); return; }
    } else {
      // fallback defensivo
      if (m.action === 'chopEngineDone') { nuiCallback('chopEngineDone', mgFrames.engine); return; }
      if (m.action === 'chopEngineAbort') { nuiCallback('chopEngineAbort', mgFrames.engine); return; }
      if (m.action === 'chopWheelDone') { nuiCallback('chopWheelDone', mgFrames.wheel); return; }
      if (m.action === 'chopWheelAbort') { nuiCallback('chopWheelAbort', mgFrames.wheel); return; }
      if (m.action === 'chopCutDone') { nuiCallback('chopCutDone', mgFrames.cut, { quality: m.quality, time: m.time }); return; }
      if (m.action === 'chopCutAbort') { nuiCallback('chopCutAbort', mgFrames.cut); return; }
      if (m.action === 'chopCutOpen') { nuiCallback('chopCutOpen', null); return; }
      if (m.action === 'chopBenchPick') { nuiCallback('chopBenchPick', mgFrames.bench, { tool: m.tool }); return; }
      if (m.action === 'chopBenchClose') { nuiCallback('chopBenchClose', mgFrames.bench); return; }
    }

    if (m.action === 'chopAdmin') open(m.data);
    else if (m.action === 'chopWheelGame') { mgFrames.wheel.el.style.display = 'block'; sendFrame('wheel', 'chopWheelGame', { bolts: m.bolts }); }
    else if (m.action === 'chopWheelClose') { mgFrames.wheel.el.style.display = 'none'; sendFrame('wheel', 'chopWheelClose'); }
    else if (m.action === 'chopCutGame') { mgFrames.cut.el.style.display = 'block'; sendFrame('cut', 'chopCutGame', { len: m.len, tol: m.tol, tentativas: m.tentativas, minQ: m.minQ }); }
    else if (m.action === 'chopEngineGame') { mgFrames.engine.el.style.display = 'block'; sendFrame('engine', 'chopEngineGame'); }
    else if (m.action === 'chopEngineClose') { mgFrames.engine.el.style.display = 'none'; sendFrame('engine', 'chopEngineClose'); }
    else if (m.action === 'chopCutClose') { mgFrames.cut.el.style.display = 'none'; sendFrame('cut', 'chopCutClose'); }
    else if (m.action === 'chopBenchOpen') { mgFrames.bench.el.style.display = 'block'; sendFrame('bench', 'chopBenchOpen', { tool: m.tool }); }
    else if (m.action === 'chopBenchClose') { mgFrames.bench.el.style.display = 'none'; sendFrame('bench', 'chopBenchClose'); }
    else if (m.action === 'chopIcons') {
      const f = mgFrames.icons;
      if (!f || !f.el || !f.el.contentWindow) return;
      const has = m.icons && m.icons.length > 0;
      f.el.style.display = has ? 'block' : 'none';
      if (f.ready) f.el.contentWindow.postMessage({ action: 'chopIcons', icons: m.icons || [] }, '*');
      else f.pending = { action: 'chopIcons', extra: { icons: m.icons || [] } };
    }
    else if (m.action === 'chopAdminHide') hide();
    else if (m.action === 'chopAdminShow') { $('#chop').classList.remove('hidden'); }
    else if (m.action === 'chopAdminUpdate') {
      m.data.points = Object.assign({}, m.data.points || {});
      m.data.facs = (m.data.facs && !Array.isArray(m.data.facs)) ? m.data.facs : {};
      for (const fk in m.data.facs) { if (!Array.isArray(m.data.facs[fk].members)) m.data.facs[fk].members = []; }
      D = m.data; ensureSelFac();
      if (!$('#chop').classList.contains('hidden')) { renderTabs(); render(); }
    }
    else if (m.action === 'chopCurPos' && facCapTarget) {
      const { fac: fid, key: pk, aim: fa } = facCapTarget;
      facCapTarget = null;
      const fv = D.facs && D.facs[fid];
      if (fv) {
        const p = { x: m.pos.x, y: m.pos.y, z: m.pos.z, h: m.h };
        fv.points = fv.points || {};
        fv.points[pk] = p;
        save('facs', { facs: facsPayload() });
        toast(true, (fa ? 'Capturado pela mira: ' : 'Capturado: ') + fid + ' → ' + pk);
        if (!$('#chop').classList.contains('hidden')) { renderTabs(); render(); }
      }
      return;
    }
    else if (m.action === 'chopCurPos') {
      // fallback legado (sem alvo de fac)
      toast(true, 'Posição capturada: ' + Number(m.pos.x).toFixed(2) + ', ' + Number(m.pos.y).toFixed(2) + ', ' + Number(m.pos.z).toFixed(2));
    }
    else if (m.action === 'chopResult') toast(m.ok, m.msg || '');
  });

  const closeBtn = $('#chop-close');
  if (closeBtn) closeBtn.addEventListener('click', () => { hide(); post('chopClose'); });
  document.addEventListener('keydown', (e) => {
    if ($('#chop').classList.contains('hidden')) return;
    if (e.key === 'Escape') { hide(); post('chopClose'); }
  });
})();
