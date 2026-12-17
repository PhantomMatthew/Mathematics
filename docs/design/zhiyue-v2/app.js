'use strict';
/* 外壳：工具函数、路由、侧栏、搜索、通知、导出、专注计时 */
const $ = (s, r = document) => r.querySelector(s), $$ = (s, r = document) => [...r.querySelectorAll(s)];
const esc = s => String(s ?? '').replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));

const FN = /^(sin|cos|tan|log|ln|lim)$/;
function tex(s) {
  const o = s.split(/([a-zA-Zαβθω]+)/).map((t, i) => i % 2
    ? (FN.test(t) ? `<span class="fn">${t}</span>` : `<i>${t}</i>`)
    : esc(t).replace(/-/g, '−')).join('');
  return `<span class="m${s.length <= 30 ? ' nw' : ''}">` + o
    .replace(/\{([^{}|]+)\|([^{}]+)\}/g, '<span class="fr"><span>$1</span><span>$2</span></span>')
    .replace(/√\(([^()]+)\)/g, '<span class="rt">√<span>$1</span></span>')
    .replace(/\^\(([^()]+)\)/g, '<sup>$1</sup>').replace(/\^(−?(?:<i>\w+<\/i>|[\d°]+))/g, '<sup>$1</sup>')
    .replace(/_\(([^()]+)\)/g, '<sub>$1</sub>').replace(/_((?:<i>\w+<\/i>|\d+))/g, '<sub>$1</sub>') + '</span>';
}
const fmt = s => String(s ?? '').split('$').map((t, i) => i % 2 ? tex(t) : esc(t)).join('')
  .replace(/\n/g, '<br>').replace(/\[\[/g, '<mark class="key">').replace(/\]\]/g, '</mark>');
const plain = s => String(s ?? '').replace(/\$|\[\[|\]\]/g, '').replace(/\{([^{}|]+)\|([^{}]+)\}/g, '$1/$2')
  .replace(/\^2/g, '²').replace(/\^3/g, '³').replace(/_(\w+)/g, '$1');

