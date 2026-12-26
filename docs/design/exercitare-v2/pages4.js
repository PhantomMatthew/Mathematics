'use strict';
/* 模型设置 · 并排的 AI 面板 · 选中文字提问 · 分步评估 · 知识库检索 */

/* ---------- 模型设置 ---------- */
const USE = { tutor: '辅导对话', grade: '分步评估', gen: '练习生成', diag: '错因分析', plan: '计划建议' };
const EMB = [['lm', 'LM Studio（本机）· text-embedding-qwen3-embedding-8b'], ['qwen', '通义千问 · text-embedding-v3']];
const ready = p => p.on && (p.kind === 'local' || p.key.trim());
const avail = () => S.llm.providers.filter(ready).flatMap(p => p.models.map(m => ({ v: `${p.id}|${m}`, t: `${p.short} · ${m}` })));
function fixRoutes() {
  const a = avail(), L = S.llm, ok = v => a.some(x => x.v === v.join('|'));
  if (!a.length) return;
  Object.keys(L.routes).forEach(k => { if (!ok(L.routes[k])) L.routes[k] = a[0].v.split('|'); });
  if (!ok(L.fb.to)) L.fb.to = a[0].v.split('|');
  if (L.embed.m === 'qwen' && !ready(prov('qwen'))) { L.embed.m = 'lm'; L.embed.stale = true; }
}
PAGES.models = {
  title: () => '模型设置', sub: () => '决定每一项 AI 功能用哪个模型，以及内容会不会离开这台 Mac',
  view() {
    const L = S.llm, a = avail(), E = L.embed, used = usedAI();
    const sel = (cur, act, label) => `<select class="inp" data-c="${act}" aria-label="${label}">${a.map(x => `<option value="${x.v}" ${x.v === cur.join('|') ? 'selected' : ''}>${esc(x.t)}</option>`).join('')}</select>`;
    const sw = (on, act, label, dis) => `<button class="sw" role="switch" aria-checked="${on}" aria-label="${label}" data-a="${act}" ${dis ? 'disabled' : ''}></button>`;
    const same = L.routes.gen[0] === L.routes.verify[0], anyCloud = Object.keys(L.routes).some(k => route(k).cloud);
    const tcls = { ok: 't-ok', bad: 't-bad', warn: 't-warn', skip: 'mut', busy: 'mut' };
    const provs = L.providers.map(p => `<div class="pv2"><div class="row"><span class="cls-i">${ic(p.kind === 'local' ? 'cpu' : 'cloud')}</span><div class="grow"><b>${esc(p.name)}</b><span>${p.kind === 'local' ? '在这台 Mac 上运行，内容不上传' : '内容会发送到服务商'}${p.on && !ready(p) ? ' · 还没有填写密钥' : ''}</span></div>${sw(p.on, 'pon:' + p.id, '启用 ' + p.name)}</div>
      ${p.on ? `<label class="field"><span>服务地址</span><input class="inp" value="${esc(p.url)}" data-c="pset:${p.id}:url" spellcheck="false"></label>
        ${p.kind === 'cloud' ? `<label class="field"><span>API 密钥</span><input class="inp" type="password" value="${esc(p.key)}" placeholder="粘贴服务商提供的密钥" data-c="pset:${p.id}:key" autocomplete="off"></label>` : ''}
        <div class="row wrap">${p.models.map(m => `<span class="chip${p.found ? (p.found.includes(m) ? ' st-m' : ' st-u') : ''}">${esc(m)}${p.found ? (p.found.includes(m) ? ' · 已安装' : ' · 未安装') : ''}</span>`).join('')}</div>
        <div class="row"><button class="btn sm" data-a="ptest:${p.id}" ${p.test && p.test.st === 'busy' ? 'disabled' : ''}>测试连接</button><span class="sm grow ${p.test ? tcls[p.test.st] : 'mut'}" role="status">${p.test ? esc(p.test.msg) : ''}</span></div>` : ''}</div>`).join('');
    return `<div class="row tb"><button class="btn sm" data-a="go:settings">${ic('left')}返回设置</button></div>
    <div class="mcols"><div class="col">
      <section class="card col"><h3 class="h3">${ic('cloud')}服务商</h3>${provs}<p class="mut sm">密钥只留在本次打开的原型里。正式版本存入系统钥匙串，不随学习数据同步。</p></section>
      <section class="card col"><h3 class="h3">${ic('shield')}隐私</h3>
        <div class="row setr"><div class="grow"><b>发送前预览</b><span>${anyCloud ? '有任务使用云端模型，发送前始终预览' : '每次发送前先确认将要发送的内容'}</span></div>${sw(anyCloud || L.preview, 'lprev', '发送前预览', anyCloud)}</div>
        <p class="mut sm">只发送你关联的原文和问题，不带图片，也不自动带上参考答案。</p></section>
      </div><div class="col">
      <section class="card col"><h3 class="h3">${ic('cpu')}每项任务用哪个模型</h3>
        ${Object.entries(TASKS).map(([k, t]) => `<label class="field"><span>${t}</span>${sel(L.routes[k], 'rset:' + k, t)}</label>`).join('')}
        ${same ? '<div class="hintb"><span>交叉验证现在不会生效</span>验证答案的模型需要和出题的模型来自不同服务商。两者相同时，生成的练习不做二次验证。启用并配置一个云端服务商就能解决。</div>' : ''}
        <div class="row setr"><div class="grow"><b>备用模型</b><span>主模型超时或出错时自动改用</span></div>${sw(L.fb.on, 'fbon', '备用模型')}</div>
        ${L.fb.on ? sel(L.fb.to, 'fbset', '备用模型') : ''}
        <label class="field"><span>单次请求最长等待</span><select class="inp" data-c="lset:timeout">${[15, 25, 40].map(n => `<option value="${n}" ${n === L.timeout ? 'selected' : ''}>${n} 秒</option>`).join('')}</select></label></section>
      <section class="card col"><h3 class="h3">${ic('library')}知识库索引</h3>
        <label class="field"><span>向量模型</span><select class="inp" data-c="eset:m">${EMB.map(([k, t]) => `<option value="${k}" ${k === E.m ? 'selected' : ''} ${k === 'qwen' && !ready(prov('qwen')) ? 'disabled' : ''}>${t}${k === 'qwen' && !ready(prov('qwen')) ? '（需先配置通义千问）' : ''}</option>`).join('')}</select></label>
        <div class="g2f"><label class="field"><span>每段长度</span><select class="inp" data-c="eset:chunk">${[200, 400, 800].map(n => `<option value="${n}" ${n === E.chunk ? 'selected' : ''}>约 ${n} 字</option>`).join('')}</select></label>
          <label class="field"><span>每次取回</span><select class="inp" data-c="eset:topk">${[3, 4, 6].map(n => `<option value="${n}" ${n === E.topk ? 'selected' : ''}>${n} 段</option>`).join('')}</select></label></div>
        ${E.busy ? `<div class="pg"><i id="embar" style="width:${E.busy}%"></i></div><span class="mut sm">正在重建索引…</span>`
          : `<div class="row setr"><div class="grow"><b>${kbChunks().length} 个段落已建立索引</b><span>${E.stale ? '向量模型或分段长度已更改，需要重建索引' : `上次更新：${esc(E.at)}`}</span></div><button class="btn sm${E.stale ? ' pri' : ''}" data-a="reindex">重建索引</button></div>`}
        <p class="mut sm">教材、笔记、错题和导入的资料会切成段落并向量化，AI 导师回答前先取回最相关的几段。演示原型用关键词匹配代替向量检索。</p></section>
      <section class="card col"><h3 class="h3">${ic('chart')}今日用量</h3>
        <div class="row"><b class="kn">${used}</b><span class="mut">/ ${L.quota} 次</span></div><div class="pg"><i style="width:${Math.min(100, used / L.quota * 100)}%"></i></div>
        <ul class="usg">${Object.entries(USE).map(([k, t]) => `<li><span>${t}</span><b>${S.usage[k]} 次</b></li>`).join('')}</ul>
        <p class="mut sm">每天的上限由服务端设定，用完后第二天恢复。这里统计的是本次打开原型后的调用。</p></section>
      </div></div>`;
  }
};
A.pon = id => {
  const p = prov(id);
  if (ready(p) && S.llm.providers.filter(ready).length === 1) { toast('至少保留一个可用的服务商'); return; }
  p.on = !p.on; p.test = null; fixRoutes(); render();
};
A.pset = (id, k, el) => {
  const p = prov(id), old = p[k]; p[k] = el.value.trim();
  if (!avail().length) { p[k] = old; el.value = old; toast('至少保留一个可用的服务商'); return; }
  p.test = null; p.found = null; fixRoutes(); render();
};
A.ptest = async id => {
  const p = prov(id); p.test = { st: 'busy', msg: '正在连接…' }; render();
  if (p.kind === 'cloud') {
    await new Promise(r => setTimeout(r, 500));
    p.test = { st: 'skip', msg: p.key.trim() ? '演示原型不会把密钥发到外部，这里没有真正连接。' : '还没有填写 API 密钥。' };
  } else {
    try {
      const r = await fetch(p.url.replace(/\/+$/, '') + '/models', { signal: AbortSignal.timeout(3000) });
      if (!r.ok) throw new Error(String(r.status));
      const ids = ((await r.json()).data || []).map(x => x.id), miss = p.models.filter(m => !ids.includes(m));
      p.found = ids;
      p.test = { st: miss.length ? 'warn' : 'ok', msg: `已连接，本机装有 ${ids.length} 个模型。` + (miss.length ? `还缺 ${miss.join('、')}，可在终端运行 ollama pull ${miss[0]}` : '') };
    } catch (e) {
      p.found = null; p.test = { st: 'bad', msg: '连接不上。请确认 Ollama 已经启动（终端运行 ollama serve），并检查服务地址。' };
    }
  }
  if (S.page === 'models' && S.logged) render();
};
A.rset = (k, el) => { S.llm.routes[k] = el.value.split('|'); render(); };
A.fbon = () => { S.llm.fb.on = !S.llm.fb.on; render(); };
A.fbset = el => { S.llm.fb.to = el.value.split('|'); };
A.lset = (k, el) => { S.llm[k] = +el.value; };
A.lprev = () => { S.llm.preview = !S.llm.preview; render(); };
A.eset = (k, el) => { const E = S.llm.embed; E[k] = k === 'm' ? el.value : +el.value; if (k !== 'topk') E.stale = true; render(); };
let embT;
A.reindex = () => {
  const E = S.llm.embed; E.busy = 4; render(); clearInterval(embT);
  embT = setInterval(() => {
    E.busy = Math.min(100, E.busy + 8); const b = $('#embar'); if (b) b.style.width = E.busy + '%';
    if (E.busy >= 100) { clearInterval(embT); E.busy = 0; E.stale = false; E.at = `今天 ${hm(new Date())}`; if (S.page === 'models' && S.logged) render(); toast('索引已更新'); }
  }, 120);
};

