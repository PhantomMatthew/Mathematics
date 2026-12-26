'use strict';
/* AI 导师 · 智能练习 · 知识图谱 · 资料库 */

/* ---------- AI 导师（演示：回答为脚本化示例） ---------- */
const sess = () => DB.sessions.find(s => s.id === S.tu.sid) || DB.sessions[0];
const srcGet = s => s.t === 'sec' ? SEC(s.id) : s.t === 'mistake' ? M(s.id) : NOTE(s.id);
const keyOf = o => (o.paras.join('').match(/\[\[(.+?)\]\]/) || [0, ''])[1];
function srcInfo(s) {
  const o = srcGet(s); if (!o) return null;
  return s.t === 'sec' ? { ic: 'library', name: `讲义 ${o.no} · ${o.title}`, sub: `第 ${o.page} 页`, ex: keyOf(o) }
    : s.t === 'mistake' ? { ic: 'book', name: `错题 · ${KP(o.kp).name}`, sub: o.src, ex: o.stem }
    : { ic: 'note', name: `笔记 · ${o.title || '未命名'}`, sub: o.at, ex: o.body.split('\n')[0] || '（空白笔记）' };
}
function newSession(src, title) {
  const s = { id: 't' + (++SEQ), title: title || '新对话', src, msgs: [], stage: 0, reveal: false };
  DB.sessions.unshift(s); S.tu.sid = s.id; S.tu.draft = ''; return s;
}
const PRE = [
  [/对称/, '把图上横坐标为 1 和 3 的两个点放在一起看，它们到 2 的距离都是 1。\n代入后平方项分别是 $(-1)^2$ 和 $1^2$，都等于 1；再减去同一个 1，高度相同。这样的点总是成对出现，正中间就是对称轴 $x=2$。'],
  [/加\s*2|\+\s*2/, '还是用同一个办法：找出让平方项为零的位置。\n$x+2=0$，所以 $x=-2$。平方项的最小值仍然是 0，外面的 $-1$ 没变，所以新顶点是 $(-2,-1)$，在原来顶点的左边 4 个单位。'],
  [/右|顶点|减\s*2/, '先别急着记「左加右减」。试着找一个数，让括号里的 $x-2$ 恰好为零。\n$x-2=0$，所以 $x=2$。这时平方项最小，函数值也最小：顶点在原点右侧 2 个单位、下方 1 个单位。']
];
function tutorReply(ss, q) {
  const src = ss.src.filter(srcGet);
  if (!src.length) return { x: '我只依据你的资料来回答。请先在右侧关联一道错题、一节教材或一条笔记，再把问题发给我。', c: [] };
  const f = src[0], o = srcGet(f), quote = (q.match(/「(.+?)」/) || [])[1]; let x;
  if (f.t === 'mistake') {
    if (ss.reveal) x = `完整思路：${o.sol || '这道题还没有填写解析。'}\n所以答案是 ${o.ans}。建议合上答案，再独立做一遍。`;
    else if (!o.hints.length) x = `这道题考查的是「${KP(o.kp).name}」。先说说你的思路：你打算从哪一步入手？\n如果需要完整解析，可以打开「允许给出答案」。`;
    else { const n = ss.stage || 0; x = n < o.hints.length ? (n ? '' : '先不看答案，我们一步一步来。\n') + o.hints[n] : '你已经走到最后一步了。把前面两步连起来写一遍；如果还是卡住，打开「允许给出答案」，我会给出完整解析。'; ss.stage = n + 1; }
  } else if (f.t === 'sec') {
    const p = f.id === 's32' && PRE.find(([k]) => k.test(q));
    const nz = t => plain(t).replace(/[\s−-]/g, ''), isKey = quote && (nz(keyOf(o)).includes(nz(quote)) || nz(quote).includes(nz(keyOf(o))));
    x = (quote ? `你划出的是「${quote}」。\n` : '') + (p ? p[1] : isKey ? `这正是本节最关键的一句。\n${o.coach}` : `讲义 ${o.no} 里最关键的一句是：「${keyOf(o)}」\n${o.coach}`);
  } else x = `你的笔记《${o.title || '未命名'}》里记着：「${o.body.split('\n')[0] || '（空白）'}」\n试着用这条方法回答刚才的问题，把第一步写给我看。`;
  return { x, c: src.map(s => ({ t: s.t, id: s.id })) };
}
function msgsHTML(ss) {
  return ss.msgs.map((m, i) => m.r === 'u' ? `<div class="mu">${fmt(m.x)}</div>`
    : `<div class="ma"><span class="ma-i">${ic('spark')}</span><div class="grow">${m.x.split('\n').map(p => `<p>${fmt(p)}</p>`).join('')}
        <div class="row wrap ma-f">${(m.c || []).map(c => { const n = srcInfo(c); return n ? `<button class="cite" data-a="cite:${c.t}:${c.id}">${ic(n.ic)}<span class="clamp1">${esc(n.name)}</span></button>` : ''; }).join('')}<span class="grow"></span>
        ${m.saved && NOTE(m.saved) ? `<button class="lnk" data-a="nopen:${m.saved}">查看笔记</button>` : `<button class="lnk" data-a="tnote:${ss.id}:${i}">${ic('note')}存为笔记</button>`}</div></div></div>`).join('')
    + (ss.busy ? `<div class="ma"><span class="ma-i">${ic('spark')}</span><p class="mut typing">正在思考<i></i><i></i><i></i></p></div>` : '');
}
function tutorSend(q, ss = sess()) {
  if (!q || !ss || ss.busy) return;
  if (needPreview('tutor') && !S.tu.ok) { previewModal(q, ss); return; }
  S.tu.ok = false;
  if (!useAI('tutor')) return;
  S.tu.draft = ''; S.sdraft = '';
  const paint = () => { if (S.logged && ['tutor', 'mistakes', 'library'].includes(S.page)) render(); };
  ss.msgs.push({ r: 'u', x: q }); if (ss.title === '新对话') ss.title = q.slice(0, 14);
  ss.busy = true; paint();
  setTimeout(() => { ss.busy = false; ss.msgs.push({ r: 'a', ...tutorReply(ss, q) }); touch(); paint(); }, 700);
}
function previewModal(q, ss) {
  S.tu.pending = { q, sid: ss.id };
  modal(`${mh('发送前预览')}<p class="mut sm">以下是本次发送给「${esc(route('tutor').label)}」的全部内容，不含图片和没有关联的资料。</p>
    <div class="pv"><b>你的问题</b><p>${fmt(q)}</p>${ss.src.map(srcInfo).filter(Boolean).map(i => `<b>${esc(i.name)}</b><p>${fmt(i.ex)}</p>`).join('')}<b>回答方式</b><p>${ss.reveal ? '允许给出完整答案' : '只给提示，不直接给答案'}</p></div>
    <div class="row end"><button class="btn" data-a="close">取消</button><button class="btn pri" data-a="tconfirm">确认发送</button></div>`);
}
function prompts(ss) {
  const f = ss.src.find(srcGet); if (!f) return [];
  return f.t === 'sec' ? SEC(f.id).asks : f.t === 'mistake' ? ['给我一个提示', '下一步该怎么想？'] : ['这条笔记怎么用在题目里？'];
}
PAGES.tutor = {
  fit: true, title: () => 'AI 导师',
  sub: () => S.tmode === 'assess' ? '按你自己定的量规，逐步检查解题过程；AI 的评分只是暂定' : '只依据你关联的教材、笔记和错题来回答，先引导，再讲解',
  view() {
    const assess = S.tmode === 'assess', r = route(assess ? 'grade' : 'tutor');
    const head = `<div class="row wrap tb"><div class="seg"><button class="${assess ? '' : 'on'}" data-a="tmode:chat">对话</button><button class="${assess ? 'on' : ''}" data-a="tmode:assess">分步评估</button></div><span class="grow"></span>
      <span class="chip" title="每天的 AI 调用上限">今日 AI 调用 ${usedAI()} / ${S.llm.quota}</span><button class="chip" data-a="go:models" title="打开模型设置">${ic(r.cloud ? 'cloud' : 'cpu')}${esc(r.label)}</button></div>`;
    if (assess) return head + assessView();
    const ss = sess(), src = ss.src.map((s, i) => [srcInfo(s), i]).filter(x => x[0]), sug = ss.busy ? [] : prompts(ss);
    return `${head}<div class="split tut">
      <aside class="card sc tses" data-keep="ts"><div class="row between"><h3 class="h3">对话</h3><button class="rb sm" data-a="tnew" aria-label="新对话" title="新对话">${ic('plus')}</button></div>
        ${DB.sessions.map(s => `<div class="tsi${s.id === ss.id ? ' on' : ''}"><button class="grow" data-a="tsel:${s.id}"><b class="clamp1">${esc(s.title)}</b><span>${s.msgs.length} 条消息</span></button><button class="rb xs" data-a="tsdel:${s.id}" aria-label="删除对话「${esc(s.title)}」">${ic('x')}</button></div>`).join('')}</aside>
      <section class="card thr"><div class="row thr-h"><b class="grow clamp1">${esc(ss.title)}</b><span class="chip st-r">演示 · 示例回答</span></div>
        <div id="thread" class="msgs" aria-live="polite">${ss.msgs.length || ss.busy ? msgsHTML(ss) : `<div class="empty">${ic('spark')}<p>${src.length ? '从下面选一个问题开始，或直接输入你的疑问。' : '先在右侧关联一道错题、一节教材或一条笔记。'}</p></div>`}</div>
        ${sug.length ? `<div class="row wrap sug">${sug.map((p, i) => `<button class="chip" data-a="tsug:${i}">${esc(p)}</button>`).join('')}</div>` : ''}
        <div class="cmp"><textarea id="tq" rows="2" placeholder="输入问题，回车发送，Shift + 回车换行" data-enter="tsend" data-i="tdraft" aria-label="输入问题">${esc(S.tu.draft)}</textarea>
          <div class="row"><button class="sw" role="switch" aria-checked="${ss.reveal}" aria-label="允许给出答案" data-a="treveal"></button><span class="sm">${ss.reveal ? '允许给出答案' : '只给提示，不直接给答案'}</span><span class="grow"></span><button class="btn pri" data-a="tsend" ${ss.busy ? 'disabled' : ''}>发送${ic('send')}</button></div></div></section>
      <aside class="card sc tsrc" data-keep="tr"><div class="row between"><h3 class="h3">依据的来源</h3><span class="mut sm">${src.length} / 4</span></div>
        ${src.map(([n, i]) => `<div class="sr"><span class="sr-i">${ic(n.ic)}</span><div class="grow"><button class="lnk b" data-a="cite:${ss.src[i].t}:${ss.src[i].id}">${esc(n.name)}</button><span class="mut sm">${esc(n.sub)}</span><p class="clamp3">${fmt(n.ex)}</p></div><button class="rb xs" data-a="srcrm:${i}" aria-label="移除来源">${ic('x')}</button></div>`).join('') || '<p class="mut sm">还没有关联来源。导师不会凭空回答。</p>'}
        <button class="btn" data-a="srcpick" ${ss.src.length >= 4 ? 'disabled' : ''}>${ic('plus')}添加来源</button>
        <div class="priv">${ic('shield')}<p>只发送你关联的原文和问题，不包含图片。${r.cloud ? '当前使用云端模型，每次发送前都会预览。' : '当前使用本地模型，内容不离开这台 Mac。'}</p></div></aside></div>`;
  },
  after() { const t = $('#thread'); if (t) t.scrollTop = t.scrollHeight; }
};
I.tdraft = v => { S.tu.draft = v; };
A.tmode = k => { S.tmode = k; render(); };
A.tsend = () => { const q = (S.tu.draft || '').trim(); if (q) tutorSend(q); };
A.tsug = i => tutorSend(prompts(sess())[i]);
A.tconfirm = () => { const p = S.tu.pending, ss = DB.sessions.find(s => s.id === p.sid); closeModal(); if (!ss) return; S.tu.ok = true; tutorSend(p.q, ss); };
A.treveal = () => { const s = sess(); s.reveal = !s.reveal; render(); };
A.tnew = () => { newSession([]); render(); };
A.tsel = id => { S.tu.sid = id; S.tu.draft = ''; render(); };
A.tsdel = id => { DB.sessions = DB.sessions.filter(s => s.id !== id); if (!DB.sessions.length) newSession([]); if (!DB.sessions.some(s => s.id === S.tu.sid)) S.tu.sid = DB.sessions[0].id; touch(); render(); };
A.tutorFor = (t, id) => {
  if (t === 'mistake') { S.mai = true; A.mopen(id); }
  else if (t === 'sec') { S.rai = true; A.read(id); }
  else { const n = srcInfo({ t, id }); newSession([{ t, id }], n ? n.name : '新对话'); S.tmode = 'chat'; go('tutor'); }
};
A.srcrm = i => { sess().src.splice(+i, 1); render(); };
A.tnote = (sid, i) => {
  const ss = DB.sessions.find(s => s.id === sid), m = ss.msgs[+i], q = ss.msgs[i - 1];
  const n = { id: 'n' + (++SEQ), title: (q ? q.x : '导师摘录').slice(0, 18), body: m.x + '\n（摘自 AI 导师的示例回答）', at: '刚刚', link: ss.src.find(srcGet) || null };
  DB.notes.unshift(n); m.saved = n.id; touch(); render(); toast('已存入笔记');
};
function srcModal() {
  const ss = sess(), tab = S.tmp.tab || 'mistake', has = (t, id) => ss.src.some(s => s.t === t && s.id === id);
  const items = tab === 'mistake' ? DB.mistakes.map(m => [m.id, KP(m.kp).name, m.stem]) : tab === 'sec' ? DB.secs.map(s => [s.id, `${s.no} ${s.title}`, keyOf(s)]) : DB.notes.map(n => [n.id, n.title || '未命名', n.body.split('\n')[0]]);
  modal(`${mh('添加来源')}<div class="seg">${[['mistake', '错题'], ['sec', '教材'], ['note', '笔记']].map(([k, t]) => `<button class="${tab === k ? 'on' : ''}" data-a="srctab:${k}">${t}</button>`).join('')}</div>
    <div class="col pick">${items.map(([id, t, x]) => `<button class="pk" data-a="srcadd:${tab}:${id}" ${has(tab, id) ? 'disabled' : ''}><span class="grow"><b>${esc(t)}</b><span class="clamp1">${fmt(x)}</span></span>${has(tab, id) ? '<em>已添加</em>' : ic('plus')}</button>`).join('') || '<p class="mut">这里还没有内容。</p>'}</div>`);
}
A.srcpick = () => { S.tmp = { tab: 'mistake' }; srcModal(); };
A.srctab = k => { S.tmp.tab = k; srcModal(); };
A.srcadd = (t, id) => { const ss = sess(); if (ss.src.length >= 4) { toast('最多关联 4 个来源'); return; } ss.src.push({ t, id }); closeModal(); render(); };

