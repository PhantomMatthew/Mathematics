'use strict';
/* 学习首页 · 今日复习 · 错题本 · 录入错题 */

/* ---------- 学习首页 ---------- */
PAGES.home = {
  title() {
    const h = new Date().getHours(), g = h < 6 ? '夜深了' : h < 12 ? '早上好' : h < 18 ? '下午好' : '晚上好', due = dueN();
    return `${g}，${esc(DB.user.name)}<br>${due ? `今天有 ${due} 道错题待复习 ✍️` : '今日复习已完成 🎉'}`;
  },
  view() {
    const h = DB.prHist.slice(-5), last = h.length - 1;
    const bars = h.map((p, i) => { const pc = Math.round(p.ok / p.n * 100); return `<div class="pb${i === last ? ' hi' : ''}" style="height:${Math.max(16, pc)}%" title="${esc(p.title)} · ${pc}%">${i === last ? `<b>${pc}%</b>` : ''}</div>`; }).join('');
    const wk = DB.time[S.week], sum = k => wk.reduce((a, d) => a + d[k], 0), hr = m => (m / 60).toFixed(1).replace(/\.0$/, '');
    const mx = Math.max(1, ...wk.map(d => d.r + d.p + d.b));
    const cols = wk.map((d, i) => `<div class="tc"><div class="ts">${['b', 'p', 'r'].map(k => d[k] ? `<i class="t-${k}" style="height:${Math.round(d[k] / mx * 112)}px"></i>` : '').join('')}</div><span>${'一二三四五六日'[i]}</span></div>`).join('');
    const sec = SEC(S.lib.sec), wk0 = weak()[0], due = dueN();
    const rows = [
      [due ? `今日复习 · ${due} 道` : '今日复习', due ? '到期的错题，先回忆再看答案' : '今天的队列已清空', 'go:review'],
      [`教材研读 · ${sec.no} ${sec.title}`, `第 ${sec.page} 页 · ${sec.read ? '已读，可以回看' : '还没读完'}`, 'read:' + sec.id],
      [`专项练习 · ${wk0.name}`, `当前掌握度 ${wk0.m}%，是最薄弱的知识点`, 'prac:' + wk0.id]];
    return `<div class="g2">
      <div class="cc"><div class="cc-a bars">${bars || '<p class="mut sm">还没有练习记录</p>'}</div>
        <div class="cc-f row between"><div><b>练习正确率</b><span>最近 ${h.length} 次练习</span></div><button class="rb sm" data-a="go:stats" aria-label="查看学习报告" title="查看学习报告">${ic('chart')}</button></div></div>
      <div class="cc"><div class="cc-a row tcw"><div class="tcs">${cols}</div>
          <ul class="lg">${[['r', '复习'], ['p', '练习'], ['b', '阅读']].map(([k, n]) => `<li><i class="t-${k}"></i><span>${n}</span><b>${hr(sum(k))} 小时</b></li>`).join('')}</ul></div>
        <div class="cc-f row between"><div><b>学习时长</b><span>合计 ${hr(sum('r') + sum('p') + sum('b'))} 小时</span></div>
          <div class="row wk"><span>${S.week ? '上周' : '本周'}</span><button class="rb sm" data-a="week:1" ${S.week ? 'disabled' : ''} aria-label="看上周">${ic('left')}</button><button class="rb sm" data-a="week:0" ${S.week ? '' : 'disabled'} aria-label="看本周">${ic('right')}</button></div></div></div>
    </div>
    <div class="row hd"><h2 class="h2">继续学习</h2><span class="mut">${rows.length} 项</span><span class="grow"></span><button class="lnk" data-a="go:plan">查看计划</button></div>
    <div class="g2b">
      <div class="col">${rows.map(([t, s, a], n) => `<button class="crow${n === 1 ? ' hi' : ''}" data-a="${a}"><span class="grow"><b>${esc(t)}</b><span>${esc(s)}</span></span>${ic('arrow')}</button>`).join('')}</div>
      <div class="ai">
        <svg class="ai-bg" viewBox="0 0 240 240" aria-hidden="true"><g fill="none" stroke="#fff" stroke-width="1.4" opacity=".5">${[0, 1, 2, 3, 4, 5].map(i => `<path d="M${20 + i * 14} 30Q130 ${420 - i * 40} ${240 - i * 14} 30"/>`).join('')}</g><circle cx="130" cy="176" r="9" fill="#fde28a"/></svg>
        <span class="ai-l">AI 导师</span><h3>卡在哪一步？<br>问问导师</h3><p>依据你的教材、笔记和错题来回答</p>
        <div class="ai-in"><input id="homeAsk" placeholder="例如：为什么顶点在右边？" data-enter="askHome" aria-label="向 AI 导师提问"><button data-a="askHome" aria-label="发送">${ic('send')}</button></div>
      </div>
    </div>
    <div class="narrow">${railView()}</div>`;
  }
};
function timeline(ev) {
  if (!ev.length) return '<p class="mut sm">今天还没有安排。</p>';
  const mins = t => { const [h, m] = t.split(':'); return h * 60 + +m; };
  const h0 = Math.floor(Math.min(...ev.map(e => mins(e.s))) / 60), h1 = Math.ceil(Math.max(...ev.map(e => mins(e.e))) / 60), H = 64;
  let hours = '';
  for (let h = h0; h <= h1; h++) hours += `<div class="tl-h" style="top:${(h - h0) * H}px"><span>${h}:00</span></div>`;
  return `<div class="tl" style="height:${(h1 - h0) * H + 16}px">${hours}${ev.map(e => {
    const top = (mins(e.s) - h0 * 60) / 60 * H, ht = Math.max(34, (mins(e.e) - mins(e.s)) / 60 * H - 4);
    return `<button class="tl-b ty-${e.type}${e.done ? ' done' : ''}" style="top:${top + 2}px;height:${ht}px" data-a="evgo:${e.id}" title="${esc(e.title)}"><b>${esc(e.title)}</b><span>${e.s}–${e.e}${e.done ? ' · 已完成' : ''}</span></button>`;
  }).join('')}</div>`;
}
function railView() {
  const u = DB.user, ks = weak().slice(0, 3), col = ['#4ec9f5', '#2b6ff7', '#f5b83d'];
  return `<div class="pf">${avatar()}<b class="pf-n">${esc(u.name)}</b><span class="mut sm">${u.grade} · ${u.track} · ${esc(u.book)}</span>
      <div class="rg">${ks.map((k, i) => `<button data-a="kopen:${k.id}" title="查看「${esc(k.name)}」">${ring(k.m, col[i], i === 1 ? 66 : 54)}<b>${esc(k.name)}</b><span>${ST[kst(k)][0]}</span></button>`).join('')}</div></div>
    <div class="row between rl-h"><div><h2 class="h3">今日安排</h2><span class="mut sm">${md(NOW)} · ${wd(NOW)}</span></div><button class="rb sm" data-a="go:plan" aria-label="打开学习计划" title="学习计划">${ic('cal')}</button></div>
    ${timeline(dayEv(0))}`;
}
A.week = v => { S.week = +v; render(); };
A.prac = kp => { S.pr = { mode: 'setup', kp, n: 3, src: 'weak', qs: [], i: 0 }; go('practice'); };
A.askHome = () => { const q = $('#homeAsk').value.trim(); const o = SEC(S.lib.sec); S.tmode = 'chat'; newSession([{ t: 'sec', id: o.id }], `${o.no} ${o.title}`); go('tutor'); if (q) tutorSend(q); };
A.evgo = id => {
  const e = DB.events.find(x => x.id === id); if (!e) return;
  ({ review: () => go('review'), practice: () => go('practice'), read: () => A.read(e.sec || S.lib.sec), class: () => { S.grp = 'class'; go('groups'); },
    compete: () => go('compete'), note: () => { S.lib.tab = 'note'; go('library'); } })[e.type]();
};

