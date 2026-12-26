'use strict';
/* 学习计划 · 学习报告 · 竞赛训练 · 班级与家庭 · 设置 · 登录 */

/* ---------- 学习计划 ---------- */
const DAYS = [-2, -1, 0, 1, 2, 3, 4];
PAGES.plan = {
  title: () => '学习计划',
  sub() { const a = DB.events.filter(e => DAYS.includes(e.d)), d = a.filter(e => e.done).length; return `这 7 天共 ${a.length} 项任务 · 已完成 ${d} 项`; },
  view() {
    const d = S.plan.day, ev = dayEv(d), dt = dOff(d), done = ev.filter(e => e.done).length;
    return `<div class="days">${DAYS.map(x => { const t = dOff(x), n = dayEv(x).length; return `<button class="dy${x === d ? ' on' : ''}" data-a="pday:${x}" aria-pressed="${x === d}"><span>${x === 0 ? '今天' : wd(t)}</span><b>${t.getDate()}</b><i>${n ? n + ' 项' : '空闲'}</i></button>`; }).join('')}</div>
    <div class="g2e"><div class="card"><div class="row between"><h3 class="h3">${md(dt)} · ${wd(dt)}</h3><button class="btn pri sm" data-a="padd">${ic('plus')}添加任务</button></div>
        <div class="col evs">${ev.map(e => `<div class="ev ty-${e.type}${e.done ? ' done' : ''}"><button class="ck" data-a="edone:${e.id}" role="checkbox" aria-checked="${e.done}" aria-label="完成「${esc(e.title)}」">${e.done ? ic('check') : ''}</button><div class="grow"><b>${esc(e.title)}</b><span>${e.s}–${e.e} · ${TYPES[e.type]}</span></div><button class="btn sm" data-a="evgo:${e.id}">开始</button><button class="rb sm" data-a="edel:${e.id}" aria-label="删除任务">${ic('trash')}</button></div>`).join('') || `<div class="empty">${ic('cal')}<p>这一天还没有安排</p></div>`}</div></div>
      <div class="col"><div class="card ctr col"><h3 class="h3">当日进度</h3>${ring(ev.length ? Math.round(done / ev.length * 100) : 0, '#2b6ff7', 96)}<span class="mut sm">${ev.length ? `已完成 ${done} / ${ev.length} 项` : '没有任务'}</span></div>
        <div class="card col"><h3 class="h3">让导师帮你排计划</h3><p class="mut sm">根据最薄弱的知识点，生成一天的学习安排，由你决定是否采纳。</p><button class="btn soft" data-a="pai">${ic('spark')}生成建议（示例）</button></div></div></div>`;
  }
};
A.pday = d => { S.plan.day = +d; render(); };
A.edone = id => { const e = DB.events.find(x => x.id === id); e.done = !e.done; touch(); render(); };
A.edel = id => { DB.events = DB.events.filter(x => x.id !== id); touch(); render(); };
A.padd = () => {
  modal(`${mh('添加任务')}<div class="col form"><label class="field"><span>任务名称</span><input id="p-t" class="inp" placeholder="例如：复习三角函数错题" data-enter="psave"></label>
    <div class="g2f"><label class="field"><span>日期</span><select id="p-d" class="inp">${DAYS.map(x => `<option value="${x}" ${x === S.plan.day ? 'selected' : ''}>${md(dOff(x))} ${x === 0 ? '今天' : wd(dOff(x))}</option>`).join('')}</select></label>
      <label class="field"><span>类型</span><select id="p-y" class="inp">${Object.entries(TYPES).map(([k, t]) => `<option value="${k}">${t}</option>`).join('')}</select></label></div>
    <div class="g2f"><label class="field"><span>开始</span><input id="p-s" type="time" class="inp" value="19:00"></label><label class="field"><span>结束</span><input id="p-e" type="time" class="inp" value="19:30"></label></div>
    <p class="err" id="p-err" role="alert"></p><div class="row end"><button class="btn" data-a="close">取消</button><button class="btn pri" data-a="psave">添加</button></div></div>`);
  $('#p-t').focus();
};
A.psave = () => {
  const t = $('#p-t').value.trim(), s = $('#p-s').value, e = $('#p-e').value;
  if (!t) { $('#p-err').textContent = '请填写任务名称。'; return; }
  if (!s || !e || e <= s) { $('#p-err').textContent = '结束时间需要晚于开始时间。'; return; }
  const d = +$('#p-d').value;
  DB.events.push({ id: 'e' + (++SEQ), d, s, e, title: t, type: $('#p-y').value, done: false });
  S.plan.day = d; closeModal(); touch(); render(); toast('已添加任务');
};
function aiPlan() {
  const t = S.tmp, dt = dOff(4);
  modal(`${mh('学习安排建议')}<p class="mut sm">根据掌握度最低的三个知识点，为 ${md(dt)}（${wd(dt)}）生成。这是示例建议，勾选后才会加入计划。</p>
    <div class="col">${t.items.map((x, i) => `<button class="pq${t.pick[i] ? ' on' : ''}" data-a="paipick:${i}" aria-pressed="${t.pick[i]}"><i>${t.pick[i] ? ic('check') : ''}</i><span class="grow"><span>${esc(x.title)}</span><em>${x.s}–${x.e} · ${TYPES[x.type]}</em></span></button>`).join('')}</div>
    <div class="row end"><button class="btn" data-a="close">取消</button><button class="btn pri" data-a="paiadd" ${t.pick.some(Boolean) ? '' : 'disabled'}>加入计划</button></div>`);
}
A.pai = () => {
  if (!useAI('plan')) return;
  const w = weak(), slot = [['19:00', '19:30'], ['19:40', '20:10'], ['20:20', '20:50']];
  S.tmp = { pick: [true, true, true], items: w.slice(0, 3).map((k, i) => ({ title: i === 2 ? `重做「${k.name}」的错题` : `${k.name}专项练习（掌握度 ${k.m}%）`, type: i === 2 ? 'review' : 'practice', s: slot[i][0], e: slot[i][1] })) };
  aiPlan();
};
A.paipick = i => { S.tmp.pick[i] = !S.tmp.pick[i]; aiPlan(); };
A.paiadd = () => {
  const t = S.tmp, add = t.items.filter((x, i) => t.pick[i]);
  add.forEach(x => DB.events.push({ id: 'e' + (++SEQ), d: 4, done: false, ...x }));
  S.plan.day = 4; closeModal(); touch(); render(); toast(`已加入 ${add.length} 项任务`);
};