/* ---------- 错题和教材旁边的 AI 面板 ---------- */
const ctxSess = (t, id) => DB.sessions.find(s => s.ctx === `${t}:${id}`);
function ctxEnsure(t, id) {
  let s = ctxSess(t, id);
  if (!s) { const keep = S.tu.sid, d = S.tu.draft, n = srcInfo({ t, id }); s = newSession([{ t, id }], n.name); s.ctx = `${t}:${id}`; S.tu.sid = keep; S.tu.draft = d; }
  return s;
}
const ctxAsks = (t, id) => t === 'sec' ? SEC(id).asks : ['给我一个提示', '下一步该怎么想？'];
function aiPanel(t, id) {
  const n = srcInfo({ t, id }); if (!n) return '';
  const ss = ctxSess(t, id), sug = ss && ss.busy ? [] : ctxAsks(t, id);
  return `<aside class="card aip" aria-label="AI 导师"><div class="row aip-h"><span class="ma-i">${ic('spark')}</span><b class="grow">AI 导师</b><span class="chip st-r">示例回答</span><button class="rb xs" data-a="aitog:${t === 'sec' ? 'r' : 'm'}" aria-label="收起 AI 导师面板">${ic('x')}</button></div>
    <div class="aip-s">${ic(n.ic)}<span class="clamp1">依据：${esc(n.name)}</span></div>
    <div class="msgs" id="sthread" aria-live="polite">${ss && (ss.msgs.length || ss.busy) ? msgsHTML(ss) : `<div class="empty">${ic('spark')}<p>${t === 'sec' ? '读到不懂的地方，选中文字就能提问。' : '卡住了？先要一条提示，不急着看答案。'}</p></div>`}</div>
    ${sug.length ? `<div class="row wrap sug">${sug.map((p, i) => `<button class="chip" data-a="aisug:${t}:${id}:${i}">${esc(p)}</button>`).join('')}</div>` : ''}
    <div class="cmp"><textarea id="sq" rows="2" placeholder="输入问题，回车发送" data-enter="aisend:${t}:${id}" data-i="sdraft" aria-label="向 AI 导师提问">${esc(S.sdraft)}</textarea>
      <div class="row">${t === 'mistake' ? `<button class="sw" role="switch" aria-checked="${!!(ss && ss.reveal)}" aria-label="允许给出答案" data-a="aireveal:${id}"></button><span class="sm">${ss && ss.reveal ? '允许给出答案' : '只给提示'}</span>` : ''}<span class="grow"></span><button class="btn pri sm" data-a="aisend:${t}:${id}" ${ss && ss.busy ? 'disabled' : ''}>发送${ic('send')}</button></div></div></aside>`;
}
I.sdraft = v => { S.sdraft = v; };
A.aisend = (t, id) => { const q = (S.sdraft || '').trim(); if (q) tutorSend(q, ctxEnsure(t, id)); };
A.aisug = (t, id, i) => tutorSend(ctxAsks(t, id)[i], ctxEnsure(t, id));
A.aireveal = id => { const s = ctxEnsure('mistake', id); s.reveal = !s.reveal; render(); };
A.aitog = k => { if (k === 'm') S.mai = !S.mai; else S.rai = !S.rai; render(); };
A.aiopen = k => { if (k === 'm') S.mai = true; else S.rai = true; render(); const e = $('#sq'); if (e) e.focus(); };

