// The operator's screen for MCP servers. It only calls the core routes under /api/mcp.
//
// Names, descriptions and errors come from somebody else's server, so everything is
// put on the page as text (`el`, `textContent`). There is no innerHTML in this file.
const token = localStorage.getItem('tmx_token');
const $ = id => document.getElementById(id);
let L = {}, state = { servers: [] }, editing = null;
const opened = new Set();                 // servers whose tools are unfolded
const picks = {};                         // server name -> Set, while there are unsaved choices

const t = (k, v = {}) => (L[k] || k).replace(/\{(\w+)\}/g, (m, n) => (n in v ? String(v[n]) : m));
function el(tag, props = {}, ...kids) {
  const e = Object.assign(document.createElement(tag), props);
  e.append(...kids.filter(k => k !== null && k !== undefined && k !== false));
  return e;
}
async function api(path, method = 'GET', body) {
  try {
    const r = await fetch('/api/mcp' + path, { method,
      headers: { Authorization: 'Bearer ' + token, 'Content-Type': 'application/json' },
      body: body === undefined ? undefined : JSON.stringify(body) });
    return { ok: r.ok, status: r.status, json: await r.json().catch(() => ({})) };
  } catch (e) { return { ok: false, status: 0, json: { error: e.message } }; }
}
const at = name => '/' + encodeURIComponent(name);
function note(text) { $('note').textContent = text || ''; $('note').hidden = !text; }

// One request at a time per button: a second press while one runs does nothing.
async function busy(button, work) {
  if (button.disabled) return;
  button.disabled = true;
  try { await work(); } finally { button.disabled = false; }
}
async function change(path, method, body) {
  const r = await api(path, method, body);
  note(r.ok ? '' : t('failed', { error: r.json.error || r.status }));
  await load();
  return r.ok;
}

// ---- drawing ----------------------------------------------------------------------
function toolList(s, manage) {
  const chosen = picks[s.name] || new Set(s.available.filter(x => x.on).map(x => x.name));
  const count = el('summary', { textContent: t('tools', { on: chosen.size, all: s.available.length }) });
  const status = el('span', { className: 'muted', textContent: picks[s.name] ? t('unsaved') : '' });
  status.setAttribute('role', 'status');
  const touched = () => { picks[s.name] = chosen; status.textContent = t('unsaved');
    count.textContent = t('tools', { on: chosen.size, all: s.available.length }); };
  const boxes = s.available.map(x => {
    const box = el('input', { type: 'checkbox', checked: chosen.has(x.name), disabled: !manage });
    box.onchange = () => { box.checked ? chosen.add(x.name) : chosen.delete(x.name); touched(); };
    return { box, row: el('li', {}, el('label', {}, box, el('b', { textContent: x.name }),
      el('span', { className: 'c', textContent: t('chars', { n: x.chars.toLocaleString() }) }),
      x.description && el('span', { className: 'd', textContent: x.description, title: x.description }))) };
  });
  const save = el('button', { type: 'button', className: 'main', textContent: t('savetools') });
  save.onclick = () => busy(save, async () => {
    const r = await api(at(s.name) + '/tools', 'PUT', { tools: [...chosen] });
    if (!r.ok) { status.textContent = t('failed', { error: r.json.error || r.status }); return; }
    delete picks[s.name];
    await load(); note(t('saved'));
  });
  const none = el('button', { type: 'button', textContent: t('alloff') });
  none.onclick = () => { chosen.clear(); boxes.forEach(b => { b.box.checked = false; }); touched(); };
  // Folded, because one server can offer dozens and the next one would be off the page.
  const fold = el('details', { open: opened.has(s.name) }, count,
    el('ul', { className: 'tools' }, ...boxes.map(b => b.row)),
    manage && el('div', { className: 'actions' }, save, none, status));
  fold.ontoggle = () => { fold.open ? opened.add(s.name) : opened.delete(s.name); };
  return [fold];
}
function serverCard(s, manage) {
  const button = (key, fn, cls) => {
    const b = el('button', { type: 'button', textContent: t(key), className: cls || '' });
    b.onclick = () => busy(b, fn);
    return b;
  };
  const mine = s.source === 'stored';
  const card = el('section', { className: 'card' },
    el('div', { className: 'head' }, el('h2', { textContent: s.name }),
      el('span', { className: 'pill ' + s.status, textContent: t('s_' + s.status) }),
      s.has_token && el('span', { className: 'muted', textContent: t('hastoken') })),
    el('p', { className: 'muted addr', textContent: s.url || t('program') }),
    !mine && s.url && el('p', { className: 'muted', textContent: t('fromconfig') }),
    s.error && el('p', { className: 'err', textContent: s.error }),
    s.token_in_clear && el('p', { className: 'note', textContent: t('inclear') }),
    (s.missing || []).length > 0 && el('p', { className: 'note', textContent: t('missing', { names: s.missing.join(', ') }) }),
    manage && el('div', { className: 'actions' },
      s.status !== 'off' && button('reconnect', () => change(at(s.name) + '/reconnect', 'POST', {})),
      mine && button('edit', async () => openForm(s)),
      mine && button(s.status === 'off' ? 'turnon' : 'turnoff', () => change(at(s.name), 'PATCH', { enabled: s.status === 'off' })),
      mine && button('remove', async () => {
        if (!confirm(t('confirmremove', { name: s.name }))) return;
        delete picks[s.name]; opened.delete(s.name);
        if (editing === s.name) openForm(null);
        await change(at(s.name), 'DELETE');
      }, 'danger')),
    ...(s.available.length ? toolList(s, manage) : []));
  card.dataset.server = s.name;
  return card;
}
function draw() {
  const { servers, room, can_manage: manage } = state;
  const n = x => x.toLocaleString();
  const total = room.other_tools + room.mcp_tools;
  $('room').hidden = false;
  $('room-text').textContent = t('roomtext', { limit: n(room.limit), other: n(room.other_tools), mcp: n(room.mcp_tools) })
    + (total > room.limit ? ' ' + t('roomover') : '');
  const pct = x => (100 * x / Math.max(total, room.limit)) + '%';
  $('b-other').style.width = pct(room.other_tools);
  $('b-mcp').style.width = pct(room.mcp_tools);
  $('servers').replaceChildren(...(servers.length ? servers.map(s => serverCard(s, manage))
    : [el('p', { className: 'card muted', textContent: t('none') })]));
  $('add').hidden = !manage;
  $('f-sealed').hidden = state.tokens_sealed;
}
async function load() {
  const r = await api('');
  if (r.status === 401) { note(t('signin')); return; }
  if (!r.ok) { note(t('failed', { error: r.json.error || r.status })); return; }
  if (!r.json.room) { note(t('noaccess')); return; }
  state = r.json;
  draw();
  if (!state.can_manage) note(t('readonly'));
}