/* ---------- 学习报告 ---------- */
PAGES.stats = {
  title: () => '学习报告', sub: () => '数据来自你的错题、练习和专注记录',
  view() {
    const ms = DB.mistakes, h = DB.prHist, ok = h.reduce((a, p) => a + p.ok, 0), n = h.reduce((a, p) => a + p.n, 0), fs = DB.focusLog.reduce((a, f) => a + f.sec, 0);
    const kpi = [['book', '错题总数', ms.length, '道'], ['check', '已掌握', cnt('m'), '道'], ['pencil', '练习正确率', n ? Math.round(ok / n * 100) : 0, '%'], ['target', '累计专注', Math.round(fs / 60), '分钟']];
    const wk = DB.time[S.week], tot = wk.map(d => d.r + d.p + d.b), mx = Math.max(60, ...tot), W = 560, H = 190, px = i => 34 + i * (W - 68) / 6, py = v => H - 30 - v / mx * (H - 60);
    const np = S.week ? 7 : TI + 1, pts = tot.slice(0, np).map((v, i) => `${px(i).toFixed(1)},${py(v).toFixed(1)}`).join(' ');
    const cs = {}; ms.forEach(m => m.causes.forEach(c => cs[c] = (cs[c] || 0) + 1));
    const ce = Object.entries(cs).sort((a, b) => b[1] - a[1]), ct = ce.reduce((a, c) => a + c[1], 0), col = ['#2b6ff7', '#4ec9f5', '#ff5a92', '#f5b83d', '#2fd65b'], R = 46, C = 2 * Math.PI * R;
    let off = 0;
    const arcs = ce.map(([c, v], i) => { const len = v / ct * C, a = `<circle cx="64" cy="64" r="${R}" fill="none" stroke="${col[i % 5]}" stroke-width="16" stroke-dasharray="${Math.max(0, len - 2).toFixed(1)} ${C.toFixed(1)}" stroke-dashoffset="${(-off).toFixed(1)}" transform="rotate(-90 64 64)"/>`; off += len; return a; }).join('');
    return `<div class="kpis">${kpi.map(([i, t, v, u]) => `<div class="card kpi"><span class="kpi-i">${ic(i)}</span><span>${t}</span><b>${v}<small>${u}</small></b></div>`).join('')}</div>
    <div class="g2e">
      <div class="card"><div class="row between"><h3 class="h3">每日学习时长</h3><div class="seg sm"><button class="${S.week ? '' : 'on'}" data-a="week:0">本周</button><button class="${S.week ? 'on' : ''}" data-a="week:1">上周</button></div></div>
        <svg viewBox="0 0 ${W} ${H}" class="line" role="img" aria-label="${S.week ? '上周' : '本周'}每日学习时长，单位分钟：${tot.slice(0, np).join('、')}"><polygon points="${px(0)},${H - 30} ${pts} ${px(np - 1)},${H - 30}" fill="#2b6ff7" opacity=".08"/><polyline points="${pts}" fill="none" stroke="#2b6ff7" stroke-width="2.6" stroke-linejoin="round" stroke-linecap="round"/>${tot.map((v, i) => `${i < np ? `<circle cx="${px(i)}" cy="${py(v)}" r="4" fill="#fff" stroke="#2b6ff7" stroke-width="2.2"/><text x="${px(i)}" y="${py(v) - 11}" text-anchor="middle" class="lv">${v}</text>` : `<circle cx="${px(i)}" cy="${H - 30}" r="3" fill="#d5d9e2"/>`}<text x="${px(i)}" y="${H - 8}" text-anchor="middle" class="lx">周${'一二三四五六日'[i]}</text>`).join('')}</svg>
        <p class="mut sm">单位：分钟。${S.week ? '' : '本周还没到的日子用灰点表示。'}</p></div>
      <div class="card"><h3 class="h3">错因分布</h3>${ct ? `<div class="row donut"><svg viewBox="0 0 128 128" width="128" height="128" aria-hidden="true">${arcs}<text x="64" y="60" text-anchor="middle" class="dn">${ct}</text><text x="64" y="78" text-anchor="middle" class="dl">次标记</text></svg>
          <ul class="lg2">${ce.map(([c, v], i) => `<li><i style="background:${col[i % 5]}"></i><span class="grow">${c}</span><b>${v}</b></li>`).join('')}</ul></div>` : '<p class="mut">还没有标记错因。</p>'}</div>
    </div>
    <div class="g2e">
      <div class="card"><div class="row between"><h3 class="h3">知识点掌握度</h3><button class="lnk" data-a="go:graph">打开知识图谱</button></div>
        <ul class="kl">${weak().map(k => `<li><button data-a="kopen:${k.id}"><b>${esc(k.name)}</b><span class="bar"><i class="${ST[kst(k)][1]}" style="width:${k.m}%"></i></span><em>${k.m}%</em></button></li>`).join('')}</ul></div>
      <div class="col"><div class="card"><h3 class="h3">专注记录</h3><ul class="phl">${DB.focusLog.map(f => `<li><span class="grow"><b>专注 ${dur(f.sec)}</b><span>${esc(f.at)}</span></span></li>`).join('') || '<li class="mut">还没有专注记录。</li>'}</ul></div>
        <div class="card col"><h3 class="h3">导出</h3><p class="mut sm">生成可打印的学习报告或错题集。</p><div class="row wrap"><button class="btn pri" data-a="export:report">${ic('print')}学习报告</button><button class="btn" data-a="export">${ic('book')}错题集</button></div></div></div>
    </div>`;
  }
};