/* ---------- 今日复习 ---------- */
const GR = { again: '忘记了', hard: '有点模糊', good: '想起来了', easy: '很熟练' };
PAGES.review = {
  title: () => '今日复习',
  sub() { const r = S.rv; return r.i < r.q.length ? `第 ${r.i + 1} / ${r.q.length} 题 · 先回忆，再看答案` : '回忆得越费力，记得越牢'; },
  view() {
    const r = S.rv;
    if (r.i >= r.q.length) {
      const c = g => r.log.filter(x => x.g === g).length;
      return `<div class="card fin"><span class="done-i">${ic('check')}</span><h2 class="h2">${r.log.length ? '今天的复习完成了' : '今天没有到期的错题'}</h2>
        <p class="mut">${r.log.length ? `共评分 ${r.log.length} 次：很熟练 ${c('easy')} · 想起来了 ${c('good')} · 有点模糊 ${c('hard')} · 忘记了 ${c('again')}` : '新录入的错题会自动排进复习计划。'}</p>
        <div class="row center wrap"><button class="btn pri" data-a="prac:${weak()[0].id}">做一组专项练习</button><button class="btn" data-a="go:mistakes">查看错题本</button><button class="btn" data-a="go:home">回到首页</button></div></div>`;
    }
    const m = M(r.q[r.i]), k = KP(m.kp), iv = m.iv || 0;
    const gs = [['again', '今天再练'], ['hard', `${Math.max(1, iv)} 天后`], ['good', `${iv * 2 + 2} 天后`], ['easy', `${iv * 3 + 5} 天后`]];
    return `<div class="rvw"><div class="col">
        <div class="pg" role="progressbar" aria-valuemin="0" aria-valuemax="${r.q.length}" aria-valuenow="${r.i}"><i style="width:${r.i / r.q.length * 100}%"></i></div>
        <article class="card rvc"><div class="row wrap"><button class="chip" data-a="kopen:${k.id}">${ic('graph')}${esc(k.name)}</button>${stChip(m.st)}<span class="grow"></span><span class="mut sm">${esc(m.src)}</span></div>
          <p class="stem">${fmt(m.stem)}</p>
          <div class="mine"><span>我当时的答案</span>${m.my ? fmt(m.my) : '未填写'}</div>
          ${r.shown ? `<div class="ansb"><span>正确答案</span><b>${fmt(m.ans)}</b>${m.sol ? `<p>${fmt(m.sol)}</p>` : ''}</div>` : `<button class="btn pri wide" data-a="rvshow">显示答案<kbd>空格</kbd></button>`}
        </article>
        ${r.shown ? `<div class="grades">${gs.map(([g, t], i) => `<button class="gr g-${g}" data-a="grade:${g}"><b>${GR[g]}</b><span>${t}</span><kbd>${i + 1}</kbd></button>`).join('')}</div>` : '<p class="mut sm ctr">先在心里或草稿纸上做一遍，再看答案。</p>'}
      </div>
      <aside class="col"><div class="card"><h3 class="h3">今日队列</h3><ul class="ql">${r.q.map((id, i) => { const x = M(id); return `<li class="${i === r.i ? 'cur' : i < r.i ? 'ok' : ''}"><i>${i < r.i ? ic('check') : i + 1}</i><span class="grow clamp1">${esc(KP(x.kp).name)}</span><em>${i < r.i ? GR[r.log[i].g] : i === r.i ? '进行中' : ''}</em></li>`; }).join('')}</ul></div>
        <div class="card col"><h3 class="h3">需要帮助？</h3><button class="btn soft" data-a="tutorFor:mistake:${m.id}">${ic('spark')}问 AI 导师</button><button class="btn" data-a="mopen:${m.id}">${ic('book')}查看错题详情</button></div></aside></div>`;
  }
};
A.rvshow = () => { const r = S.rv; if (r.i < r.q.length && !r.shown) { r.shown = true; render(); } };
A.grade = g => {
  const r = S.rv, m = M(r.q[r.i]); if (!m || !r.shown) return;
  const iv = m.iv || 0;
  r.log.push({ id: m.id, g });
  if (g === 'again') { m.st = 'u'; m.iv = 0; r.q.push(m.id); }
  else { m.due = false; m.iv = g === 'hard' ? Math.max(1, iv) : g === 'good' ? iv * 2 + 2 : iv * 3 + 5; m.st = g === 'easy' && m.iv >= 7 ? 'm' : 'r'; }
  m.hist.unshift({ d: '今天', t: '复习', r: GR[g] });
  r.i++; r.shown = false; touch(); render();
};