/* ---------- 在教材里选中文字：提问或摘到笔记 ---------- */
function selCheck() {
  const pop = $('#selpop'), sel = getSelection(), p = $('#paper');
  if (!S.logged || S.page !== 'library' || S.lib.tab !== 'book' || !p || sel.isCollapsed || !p.contains(sel.anchorNode) || !p.contains(sel.focusNode)) { pop.hidden = true; return; }
  const t = sel.toString().replace(/\s+/g, ' ').trim();
  if (t.length < 2 || t.length > 120) { pop.hidden = true; return; }
  S.sel = t;
  const r = sel.getRangeAt(0).getBoundingClientRect(), w = $('#win').getBoundingClientRect();
  pop.hidden = false;
  pop.style.left = Math.max(10, Math.min(w.width - pop.offsetWidth - 10, r.left - w.left + r.width / 2 - pop.offsetWidth / 2)) + 'px';
  pop.style.top = Math.max(8, r.top - w.top - 46) + 'px';
}
document.addEventListener('mouseup', () => setTimeout(selCheck, 0));
document.addEventListener('keyup', e => { if (e.shiftKey || e.key === 'Shift') selCheck(); });
$('#selpop').addEventListener('mousedown', e => e.preventDefault());
$('#selpop').innerHTML = `<button data-a="selask">${ic('spark')}问导师</button><button data-a="selnote">${ic('note')}摘到笔记</button>`;
A.selask = () => {
  const q = S.sel, id = S.lib.sec; if (!q) return;
  getSelection().removeAllRanges(); $('#selpop').hidden = true; S.rai = true;
  tutorSend(`这句话我没看懂：「${q}」`, ctxEnsure('sec', id));
};
A.selnote = () => {
  const q = S.sel, id = S.lib.sec, s = SEC(id); if (!q) return;
  let n = DB.notes.find(x => x.link && x.link.t === 'sec' && x.link.id === id);
  if (!n) { n = { id: 'n' + (++SEQ), title: `${s.no} ${s.title}`, body: '', at: '刚刚', link: { t: 'sec', id } }; DB.notes.unshift(n); }
  n.body += (n.body ? '\n' : '') + `「${q}」`; n.at = '刚刚';
  getSelection().removeAllRanges(); $('#selpop').hidden = true; touch(); toast(`已摘到笔记《${n.title || '未命名'}》`);
};