const ICONS = {
  dash: '<rect x="3" y="3" width="18" height="18" rx="5"/><path d="M8 13v3M12 8v8M16 11v5"/>',
  review: '<circle cx="12" cy="12" r="9"/><path d="m8 12.5 2.8 2.8L16 9.5"/>',
  book: '<path d="M5 4.5A1.5 1.5 0 0 1 6.5 3H19v15H6.5A1.5 1.5 0 0 0 5 19.5z"/><path d="M5 19.5A1.5 1.5 0 0 0 6.5 21H19M9 8h6"/>',
  camera: '<path d="M4 8h3l1.5-2.5h7L17 8h3a1 1 0 0 1 1 1v9a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V9a1 1 0 0 1 1-1z"/><circle cx="12" cy="13" r="3.5"/>',
  spark: '<path d="M11 3c.6 4.6 2.9 6.9 7.5 7.5C13.9 11.1 11.6 13.4 11 18c-.6-4.6-2.9-6.9-7.5-7.5C8.1 9.900 10.4 7.6 11 3z"/><path d="M19 15v5M16.5 17.5h5"/>',
  pencil: '<path d="M4 20l1-4.5L16.500 4a2.1 2.1 0 0 1 3 3L8 18.5z"/><path d="M14.5 6l3 3"/>',
  graph: '<circle cx="6" cy="6" r="2.5"/><circle cx="18" cy="8" r="2.5"/><circle cx="9" cy="18" r="2.5"/><path d="M8.4 6.4l7.200 1.200M6.7 8.4l1.700 7.200M16.400 9.900l-5.700 6.400"/>',
  library: '<rect x="3" y="4" width="4" height="16" rx="1"/><rect x="9" y="4" width="4" height="16" rx="1"/><path d="m15.5 7 3.400-1 2.800 12.500-3.400 1z"/>',
  cal: '<rect x="3.5" y="5" width="17" height="15.5" rx="3"/><path d="M8 3v4M16 3v4M3.500 10h17"/>',
  chart: '<path d="M3 20h18M6.500 20v-6M11 20V6M15.500 20v-9M20 20v-4"/>',
  trophy: '<path d="M8 4h8v5a4 4 0 0 1-8 0z"/><path d="M8 6H5a3 3 0 0 0 3 4M16 6h3a3 3 0 0 1-3 4M12 13v4M8.500 20h7M10 17h4"/>',
  users: '<circle cx="9" cy="8" r="3.200"/><path d="M3 20a6 6 0 0 1 12 0"/><circle cx="17" cy="9" r="2.500"/><path d="M17 14a4.500 4.500 0 0 1 4 6"/>',
  gear: '<path d="M12 3l7.800 4.500v9L12 21l-7.800-4.500v-9z"/><circle cx="12" cy="12" r="3"/>',
  logout: '<path d="M14 4h4a2 2 0 0 1 2 2v12a2 2 0 0 1-2 2h-4"/><path d="M10 8l-4 4 4 4M6 12h9"/>',
  search: '<circle cx="11" cy="11" r="6.500"/><path d="m16 16 4 4"/>',
  bell: '<path d="M6 16v-5a6 6 0 0 1 12 0v5l1.500 2h-15z"/><path d="M10 20.500a2.200 2.200 0 0 0 4 0"/>',
  left: '<path d="m14 6-6 6 6 6"/>', right: '<path d="m10 6 6 6-6 6"/>',
  arrow: '<path d="M5 12h14M13 6l6 6-6 6"/>', plus: '<path d="M12 5v14M5 12h14"/>', x: '<path d="M6 6l12 12M18 6 6 18"/>',
  trash: '<path d="M4 7h16M9 7V4.500h6V7M6.500 7l1 13h9l1-13M10 11v5M14 11v5"/>',
  upload: '<path d="M12 16V5M7 9l5-5 5 5M5 20h14"/>',
  tag: '<path d="M3.500 12.500v-8h8l9 9-8 8z"/><circle cx="8" cy="9" r="1.300"/>',
  clock: '<circle cx="12" cy="12" r="9"/><path d="M12 7v5.500l3.500 2"/>',
  play: '<path d="M8 5.500v13l10.500-6.500z"/>', pause: '<path d="M8 5v14M16 5v14"/>', stop: '<rect x="6" y="6" width="12" height="12" rx="2.500"/>',
  send: '<path d="M12 19V5M6 11l6-6 6 6"/>',
  flag: '<path d="M6 21V5a2 2 0 0 1 2-2h8a2 2 0 0 1 2 2v16l-6-4.500z"/>',
  eye: '<path d="M2.500 12S6 5.500 12 5.500 21.500 12 21.500 12 18 18.500 12 18.500 2.500 12 2.500 12z"/><circle cx="12" cy="12" r="2.800"/>',
  file: '<path d="M6 3h8l5 5v13H6z"/><path d="M14 3v5h5M9 13h6M9 17h6"/>',
  image: '<rect x="3" y="4" width="18" height="16" rx="3"/><circle cx="8.500" cy="9.500" r="1.700"/><path d="m4 17 5-5 4 4 3-3 4 4"/>',
  sync: '<path d="M20 11a8 8 0 0 0-14.300-4.300L4 8.500M4 4v4.500h4.500M4 13a8 8 0 0 0 14.300 4.300L20 15.500M20 20v-4.500h-4.500"/>',
  bulb: '<path d="M9 17h6M10 20.500h4M8.500 14a6 6 0 1 1 7 0c-.6.6-1 1.500-1 3h-5c0-1.500-.4-2.400-1-3z"/>',
  check: '<path d="m5 12.500 4.500 4.500L19 7.500"/>',
  note: '<rect x="5" y="3" width="15" height="18" rx="2.500"/><path d="M3 8h4M3 12h4M3 16h4M11 8.500h5M11 12.500h4"/>',
  target: '<circle cx="12" cy="12" r="9"/><circle cx="12" cy="12" r="4.500"/><circle cx="12" cy="12" r=".8"/>',
  scan: '<path d="M4 8V6a2 2 0 0 1 2-2h2M16 4h2a2 2 0 0 1 2 2v2M20 16v2a2 2 0 0 1-2 2h-2M8 20H6a2 2 0 0 1-2-2v-2M4 12h16"/>',
  keyboard: '<rect x="2.500" y="6" width="19" height="12" rx="3"/><path d="M6.500 10h.01M10 10h.01M13.500 10h.01M17 10h.01M7 14h10"/>',
  shield: '<path d="M12 3l7.500 3v5.500c0 4.500-3 8-7.500 9.500-4.500-1.500-7.500-5-7.500-9.500V6z"/><path d="m9 12 2.200 2.200L15 10.400"/>',
  cpu: '<rect x="6" y="6" width="12" height="12" rx="2.500"/><path d="M9.500 3v3M14.500 3v3M9.500 18v3M14.500 18v3M3 9.500h3M3 14.500h3M18 9.500h3M18 14.500h3"/>',
  redo: '<path d="M19 12a7 7 0 1 1-2.200-5.100M19 4v4.500h-4.500"/>',
  print: '<path d="M7 9V4h10v5M7 17H5a2 2 0 0 1-2-2v-4a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2v4a2 2 0 0 1-2 2h-2"/><rect x="7" y="14" width="10" height="6" rx="1"/>',
  lock: '<rect x="5" y="10.500" width="14" height="10" rx="2.500"/><path d="M8 10.500V8a4 4 0 0 1 8 0v2.500"/>',
  phone: '<rect x="7" y="2.500" width="10" height="19" rx="2.500"/><path d="M11 18h2"/>',
  cloud: '<path d="M7 18.500a4.500 4.500 0 0 1-.6-8.960A6 6 0 0 1 18 10.600a4 4 0 0 1-.5 7.900z"/>',
  sound: '<path d="M4 9.500v5h3.500L12 18V6L7.500 9.500z"/><path d="M15.500 9a4 4 0 0 1 0 6M18 6.500a7.500 7.500 0 0 1 0 11"/>'
};
document.body.insertAdjacentHTML('afterbegin', '<svg width="0" height="0" style="position:absolute" aria-hidden="true">' +
  Object.entries(ICONS).map(([k, v]) => `<symbol id="i-${k}" viewBox="0 0 24 24">${v}</symbol>`).join('') + '</svg>');