// ---- the form, for a new server and for a change ------------------------------------
function openForm(s) {
  editing = s ? s.name : null;
  $('form').reset();
  $('form-title').textContent = s ? t('editing', { name: s.name }) : t('add');
  $('save').textContent = s ? t('save') : t('add');
  $('f-name').value = s ? s.name : ''; $('f-name').disabled = !!s;
  $('f-url').value = s ? s.url : '';
  $('f-timeout').value = s ? s.timeout : 60;
  $('f-token').placeholder = s && s.has_token ? t('keeptoken') : '';
  $('f-clear-row').hidden = !(s && s.has_token);
  $('cancel').hidden = !s;
  say('');
  if (s) { $('add').scrollIntoView({ block: 'nearest' }); $('f-url').focus(); }
}
function say(text, cls) { $('result').textContent = text; $('result').className = cls || ''; }
const typed = () => ({ url: $('f-url').value.trim(), token: $('f-token').value.trim() });

$('form').onsubmit = ev => {
  ev.preventDefault();
  busy($('save'), async () => {
    const v = typed(), body = { url: v.url, timeout: Number($('f-timeout').value) || 60 };
    if (v.token) body.token = v.token;
    else if (editing && $('f-clear').checked) body.token = null;
    if (!editing) body.name = $('f-name').value.trim();
    say(t('working'));
    const r = await api(editing ? at(editing) : '', editing ? 'PATCH' : 'POST', body);
    if (!r.ok) { say(t('failed', { error: r.json.error || r.status }), 'err'); return; }
    if (!editing) opened.add(r.json.server.name);   // its tools are off: choosing is next
    openForm(null);                       // which also clears the token from the page
    note('');
    await load();
    const card = [...document.querySelectorAll('[data-server]')].find(c => c.dataset.server === r.json.server.name);
    if (card) card.scrollIntoView({ block: 'nearest' });
  });
};
$('test').onclick = () => busy($('test'), async () => {
  if (!$('f-url').reportValidity()) return;
  const v = typed();
  say(t('working'));
  const r = await api('/test', 'POST', v.token ? v : { url: v.url });
  if (r.ok && r.json.ok) say(t('testok', { n: r.json.tools.length, names: r.json.tools.map(x => x.name).join(', ') }), 'good');
  else say(t('testbad', { error: r.json.error || r.status }), 'err');
});
$('cancel').onclick = () => openForm(null);

// ---- the instance's language and theme -------------------------------------------------
const HEX = /^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6})$/;
async function dress() {
  const get = async u => { try { const r = await fetch(u, { headers: { Authorization: 'Bearer ' + token } }); return r.ok ? await r.json() : {}; } catch (e) { return {}; } };
  const [strings, config, brand] = await Promise.all([get('./strings.json'), get('/api/config'), get('/api/branding')]);
  const lang = [localStorage.getItem('tmx_lang'), (config.i18n || {}).default, 'en'].find(x => x && strings[x]);
  L = Object.assign({}, strings.en, strings[lang]);
  document.documentElement.lang = lang || 'en';
  document.querySelectorAll('[data-t]').forEach(e => { e.textContent = t(e.dataset.t); });
  document.title = (brand.title ? brand.title + ' — ' : '') + t('title');
  const th = brand.theme || {}, s = document.documentElement.style;
  for (const [v, k] of [['--bg', 'bg'], ['--panel', 'surface'], ['--ink', 'ink'], ['--muted', 'muted'], ['--brand', 'brand'], ['--brandink', 'brandInk']])
    if (HEX.test(String(th[k] || ''))) s.setProperty(v, th[k]);
  if (/^[0-9]{1,2}px$/.test(String(th.radius || ''))) s.setProperty('--radius', th.radius);
}
dress().then(() => { openForm(null); return load(); });