/* ---------- 分步评估 ---------- */
function startAssess(mid) {
  const sc = DB.assess[mid];
  S.as = { step: 1, mid, text: sc ? sc.text : '', res: null, rev: [], note: '', busy: false, saved: false,
    rubric: sc ? sc.rubric.map(r => ({ c: r.c, max: r.max })) : [{ c: '写出关键式子或思路', max: 4 }, { c: '计算过程', max: 4 }, { c: '结论', max: 2 }] };
}
startAssess('m2');
function assessView() {
  const a = S.as;
  if (!M(a.mid) && DB.mistakes[0]) startAssess(DB.mistakes[0].id);
  const m = M(S.as.mid);
  if (!m) return `<div class="card fin"><h2 class="h2">错题本里还没有错题</h2><button class="btn pri" data-a="go:capture">去录入</button></div>`;
  const steps = ['解题过程', '评分量规', 'AI 暂定评分', '我的复核'], tot = a.rubric.reduce((s, r) => s + (+r.max || 0), 0);
  const bar = `<ol class="steps">${steps.map((t, i) => `<li class="${i + 1 === a.step ? 'cur' : i + 1 < a.step ? 'ok' : ''}"><i>${i + 1 < a.step ? ic('check') : i + 1}</i>${t}</li>`).join('')}</ol>`;
  const back = n => `<button class="btn" data-a="asgo:${n}">上一步</button>`;
  let body;
  if (a.step === 1) body = `<label class="field"><span>选择错题</span><select class="inp" data-c="asmid">${DB.mistakes.map(x => `<option value="${x.id}" ${x.id === m.id ? 'selected' : ''}>${esc(KP(x.kp).name)} · ${esc(plain(x.stem).slice(0, 28))}</option>`).join('')}</select></label>
      <p class="stem">${fmt(m.stem)}</p>
      <label class="field"><span>确认你的解题过程（由手写转录而来，可以修改）</span><textarea id="as-t" class="inp" rows="4" data-i="astext" placeholder="把你当时写下的步骤逐行录入">${esc(a.text)}</textarea></label>
      <p class="mut sm">只评估你确认过的文字，不读取图片，也不自动带上参考答案。${DB.assess[m.id] ? '' : '演示原型只为两道内置错题准备了评分脚本，其他题目会返回「证据不足」。'}</p>
      <div class="row end"><button class="btn pri" data-a="asgo:2">下一步</button></div>`;
  else if (a.step === 2) body = `<p class="mut sm">量规由你来定：把解答拆成几步，每一步值多少分。</p>
      <div class="rub">${a.rubric.map((r, i) => `<div class="row"><span class="rn">${i + 1}</span><input class="inp" value="${esc(r.c)}" data-c="asrc:${i}" aria-label="第 ${i + 1} 步的评分标准"><input class="inp pts" type="number" min="1" max="20" value="${r.max}" data-c="asrm:${i}" aria-label="第 ${i + 1} 步的满分"><span class="mut sm">分</span><button class="rb sm" data-a="asrdel:${i}" ${a.rubric.length > 1 ? '' : 'disabled'} aria-label="删除第 ${i + 1} 步">${ic('trash')}</button></div>`).join('')}</div>
      <div class="row"><button class="btn sm" data-a="asradd" ${a.rubric.length >= 8 ? 'disabled' : ''}>${ic('plus')}添加一步</button><span class="grow"></span><span class="mut sm">满分 ${tot} 分</span></div>
      <div class="row end">${back(1)}<button class="btn pri" data-a="asgo:3">下一步</button></div>`;
  else if (a.step === 3) {
    const sc = a.res && a.res.filter(x => x.pts != null);
    body = `<div class="pv"><b>将要发送的内容</b><p>${esc(a.text)}</p><b>评分量规</b>${a.rubric.map((r, i) => `<p>${i + 1}. ${esc(r.c)}（${r.max} 分）</p>`).join('')}</div>
      ${a.res ? `<div class="row wrap"><b class="kn">${sc.reduce((s, x) => s + x.pts, 0)}</b><span class="mut">/ ${tot} 分 · 暂定</span><span class="grow"></span><span class="chip st-r">${sc.length} / ${a.res.length} 步找到了证据</span></div>
        <ul class="ares">${a.res.map((x, i) => `<li><div class="row"><b class="grow">${i + 1}. ${esc(a.rubric[i].c)}</b>${x.pts == null ? '<span class="chip st-u">证据不足，未评分</span>' : `<span class="chip st-m">${x.pts} / ${a.rubric[i].max}</span>`}</div>${x.ev ? `<q>${esc(x.ev)}</q>` : ''}<span>${fmt(x.fb)}</span></li>`).join('')}</ul>
        <p class="mut sm">这是示例评分。每一步都必须引用你写下的原文作为证据，找不到就不评分；总分由应用相加，不采用模型给出的总分。</p>
        <div class="row end">${back(2)}<button class="btn pri" data-a="asgo:4">下一步：我来复核</button></div>`
      : `<div class="row end">${back(2)}<button class="btn pri" data-a="asrun" ${a.busy ? 'disabled' : ''}>${ic('spark')}${a.busy ? '正在评分…' : '开始评分（示例）'}</button></div>`}`;
  } else {
    const ai = a.res.reduce((s, x) => s + (x.pts || 0), 0), mine = a.rev.reduce((s, x) => s + (+x || 0), 0);
    body = a.saved ? `<div class="ansb"><span>已保存</span><b>我的复核 ${mine} / ${tot} 分</b><p>AI 暂定 ${ai} 分。复核结果已写进这道错题的记录，不改变掌握度。</p></div>
        <div class="row end wrap"><button class="btn" data-a="mopen:${m.id}">回到这道错题</button><button class="btn pri" data-a="asnew">再评估一道</button></div>`
      : `<p class="mut sm">AI 的分数只是参考，以你的判断为准。两个分数分开保存。</p>
        <div class="rub">${a.rubric.map((r, i) => `<div class="row"><span class="rn">${i + 1}</span><span class="grow">${esc(r.c)}<br><span class="mut sm">AI：${a.res[i].pts == null ? '未评分' : a.res[i].pts + ' 分'}</span></span><input class="inp pts" type="number" min="0" max="${r.max}" value="${a.rev[i]}" data-c="asrev:${i}" aria-label="第 ${i + 1} 步我的评分"><span class="mut sm">/ ${r.max}</span></div>`).join('')}</div>
        <label class="field"><span>复核备注（可选）</span><textarea class="inp" rows="2" data-i="asnote" placeholder="例如：下次先判断对称轴的位置">${esc(a.note)}</textarea></label>
        <div class="row"><span class="mut sm grow">AI 暂定 ${ai} 分 · 我的复核 <b id="as-mine">${mine}</b> / ${tot} 分</span>${back(3)}<button class="btn pri" data-a="assave">保存复核</button></div>`;
  }
  return `<div class="fill">${bar}<div class="g2e"><div class="card col">${body}</div>
    <div class="card col"><h3 class="h3">分步评估怎么用</h3><ul class="tips"><li>评分依据是你自己定的量规，不是统一标准。</li><li>AI 只看你确认过的文字；每一步要引用原文作证据，找不到就不评分。</li><li>结果是暂定的，最后以你的复核为准，也不会改变掌握度。</li></ul>
      <h4 class="h4">这道题</h4><p>${fmt(m.stem)}</p><span class="mut sm">${esc(KP(m.kp).name)} · ${esc(m.src)}</span></div></div></div>`;
}
I.astext = v => { S.as.text = v; S.as.res = null; };
I.asnote = v => { S.as.note = v; };
A.asmid = el => { startAssess(el.value); render(); };
A.asnew = () => { startAssess(S.as.mid); render(); };
A.asgo = n => {
  const a = S.as; n = +n;
  if (n >= 2 && !a.text.trim()) { toast('先写下或确认你的解题过程'); return; }
  if (n >= 3 && a.rubric.some(r => !r.c.trim() || !(+r.max >= 1))) { toast('每一步都需要评分标准和不小于 1 的分值'); return; }
  if (n >= 4 && !a.res) return;
  a.step = n; render();
};
A.asrc = (i, el) => { S.as.rubric[i].c = el.value; S.as.res = null; };
A.asrm = (i, el) => { S.as.rubric[i].max = Math.max(1, Math.min(20, Math.round(+el.value) || 1)); S.as.res = null; render(); };
A.asradd = () => { S.as.rubric.push({ c: '', max: 2 }); S.as.res = null; render(); };
A.asrdel = i => { S.as.rubric.splice(+i, 1); S.as.res = null; render(); };
A.asrev = (i, el) => {
  const a = S.as, v = Math.max(0, Math.min(a.rubric[i].max, +el.value || 0)); a.rev[i] = v; el.value = v;
  $('#as-mine').textContent = a.rev.reduce((s, x) => s + (+x || 0), 0);
};
A.asrun = () => {
  const a = S.as; if (a.busy) return;
  if (!useAI('grade')) return;
  a.busy = true; render();
  setTimeout(() => {
    const sc = DB.assess[a.mid];
    a.res = a.rubric.map(r => {
      const s = sc && sc.rubric.find(x => x.c === r.c.trim());
      if (!s) return { pts: null, ev: '', fb: sc ? '示例评分脚本没有覆盖这条标准。' : '演示原型没有这道题的评分脚本。' };
      if (!s.ev) return { pts: null, ev: '', fb: s.fb };
      if (!a.text.includes(s.ev)) return { pts: null, ev: '', fb: '在你确认的文字里找不到对应的原文，无法评分。' };
      return { pts: Math.min(s.pts, +r.max || 0), ev: s.ev, fb: s.fb };
    });
    a.rev = a.res.map(x => x.pts == null ? 0 : x.pts); a.busy = false; touch();
    if (S.page === 'tutor' && S.logged) render();
  }, 800);
};
A.assave = () => {
  const a = S.as, m = M(a.mid), tot = a.rubric.reduce((s, r) => s + (+r.max || 0), 0);
  m.hist.unshift({ d: '今天', t: '分步评估', r: `AI 暂定 ${a.res.reduce((s, x) => s + (x.pts || 0), 0)} 分 · 我的复核 ${a.rev.reduce((s, x) => s + (+x || 0), 0)} / ${tot} 分${a.note.trim() ? ' · ' + a.note.trim() : ''}` });
  a.saved = true; touch(); render(); toast('复核已保存');
};