const ic = (n, c = '') => `<svg class="ic ${c}" aria-hidden="true"><use href="#i-${n}"/></svg>`;

const ST = { u: ['未掌握', 'st-u'], r: ['复习中', 'st-r'], m: ['已掌握', 'st-m'] };
const TYPES = { review: '复习', practice: '练习', read: '阅读', note: '笔记', class: '作业', compete: '竞赛' };
const kst = k => k.m >= 80 ? 'm' : k.m >= 50 ? 'r' : 'u';
const M = id => DB.mistakes.find(x => x.id === id), KP = id => DB.kps.find(x => x.id === id);
const SEC = id => DB.secs.find(x => x.id === id), NOTE = id => DB.notes.find(x => x.id === id);
const cnt = s => DB.mistakes.filter(m => m.st === s).length;
const dueN = () => DB.mistakes.filter(m => m.due).length;
const weak = () => [...DB.kps].sort((a, b) => a.m - b.m);
const dayEv = d => DB.events.filter(e => e.d === d).sort((a, b) => a.s.localeCompare(b.s));
const stChip = s => `<span class="chip ${ST[s][1]}">${ST[s][0]}</span>`;
const kpOpts = sel => DB.kps.map(k => `<option value="${k.id}" ${k.id === sel ? 'selected' : ''}>${esc(k.name)}</option>`).join('');
const shuffle = a => { a = [...a]; for (let i = a.length - 1; i > 0; i--) { const j = Math.floor(Math.random() * (i + 1)); [a[i], a[j]] = [a[j], a[i]]; } return a; };
const dur = s => s >= 60 ? `${Math.round(s / 60)} 分钟` : `${s} 秒`;
const mh = t => `<div class="row between"><h2 class="h2">${t}</h2><button class="rb sm" data-a="close" aria-label="关闭">${ic('x')}</button></div>`;
function ring(v, c, sz = 54) {
  const r = sz / 2 - 5, C = 2 * Math.PI * r, h = sz / 2;
  return `<svg width="${sz}" height="${sz}" viewBox="0 0 ${sz} ${sz}" aria-hidden="true"><circle cx="${h}" cy="${h}" r="${r}" fill="none" stroke="#e9edf4" stroke-width="5"/><circle cx="${h}" cy="${h}" r="${r}" fill="none" stroke="${c}" stroke-width="5" stroke-linecap="round" stroke-dasharray="${(C * v / 100).toFixed(1)} ${C.toFixed(1)}" transform="rotate(-90 ${h} ${h})"/><text x="${h}" y="${h}" dy=".36em" text-anchor="middle" font-size="${sz > 60 ? 14 : 11.5}" font-weight="600" fill="#25262b">${v}%</text></svg>`;
}

const NAV = [['home', 'dash', '学习首页'], ['review', 'review', '今日复习'], ['mistakes', 'book', '错题本'], ['capture', 'camera', '录入错题'],
  ['tutor', 'spark', 'AI 导师'], ['practice', 'pencil', '智能练习'], ['graph', 'graph', '知识图谱'], ['library', 'library', '资料库'],
  ['plan', 'cal', '学习计划'], ['stats', 'chart', '学习报告'], ['compete', 'trophy', '竞赛训练'], ['groups', 'users', '班级与家庭']];