/* ---------- 竞赛训练 ---------- */
PAGES.compete = {
  fit: true, title: () => '竞赛训练',
  sub: () => `已解决 ${DB.comp.filter(c => c.done).length} / ${DB.comp.length} 题 · 先独立思考，再逐级看提示`,
  view() {
    const c = DB.comp.find(x => x.id === S.cp) || DB.comp[0], hn = S.ch[c.id] || 0, sh = S.cs[c.id];
    return `<div class="split ms"><div class="card sc list">${DB.comp.map(x => `<button class="mi${x.id === c.id ? ' on' : ''}" data-a="csel:${x.id}"><span class="row"><em>${x.cat}</em><span class="grow"></span><span class="stars" title="难度 ${x.lv}">${'★'.repeat(x.lv)}${'☆'.repeat(3 - x.lv)}</span>${x.done ? `<i class="okm">${ic('check')}</i>` : ''}</span><b>${esc(x.title)}</b><span class="clamp2">${fmt(x.q)}</span></button>`).join('')}</div>
      <div class="card sc"><div class="row wrap"><span class="chip">${c.cat}</span><span class="chip" title="难度">${'★'.repeat(c.lv)}${'☆'.repeat(3 - c.lv)}</span>${c.done ? '<span class="chip st-m">已解决</span>' : '<span class="chip st-r">未解决</span>'}</div>
        <h2 class="rd-t">${esc(c.title)}</h2><p class="stem">${fmt(c.q)}</p>
        ${c.hints.slice(0, hn).map((h, i) => `<div class="hintb"><span>提示 ${i + 1} / ${c.hints.length}</span>${fmt(h)}</div>`).join('')}
        ${sh ? `<div class="ansb"><span>参考解答</span><p>${fmt(c.sol)}</p></div>` : ''}
        <div class="row wrap acts">${hn < c.hints.length ? `<button class="btn" data-a="chint:${c.id}">${ic('bulb')}${hn ? '再看一条提示' : '看一条提示'}</button>` : ''}
          <button class="btn" data-a="csol:${c.id}">${ic('eye')}${sh ? '收起解答' : '查看解答'}</button>
          <button class="btn ${c.done ? '' : 'pri'}" data-a="cdone:${c.id}">${ic('check')}${c.done ? '标为未解决' : '我解出来了'}</button></div>
        <p class="mut sm">演示原型内置 ${DB.comp.length} 道示例题。</p></div></div>`;
  }
};
A.csel = id => { S.cp = id; render(); };
A.chint = id => { S.ch[id] = (S.ch[id] || 0) + 1; render(); };
A.csol = id => { S.cs[id] = !S.cs[id]; render(); };
A.cdone = id => { const c = DB.comp.find(x => x.id === id); c.done = !c.done; touch(); render(); };