/* ---------- 智能练习 ---------- */
PAGES.practice = {
  title: () => '智能练习',
  sub() { const p = S.pr; return p.mode === 'run' ? `${esc(KP(p.kp).name)} · 第 ${p.i + 1} / ${p.qs.length} 题` : '针对薄弱知识点和错题生成练习，做错的题可以直接收进错题本'; },
  view() {
    const p = S.pr;
    if (p.mode === 'load') return `<div class="card fin"><span class="done-i spin">${ic('sync')}</span><h2 class="h2">正在生成练习…</h2><p class="mut">从演示题库中挑选「${esc(KP(p.kp).name)}」的题目</p></div>`;
    if (p.mode === 'run') {
      const c = p.qs[p.i], q = c.q, good = c.pick === 0;
      return `<div class="prun"><div class="dots">${p.qs.map((x, i) => `<i class="${i === p.i ? 'cur' : x.sub ? (x.pick === 0 ? 'ok' : 'no') : ''}"></i>`).join('')}</div>
        <article class="card"><div class="row"><span class="chip">${esc(KP(q.kp).name)}</span>${q.kp !== p.kp ? '<span class="chip st-r">补充题</span>' : ''}</div><p class="stem">${fmt(q.s)}</p>
          <div class="opts">${c.ord.map((oi, j) => `<button class="opt${c.pick === oi ? ' on' : ''}${c.sub && oi === 0 ? ' ok' : ''}${c.sub && c.pick === oi && oi !== 0 ? ' no' : ''}" data-a="prpick:${oi}" ${c.sub ? 'disabled' : ''} aria-pressed="${c.pick === oi}"><i>${'ABCD'[j]}</i><span>${fmt(q.o[oi])}</span></button>`).join('')}</div>
          ${c.sub ? `<div class="ansb ${good ? '' : 'bad'}"><span>${good ? '回答正确' : '回答错误'}</span><p>${fmt(q.e)}</p></div>` : ''}
          <div class="row end wrap">${c.sub && !good ? `<button class="btn" data-a="pradd" ${c.added ? 'disabled' : ''}>${ic('book')}${c.added ? '已加入错题本' : '加入错题本'}</button>` : ''}
            ${c.sub ? `<button class="btn pri" data-a="prnext">${p.i + 1 < p.qs.length ? '下一题' : '查看结果'}${ic('arrow')}</button>` : `<button class="btn" data-a="prquit">退出练习</button><button class="btn pri" data-a="prsub" ${c.pick == null ? 'disabled' : ''}>提交答案</button>`}</div></article></div>`;
    }
    if (p.mode === 'done') {
      const ok = p.qs.filter(c => c.pick === 0).length, pc = Math.round(ok / p.qs.length * 100);
      return `<div class="card fin">${ring(pc, pc >= 60 ? '#2b6ff7' : '#ff5a92', 96)}<h2 class="h2">答对 ${ok} / ${p.qs.length} 题</h2>
        <ul class="res">${p.qs.map((c, i) => `<li><i class="${c.pick === 0 ? 'ok' : 'no'}">${ic(c.pick === 0 ? 'check' : 'x')}</i><span class="grow">${fmt(c.q.s)}</span>${c.added ? '<em>已收进错题本</em>' : ''}</li>`).join('')}</ul>
        <div class="row center wrap"><button class="btn pri" data-a="prgen">再来一组</button><button class="btn" data-a="prsetup">更换知识点</button><button class="btn" data-a="go:mistakes">查看错题本</button></div></div>`;
    }
    const ks = p.src === 'var' ? [...new Set(DB.mistakes.filter(m => m.st !== 'm').map(m => m.kp))].map(KP) : weak();
    if (!ks.some(k => k.id === p.kp) && ks[0]) p.kp = ks[0].id;
    const have = DB.bank.filter(q => q.kp === p.kp).length;
    return `<div class="g2e"><div class="card col form"><h3 class="h3">生成一组练习</h3>
        <div class="field"><span>出题依据</span><div class="seg"><button class="${p.src === 'weak' ? 'on' : ''}" data-a="prsrc:weak">薄弱知识点</button><button class="${p.src === 'var' ? 'on' : ''}" data-a="prsrc:var">未掌握的错题</button></div></div>
        <label class="field"><span>知识点</span><select class="inp" data-c="prkp">${ks.map(k => `<option value="${k.id}" ${k.id === p.kp ? 'selected' : ''}>${esc(k.name)} · 掌握度 ${k.m}%${p.src === 'var' ? ` · ${DB.mistakes.filter(m => m.kp === k.id && m.st !== 'm').length} 道错题` : ''}</option>`).join('') || '<option>没有未掌握的错题</option>'}</select></label>
        <div class="field"><span>题量</span><div class="seg">${[3, 5].map(n => `<button class="${p.n === n ? 'on' : ''}" data-a="prn:${n}">${n} 题</button>`).join('')}</div></div>
        <button class="btn pri" data-a="prgen" ${ks.length ? '' : 'disabled'}>${ic('spark')}生成练习</button>
        <p class="mut sm">演示题库共 ${DB.bank.length} 题，「${esc(KP(p.kp).name)}」有 ${have} 题${have < p.n ? '，不足的部分用相邻薄弱知识点补充' : ''}。正式版本由模型生成变式题并交叉验证答案。</p></div>
      <div class="card"><div class="row between"><h3 class="h3">练习记录</h3><span class="mut sm">${DB.prHist.length} 组</span></div>
        <ul class="phl">${[...DB.prHist].reverse().map(h => `<li><span class="grow"><b>${esc(h.title)}</b><span>${esc(h.d)}</span></span><em class="${h.ok / h.n >= .6 ? 'ok' : 'no'}">${h.ok} / ${h.n}</em><button class="btn sm" data-a="prac:${h.kp}">再练</button></li>`).join('') || '<li class="mut">还没有练习记录。</li>'}</ul></div></div>`;
  }
};
A.prsrc = v => { S.pr.src = v; render(); };
A.prkp = el => { S.pr.kp = el.value; render(); };
A.prn = n => { S.pr.n = +n; render(); };
A.prsetup = () => { S.pr.mode = 'setup'; render(); };
A.prquit = () => { S.pr.mode = 'setup'; render(); };
A.prgen = () => {
  if (!useAI('gen')) return;
  const p = S.pr, own = shuffle(DB.bank.filter(q => q.kp === p.kp)).slice(0, p.n);
  const rest = DB.bank.filter(q => q.kp !== p.kp).sort((a, b) => KP(a.kp).m - KP(b.kp).m).slice(0, p.n - own.length);
  p.qs = own.concat(rest).map(q => ({ q, ord: shuffle([0, 1, 2, 3]), pick: null, sub: false, added: false }));
  p.i = 0; p.mode = 'load'; render();
  setTimeout(() => { if (p.mode !== 'load') return; p.mode = 'run'; if (S.page === 'practice' && S.logged) render(); }, 700);
};
A.prpick = i => { const c = S.pr.qs[S.pr.i]; if (!c.sub) { c.pick = +i; render(); } };
A.prsub = () => { const c = S.pr.qs[S.pr.i]; if (c.pick != null) { c.sub = true; render(); } };
A.pradd = () => {
  const c = S.pr.qs[S.pr.i]; if (c.added) return;
  addMistake({ kp: c.q.kp, stem: c.q.s, my: c.q.o[c.pick], ans: c.q.o[0], sol: c.q.e, src: '智能练习' });
  c.added = true; touch(); render(); toast('已加入错题本，并排入今日复习');
};
A.prnext = () => {
  const p = S.pr;
  if (p.i + 1 < p.qs.length) { p.i++; render(); return; }
  DB.prHist.push({ id: 'p' + (++SEQ), title: `${KP(p.kp).name}专项`, kp: p.kp, n: p.qs.length, ok: p.qs.filter(c => c.pick === 0).length, d: '今天' });
  p.mode = 'done'; touch(); render();
};