/* ---------- 知识库检索（演示：关键词匹配） ---------- */
const reEsc = s => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
function kbChunks() {
  return [
    ...DB.secs.flatMap(s => [s.lead, ...s.paras].map((p, i) => ({ t: 'sec', id: s.id, pi: i - 1, ic: 'library', name: `讲义 ${s.no} · ${s.title}`, x: plain(p) }))),
    ...DB.notes.flatMap(n => n.body.split('\n').filter(x => x.trim()).map(x => ({ t: 'note', id: n.id, ic: 'note', name: `笔记 · ${n.title || '未命名'}`, x: plain(x) }))),
    ...DB.mistakes.map(m => ({ t: 'mistake', id: m.id, ic: 'book', name: `错题 · ${KP(m.kp).name}`, x: plain(m.stem + ' ' + m.sol) })),
    ...DB.files.flatMap(f => (DB.chunks[f.id] || []).map(x => ({ t: 'file', id: f.id, ic: 'file', name: `资料 · ${f.name}`, x })))
  ];
}
function kbTerms(q) {
  q = q.trim(); const t = new Set(q.split(/\s+/)); t.add(q);
  if (/[\u4e00-\u9fff]/.test(q)) for (let i = 0; i < q.length - 1; i++) { const b = q.slice(i, i + 2); if (!/\s/.test(b)) t.add(b); }
  return [...t].filter(Boolean).sort((a, b) => b.length - a.length);
}
function kbSearch(q) {
  const ts = kbTerms(q); if (!ts.length) return [];
  return kbChunks().map(c => {
    const low = c.x.toLowerCase(); let s = 0;
    ts.forEach(t => { s += (low.split(t.toLowerCase()).length - 1) * (t === q.trim() ? 4 : t.length); });
    return { ...c, s };
  }).filter(c => c.s > 0).sort((a, b) => b.s - a.s).slice(0, 8);
}
function kbMark(x, q) {
  const re = new RegExp(kbTerms(q).map(reEsc).join('|'), 'gi'); let o = '', i = 0, m;
  while ((m = re.exec(x))) { if (!m[0]) { re.lastIndex++; continue; } o += esc(x.slice(i, m.index)) + '<mark class="key">' + esc(m[0]) + '</mark>'; i = m.index + m[0].length; }
  return o + esc(x.slice(i));
}
function kbResults() {
  const q = S.lib.q || '', r = kbSearch(q);
  if (!q.trim()) return `<div class="empty">${ic('search')}<p>输入关键词，在 ${kbChunks().length} 个段落里检索。<br>试试「对称轴」「象限」「离心率」。</p></div>`;
  if (!r.length) return `<p class="mut pad">没有找到包含「${esc(q)}」的段落。换一个更短的词试试。</p>`;
  return r.map(c => {
    const body = `<span class="sr-i">${ic(c.ic)}</span><span class="grow"><em>${esc(c.name)}</em><span>${kbMark(c.x, q)}</span></span>`;
    return c.t === 'file' ? `<div class="kb">${body}</div>` : `<button class="kb" data-a="kbopen:${c.t}:${c.id}:${c.pi == null ? '' : c.pi}">${body}${ic('arrow')}</button>`;
  }).join('') + '<p class="mut sm pad">按关键词出现的次数排序，最多显示 8 条。</p>';
}
I.kbq = v => { S.lib.q = v; $('#kbr').innerHTML = kbResults(); };
A.kbopen = (t, id, pi) => {
  if (t === 'sec') { S.lib.tab = 'book'; S.lib.sec = id; S.lib.hit = +pi; S.lib.flash = false; go('library'); }
  else if (t === 'mistake') A.mopen(id); else A.nopen(id);
};