/* ---------- 班级与家庭 ---------- */
const PERM = [[2, 0, 3, 1], [1, 3, 0, 2], [3, 1, 2, 0]];
const ASG = { todo: ['待完成', 'st-u'], done: ['已提交', 'st-r'], graded: ['已批改', 'st-m'] };
function asgHTML() {
  const a = DB.asg.find(x => x.id === S.asg);
  if (!a) return `<div class="empty">${ic('file')}<p>选择一项作业查看详情</p></div>`;
  const head = `<div class="row wrap"><h3 class="h2 grow">${esc(a.title)}</h3><span class="chip ${ASG[a.st][1]}">${ASG[a.st][0]}</span></div><p class="mut sm">截止：${esc(a.due)}</p>`;
  if (a.st === 'todo') {
    const all = a.qs.every(q => S.pick[q] != null);
    return head + a.qs.map((qid, n) => { const q = DB.bank.find(x => x.id === qid); return `<div class="aq"><p class="stem s2"><b>${n + 1}.</b> ${fmt(q.s)}</p><div class="opts">${PERM[n % 3].map((oi, j) => `<button class="opt${S.pick[qid] === oi ? ' on' : ''}" data-a="apick:${qid}:${oi}" aria-pressed="${S.pick[qid] === oi}"><i>${'ABCD'[j]}</i><span>${fmt(q.o[oi])}</span></button>`).join('')}</div></div>`; }).join('') +
      `<div class="row end"><span class="mut sm grow">${all ? '已全部作答' : '还有题目没有作答'}</span><button class="btn pri" data-a="asub:${a.id}" ${all ? '' : 'disabled'}>提交作业</button></div>`;
  }
  return head + (a.score ? `<div class="ansb"><span>${a.st === 'graded' ? '老师评分' : '自动判分'}</span><b>${esc(a.score)}</b></div>` : '') + (a.note ? `<div class="hintb"><span>老师评语</span>${esc(a.note)}</div>` : '<p class="mut">已提交，等待老师批改。</p>');
}
PAGES.groups = {
  fit: true, title: () => '班级与家庭',
  sub: () => ({ class: '加入班级、完成老师布置的作业', family: '决定家人可以看到哪些学习数据，以及是否采纳他们的提议', teach: '给自己任课的班级布置作业、查看提交并批改' })[S.grp],
  view() {
    const tabs = `<div class="row tb"><div class="seg">${[['class', '班级作业'], ['family', '家庭'], ['teach', '我教的班级']].map(([k, t]) => `<button class="${S.grp === k ? 'on' : ''}" data-a="gtab:${k}">${t}</button>`).join('')}</div></div>`;
    if (S.grp === 'family') return tabs + familyHTML();
    if (S.grp === 'teach') return tabs + teachHTML();
    return tabs + `<div class="split ms"><div class="card sc col">
          ${DB.classes.map(c => `<div class="cls"><span class="cls-i">${ic('users')}</span><div class="grow"><b>${esc(c.name)}</b><span>${esc(c.teacher)}${c.n ? ` · ${c.n} 人` : ''}</span></div><button class="lnk" data-a="cleave:${c.id}">退出</button></div>`).join('') || '<p class="mut">还没有加入班级。</p>'}
          <div class="row"><input id="ccode" class="inp" placeholder="输入 6 位班级码" maxlength="6" data-enter="cjoin" aria-label="班级码"><button class="btn" data-a="cjoin">加入</button></div><p class="mut sm">演示：任意 6 位字母或数字都可以加入一个示例班级。</p>
          <h4 class="h4">作业</h4>${DB.asg.map(a => `<button class="mi${a.id === S.asg ? ' on' : ''}" data-a="asel:${a.id}"><span class="row"><b class="grow">${esc(a.title)}</b><span class="chip ${ASG[a.st][1]}">${ASG[a.st][0]}</span></span><span>截止 ${esc(a.due)}</span></button>`).join('') || '<p class="mut sm">暂时没有作业。</p>'}</div>
        <div class="card sc" data-keep="ag">${asgHTML()}</div></div>`;
  }
};
A.gtab = k => { S.grp = k; S.codesShown = false; S.tsub = null; render(); };
A.asel = id => { S.asg = id; render(); };
A.apick = (q, o) => { S.pick[q] = +o; render(); };
A.asub = id => {
  const a = DB.asg.find(x => x.id === id), ok = a.qs.filter(q => S.pick[q] === 0).length;
  a.st = 'done'; a.score = `${ok} / ${a.qs.length}`;
  const e = DB.events.find(x => x.type === 'class' && !x.done); if (e) e.done = true;
  touch(); render(); toast('作业已提交');
};
A.cjoin = () => {
  const v = $('#ccode').value.trim();
  if (!/^[a-z0-9]{6}$/i.test(v)) { toast('班级码是 6 位字母或数字'); return; }
  DB.classes.push({ id: 'cl' + (++SEQ), name: `示例班级 ${v.toUpperCase()}`, teacher: '示例老师', n: 0 });
  touch(); render(); toast('已加入班级');
};
A.cleave = id => { S.tmp = { id }; confirmModal('退出班级？', '退出后不再收到这个班级的作业，已提交的作业不受影响。', 'cleave2', '退出班级'); };
A.cleave2 = () => { const id = S.tmp.id; DB.classes = DB.classes.filter(c => c.id !== id); DB.asg = DB.asg.filter(a => a.cls !== id); closeModal(); touch(); render(); };
A.fperm = k => { DB.family.perm[k] = !DB.family.perm[k]; touch(); render(); };
A.fcode = () => { DB.family.code = String(Math.floor(100000 + Math.random() * 900000)); render(); };
A.funbind = id => { S.tmp = { id }; confirmModal('解除绑定？', '对方将立即无法查看你共享的任何学习数据。', 'funbind2', '解除绑定'); };
A.funbind2 = () => { DB.family.members = DB.family.members.filter(m => m.id !== S.tmp.id); closeModal(); touch(); render(); };