/* ---------- 知识图谱 ---------- */
const NCOL = { u: ['#ff5a92', '#ffe7ef', '#c22560'], r: ['#f0a81c', '#fff3cf', '#8a5a00'], m: ['#1faa5c', '#def6e7', '#137a41'] };
PAGES.graph = {
  fit: true, title: () => '知识图谱',
  sub() { const n = s => DB.kps.filter(k => kst(k) === s).length; return `${DB.kps.length} 个知识点 · 已掌握 ${n('m')} · 复习中 ${n('r')} · 未掌握 ${n('u')}`; },
  view() {
    const k = KP(S.kp), s = kst(k), pre = DB.edges.filter(e => e[1] === k.id).map(e => KP(e[0])), nxt = DB.edges.filter(e => e[0] === k.id).map(e => KP(e[1]));
    const ms = DB.mistakes.filter(m => m.kp === k.id), sec = k.id === 'kp3' ? SEC(S.lib.sec) : null, n = x => DB.kps.filter(y => kst(y) === x).length;
    const edges = DB.edges.map(([a, b]) => { const p = KP(a), q = KP(b), mx = (p.x + q.x) / 2; return `<path class="eg${a === k.id || b === k.id ? ' on' : ''}" d="M${p.x + 28} ${p.y}C${mx} ${p.y},${mx} ${q.y},${q.x - 28} ${q.y}"/>`; }).join('');
    const nodes = DB.kps.map(x => { const t = kst(x), [c, bg, tx] = NCOL[t], on = x.id === k.id; return `<g class="nd${on ? ' on' : ''}${S.gf !== 'all' && S.gf !== t ? ' dim' : ''}" data-a="ksel:${x.id}" role="button" tabindex="0" aria-label="${esc(x.name)}，掌握度 ${x.m}%，${ST[t][0]}">${on ? `<circle cx="${x.x}" cy="${x.y}" r="34" fill="none" stroke="${c}" stroke-width="1.5" opacity=".45"/>` : ''}<circle cx="${x.x}" cy="${x.y}" r="27" fill="${bg}" stroke="${c}" stroke-width="${on ? 3.5 : 2}"/><text x="${x.x}" y="${x.y}" dy=".36em" text-anchor="middle" class="nd-p" fill="${tx}">${x.m}</text><text x="${x.x}" y="${x.y + 46}" text-anchor="middle" class="nd-t">${esc(x.name)}</text></g>`; }).join('');
    const list = `<ul class="kl">${weak().filter(x => S.gf === 'all' || kst(x) === S.gf).map(x => `<li><button class="${x.id === k.id ? 'on' : ''}" data-a="ksel:${x.id}"><b>${esc(x.name)}</b><span class="bar"><i class="${ST[kst(x)][1]}" style="width:${x.m}%"></i></span><em>${x.m}%</em></button></li>`).join('')}</ul>`;
    const links = (a, t) => `<h4 class="h4">${t}</h4><div class="row wrap">${a.map(x => `<button class="chip" data-a="ksel:${x.id}"><i class="sd ${ST[kst(x)][1]}"></i>${esc(x.name)}</button>`).join('') || '<span class="mut sm">无</span>'}</div>`;
    return `<div class="row wrap tb"><div class="seg"><button class="${S.gview === 'graph' ? 'on' : ''}" data-a="gview:graph">图谱</button><button class="${S.gview === 'list' ? 'on' : ''}" data-a="gview:list">列表</button></div>
      ${[['all', '全部', DB.kps.length], ['u', '未掌握', n('u')], ['r', '复习中', n('r')], ['m', '已掌握', n('m')]].map(([f, t, c]) => `<button class="chip tg${S.gf === f ? ' on' : ''}" data-a="gf:${f}" aria-pressed="${S.gf === f}">${t} ${c}</button>`).join('')}
      <span class="grow"></span><span class="mut sm">圆圈里的数字是掌握度，连线表示先修关系</span></div>
    <div class="split gr"><div class="card sc gcv" data-keep="gc">${S.gview === 'graph' ? `<svg viewBox="0 0 800 460" class="gsvg" role="group" aria-label="知识点关系图">${edges}${nodes}</svg>` : list}</div>
      <aside class="card sc" data-keep="gd"><div class="row"><h3 class="h2 grow">${esc(k.name)}</h3>${stChip(s)}</div>
        <div class="row kbar"><span class="bar grow"><i class="${ST[s][1]}" style="width:${k.m}%"></i></span><b>${k.m}%</b></div>
        ${links(pre, '先修知识')}${links(nxt, '后续知识')}
        <h4 class="h4">关联错题 · ${ms.length}</h4><div class="col">${ms.map(m => `<button class="mi" data-a="mopen:${m.id}"><span class="row"><i class="sd ${ST[m.st][1]}"></i><em>${ST[m.st][0]}</em></span><span class="clamp2">${fmt(m.stem)}</span></button>`).join('') || '<p class="mut sm">这个知识点还没有错题。</p>'}</div>
        <div class="col acts2"><button class="btn pri" data-a="prac:${k.id}">${ic('pencil')}专项练习</button>${sec ? `<button class="btn" data-a="read:${sec.id}">${ic('library')}研读教材 ${sec.no}</button>` : ''}</div></aside></div>`;
  }
};
A.ksel = id => { S.kp = id; render(); };
A.gview = v => { S.gview = v; render(); };
A.gf = v => { S.gf = v; render(); };