const S = {
  page: 'home', logged: true, mini: false, sync: 'ok', syncAt: '刚刚', week: 0, tmp: {},
  mf: { st: 'all', q: '', tag: '' }, msel: 'm1', shown: {}, hint: {},
  rv: { q: DB.mistakes.filter(m => m.due).map(m => m.id), i: 0, shown: false, log: [] },
  cap: { step: 1 },
  tu: { sid: 't1', draft: '' },
  pr: { mode: 'setup', kp: 'kp3', n: 3, src: 'weak', qs: [], i: 0 },
  kp: 'kp3', gview: 'graph', gf: 'all',
  lib: { tab: 'book', sec: 's32', note: 'n1', flash: false, mark: {} },
  plan: { day: 0 },
  cp: 'c1', ch: {}, cs: {},
  grp: 'class', asg: 'a1', pick: {},
  set: { nt: { review: true, assign: true, sys: false }, quiet: true, qs: '22:30', qe: '07:00' },
  llm: {
    providers: [
      { id: 'ollama', name: 'Ollama（本机）', short: '本地', kind: 'local', url: 'http://127.0.0.1:11434/v1', key: '', models: ['qwen2.5:7b', 'qwen2.5:14b', 'qwen2.5:32b'], on: true, test: null, found: null },
      { id: 'deepseek', name: 'DeepSeek', short: 'DeepSeek', kind: 'cloud', url: 'https://api.deepseek.com/v1', key: '', models: ['deepseek-chat', 'deepseek-reasoner'], on: false, test: null, found: null },
      { id: 'qwen', name: '通义千问', short: '通义千问', kind: 'cloud', url: 'https://dashscope.aliyuncs.com/compatible-mode/v1', key: '', models: ['qwen-plus'], on: false, test: null, found: null }],
    routes: { tutor: ['ollama', 'qwen2.5:14b'], grade: ['ollama', 'qwen2.5:14b'], gen: ['ollama', 'qwen2.5:14b'], verify: ['ollama', 'qwen2.5:7b'], tag: ['ollama', 'qwen2.5:7b'] },
    fb: { on: true, to: ['ollama', 'qwen2.5:7b'] }, timeout: 25, quota: 40, preview: false,
    embed: { m: 'lm', chunk: 400, topk: 4, at: '今天 08:12', busy: 0, stale: false }
  },
  usage: { tutor: 0, grade: 0, gen: 0, diag: 0, plan: 0 },
  mai: true, rai: true, mtab: 'list', mbook: '', pp: 'pp1', diag: {}, sdraft: '', sel: '', tmode: 'chat', as: {}, tview: 'ta1', tsub: null, speaking: null, codesShown: false,
  focus: { on: false, paused: false, total: 1500, left: 1500, start: null },
  lg: { tab: 'phone', cd: 0, mode: 'in', hprev: false, hs: { report: true, mistakes: false, focus: true, plan: true } }
};
const A = {}, I = {}, PAGES = {};
let SEQ = 100;

/* ---------- 模型路由与用量 ---------- */
const TASKS = { tutor: '辅导对话', grade: '分步评估与判分', gen: '变式出题', verify: '交叉验证', tag: '知识点标注' };
const BANK = id => DB.bank.find(q => q.id === id);
const inBook = (m, b) => b.type === 'manual' ? b.ids.includes(m.id) : (!b.rule.st || m.st === b.rule.st) && (!b.rule.kp || m.kp === b.rule.kp);
const prov = id => S.llm.providers.find(p => p.id === id);
const route = t => { const [pid, model] = S.llm.routes[t], p = prov(pid); return { p, model, cloud: p.kind === 'cloud', label: `${p.short} · ${model}` }; };
const needPreview = t => route(t).cloud || S.llm.preview;
const usedAI = () => Object.values(S.usage).reduce((a, b) => a + b, 0);
function useAI(k) {
  if (usedAI() >= S.llm.quota) { toast(`今天的 ${S.llm.quota} 次 AI 调用已经用完，明天恢复`); return false; }
  S.usage[k]++; return true;
}

function addMistake(f) {
  const id = 'm' + (++SEQ);
  DB.mistakes.unshift({ id, kp: f.kp, stem: f.stem, my: f.my || '', ans: f.ans, sol: f.sol || '', hints: f.hints || [],
    causes: [...(f.causes || [])], tags: [...(f.tags || [])], diff: f.diff || 1, src: f.src || '手动录入', at: md(NOW),
    st: 'u', due: true, iv: 0, hist: [{ d: '今天', t: '录入', r: '已排入今日复习' }] });
  S.rv.q.push(id);
  return id;
}