/* ---------- 设置 ---------- */
PAGES.settings = {
  title: () => '设置', sub: () => '账号、教材、AI 模型、通知与数据',
  view() {
    const u = DB.user, s = S.set, r = route('tutor'), sw = (on, act, label) => `<button class="sw" role="switch" aria-checked="${on}" aria-label="${label}" data-a="${act}"></button>`;
    const opt = (list, v) => list.map(x => `<option ${x === v ? 'selected' : ''}>${x}</option>`).join('');
    return `<div class="sets">
      <section class="card col"><h3 class="h3">${ic('users')}个人资料</h3>
        <div class="row">${avatar('s')}<div class="col avp"><span class="mut sm">头像</span><div class="row wrap">${AVC.map((c, i) => `<button class="sw2${!u.img && (u.av || 0) === i ? ' on' : ''}" style="background:${c}" data-a="sav:${i}" aria-label="头像颜色 ${i + 1}" aria-pressed="${!u.img && (u.av || 0) === i}"></button>`).join('')}<label class="btn sm">${ic('image')}上传图片<input type="file" hidden accept="image/*" data-c="savup"></label></div></div></div>
        <div class="g2f"><label class="field"><span>昵称</span><input id="s-name" class="inp" value="${esc(u.name)}" maxlength="20"></label><label class="field"><span>年级</span><select id="s-grade" class="inp">${opt(['高一', '高二', '高三'], u.grade)}</select></label></div>
        <label class="field"><span>手机号</span><input class="inp" value="${u.phone.slice(0, 3)}****${u.phone.slice(7)}" readonly></label>
        <div class="row end"><button class="btn pri" data-a="sprof">保存资料</button></div></section>
      <section class="card col"><h3 class="h3">${ic('library')}教材版本</h3>
        <label class="field"><span>当前教材</span><select class="inp" data-c="sbook">${opt(['人教 A 版', '人教 B 版', '北师大版', '苏教版'], u.book)}</select></label>
        <p class="mut sm">知识点目录和教材章节按所选版本排列。演示原型只保存这个选择。</p></section>
      <section class="card col"><h3 class="h3">${ic('cpu')}AI 模型</h3>
        <div class="row setr"><div class="grow"><b>辅导对话</b><span>${esc(r.label)} · ${r.cloud ? '内容会发送到服务商' : '内容不离开这台 Mac'}</span></div></div>
        <div class="row setr"><div class="grow"><b>今日用量</b><span>${usedAI()} / ${S.llm.quota} 次</span></div></div>
        <button class="btn pri" data-a="go:models">${ic('cpu')}打开模型设置</button>
        <p class="mut sm">服务商与密钥、每项任务用哪个模型、知识库索引、用量和隐私，都在模型设置里。</p></section>
      <section class="card col"><h3 class="h3">${ic('bell')}通知与免打扰</h3>
        ${[['review', '复习提醒', '错题到期时提醒'], ['assign', '作业通知', '新作业和截止提醒'], ['sys', '系统消息', '同步结果与版本更新']].map(([k, t, d]) => `<div class="row setr"><div class="grow"><b>${t}</b><span>${d}</span></div>${sw(s.nt[k], 'snt:' + k, t)}</div>`).join('')}
        <div class="row setr"><div class="grow"><b>免打扰</b><span>这段时间内不推送通知</span></div>${sw(s.quiet, 'squiet', '免打扰')}</div>
        ${s.quiet ? `<div class="g2f"><label class="field"><span>开始</span><input type="time" class="inp" value="${s.qs}" data-c="sset:qs"></label><label class="field"><span>结束</span><input type="time" class="inp" value="${s.qe}" data-c="sset:qe"></label></div>` : ''}</section>
      <section class="card col"><h3 class="h3">${ic('sync')}数据与同步</h3>
        <div class="row setr"><div class="grow"><b>${S.sync === 'ok' ? '已同步' : '同步中…'}</b><span>上次同步：${esc(S.syncAt)} · 本机数据库是唯一事实来源，离线也能使用</span></div><button class="btn sm" data-a="ssync" ${S.sync === 'ok' ? '' : 'disabled'}>立即同步</button></div>
        <div class="row setr"><div class="grow"><b>回收站</b><span>${DB.trash.length ? `${DB.trash.length} 项，可以恢复` : '现在是空的'}</span></div><button class="btn sm" data-a="trash">打开</button></div>
        <div class="row setr"><div class="grow"><b>备份</b><span>把错题、笔记、标签、笔记本、整卷和计划存成一个 JSON 文件</span></div></div>
        <div class="row wrap"><button class="btn" data-a="backup">${ic('upload')}导出备份</button><label class="btn">${ic('redo')}从备份恢复<input type="file" hidden accept=".json,application/json" data-c="bkfile"></label></div>
        <div class="row wrap"><button class="btn" data-a="export">${ic('print')}打印错题集</button><button class="btn" data-a="export:report">${ic('chart')}打印学习报告</button></div></section>
      <section class="card col"><h3 class="h3">${ic('lock')}账号</h3>
        <div class="row setr"><div class="grow"><b>退出登录</b><span>本机未同步的修改会保留</span></div><button class="btn sm" data-a="logout">退出</button></div>
        <div class="row setr"><div class="grow"><b>注销账号</b><span>进入 15 天冷静期，期间重新登录可以恢复</span></div><button class="btn sm red" data-a="sdelete">注销</button></div></section>
    </div>`;
  }
};
A.sprof = () => { const n = $('#s-name').value.trim(); if (!n) { toast('昵称不能为空'); return; } DB.user.name = n; DB.user.grade = $('#s-grade').value; touch(); render(); toast('资料已保存'); };
A.sbook = el => { DB.user.book = el.value; touch(); toast('已切换教材版本'); };
A.sset = (k, el) => { S.set[k] = el.value; };
A.snt = k => { S.set.nt[k] = !S.set.nt[k]; render(); };
A.squiet = () => { S.set.quiet = !S.set.quiet; render(); };
A.ssync = () => { touch(); render(); };
A.sdelete = () => confirmModal('注销账号？', '账号将进入 15 天冷静期。期间用同一手机号登录并确认，可以恢复全部数据；到期后数据永久删除。', 'sdelete2', '确认注销');
A.sdelete2 = () => { closeModal(); S.logged = false; history.replaceState(null, '', '#login'); render(); toast('已申请注销，15 天内登录可以恢复'); };