/* ---------- 错题本 ---------- */
const curBook = () => DB.books.find(b => b.id === S.mbook);
function mfilter() {
  const f = S.mf, q = f.q.trim().toLowerCase(), b = curBook();
  return DB.mistakes.filter(m => (f.st === 'all' || m.st === f.st) && (!f.tag || m.tags.includes(f.tag)) && (!b || inBook(m, b)) && (!q || (plain(m.stem) + KP(m.kp).name + m.src).toLowerCase().includes(q)));
}
function mlistHTML() {
  const l = mfilter();
  if (!l.some(m => m.id === S.msel)) S.msel = l[0] ? l[0].id : null;
  return l.length ? l.map(m => `<button class="mi${m.id === S.msel ? ' on' : ''}" data-a="msel:${m.id}"><span class="row"><em>${esc(KP(m.kp).name)}</em><span class="grow"></span>${m.due ? '<i class="duem">今日复习</i>' : ''}<i class="sd ${ST[m.st][1]}" title="${ST[m.st][0]}"></i></span><span class="clamp2">${fmt(m.stem)}</span></button>`).join('')
    : '<p class="mut pad">没有符合条件的错题。<button class="lnk" data-a="mclear">清除筛选</button></p>';
}
function mdetailHTML() {
  const m = M(S.msel);
  if (!m) return `<div class="empty">${ic('book')}<p>选择一道错题查看详情</p></div>`;
  const k = KP(m.kp), sh = S.shown[m.id], hn = S.hint[m.id] || 0, d = DB.diag[m.id];
  const books = DB.books.filter(b => b.type === 'manual' || inBook(m, b));
  return `<div class="row wrap"><button class="chip" data-a="kopen:${k.id}">${ic('graph')}${esc(k.name)}</button>${stChip(m.st)}<span class="chip" title="难度">${'★'.repeat(m.diff)}${'☆'.repeat(3 - m.diff)}</span><span class="grow"></span>
      <button class="rb sm" data-a="medit:${m.id}" aria-label="编辑" title="编辑">${ic('pencil')}</button><button class="rb sm" data-a="mdel:${m.id}" aria-label="删除" title="移到回收站">${ic('trash')}</button></div>
    <p class="mut sm">${esc(m.src)} · 录入于 ${esc(m.at)}</p>
    <p class="stem">${fmt(m.stem)}</p>
    <div class="mine"><span>我的答案</span>${m.my ? fmt(m.my) : '未填写'}</div>
    ${m.hints.slice(0, hn).map((h, i) => `<div class="hintb"><span>提示 ${i + 1}</span>${fmt(h)}</div>`).join('')}
    ${sh ? `<div class="ansb"><span>正确答案</span><b>${fmt(m.ans)}</b>${m.sol ? `<p>${fmt(m.sol)}</p>` : ''}</div>` : ''}
    ${S.diag[m.id] ? `<div class="diagb"><span>${ic('spark')}错因分析 · 示例</span>${d ? `<p>${fmt(d.x)}</p><div class="row wrap"><span class="sm">建议标记为</span><span class="chip st-u">${d.c}</span>${m.causes.includes(d.c) ? '<span class="mut sm">已标记</span>' : `<button class="btn sm" data-a="mdiagok:${m.id}">采纳</button>`}</div>` : '<p>演示原型只为内置的错题准备了示例分析。</p>'}</div>` : ''}
    <div class="row wrap acts">
      ${hn < m.hints.length ? `<button class="btn" data-a="mhint:${m.id}">${ic('bulb')}${hn ? '再看一条提示' : '看一条提示'}</button>` : ''}
      <button class="btn" data-a="mshow:${m.id}">${ic('eye')}${sh ? '收起答案' : '查看答案与解析'}</button>
      <button class="btn pri" data-a="redo:${m.id}">${ic('redo')}重做一遍</button>
      ${S.mai ? '' : `<button class="btn soft" data-a="aiopen:m">${ic('spark')}问 AI 导师</button>`}
      <button class="btn" data-a="mdiag:${m.id}">${ic('search')}${S.diag[m.id] ? '收起错因分析' : '分析错因'}</button>
      <button class="btn" data-a="massess:${m.id}">${ic('check')}分步评估</button>
      <button class="btn" data-a="prac:${m.kp}">${ic('pencil')}练同类题</button>
      <button class="btn" data-a="mdue:${m.id}" ${m.due ? 'disabled' : ''}>${ic('review')}${m.due ? '已在今日复习' : '加入今日复习'}</button>
      <button class="btn" data-a="mnote:${m.id}">${ic('note')}记笔记</button></div>
    <h4 class="h4">错因</h4><div class="row wrap">${DB.causes.map(c => `<button class="chip tg${m.causes.includes(c) ? ' on' : ''}" data-a="mcause:${m.id}:${c}" aria-pressed="${m.causes.includes(c)}">${c}</button>`).join('')}</div>
    <h4 class="h4">标签</h4><div class="row wrap">${DB.tags.map(t => `<button class="chip tg${m.tags.includes(t.id) ? ' on' : ''}" data-a="mtg:${m.id}:${t.id}" aria-pressed="${m.tags.includes(t.id)}">${esc(t.name)}</button>`).join('') || '<span class="mut sm">还没有标签</span>'}</div>
    <h4 class="h4">所在笔记本</h4><div class="row wrap">${books.map(b => b.type === 'manual' ? `<button class="chip tg${b.ids.includes(m.id) ? ' on' : ''}" data-a="mbk:${m.id}:${b.id}" aria-pressed="${b.ids.includes(m.id)}">${esc(b.name)}</button>` : `<span class="chip st-r" title="智能笔记本按规则自动收录">${esc(b.name)} · 自动收录</span>`).join('') || '<span class="mut sm">还没有笔记本</span>'}</div>
    <h4 class="h4">记录</h4><ul class="hist">${m.hist.map(h => `<li><i></i><b>${esc(h.t)}</b><span>${esc(h.r)}</span><em>${esc(h.d)}</em></li>`).join('')}</ul>`;
}
PAGES.mistakes = {
  fit: true, title: () => '错题本',
  sub: () => S.mtab === 'papers' ? `${DB.papers.length} 份整卷与作业 · 逐题记录对错，再决定哪些收进错题本` : `共 ${DB.mistakes.length} 道 · ${cnt('u')} 道未掌握 · ${dueN()} 道今日待复习`,
  view() {
    const f = S.mf, tabs = `<div class="seg"><button class="${S.mtab === 'list' ? 'on' : ''}" data-a="mtab:list">错题</button><button class="${S.mtab === 'papers' ? 'on' : ''}" data-a="mtab:papers">整卷</button></div>`;
    if (S.mtab === 'papers') return `<div class="row wrap tb">${tabs}<span class="grow"></span><button class="btn pri sm" data-a="ppnew">${ic('plus')}新建整卷</button></div>${papersHTML()}`;
    const list = mlistHTML(), ai = S.mai && M(S.msel) ? aiPanel('mistake', S.msel) : '', scope = S.mbook && curBook() ? 'b:' + S.mbook : f.tag ? 't:' + f.tag : '';
    return `<div class="col tb"><div class="row wrap">${tabs}<label class="srch">${ic('search')}<input id="msq" placeholder="搜索题干、知识点、来源" value="${esc(f.q)}" data-i="mq" aria-label="搜索错题"></label><span class="grow"></span><button class="btn sm" data-a="books">${ic('book')}笔记本</button><button class="btn sm" data-a="tags">${ic('tag')}标签</button><button class="btn sm" data-a="export">${ic('print')}导出</button><button class="btn pri sm" data-a="go:capture">${ic('plus')}录入</button><button class="rb sm${S.mai ? ' act' : ''}" data-a="aitog:m" aria-pressed="${S.mai}" aria-label="AI 导师面板" title="AI 导师面板">${ic('spark')}</button></div>
      <div class="row wrap">${[['all', '全部', DB.mistakes.length], ['u', '未掌握', cnt('u')], ['r', '复习中', cnt('r')], ['m', '已掌握', cnt('m')]].map(([k, t, n]) => `<button class="chip tg${f.st === k ? ' on' : ''}" data-a="mst:${k}" aria-pressed="${f.st === k}">${t} ${n}</button>`).join('')}
      <select class="inp sel" data-c="mscope" aria-label="按笔记本或标签筛选"><option value="">全部笔记本与标签</option>
        <optgroup label="笔记本">${DB.books.map(b => `<option value="b:${b.id}" ${scope === 'b:' + b.id ? 'selected' : ''}>${esc(b.name)}（${DB.mistakes.filter(m => inBook(m, b)).length}）</option>`).join('')}</optgroup>
        <optgroup label="标签">${DB.tags.map(t => `<option value="t:${t.id}" ${scope === 't:' + t.id ? 'selected' : ''}>${esc(t.name)}</option>`).join('')}</optgroup></select>
      </div></div>
    <div class="split ms${ai ? ' ms3' : ''}"><div class="card sc list" id="mlist" data-keep="ml">${list}</div><div class="card sc" id="mdetail" data-keep="md">${mdetailHTML()}</div>${ai}</div>`;
  },
  after() { const t = $('#sthread'); if (t) t.scrollTop = t.scrollHeight; }
};
I.mq = v => {
  const old = S.msel; S.mf.q = v; $('#mlist').innerHTML = mlistHTML(); $('#mdetail').innerHTML = mdetailHTML();
  const p = $('#view .aip'); if (p && old !== S.msel) { const h = M(S.msel) ? aiPanel('mistake', S.msel) : ''; if (h) p.outerHTML = h; else p.remove(); }
};
A.mst = k => { S.mf.st = k; render(); };
A.mscope = el => { const v = el.value; S.mf.tag = v.startsWith('t:') ? v.slice(2) : ''; S.mbook = v.startsWith('b:') ? v.slice(2) : ''; render(); };
A.mclear = () => { S.mf = { st: 'all', q: '', tag: '' }; S.mbook = ''; render(); };
A.msel = id => { S.msel = id; render(); $('#mdetail').scrollTop = 0; };
A.mshow = id => { S.shown[id] = !S.shown[id]; render(); };
A.mhint = id => { S.hint[id] = (S.hint[id] || 0) + 1; render(); };
A.mcause = (id, c) => { const a = M(id).causes, i = a.indexOf(c); i < 0 ? a.push(c) : a.splice(i, 1); touch(); render(); };
A.mtg = (id, t) => { const a = M(id).tags, i = a.indexOf(t); i < 0 ? a.push(t) : a.splice(i, 1); touch(); render(); };
A.mbk = (id, b) => { const a = DB.books.find(x => x.id === b).ids, i = a.indexOf(id); i < 0 ? a.push(id) : a.splice(i, 1); touch(); render(); };
A.mdue = id => { const m = M(id); if (m.due) return; m.due = true; S.rv.q.push(id); touch(); render(); toast('已加入今日复习'); };
A.mdiag = id => { if (S.diag[id]) { S.diag[id] = false; render(); return; } if (!useAI('diag')) return; S.diag[id] = true; render(); };
A.mdiagok = id => { const m = M(id), c = DB.diag[id].c; if (!m.causes.includes(c)) m.causes.push(c); touch(); render(); toast(`已标记为「${c}」`); };
A.massess = id => { startAssess(id); S.tmode = 'assess'; go('tutor'); };
A.mnote = id => {
  const m = M(id), n = { id: 'n' + (++SEQ), title: `${KP(m.kp).name} · 错题笔记`, body: '', at: '刚刚', link: { t: 'mistake', id } };
  DB.notes.unshift(n); touch(); A.nopen(n.id);
};
A.medit = id => {
  const m = M(id); S.tmp = { id };
  modal(`${mh('编辑错题')}<div class="col form"><label class="field"><span>题干（公式写在 $ $ 之间）</span><textarea id="e-stem" class="inp" rows="3">${esc(m.stem)}</textarea></label>
    <div class="g2f"><label class="field"><span>我的答案</span><input id="e-my" class="inp" value="${esc(m.my)}"></label><label class="field"><span>正确答案</span><input id="e-ans" class="inp" value="${esc(m.ans)}"></label></div>
    <label class="field"><span>解析</span><textarea id="e-sol" class="inp" rows="3">${esc(m.sol)}</textarea></label>
    <div class="g2f"><label class="field"><span>知识点</span><select id="e-kp" class="inp">${kpOpts(m.kp)}</select></label><label class="field"><span>难度</span><select id="e-diff" class="inp">${[1, 2, 3].map(d => `<option value="${d}" ${d === m.diff ? 'selected' : ''}>${'★'.repeat(d)}</option>`).join('')}</select></label></div>
    <p class="err" id="e-err" role="alert"></p><div class="row end"><button class="btn" data-a="close">取消</button><button class="btn pri" data-a="msave">保存</button></div></div>`);
};
A.msave = () => {
  const m = M(S.tmp.id), stem = $('#e-stem').value.trim(), ans = $('#e-ans').value.trim();
  if (!stem || !ans) { $('#e-err').textContent = '题干和正确答案不能为空。'; return; }
  Object.assign(m, { stem, ans, my: $('#e-my').value.trim(), sol: $('#e-sol').value.trim(), kp: $('#e-kp').value, diff: +$('#e-diff').value });
  closeModal(); touch(); render(); toast('已保存修改');
};
A.mdel = id => { S.tmp = { id }; confirmModal('删除这道错题？', '它会移到回收站，并从复习队列中移除。之后可以在「设置 → 数据与同步」里恢复。', 'mdel2', '移到回收站'); };
A.mdel2 = () => {
  const id = S.tmp.id, r = S.rv, m = M(id);
  if (!m) { closeModal(); return; }
  if (r.q[r.i] === id) r.shown = false;
  r.q = r.q.filter((x, i) => i < r.i || x !== id);
  trashPut('mistake', m); DB.mistakes = DB.mistakes.filter(x => x.id !== id);
  closeModal(); touch(); render(); toast('已移到回收站');
};
A.redo = id => { S.tmp = { id, checked: false, txt: '' }; redoModal(); };
function redoModal() {
  const t = S.tmp, m = M(t.id);
  modal(`${mh('重做一遍')}<p class="stem">${fmt(m.stem)}</p><label class="field"><span>写下你的解答</span><textarea id="rd" class="inp" rows="4" placeholder="不看答案，独立做一遍" ${t.checked ? 'readonly' : ''}>${esc(t.txt)}</textarea></label>
    ${t.checked ? `<div class="ansb"><span>正确答案</span><b>${fmt(m.ans)}</b>${m.sol ? `<p>${fmt(m.sol)}</p>` : ''}</div>
      <label class="field"><span>订正说明（可选）</span><input id="rdfix" class="inp" placeholder="这次错在哪里，或者这次为什么做对了"></label>
      <p class="mut sm">对照答案，这次做对了吗？</p><div class="row end"><button class="btn" data-a="redone:0">还是做错了</button><button class="btn pri" data-a="redone:1">这次做对了</button></div>`
      : '<div class="row end"><button class="btn" data-a="close">取消</button><button class="btn pri" data-a="redocheck">核对答案</button></div>'}`);
}
A.redocheck = () => { S.tmp.txt = $('#rd').value; S.tmp.checked = true; redoModal(); };
A.redone = ok => {
  const m = M(S.tmp.id), good = ok === '1', fix = $('#rdfix').value.trim();
  m.hist.unshift({ d: '今天', t: '重做', r: (good ? '做对了' : '仍然做错') + (fix ? ` · 订正：${fix}` : '') });
  if (good && m.st === 'u') m.st = 'r'; if (!good) m.st = 'u';
  closeModal(); touch(); render(); toast(good ? '已记录：这次做对了' : '已记录。可以加入今日复习再练一次');
};
function tagModal() {
  modal(`${mh('标签管理')}<ul class="tgl">${DB.tags.map(t => `<li class="row"><input class="inp" value="${esc(t.name)}" data-c="tren:${t.id}" aria-label="标签名称"><span class="mut sm nw">${DB.mistakes.filter(m => m.tags.includes(t.id)).length} 题</span><button class="rb sm" data-a="tdel:${t.id}" aria-label="删除标签「${esc(t.name)}」">${ic('trash')}</button></li>`).join('') || '<li class="mut">还没有标签。</li>'}</ul>
    <div class="row"><input id="tnew" class="inp" placeholder="新标签名称" data-enter="tadd" aria-label="新标签名称"><button class="btn pri" data-a="tadd">添加</button></div>`);
}
A.tags = () => tagModal();
A.tren = (id, el) => { const v = el.value.trim(), t = DB.tags.find(x => x.id === id); if (v && t) { t.name = v; touch(); render(); } else if (t) el.value = t.name; };
A.tdel = id => { DB.tags = DB.tags.filter(t => t.id !== id); DB.mistakes.forEach(m => m.tags = m.tags.filter(t => t !== id)); if (S.mf.tag === id) S.mf.tag = ''; touch(); render(); tagModal(); };
A.tadd = () => { const v = $('#tnew').value.trim(); if (!v) return; DB.tags.push({ id: 'tg' + (++SEQ), name: v }); touch(); render(); tagModal(); $('#tnew').focus(); };