/* ---------- 反馈：提示条、弹窗、同步状态 ---------- */
let toastT, syncT;
function toast(m) { const t = $('#toast'); t.textContent = m; t.classList.add('on'); clearTimeout(toastT); toastT = setTimeout(() => t.classList.remove('on'), 2400); }
function modal(html, cls = '') { const d = $('#dlg'); d.className = cls; d.innerHTML = `<div class="dlgc">${html}</div>`; if (!d.open) d.showModal(); }
function closeModal() { const d = $('#dlg'); if (d.open) d.close(); d.innerHTML = ''; }
function confirmModal(title, body, act, label = '确认', danger = true) {
  modal(`${mh(title)}<p class="mut">${body}</p><div class="row end"><button class="btn" data-a="close">取消</button><button class="btn ${danger ? 'red' : 'pri'}" data-a="${act}">${label}</button></div>`);
}
const syncHTML = () => `<span id="syncc" class="sync ${S.sync}" title="同步状态">${ic(S.sync === 'ok' ? 'check' : 'sync')}<em>${S.sync === 'ok' ? '已同步' : '同步中…'}</em></span>`;
function touch() {
  S.sync = 'busy'; const c = $('#syncc'); if (c) c.outerHTML = syncHTML();
  clearTimeout(syncT);
  syncT = setTimeout(() => { S.sync = 'ok'; S.syncAt = `今天 ${hm(new Date())}`; const e = $('#syncc'); if (e) e.outerHTML = syncHTML(); if (S.page === 'settings' && S.logged) render(); }, 1300);
}
A.close = () => closeModal();

/* ---------- 路由与外壳 ---------- */
let lastPage = '';
function go(p, o) { if (o) Object.assign(S, o); S.page = p; history.replaceState(null, '', '#' + p); render(); }
A.go = p => go(p);
A.mini = () => { S.mini = !S.mini; render(); };

function renderSide() {
  const due = dueN(), badge = { review: due ? `<b class="bdg">${due}</b>` : '', tutor: '<b class="bdg solid">AI</b>' };
  $('#fold').innerHTML = ic('left');
  $('#nav').innerHTML = NAV.map(([p, i, t]) => `<button data-a="go:${p}" class="${S.page === p ? 'on' : ''}" title="${t}"${S.page === p ? ' aria-current="page"' : ''}>${ic(i)}<span>${t}</span>${badge[p] || ''}</button>`).join('');
  $('#nav2').innerHTML = `<button data-a="go:settings" class="${S.page === 'settings' ? 'on' : ''}" title="设置">${ic('gear')}<span>设置</span></button><button data-a="logout" title="退出登录">${ic('logout')}<span>退出登录</span></button>`;
  renderFocus();
}
function renderTools() {
  const f = S.focus, un = DB.notif.some(n => n.un);
  $('#tools').innerHTML = (f.on ? `<button class="fchip${f.paused ? ' paused' : ''}" data-a="fpause" title="${f.paused ? '继续专注' : '暂停专注'}">${ic('target')}<b data-ft>${ftxt()}</b></button>` : '') + syncHTML() +
    `<button class="rb" data-a="palette" aria-label="搜索" title="搜索（⌘K）">${ic('search')}</button><button class="rb" data-a="bell" aria-label="通知${un ? '，有未读' : ''}" title="通知">${ic('bell')}${un ? '<i class="dot"></i>' : ''}</button>`;
}
function render() {
  if (!S.logged) { $('#shell').hidden = true; $('#login').hidden = false; $('#login').innerHTML = loginView(); return; }
  $('#login').hidden = true; $('#shell').hidden = false;
  if (!PAGES[S.page]) S.page = 'home';
  const P = PAGES[S.page], v = $('#view'), same = lastPage === S.page, keep = {}, top = same ? v.scrollTop : 0;
  const ae = document.activeElement, fid = same && ae && ae.id && v.contains(ae) ? ae.id : '', pos = fid ? ae.selectionStart : null;
  $('#selpop').hidden = true;
  if (same) $$('[data-keep]').forEach(e => keep[e.dataset.keep] = e.scrollTop);
  $('#win').classList.toggle('mini', S.mini);
  renderSide(); renderTools();
  $('#h1').innerHTML = P.title(); $('#h1').className = S.page === 'home' ? 'big' : '';
  $('#sub').innerHTML = P.sub ? P.sub() : ''; $('#sub').hidden = !P.sub;
  v.className = P.fit ? 'fit' : ''; v.innerHTML = P.view();
  const rail = $('#rail'); rail.hidden = S.page !== 'home'; rail.innerHTML = S.page === 'home' ? railView() : '';
  v.scrollTop = top;
  if (same) $$('[data-keep]').forEach(e => { if (keep[e.dataset.keep]) e.scrollTop = keep[e.dataset.keep]; });
  lastPage = S.page;
  if (P.after) P.after();
  if (fid) { const e = document.getElementById(fid); if (e) { e.focus(); if (pos != null) try { e.setSelectionRange(pos, pos); } catch (x) { /* 该输入类型不支持光标定位 */ } } }
}