/* ---------- 资料库：教材 / 笔记 / 资料 ---------- */
const FIG = `<figure class="fig"><svg viewBox="0 0 600 300" role="img" aria-label="抛物线 y 等于 x 减 2 的平方减 1，对称轴 x 等于 2，顶点坐标为 2、负 1">
<defs><pattern id="gd" width="29" height="29" x="68" y="7" patternUnits="userSpaceOnUse"><path d="M0 29V0H29" fill="none" stroke="#dde5f3" stroke-width=".85"/></pattern><linearGradient id="ws" x2="0" y2="1"><stop stop-color="#4ec9f5" stop-opacity=".04"/><stop offset="1" stop-color="#4ec9f5" stop-opacity=".3"/></linearGradient></defs>
<rect width="600" height="300" fill="url(#gd)"/><path d="M184 7Q300 471 416 7Z" fill="url(#ws)"/>
<g stroke="#9aa3b5" fill="none"><path d="M43 181H561l-7-4m7 4-7 4M184 272V12l-4 7m4-7 4 7"/><path d="M242 177v8m58-8v8m58-8v8m-178 54h8m-8-116h8m-8-58h8"/></g>
<path d="M300 11V276" stroke="#ff5a92" stroke-dasharray="5 5" stroke-width="1.6"/><path d="M184 7Q300 471 416 7" stroke="#2b6ff7" stroke-width="3.3" fill="none"/>
<g font-family="Georgia,serif" font-size="14" fill="#6c707d"><text x="166" y="198">0</text><text x="238" y="201">1</text><text x="284" y="201">2</text><text x="354" y="201">3</text><text x="157" y="244">−1</text><text x="168" y="128">1</text><text x="168" y="70">2</text><text x="565" y="186" font-style="italic">x</text><text x="164" y="20" font-style="italic">y</text></g>
<g fill="#2b6ff7"><circle cx="242" cy="181" r="4"/><circle cx="358" cy="181" r="4"/></g><circle cx="300" cy="239" r="12" fill="#f5b83d" opacity=".3"/><circle cx="300" cy="239" r="5.8" fill="#f0a81c" stroke="#fff" stroke-width="2"/>
<g font-family="Georgia,serif" font-style="italic" font-size="17"><text x="311" y="32" fill="#c22560">x = 2</text><text x="428" y="70" fill="#1c5ad9">y = (x − 2)² − 1</text></g>
<text x="398" y="250" fill="#8a5a00" font-size="15">顶点 (2, −1)</text><path d="M313 243Q350 262 392 246" fill="none" stroke-width="1.2" stroke="#c9972f"/></svg><figcaption>图 3.2　抛物线上的对称点与最低点</figcaption></figure>`;
const fsize = b => b >= 1048576 ? (b / 1048576).toFixed(1) + ' MB' : Math.max(1, Math.round(b / 1024)) + ' KB';
PAGES.library = {
  fit: true, title: () => '资料库', sub: () => '教材、笔记和导入的资料，都是 AI 导师回答的依据',
  view() {
    const l = S.lib, tabs = `<div class="seg">${[['book', '教材'], ['note', `笔记 ${DB.notes.length}`], ['file', `资料 ${DB.files.length}`], ['find', '检索']].map(([k, t]) => `<button class="${l.tab === k ? 'on' : ''}" data-a="ltab:${k}">${t}</button>`).join('')}</div>`;
    if (l.tab === 'book') {
      const s = SEC(l.sec), i = DB.secs.indexOf(s), rd = DB.secs.filter(x => x.read).length, ai = S.rai ? aiPanel('sec', s.id) : '', sp = S.speaking === s.id;
      return `<div class="row wrap tb">${tabs}<span class="grow"></span><span class="mut sm">${esc(DB.book.title)} · 已读 ${rd} / ${DB.secs.length} 节</span><button class="rb sm${S.rai ? ' act' : ''}" data-a="aitog:r" aria-pressed="${S.rai}" aria-label="AI 导师面板" title="AI 导师面板">${ic('spark')}</button></div>
        <div class="split rd${ai ? ' rd3' : ''}"><aside class="card sc"><b>${esc(DB.book.chapter)}</b><div class="pg"><i style="width:${rd / DB.secs.length * 100}%"></i></div>
            ${DB.secs.map(x => `<button class="sc-i${x.id === s.id ? ' on' : ''}" data-a="read:${x.id}"><em>${x.no}</em><span class="grow">${esc(x.title)}</span>${x.read ? ic('check') : ''}</button>`).join('')}</aside>
          <article class="card sc paper" id="paper" data-keep="pp"><div class="row"><span class="chap">${esc(DB.book.chapter)}</span><span class="grow"></span>
              <button class="rb sm${sp ? ' act' : ''}" data-a="speak:${s.id}" aria-pressed="${sp}" aria-label="${sp ? '停止朗读' : '朗读本节'}" title="${sp ? '停止朗读' : '朗读本节'}">${ic(sp ? 'stop' : 'sound')}</button>
              <button class="rb sm${l.mark[s.id] ? ' act' : ''}" data-a="lmark:${s.id}" aria-pressed="${!!l.mark[s.id]}" aria-label="收藏本节" title="收藏本节">${ic('flag')}</button></div>
            <h2 class="rd-t">${s.no}　${esc(s.title)}</h2><p class="lead${l.hit === -1 ? ' hit' : ''}">${fmt(s.lead)}</p>${s.fig ? FIG : ''}${s.paras.map((p, pi) => `<p class="para${l.hit === pi ? ' hit' : ''}">${fmt(p)}</p>`).join('')}
            <div class="row wrap acts">${S.rai ? '' : `<button class="btn soft" data-a="aiopen:r">${ic('spark')}问导师这一节</button>`}<button class="btn" data-a="lnote:${s.id}">${ic('note')}记笔记</button><button class="btn" data-a="lread:${s.id}">${ic('check')}${s.read ? '标为未读' : '标为已读'}</button><span class="grow"></span>
              <button class="btn" data-a="read:${(DB.secs[i - 1] || s).id}" ${i ? '' : 'disabled'}>${ic('left')}上一节</button><button class="btn" data-a="read:${(DB.secs[i + 1] || s).id}" ${i < DB.secs.length - 1 ? '' : 'disabled'}>下一节${ic('right')}</button></div>
            <div class="row between foot"><span>${esc(DB.book.title)} · 示例内容</span><span>第 ${s.page} 页</span></div></article>${ai}</div>`;
    }
    if (l.tab === 'note') {
      if (!NOTE(l.note)) l.note = DB.notes[0] ? DB.notes[0].id : null;
      const n = NOTE(l.note), li = n && n.link && srcInfo(n.link);
      return `<div class="row wrap tb">${tabs}<span class="grow"></span><button class="btn pri sm" data-a="nnew">${ic('plus')}新建笔记</button></div>
        <div class="split nt2"><aside class="card sc" data-keep="nl">${DB.notes.map(x => `<button class="ni${x.id === l.note ? ' on' : ''}" data-a="nsel:${x.id}" data-nt="${x.id}"><b class="clamp1">${esc(x.title || '未命名笔记')}</b><span class="clamp1">${esc(plain(x.body.split('\n')[0]) || '空白')}</span><em>${esc(x.at)}</em></button>`).join('') || '<p class="mut pad">还没有笔记。</p>'}</aside>
          <section class="card sc">${n ? `<div class="row"><input class="nti" value="${esc(n.title)}" placeholder="笔记标题" data-i="ntitle" aria-label="笔记标题"><button class="rb sm" data-a="ndel" aria-label="删除笔记" title="移到回收站">${ic('trash')}</button></div>
            ${li ? `<button class="cite" data-a="cite:${n.link.t}:${n.link.id}">${ic(li.ic)}关联：${esc(li.name)}</button>` : ''}
            <textarea class="inp ntb" data-i="nbody" placeholder="写下你的理解。公式写在 $ $ 之间。" aria-label="笔记内容">${esc(n.body)}</textarea>
            <h4 class="h4">预览</h4><div class="prev" id="nprev">${n.body ? fmt(n.body) : '<span class="mut">这里显示排版后的笔记</span>'}</div>` : `<div class="empty">${ic('note')}<p>新建一条笔记，记下自己的理解</p></div>`}</section></div>`;
    }
    if (l.tab === 'find') return `<div class="row wrap tb">${tabs}<label class="srch wide">${ic('search')}<input id="kq" placeholder="在教材、笔记、错题和导入的资料里检索" value="${esc(l.q || '')}" data-i="kbq" aria-label="检索知识库"></label><span class="grow"></span><span class="mut sm">演示用关键词匹配；正式版本用向量检索</span></div>
      <div class="card sc" id="kbr">${kbResults()}</div>`;
    return `<div class="row wrap tb">${tabs}<span class="grow"></span><label class="btn pri sm">${ic('upload')}导入资料<input type="file" multiple hidden data-c="fadd" accept=".pdf,.doc,.docx,.md,.txt,image/*"></label></div>
      <div class="card sc"><ul class="fl">${DB.files.map(f => { const n = (DB.chunks[f.id] || []).length; return `<li><span class="fl-i">${ic(f.kind === 'img' ? 'image' : 'file')}</span><span class="grow"><b class="clamp1">${esc(f.name)}</b><span>${esc(f.size)} · ${n ? `${n} 个段落可检索` : '没有提取内容（演示）'}</span></span>${f.idx < 100 ? `<span class="pg sm2"><i data-fp="${f.id}" style="width:${f.idx}%"></i></span><em>建立索引中</em>` : `<em class="ok">${ic('check')}已建立索引</em>`}<button class="rb sm" data-a="fdel:${f.id}" aria-label="移除「${esc(f.name)}」">${ic('trash')}</button></li>`; }).join('') || '<li class="mut">还没有导入资料。</li>'}</ul>
        <p class="mut sm">导入后会切分段落并建立索引，供 AI 导师检索和引用。演示原型只记录文件名和大小，不读取文件内容；内置的三份示例资料带有可检索的段落。</p></div>`;
  },
  after() {
    const l = S.lib;
    if (l.tab === 'book' && l.flash) { l.flash = false; const k = $('#paper .key'); if (k) { k.scrollIntoView({ block: 'center' }); k.classList.add('flash'); } }
    if (l.tab === 'book' && l.hit != null) { const h = $('#paper .hit'); if (h) h.scrollIntoView({ block: 'center' }); l.hit = null; }
    const t = $('#sthread'); if (t) t.scrollTop = t.scrollHeight;
  }
};
A.ltab = k => { S.lib.tab = k; if (k !== 'book') stopSpeak(); render(); };
A.lmark = id => { S.lib.mark[id] = !S.lib.mark[id]; render(); toast(S.lib.mark[id] ? '已收藏本节' : '已取消收藏'); };
A.lread = id => { const s = SEC(id); s.read = !s.read; touch(); render(); };
A.lnote = id => { const s = SEC(id), n = { id: 'n' + (++SEQ), title: `${s.no} ${s.title}`, body: '', at: '刚刚', link: { t: 'sec', id } }; DB.notes.unshift(n); touch(); A.nopen(n.id); };
A.nsel = id => { S.lib.note = id; render(); };
A.nnew = () => { const n = { id: 'n' + (++SEQ), title: '', body: '', at: '刚刚', link: null }; DB.notes.unshift(n); S.lib.note = n.id; touch(); render(); const t = $('.nti'); if (t) t.focus(); };
A.ndel = () => confirmModal('删除这条笔记？', '它会移到回收站，之后可以在「设置 → 数据与同步」里恢复。', 'ndel2', '移到回收站');
A.ndel2 = () => { const n = NOTE(S.lib.note); if (n) { trashPut('note', n); DB.notes = DB.notes.filter(x => x.id !== n.id); } closeModal(); touch(); render(); toast('已移到回收站'); };
I.ntitle = v => { const n = NOTE(S.lib.note); n.title = v; n.at = '刚刚'; const b = $(`[data-nt="${n.id}"] b`); if (b) b.textContent = v || '未命名笔记'; touch(); };
I.nbody = v => { const n = NOTE(S.lib.note); n.body = v; n.at = '刚刚'; $('#nprev').innerHTML = v ? fmt(v) : '<span class="mut">这里显示排版后的笔记</span>'; const s = $(`[data-nt="${n.id}"] span`); if (s) s.textContent = plain(v.split('\n')[0]) || '空白'; touch(); };
A.fadd = el => {
  [...el.files].forEach(f => {
    const it = { id: 'f' + (++SEQ), name: f.name, kind: /^image\//.test(f.type) ? 'img' : 'pdf', size: fsize(f.size), idx: 0 };
    DB.files.unshift(it);
    const t = setInterval(() => {
      it.idx = Math.min(100, it.idx + 10);
      const b = $(`[data-fp="${it.id}"]`); if (b) b.style.width = it.idx + '%';
      if (it.idx >= 100) { clearInterval(t); if (S.page === 'library' && S.lib.tab === 'file' && S.logged) render(); }
    }, 220);
  });
  touch(); render();
};
A.fdel = id => { DB.files = DB.files.filter(f => f.id !== id); touch(); render(); };
