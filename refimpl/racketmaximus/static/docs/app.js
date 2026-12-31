// The API reference page. It reads GET /api/openapi.json with the reader's own session
// and draws it. A plugin's text is somebody else's, so everything is set as text: there
// is no innerHTML in this file.
const token = localStorage.getItem('tmx_token');
const $ = id => document.getElementById(id);
let L = {}, ops = [], tag = '';
const t = (k, v = {}) => (L[k] || k).replace(/\{(\w+)\}/g, (m, n) => (n in v ? String(v[n]) : m));
function el(name, props = {}, ...kids) {
  const e = Object.assign(document.createElement(name), props);
  e.append(...kids.filter(k => k !== null && k !== undefined && k !== false));
  return e;
}
// `code` in the prose becomes a code element; nothing else is interpreted
const prose = s => String(s).split('`').map((p, i) => (i % 2 ? el('code', { textContent: p }) : p));
// a named shape is written once in the document and pointed at with $ref
let shapes = {};
const deref = s => (s && s.$ref ? shapes[s.$ref.split('/').pop()] || {} : s || {});
const typeOf = s => (s.$ref ? s.$ref.split('/').pop() : s.anyOf ? s.anyOf.map(typeOf).join(' | ')
  : [].concat(s.type || (s.properties ? 'object' : 'any')).length > 5 ? 'any'
    : [].concat(s.type || (s.properties ? 'object' : 'any')).map(x => (x === 'array' && s.items ? typeOf(s.items) + '[]' : x)).join(' | '));