/* ---------- 事件委托 ---------- */
document.addEventListener('click', e => {
  const el = e.target.closest('[data-a]'), pop = $('#pop');
  if (!pop.hidden && !e.target.closest('#pop') && !(el && el.dataset.a === 'bell')) pop.hidden = true;
  if (e.target.id === 'dlg') { closeModal(); return; }
  if (!el || el.disabled) return;
  const [n, ...args] = el.dataset.a.split(':');
  if (el.hasAttribute('data-pal')) closeModal();
  if (A[n]) A[n](...args, el);
});
document.addEventListener('input', e => { const el = e.target.closest('[data-i]'); if (el && I[el.dataset.i]) I[el.dataset.i](el.value, el); });
document.addEventListener('change', e => { const el = e.target.closest('[data-c]'); if (!el) return; const [n, ...a] = el.dataset.c.split(':'); if (A[n]) A[n](...a, el); });
document.addEventListener('keydown', e => {
  const t = e.target;
  if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'k') { e.preventDefault(); if (S.logged) A.palette(); return; }
  if (e.key === 'Escape') $('#pop').hidden = true;
  if (e.key === 'Enter' && t.dataset && t.dataset.enter && !e.shiftKey && !e.isComposing) {
    e.preventDefault(); const [n, ...a] = t.dataset.enter.split(':'); if (A[n]) A[n](...a, t); return;
  }
  if ((e.key === 'Enter' || e.key === ' ') && t.matches && t.matches('g[data-a]')) { e.preventDefault(); t.dispatchEvent(new MouseEvent('click', { bubbles: true })); return; }
  if (S.logged && S.page === 'review' && !$('#dlg').open && !/INPUT|TEXTAREA|SELECT|BUTTON/.test(t.tagName)) {
    if (e.key === ' ') { e.preventDefault(); A.rvshow(); }
    else if ('1234'.includes(e.key) && S.rv.shown) A.grade(['again', 'hard', 'good', 'easy'][e.key - 1]);
  }
});
$('#dlg').addEventListener('close', () => { const d = $('#dlg'); if (!d.open) d.innerHTML = ''; });

/* ---------- 全局搜索 ---------- */
function palItems(q) {
  q = q.trim().toLowerCase();
  const all = [...NAV.map(([p, i, t]) => ({ g: '页面', i, t, a: 'go:' + p })), { g: '页面', i: 'gear', t: '设置', a: 'go:settings' }, { g: '页面', i: 'cpu', t: '模型设置', a: 'go:models' },
    ...DB.mistakes.map(m => ({ g: '错题', i: 'book', t: plain(m.stem), a: 'mopen:' + m.id })),
    ...DB.kps.map(k => ({ g: '知识点', i: 'graph', t: k.name, a: 'kopen:' + k.id })),
    ...DB.notes.map(n => ({ g: '笔记', i: 'note', t: n.title || '未命名笔记', a: 'nopen:' + n.id })),
    ...DB.secs.map(s => ({ g: '教材', i: 'library', t: `${s.no} ${s.title}`, a: 'read:' + s.id }))];
  return (q ? all.filter(x => x.t.toLowerCase().includes(q)) : all.filter(x => x.g === '页面')).slice(0, 9);
}
function palResults(q) {
  const r = palItems(q);
  return r.length ? r.map(x => `<button class="palit" data-a="${x.a}" data-pal>${ic(x.i)}<span class="grow clamp1">${esc(x.t)}</span><em>${x.g}</em></button>`).join('')
    : `<p class="mut pad">没有找到「${esc(q)}」。试试知识点名称，或题干里的词。</p>`;
}
A.palette = () => {
  modal(`<label class="row palin">${ic('search')}<input id="palq" placeholder="搜索页面、错题、知识点、笔记、教材" data-i="pal" data-enter="palgo" autocomplete="off" aria-label="全局搜索"></label><div id="palr">${palResults('')}</div><p class="mut sm">回车打开第一项 · Esc 关闭</p>`, 'pald');
  $('#palq').focus();
};
I.pal = v => { $('#palr').innerHTML = palResults(v); };
A.palgo = () => { const b = $('#palr .palit'); if (b) b.click(); };
A.mopen = id => { S.mf = { st: 'all', q: '', tag: '' }; S.mbook = ''; S.mtab = 'list'; S.msel = id; go('mistakes'); };
A.kopen = id => { S.kp = id; S.gview = 'graph'; S.gf = 'all'; go('graph'); };
A.nopen = id => { S.lib.tab = 'note'; S.lib.note = id; go('library'); };
A.read = id => { S.lib.tab = 'book'; S.lib.sec = id; S.lib.flash = false; go('library'); };
A.cite = (t, id) => { if (t === 'sec') { S.lib.tab = 'book'; S.lib.sec = id; S.lib.flash = true; go('library'); } else if (t === 'mistake') A.mopen(id); else A.nopen(id); };