/* ---------- 录入错题 ---------- */
let capT;
const PHOTO = `<svg viewBox="0 0 420 300" role="img" aria-label="示例照片：一道二次函数最小值的题目和手写的错误答案"><rect width="420" height="300" fill="#e9e4d8"/><g transform="rotate(-2 210 150)"><rect x="26" y="22" width="368" height="256" fill="#fffdf7" stroke="#ddd6c4"/><g font-family="Songti SC,STSong,serif" font-size="15" fill="#2b2b2b"><text x="46" y="66">7. 已知函数 f(x)=2x²−8x+5，</text><text x="66" y="92">求 f(x) 的最小值。</text></g><g font-family="Kaiti SC,STKaiti,serif" font-size="19" fill="#2948a8"><text x="60" y="150" transform="rotate(-3 60 150)">解：最小值为 5</text></g><path d="M236 124l24 28M260 124l-24 28" stroke="#e0393f" stroke-width="3" stroke-linecap="round"/><text x="280" y="176" fill="#e0393f" font-size="15" font-family="Kaiti SC,STKaiti,serif">−3 分</text></g></svg>`;
const PAGEIMG = `<svg viewBox="0 0 420 520" role="img" aria-label="示例试卷：三道题目"><rect width="420" height="520" fill="#fffdf7"/><g font-family="Songti SC,STSong,serif" fill="#2b2b2b"><text x="210" y="44" text-anchor="middle" font-size="17" font-weight="600">高二数学 · 周测（节选）</text><g font-size="14"><text x="34" y="106">1. 函数 y=−x²+4x 的最大值是多少？</text><text x="34" y="246">2. 已知 tan α=2，求 sin α·cos α 的值。</text><text x="34" y="386">3. 求曲线 y=x² 在点 (1,1) 处的切线方程。</text></g></g><g font-family="Kaiti SC,STKaiti,serif" font-size="17" fill="#2948a8"><text x="54" y="146">答：2</text><text x="54" y="286">答：2</text><text x="54" y="426">答：y=x</text></g><g stroke="#e0393f" stroke-width="2.6" stroke-linecap="round"><path d="M120 130l18 22M138 130l-18 22M120 270l18 22M138 270l-18 22M150 410l18 22M168 410l-18 22"/></g></svg>`;
function capForm() {
  const f = S.cap.f;
  return `<div class="col form">
    <label class="field"><span>题干（公式写在 $ $ 之间，如 $x^2$）</span><textarea id="c-stem" class="inp" rows="3" data-i="cprev" placeholder="输入或粘贴题干">${esc(f.stem)}</textarea></label>
    <div class="prev" id="cprev">${f.stem ? fmt(f.stem) : '<span class="mut">题干预览</span>'}</div>
    <div class="g2f"><label class="field"><span>我的答案</span><input id="c-my" class="inp" value="${esc(f.my)}"></label><label class="field"><span>正确答案</span><input id="c-ans" class="inp" value="${esc(f.ans)}"></label></div>
    <label class="field"><span>解析（可选）</span><textarea id="c-sol" class="inp" rows="2">${esc(f.sol)}</textarea></label>
    <div class="g2f"><label class="field"><span>知识点</span><select id="c-kp" class="inp">${kpOpts(f.kp)}</select></label><label class="field"><span>难度</span><select id="c-diff" class="inp">${[1, 2, 3].map(d => `<option value="${d}" ${d === f.diff ? 'selected' : ''}>${'★'.repeat(d)}</option>`).join('')}</select></label></div>
    <div class="field"><span>错因</span><div class="row wrap">${DB.causes.map(c => `<button class="chip tg${f.causes.includes(c) ? ' on' : ''}" data-a="ccause:${c}" aria-pressed="${f.causes.includes(c)}">${c}</button>`).join('')}</div></div>
    <div class="field"><span>标签</span><div class="row wrap">${DB.tags.map(t => `<button class="chip tg${f.tags.includes(t.id) ? ' on' : ''}" data-a="ctag:${t.id}" aria-pressed="${f.tags.includes(t.id)}">${esc(t.name)}</button>`).join('')}</div></div>
    <p class="err" id="c-err" role="alert"></p>
    <div class="row end"><button class="btn" data-a="capreset">重新选择来源</button><button class="btn pri" data-a="capsave">保存到错题本</button></div></div>`;
}
PAGES.capture = {
  title: () => '录入错题', sub: () => '拍照、导入整页试卷或手动输入，保存后自动排入复习计划',
  view() {
    const c = S.cap, steps = ['选择来源', '识别与校对', '完成'];
    const bar = `<ol class="steps">${steps.map((t, i) => `<li class="${i + 1 === c.step ? 'cur' : i + 1 < c.step ? 'ok' : ''}"><i>${i + 1 < c.step ? ic('check') : i + 1}</i>${t}</li>`).join('')}</ol>`;
    if (c.step === 1) return bar + `<div class="srcs">${[['photo', 'camera', '拍照或导入图片', '识别单道题目，自动提取题干和公式', '使用示例照片'], ['page', 'scan', '整页试卷', '检测题目区域，一次导入多道题', '使用示例试卷'], ['manual', 'keyboard', '手动录入', '直接输入题干、答案和解析', '开始输入']].map(([k, i, t, d, b]) => `<button class="card srcc" data-a="capsrc:${k}"><span class="srci">${ic(i)}</span><b>${t}</b><p>${d}</p><span class="btn soft sm">${b}</span></button>`).join('')}</div>
      <p class="mut sm">演示原型使用内置的示例图片，识别结果为示例数据；正式版本通过相机、相册或拖入图片录入。</p>`;
    if (c.step === 3) return bar + `<div class="card fin"><span class="done-i">${ic('check')}</span><h2 class="h2">已保存 ${c.saved.length} 道错题</h2><p class="mut">已排入今日复习，稍后会在复习队列中出现。</p>
      <div class="row center wrap"><button class="btn pri" data-a="mopen:${c.saved[0]}">查看错题</button><button class="btn" data-a="go:review">去复习</button><button class="btn" data-a="capreset">继续录入</button></div></div>`;
    const wait = t => `<div class="col ocr"><b>${t}</b><div class="pg"><i id="capbar" style="width:${c.prog}%"></i></div><span class="mut sm">演示：识别结果为示例数据</span></div>`;
    if (c.mode === 'manual') return bar + `<div class="card capm">${capForm()}</div>`;
    if (c.mode === 'photo') return bar + `<div class="split cp"><div class="card sc"><div class="shot${c.prog < 100 ? ' scan' : ''}">${PHOTO}</div><p class="mut sm ctr">示例照片</p></div><div class="card sc">${c.prog < 100 ? wait('正在识别题干与公式…') : capForm()}</div></div>`;
    const pos = [[13, 22], [40, 22], [67, 22]], n = c.regs.filter(Boolean).length;
    return bar + `<div class="split cp"><div class="card sc"><div class="shot page${c.prog < 100 ? ' scan' : ''}">${PAGEIMG}${c.prog >= 100 ? pos.map(([t, h], i) => `<button class="reg${c.regs[i] ? ' on' : ''}" style="top:${t}%;height:${h}%" data-a="capreg:${i}" aria-pressed="${c.regs[i]}" aria-label="第 ${i + 1} 题区域">${i + 1}</button>`).join('') : ''}</div><p class="mut sm ctr">示例试卷 · 点击区域可以取消或重新选中</p></div>
      <div class="card sc">${c.prog < 100 ? wait('正在检测题目区域…') : `<h3 class="h3">检测到 ${DB.pageSample.length} 道题</h3><div class="col">${DB.pageSample.map((q, i) => `<button class="pq${c.regs[i] ? ' on' : ''}" data-a="capreg:${i}" aria-pressed="${c.regs[i]}"><i>${c.regs[i] ? ic('check') : ''}</i><span class="grow"><span>${fmt(q.stem)}</span><em>${esc(KP(q.kp).name)} · 正确答案 ${fmt(q.ans)}</em></span></button>`).join('')}</div>
        <div class="row end"><button class="btn" data-a="capreset">重新选择来源</button><button class="btn pri" data-a="capimport" ${n ? '' : 'disabled'}>导入所选 ${n} 题</button></div>`}</div></div>`;
  }
};
I.cprev = v => { $('#cprev').innerHTML = v.trim() ? fmt(v) : '<span class="mut">题干预览</span>'; };
A.capsrc = mode => {
  clearInterval(capT);
  const blank = { stem: '', my: '', ans: '', sol: '', kp: 'kp3', diff: 1, causes: [], tags: [], hints: [], src: '手动录入' };
  S.cap = mode === 'manual' ? { step: 2, mode, prog: 100, f: blank } : mode === 'page' ? { step: 2, mode, prog: 0, regs: [true, true, true] } : { step: 2, mode, prog: 0, f: { ...blank, ...DB.photoSample } };
  render();
  if (mode !== 'manual') capT = setInterval(() => {
    const c = S.cap; c.prog = Math.min(100, c.prog + 9);
    const b = $('#capbar'); if (b) b.style.width = c.prog + '%';
    if (c.prog >= 100) { clearInterval(capT); if (S.page === 'capture' && S.logged) render(); }
  }, 120);
};
A.capreset = () => { clearInterval(capT); S.cap = { step: 1 }; render(); };
A.capreg = i => { S.cap.regs[i] = !S.cap.regs[i]; render(); };
A.ccause = (c, el) => { const a = S.cap.f.causes, i = a.indexOf(c); i < 0 ? a.push(c) : a.splice(i, 1); el.classList.toggle('on', i < 0); el.setAttribute('aria-pressed', i < 0); };
A.ctag = (t, el) => { const a = S.cap.f.tags, i = a.indexOf(t); i < 0 ? a.push(t) : a.splice(i, 1); el.classList.toggle('on', i < 0); el.setAttribute('aria-pressed', i < 0); };
A.capsave = () => {
  const f = S.cap.f;
  ['stem', 'my', 'ans', 'sol'].forEach(k => f[k] = $('#c-' + k).value.trim());
  f.kp = $('#c-kp').value; f.diff = +$('#c-diff').value;
  if (!f.stem || !f.ans) { $('#c-err').textContent = '请填写题干和正确答案。'; return; }
  S.cap = { step: 3, saved: [addMistake(f)] }; touch(); render();
};
A.capimport = () => {
  const ids = DB.pageSample.filter((q, i) => S.cap.regs[i]).map(q => addMistake({ ...q, src: '整页试卷导入' }));
  S.cap = { step: 3, saved: ids.reverse() }; touch(); render();
};