function table(rows) {
  return el('table', {}, el('thead', {}, el('tr', {}, ...['field', 'type', 'about'].map(k => el('th', { textContent: t(k) })))),
    el('tbody', {}, ...rows.map(r => el('tr', {}, el('td', {}, el('code', { textContent: r.name })),
      el('td', { textContent: r.type + (r.required ? ' · ' + t('required') : r.maybe ? ' · ' + t('maybe') : '') }), el('td', {}, ...prose(r.about || ''))))));
}
// `sent` marks which fields a request must have; an answer says which may be missing
const fields = (top, sent, prefix = '', depth = 0) => { const schema = deref(top); return Object.entries(schema.properties || {}).flatMap(([k, s]) => {
  const one = (s.anyOf || [s]).find(x => deref(x).properties), many = (s.anyOf || [s]).find(x => x.items && deref(x.items).properties);
  const name = prefix + k + (many ? '[]' : ''), inner = one || (many && many.items), has = (schema.required || []).includes(k);
  return [{ name, type: typeOf(s), required: sent && has, maybe: !sent && !has, about: s.description },
    ...(inner && depth < 2 ? fields(inner, sent, name + '.', depth + 1) : [])];
}); };
function sample(s, name) {
  if (s.example !== undefined) return s.example;
  const k = [].concat(s.type)[0];
  if (s.anyOf) return sample(s.anyOf[0], name);
  if (s.properties) {                    // what must be sent, or the first two when nothing must
    const all = Object.entries(s.properties), must = all.filter(([n]) => (s.required || []).includes(n));
    return Object.fromEntries((must.length ? must : all.slice(0, 2)).map(([n, v]) => [n, sample(v, n)]));
  }
  return { string: name || '…', integer: 1, number: 1, boolean: true, array: [], object: {} }[k] ?? null;
}
const quote = s => "'" + s.replace(/'/g, "'\\''") + "'";
function curl(o) {
  const path = o.path.replace(/\{(\w+)\}/g, (_, n) => '<' + n + '>');
  const lines = ['curl' + (o.method === 'get' ? '' : ' -X ' + o.method.toUpperCase()) + ' ' + quote(location.origin + path)];
  if (o.op['x-tmach-auth'] !== 'public') lines.push('-H "Authorization: Bearer $TOKEN"');
  if (o.raw) lines.push("-H 'Content-Type: " + o.raw + "'", '--data-binary @' + (o.raw === 'text/plain' ? 'note.org' : 'file'));
  const js = o.schema && sample(o.schema);
  if (js) lines.push("-H 'Content-Type: application/json'", '-d ' + quote(JSON.stringify(js)));
  return lines.join(' \\\n  ');
}
function copyable(text) {
  const b = el('button', { type: 'button', textContent: t('copy') });
  b.onclick = async () => { try { await navigator.clipboard.writeText(text); b.textContent = t('copied'); } catch (e) { /* select it by hand */ } };
  return [el('pre', { textContent: text }), b];
}
function detail(o) {
  const x = o.op, perm = x['x-tmach-permission'];
  const who = x['x-tmach-auth'] === 'public' ? [t('public')]
    : perm ? [t('needs') + ' ', el('code', { textContent: perm }), x['x-tmach-permission-checked'] === 'resource' ? ', ' + t('byobject') : '']
      : [t('anyuser')];
  const params = (x.parameters || []).map(p => ({ name: (p.in === 'query' ? '?' : '') + p.name, type: typeOf(p.schema || {}),
    required: p.required, about: p['x-tmach-rest'] ? t('rest') : p.description }));
  const answers = Object.entries(x.responses || {}).filter(([, r]) => r.content && r.content['application/json']);
  return el('div', { className: 'body' }, el('p', {}, ...prose(x.description || '')), el('p', { className: 'muted' }, ...who),
    x['x-tmach-plugin'] && el('p', { className: 'muted', textContent: t('plugin', { id: x['x-tmach-plugin'] }) }),
    x['x-tmach-feature'] && el('p', { className: 'muted', textContent: t('feature', { id: x['x-tmach-feature'] }) }),
    ...(params.length ? [el('h3', { textContent: t('params') }), table(params)] : []),
    ...(o.schema ? [el('h3', { textContent: t('body') }), table(fields(o.schema, true))]
      : o.raw ? [el('h3', { textContent: t('body') }), el('p', { textContent: t('rawbody', { type: o.raw }) })]
      : ['post', 'put', 'patch'].includes(o.method) ? [el('p', { className: 'muted', textContent: t('openbody') })] : []),
    ...answers.flatMap(([code, r]) => [el('h3', { textContent: t('response') + ' ' + code }), table(fields(r.content['application/json'].schema, false))]),
    el('h3', { textContent: t('example') }), ...copyable(curl(o)));
}
function row(o) {
  const d = el('details', { id: 'op-' + o.id }, el('summary', {}, el('span', { className: 'm ' + o.method, textContent: o.method.toUpperCase() }),
    el('span', { className: 'p', textContent: o.path }), el('span', { className: 'd', textContent: (o.op.description || '').replace(/`/g, '') })));
  d.ontoggle = () => { if (d.open && d.children.length === 1) d.append(detail(o)); };   // drawn when opened: there are hundreds
  return d;
}
function draw() {
  const words = $('q').value.toLowerCase().split(/\s+/).filter(Boolean);
  const hit = ops.filter(o => (words.length || !tag || o.tag === tag) && words.every(w => o.text.includes(w)));
  $('intro').hidden = !!(tag || words.length);
  $('count').textContent = hit.length ? t('count', { n: hit.length }) : t('none');
  $('ops').replaceChildren(...hit.map(row));
  for (const a of $('tags').children) {
    if (words.length || a.dataset.tag !== tag) { a.removeAttribute('aria-current'); continue; }
    a.setAttribute('aria-current', 'page');
    const box = $('tags'), y = a.offsetTop - box.offsetTop;      // the list scrolls on its own
    if (y < box.scrollTop || y > box.scrollTop + box.clientHeight - 40) box.scrollTop = y - 40;
  }
}
// #notes is an area, #op-get.api.notes is one route: both can be sent to somebody
function follow() {
  const h = decodeURIComponent(location.hash.slice(1)), one = ops.find(o => 'op-' + o.id === h);
  tag = one ? one.tag : h; $('q').value = '';
  draw();
  if (one) { const d = $(h); d.open = true; d.scrollIntoView({ block: 'start' }); }
}
async function get(url) {
  const r = await fetch(url, { headers: Object.assign({}, localStorage.getItem('tmx_lang') && { 'X-Telemachus-Locale': localStorage.getItem('tmx_lang') }, token ? { Authorization: 'Bearer ' + token } : {}) });
  return { ok: r.ok, status: r.status, json: await r.json().catch(() => ({})) };
}
const say = (...kids) => { $('note').replaceChildren(...kids); $('note').hidden = false; };
async function start() {
  const [strings, config, brand, doc] = await Promise.all(['/docs/strings.json', '/api/config', '/api/branding', '/api/openapi.json']
    .map(u => get(u).catch(e => ({ ok: false, status: 0, json: { error: e.message } }))));
  const lang = [localStorage.getItem('tmx_lang'), (config.json.i18n || {}).default, 'en'].find(x => x && strings.json[x]) || 'en';
  L = Object.assign({}, strings.json.en, strings.json[lang]);
  document.documentElement.lang = lang;
  document.querySelectorAll('[data-t]').forEach(e => { e.textContent = t(e.dataset.t); });
  document.title = (brand.json.title ? brand.json.title + ' — ' : '') + t('title');
  const th = brand.json.theme || {};
  for (const [v, k] of [['--bg', 'bg'], ['--panel', 'surface'], ['--ink', 'ink'], ['--muted', 'muted'], ['--brand', 'brand'], ['--brandink', 'brandInk']])
    if (/^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6})$/.test(String(th[k] || ''))) document.documentElement.style.setProperty(v, th[k]);
  if (doc.status === 401) { say(t('signin') + ' ', el('a', { href: '/login', textContent: t('opentmach') })); return; }
  if (!doc.ok) { say(t('failed', { error: doc.json.error || doc.status })); return; }
  shapes = (doc.json.components || {}).schemas || {};
  ops = Object.entries(doc.json.paths).flatMap(([path, ms]) => Object.entries(ms).map(([method, op]) => ({ path, method, op, id: op.operationId, tag: op.tags[0],
    raw: op.requestBody && Object.keys(op.requestBody.content).find(k => k !== 'application/json'),
    schema: op.requestBody && op.requestBody.content && (op.requestBody.content['application/json'] || {}).schema,
    text: (method + ' ' + path + ' ' + (op.description || '') + ' ' + (op['x-tmach-permission'] || '')).toLowerCase() })));
  const n = {}; ops.forEach(o => { n[o.tag] = (n[o.tag] || 0) + 1; });
  $('ver').textContent = t('version', { v: doc.json.info.version, n: ops.length });
  $('tags').replaceChildren(...[['', t('all'), ops.length], ...Object.keys(n).sort().map(k => [k, k, n[k]])].map(([k, name, c]) => {
    const a = el('a', { href: '#' + k }, name, el('small', { textContent: c })); a.dataset.tag = k; return a; }));
  $('intro').replaceChildren(el('h2', { textContent: t('start') }), el('ul', {}, el('li', { textContent: t('s1') }), el('li', { textContent: t('s2') }),
    el('li', {}, t('s3') + ' ', el('code', { textContent: location.origin + '/llms.txt' })), el('li', {}, t('s4') + ' ', el('code', { textContent: location.origin + '/api/openapi.json' }))));
  $('cols').hidden = false;
  $('q').oninput = draw;
  addEventListener('hashchange', follow);
  follow();
}
start();