/* ---------- 登录 ---------- */
let lgT;
const HSC = [['report', '学习报告'], ['mistakes', '错题本'], ['focus', '专注记录'], ['plan', '学习计划']];
function loginView() {
  const g = S.lg, pw = t => `<label class="field"><span>${t}</span><input id="lg-w" class="inp" type="password" placeholder="至少 12 位" data-enter="lgin" autocomplete="${g.mode === 'in' ? 'current-password' : 'new-password'}"></label>`;
  const acct = `<div class="seg sm">${[['in', '登录'], ['handoff', '接收档案'], ['recover', '用恢复码重置']].map(([k, t]) => `<button class="${g.mode === k ? 'on' : ''}" data-a="lgmode:${k}">${t}</button>`).join('')}</div>
      <label class="field"><span>用户名</span><input id="lg-u" class="inp" placeholder="6–40 位字母、数字或 _ . -" value="${esc(g.user || '')}" data-enter="lgin" autocomplete="username"></label>
      ${g.mode === 'in' ? pw('密码') + '<p class="mut sm">学习账号由学生本人保管密码，家长不能重置。演示原型接受任意符合格式的输入。</p>'
        : g.mode === 'handoff' ? `<label class="field"><span>一次性交接码</span><div class="row"><input id="lg-h" class="inp" maxlength="8" placeholder="家长给你的 8 位交接码" value="${esc(g.hcode || '')}"><button class="btn" data-a="lgprev">预览</button></div></label>
          ${g.hprev ? `<div class="hintb"><span>交接对象</span>档案「${esc(DB.user.name)}」· 来自 妈妈 · 10 分钟内有效<div class="col hsc"><span class="mut sm">家长希望继续看到下面这些内容，勾选你同意共享的：</span>${HSC.map(([k, t]) => `<label class="row"><input type="checkbox" data-c="lghs:${k}" ${g.hs[k] ? 'checked' : ''}>${t}</label>`).join('')}</div></div>` : ''}
          ${pw('为自己设置密码')}<p class="mut sm">接收后，这份档案归你自己管理，只共享你勾选的内容。演示原型接受任意 8 位字母或数字。</p>`
        : `<label class="field"><span>恢复码</span><input id="lg-r" class="inp" maxlength="9" placeholder="形如 ABCD-2345" data-enter="lgin"></label>${pw('新密码')}<p class="mut sm">重置后旧的会话和恢复码全部失效，也不会恢复家庭共享。演示原型接受任意符合格式的恢复码。</p>`}`;
  return `<div class="lgw"><div class="lgl">
      <svg class="lgbg" viewBox="0 0 520 620" preserveAspectRatio="xMidYMid slice" aria-hidden="true"><g fill="none" stroke="#fff" stroke-width="1.3" opacity=".42">${[0, 1, 2, 3, 4, 5, 6, 7].map(i => `<path d="M${-40 + i * 30} 0Q260 ${560 - i * 62} ${560 - i * 30} 0"/>`).join('')}</g><circle cx="260" cy="280" r="12" fill="#fde28a"/></svg>
      <div class="logo"><svg viewBox="0 0 40 40" aria-hidden="true"><rect width="40" height="40" rx="12" fill="#fff"/><path d="M9 11Q20 41 31 11" fill="none" stroke="#2b6ff7" stroke-width="3" stroke-linecap="round"/><circle cx="20" cy="26" r="3.2" fill="#f5b83d"/></svg><b>Exercitare</b></div>
      <h2>把每一道错题，<br>变成真正的理解。</h2><p>错题本 · AI 导师 · 个人知识库</p></div>
    <div class="lgr"><div class="lgf col">
      <h1>登录</h1>
      <div class="seg"><button class="${g.tab === 'phone' ? 'on' : ''}" data-a="lgtab:phone">手机号</button><button class="${g.tab === 'acct' ? 'on' : ''}" data-a="lgtab:acct">学习账号</button></div>
      ${g.tab === 'phone' ? `<label class="field"><span>手机号</span><input id="lg-p" class="inp" inputmode="numeric" maxlength="11" placeholder="11 位手机号" value="${esc(g.phone || '')}" data-enter="lgin" autocomplete="tel"></label>
        <label class="field"><span>验证码</span><div class="row"><input id="lg-c" class="inp" inputmode="numeric" maxlength="6" placeholder="4–6 位数字" data-enter="lgin" autocomplete="one-time-code"><button class="btn" id="lg-cb" data-a="lgcode" ${g.cd ? 'disabled' : ''}>${g.cd ? `${g.cd} 秒后重发` : '获取验证码'}</button></div></label>
        <p class="mut sm">未注册的手机号会自动注册。演示原型不发送短信，任意 4–6 位数字都可以登录。</p>` : acct}
      <p class="err" id="lg-e" role="alert"></p>
      <button class="btn pri wide" data-a="lgin">${g.tab === 'phone' ? '登录 / 注册' : { in: '登录', handoff: '接收档案并登录', recover: '重置密码并登录' }[g.mode]}</button>
    </div></div></div>`;
}
const lgErr = m => { $('#lg-e').textContent = m; };
A.lgtab = t => { lgKeep(); S.lg.tab = t; render(); };
A.lgcode = () => {
  const p = $('#lg-p').value.trim(), g = S.lg;
  if (!/^1\d{10}$/.test(p)) { lgErr('请输入以 1 开头的 11 位手机号。'); return; }
  if (g.cd) return;
  g.phone = p; g.cd = 60; lgErr('');
  const paint = () => { const b = $('#lg-cb'); if (b) { b.disabled = g.cd > 0; b.textContent = g.cd ? `${g.cd} 秒后重发` : '获取验证码'; } };
  paint(); clearInterval(lgT);
  lgT = setInterval(() => { g.cd--; if (g.cd <= 0) { g.cd = 0; clearInterval(lgT); } paint(); }, 1000);
  toast('演示：未发送短信，输入任意 4–6 位数字即可');
  $('#lg-c').focus();
};
const lgKeep = () => { const p = $('#lg-p'), u = $('#lg-u'), h = $('#lg-h'); if (p) S.lg.phone = p.value; if (u) S.lg.user = u.value; if (h) S.lg.hcode = h.value; };
A.lgmode = m => { lgKeep(); S.lg.mode = m; S.lg.hprev = false; render(); };
A.lgprev = () => {
  lgKeep();
  if (!/^[a-z0-9]{8}$/i.test((S.lg.hcode || '').trim())) { lgErr('交接码是 8 位字母或数字。'); return; }
  S.lg.hprev = true; render();
};
A.lghs = (k, el) => { S.lg.hs[k] = el.checked; };
A.lgin = () => {
  const g = S.lg; let msg = `欢迎回来，${DB.user.name}`;
  if (g.tab === 'phone') {
    if (!/^1\d{10}$/.test($('#lg-p').value.trim())) { lgErr('请输入以 1 开头的 11 位手机号。'); return; }
    if (!/^\d{4,6}$/.test($('#lg-c').value.trim())) { lgErr('请输入 4–6 位数字验证码。'); return; }
  } else {
    if (!/^[a-z0-9][a-z0-9_.-]{5,39}$/i.test($('#lg-u').value.trim())) { lgErr('用户名为 6–40 位字母、数字或 _ . -，以字母或数字开头。'); return; }
    if (g.mode === 'handoff') {
      if (!/^[a-z0-9]{8}$/i.test($('#lg-h').value.trim())) { lgErr('交接码是 8 位字母或数字。'); return; }
      if (!g.hprev) { lgErr('请先点「预览」，确认交接对象和共享内容。'); return; }
    }
    if (g.mode === 'recover' && !/^[a-z0-9]{4}-[a-z0-9]{4}$/i.test($('#lg-r').value.trim())) { lgErr('恢复码形如 ABCD-2345。'); return; }
    if ($('#lg-w').value.length < 12) { lgErr('密码至少 12 位。'); return; }
    if (g.mode === 'handoff') { Object.assign(DB.family.perm, g.hs); DB.family.acct.user = $('#lg-u').value.trim().toLowerCase(); msg = '已接收档案，只共享你勾选的内容'; }
    if (g.mode === 'recover') { DB.family.acct.codes = []; msg = '密码已重置。旧的恢复码已失效，请到「家庭」里重新生成'; }
  }
  clearInterval(lgT); g.cd = 0; g.hprev = false; g.mode = 'in'; S.logged = true; go('home'); toast(msg);
};

/* ---------- 启动 ---------- */
(() => {
  const h = location.hash.slice(1);
  if (h === 'login') S.logged = false; else if (PAGES[h]) S.page = h;
  const mq = matchMedia('(max-width:1080px)');
  S.mini = mq.matches; if (mq.matches) S.mai = S.rai = false;
  mq.addEventListener('change', e => { S.mini = e.matches; render(); });
  render();
})();