/* ---------- 通知 ---------- */
A.bell = el => {
  const p = $('#pop');
  if (!p.hidden) { p.hidden = true; return; }
  p.innerHTML = `<div class="row between"><h3 class="h3">通知</h3><button class="lnk" data-a="readall">全部已读</button></div>` +
    DB.notif.map(n => `<button class="nt${n.un ? ' un' : ''}" data-a="ntgo:${n.id}"><span class="nt-i">${ic(n.ic)}</span><span class="grow"><b>${esc(n.t)}</b><span>${esc(n.b)}</span><em>${esc(n.time)}</em></span></button>`).join('');
  const r = el.getBoundingClientRect(), w = $('#win').getBoundingClientRect();
  p.style.top = (r.bottom - w.top + 10) + 'px'; p.style.right = Math.max(12, w.right - r.right) + 'px';
  p.hidden = false;
};
A.readall = () => { DB.notif.forEach(n => n.un = false); $('#pop').hidden = true; renderTools(); };
A.ntgo = id => { const n = DB.notif.find(x => x.id === id); n.un = false; $('#pop').hidden = true; go(n.go); };

/* ---------- 导出与打印 ---------- */
const exList = () => { const x = S.ex; return DB.mistakes.filter(m => x.scope === 'all' || (x.scope === 'u' && m.st === 'u') || (x.scope === 'due' && m.due) || (x.scope === 'kp' && m.kp === x.kp)); };
function sheetHTML() {
  const x = S.ex, head = t => `<div class="sh-h"><b>${t}</b><span>${esc(DB.user.name)} · ${DB.user.grade} · ${md(NOW)}</span></div>`;
  if (x.kind === 'report') {
    const h = DB.prHist, ok = h.reduce((a, p) => a + p.ok, 0), n = h.reduce((a, p) => a + p.n, 0), cs = {};
    DB.mistakes.forEach(m => m.causes.forEach(c => cs[c] = (cs[c] || 0) + 1));
    return `<div class="sheet">${head('学习报告')}<p>错题共 ${DB.mistakes.length} 道：未掌握 ${cnt('u')} 道，复习中 ${cnt('r')} 道，已掌握 ${cnt('m')} 道。</p><p>练习 ${h.length} 组，共 ${n} 题，答对 ${ok} 题${n ? `，正确率 ${Math.round(ok / n * 100)}%` : ''}。</p><h4>知识点掌握度</h4><table>${weak().map(k => `<tr><td>${esc(k.name)}</td><td>${k.m}%</td><td>${ST[kst(k)][0]}</td></tr>`).join('')}</table><h4>错因分布</h4><p>${Object.entries(cs).sort((a, b) => b[1] - a[1]).map(([c, v]) => `${c} ${v} 次`).join('　') || '暂无记录'}</p></div>`;
  }
  const l = exList();
  return `<div class="sheet">${head('错题集')}${l.map((m, i) => `<div class="sh-q"><p><b>${i + 1}.</b> ${fmt(m.stem)}　<em>〔${esc(KP(m.kp).name)}〕</em></p>${x.blank ? '<div class="sh-b"></div>' : ''}${x.ans ? `<p class="sh-a">答案：${fmt(m.ans)}${m.sol ? `<br>解析：${fmt(m.sol)}` : ''}</p>` : ''}</div>`).join('') || '<p>所选范围内没有错题。</p>'}</div>`;
}
function exModal() {
  const x = S.ex, sw = (k, t) => `<div class="row between"><span>${t}</span><button class="sw" role="switch" aria-checked="${x[k]}" aria-label="${t}" data-a="extog:${k}"></button></div>`;
  modal(`${mh('导出与打印')}<div class="exw"><div class="col form">
    <div class="seg"><button class="${x.kind === 'mistakes' ? 'on' : ''}" data-a="exkind:mistakes">错题集</button><button class="${x.kind === 'report' ? 'on' : ''}" data-a="exkind:report">学习报告</button></div>
    ${x.kind === 'mistakes' ? `<label class="field"><span>范围</span><select class="inp" data-c="exsel:scope"><option value="all" ${x.scope === 'all' ? 'selected' : ''}>全部错题（${DB.mistakes.length}）</option><option value="u" ${x.scope === 'u' ? 'selected' : ''}>未掌握（${cnt('u')}）</option><option value="due" ${x.scope === 'due' ? 'selected' : ''}>今日待复习（${dueN()}）</option><option value="kp" ${x.scope === 'kp' ? 'selected' : ''}>按知识点</option></select></label>
    ${x.scope === 'kp' ? `<label class="field"><span>知识点</span><select class="inp" data-c="exsel:kp">${kpOpts(x.kp)}</select></label>` : ''}${sw('ans', '附答案与解析')}${sw('blank', '留出订正空白')}` : '<p class="mut sm">报告包含错题概况、练习正确率、知识点掌握度与错因分布。</p>'}
    <span class="grow"></span><button class="btn pri" data-a="print">${ic('print')}打印 / 存为 PDF</button></div>
    <div class="exp" data-keep="ex">${sheetHTML()}</div></div>`, 'wide');
}
A.export = k => { S.ex = { kind: k === 'report' ? 'report' : 'mistakes', scope: 'all', kp: 'kp3', ans: true, blank: true }; exModal(); };
A.exkind = k => { S.ex.kind = k; exModal(); };
A.exsel = (k, el) => { S.ex[k] = el.value; exModal(); };
A.extog = k => { S.ex[k] = !S.ex[k]; exModal(); };
A.print = () => { $('#print').innerHTML = sheetHTML(); window.print(); };

/* ---------- 专注计时 ---------- */
let focusT;
const ftxt = () => { const l = S.focus.left; return `${pad(Math.floor(l / 60))}:${pad(l % 60)}`; };
function renderFocus() {
  const f = S.focus;
  $('#focus').innerHTML = `<button class="fmini" data-a="mini" aria-label="展开侧栏查看专注模式" title="专注模式">${ic('target')}</button>` + (f.on
    ? `<div class="fc on"><span class="fc-l">${f.paused ? '已暂停' : '专注中'}</span><b class="fc-t" data-ft>${ftxt()}</b><div class="row"><button class="fbtn" data-a="fpause">${ic(f.paused ? 'play' : 'pause')}${f.paused ? '继续' : '暂停'}</button><button class="fbtn" data-a="fend">${ic('stop')}结束</button></div></div>`
    : `<div class="fc"><span class="fc-s">${ic('spark')}</span><b>专注模式</b><p>放下干扰，专心学一会儿</p><div class="row"><button class="fmin${f.total === 1500 ? ' on' : ''}" data-a="fset:25" aria-pressed="${f.total === 1500}">25 分钟</button><button class="fmin${f.total === 2700 ? ' on' : ''}" data-a="fset:45" aria-pressed="${f.total === 2700}">45 分钟</button></div><button class="fgo" data-a="fstart">开始专注${ic('arrow')}</button></div>`);
}
function focusDone(full) {
  const f = S.focus, sec = f.total - f.left;
  clearInterval(focusT); f.on = false; f.paused = false; f.left = f.total;
  if (sec > 0) { DB.focusLog.unshift({ sec, at: `今天 ${hm(f.start)}` }); touch(); }
  renderFocus(); renderTools();
  toast(full ? '专注完成，休息一下吧' : `已结束，本次专注 ${dur(sec)}`);
  if (S.page === 'stats' && S.logged) render();
}
A.fset = m => { S.focus.total = S.focus.left = m * 60; renderFocus(); };
A.fstart = () => {
  const f = S.focus; f.on = true; f.paused = false; f.left = f.total; f.start = new Date();
  clearInterval(focusT);
  focusT = setInterval(() => { if (f.paused) return; f.left--; $$('[data-ft]').forEach(e => e.textContent = ftxt()); if (f.left <= 0) focusDone(true); }, 1000);
  renderFocus(); renderTools(); toast('专注开始');
};
A.fpause = () => { S.focus.paused = !S.focus.paused; renderFocus(); renderTools(); };
A.fend = () => focusDone(false);

A.logout = () => confirmModal('退出登录', '退出后需要重新登录才能继续学习。本机未同步的修改会保留。', 'logout2', '退出登录', false);
A.logout2 = () => { closeModal(); stopSpeak(); S.logged = false; history.replaceState(null, '', '#login'); render(); };
