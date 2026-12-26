'use strict';
/* 整卷 · 笔记本 · 回收站与备份 · 教师端 · 家庭补充 · 朗读与头像 */

/* ---------- 整卷与作业 ---------- */
const PST = { ok: ['做对', 'st-m'], no: ['做错', 'st-u'], skip: ['漏答', 'st-r'] };
function papersHTML() {
  const p = DB.papers.find(x => x.id === S.pp) || DB.papers[0], n = (x, s) => x.qs.filter(q => q.st === s).length;
  if (p) S.pp = p.id;
  return `<div class="split ms"><div class="card sc list">${DB.papers.map(x => `<button class="mi${p && x.id === p.id ? ' on' : ''}" data-a="ppsel:${x.id}"><span class="row"><em>${esc(x.kind)}</em><span class="grow"></span><em>${esc(x.at)}</em></span><b>${esc(x.name)}</b><span>${x.qs.length} 题 · 做错 ${n(x, 'no')} · 漏答 ${n(x, 'skip')}</span></button>`).join('') || '<p class="mut pad">还没有整卷。</p>'}</div>
    <div class="card sc" data-keep="ppd">${p ? `<div class="row wrap"><h3 class="h2 grow">${esc(p.name)}</h3>${Object.entries(PST).map(([k, [t, c]]) => `<span class="chip ${c}">${t} ${n(p, k)}</span>`).join('')}</div>
      <p class="mut sm">整卷里的题不会自动变成错题。做对和漏答的题都保留在这里，由你决定哪些收进错题本。</p>
      ${p.qs.map((it, i) => {
        const q = BANK(it.q), inm = it.mid && M(it.mid);
        return `<div class="aq"><p class="stem s2"><b>${i + 1}.</b> ${fmt(q.s)}</p><div class="row wrap"><div class="seg sm">${Object.entries(PST).map(([k, [t]]) => `<button class="${it.st === k ? 'on' : ''}" data-a="ppst:${i}:${k}" aria-pressed="${it.st === k}">${t}</button>`).join('')}</div><span class="grow"></span>${it.st === 'no' || it.st === 'skip' ? (inm ? `<button class="lnk" data-a="mopen:${it.mid}">已在错题本，查看</button>` : `<button class="btn sm" data-a="ppadd:${i}">${ic('book')}收进错题本</button>`) : it.st ? '' : '<span class="mut sm">还没有标记</span>'}</div></div>`;
      }).join('')}` : `<div class="empty">${ic('file')}<p>新建一份整卷，逐题记录对错</p></div>`}</div></div>`;
}
A.mtab = k => { S.mtab = k; render(); };
A.ppsel = id => { S.pp = id; render(); };
A.ppst = (i, k) => { DB.papers.find(x => x.id === S.pp).qs[i].st = k; touch(); render(); };
A.ppadd = i => {
  const p = DB.papers.find(x => x.id === S.pp), it = p.qs[i], q = BANK(it.q);
  it.mid = addMistake({ kp: q.kp, stem: q.s, my: '', ans: q.o[0], sol: q.e, src: p.name });
  touch(); render(); toast('已收进错题本，并排入今日复习');
};
A.ppnew = () => {
  modal(`${mh('新建整卷')}<div class="col form"><label class="field"><span>名称</span><input id="pp-n" class="inp" placeholder="例如：第四章单元测验" data-enter="ppsave"></label>
    <label class="field"><span>类型</span><select id="pp-k" class="inp"><option>作业</option><option>测验</option><option>考试</option></select></label>
    <p class="mut sm">演示原型会从题库里随机放入 5 道题，由你逐题标记做对、做错或漏答。正式版本通过拍照导入整卷。</p>
    <p class="err" id="pp-e" role="alert"></p><div class="row end"><button class="btn" data-a="close">取消</button><button class="btn pri" data-a="ppsave">创建</button></div></div>`);
  $('#pp-n').focus();
};
A.ppsave = () => {
  const name = $('#pp-n').value.trim(); if (!name) { $('#pp-e').textContent = '请填写名称。'; return; }
  const p = { id: 'pp' + (++SEQ), name, kind: $('#pp-k').value, at: md(NOW), qs: shuffle(DB.bank).slice(0, 5).map(q => ({ q: q.id, st: '' })) };
  DB.papers.unshift(p); S.pp = p.id; closeModal(); touch(); render();
};

/* ---------- 笔记本（手动 / 智能） ---------- */
function booksModal() {
  const t = S.tmp;
  modal(`${mh('笔记本')}<ul class="tgl">${DB.books.map(b => `<li class="cls"><div class="grow"><b>${esc(b.name)}</b><span>${b.type === 'manual' ? '手动' : `智能 · ${[b.rule.st && ST[b.rule.st][0], b.rule.kp && KP(b.rule.kp).name].filter(Boolean).join(' + ') || '全部错题'}`} · ${DB.mistakes.filter(m => inBook(m, b)).length} 题</span></div><button class="rb sm" data-a="bkdel:${b.id}" aria-label="删除笔记本「${esc(b.name)}」">${ic('trash')}</button></li>`).join('') || '<li class="mut">还没有笔记本。</li>'}</ul>
    <h4 class="h4">新建</h4><div class="seg"><button class="${t.type === 'manual' ? 'on' : ''}" data-a="bktype:manual">手动挑选</button><button class="${t.type === 'smart' ? 'on' : ''}" data-a="bktype:smart">按规则自动收录</button></div>
    <input id="bk-n" class="inp" placeholder="笔记本名称" value="${esc(t.name || '')}" data-enter="bkadd" aria-label="笔记本名称">
    ${t.type === 'smart' ? `<div class="g2f"><label class="field"><span>掌握状态</span><select id="bk-s" class="inp"><option value="">不限</option>${Object.entries(ST).map(([k, [n]]) => `<option value="${k}">${n}</option>`).join('')}</select></label><label class="field"><span>知识点</span><select id="bk-k" class="inp"><option value="">不限</option>${kpOpts('')}</select></label></div>` : '<p class="mut sm">创建后，在错题详情里把题目加进这个笔记本。同一道题可以放进多个笔记本。</p>'}
    <div class="row end"><button class="btn pri" data-a="bkadd">创建笔记本</button></div>`);
}
A.books = () => { S.tmp = { type: 'manual', name: '' }; booksModal(); };
A.bktype = k => { S.tmp.name = $('#bk-n').value; S.tmp.type = k; booksModal(); };
A.bkadd = () => {
  const name = $('#bk-n').value.trim(); if (!name) { toast('请填写笔记本名称'); return; }
  DB.books.push(S.tmp.type === 'manual' ? { id: 'b' + (++SEQ), name, type: 'manual', ids: [] } : { id: 'b' + (++SEQ), name, type: 'smart', rule: { st: $('#bk-s').value, kp: $('#bk-k').value } });
  S.tmp = { type: S.tmp.type, name: '' }; touch(); render(); booksModal();
};
A.bkdel = id => { DB.books = DB.books.filter(b => b.id !== id); if (S.mbook === id) S.mbook = ''; touch(); render(); booksModal(); };

/* ---------- 回收站（只恢复，不永久删除） ---------- */
function trashPut(kind, item) { DB.trash.unshift({ kind, item, at: `今天 ${hm(new Date())}` }); }
function trashModal() {
  modal(`${mh('回收站')}<p class="mut sm">删除的错题和笔记都在这里，可以随时恢复。</p><ul class="tgl">${DB.trash.map((t, i) => `<li class="cls"><span class="cls-i">${ic(t.kind === 'mistake' ? 'book' : 'note')}</span><div class="grow"><b class="clamp1">${t.kind === 'mistake' ? esc(plain(t.item.stem)) : esc(t.item.title || '未命名笔记')}</b><span>${t.kind === 'mistake' ? '错题' : '笔记'} · 删除于 ${esc(t.at)}</span></div><button class="btn sm" data-a="trestore:${i}">${ic('redo')}恢复</button></li>`).join('') || '<li class="mut">回收站是空的。</li>'}</ul>`);
}
A.trash = () => trashModal();
A.trestore = i => {
  const t = DB.trash.splice(+i, 1)[0];
  if (t.kind === 'mistake') { DB.mistakes.unshift(t.item); if (t.item.due) S.rv.q.push(t.item.id); } else DB.notes.unshift(t.item);
  touch(); render(); trashModal(); toast('已恢复');
};

/* ---------- 备份与恢复（JSON） ---------- */
const backupData = () => ({ app: 'exercitare-prototype', version: 1, exported_at: new Date().toISOString(), mistakes: DB.mistakes, notes: DB.notes, tags: DB.tags, books: DB.books, papers: DB.papers, events: DB.events });
function backupCheck(d) {
  const arr = k => Array.isArray(d[k]);
  if (!d || d.app !== 'exercitare-prototype' || d.version !== 1 || !arr('mistakes') || !arr('notes') || !arr('tags')) return '这不是 Exercitare 的备份文件，或者版本不对。';
  if (d.mistakes.some(m => !m || !m.id || !KP(m.kp) || typeof m.stem !== 'string' || typeof m.ans !== 'string' || !Array.isArray(m.hist))) return '备份里有错题记录不完整，没有恢复。';
  if (d.notes.some(n => !n || !n.id || typeof n.body !== 'string')) return '备份里有笔记记录不完整，没有恢复。';
  return '';
}
function applyBackup(d) {
  DB.mistakes = d.mistakes; DB.notes = d.notes; DB.tags = d.tags; DB.books = d.books || []; DB.papers = d.papers || []; DB.events = d.events || []; DB.trash = [];
  S.rv = { q: DB.mistakes.filter(m => m.due).map(m => m.id), i: 0, shown: false, log: [] };
  S.mf = { st: 'all', q: '', tag: '' }; S.mbook = ''; S.msel = DB.mistakes[0] ? DB.mistakes[0].id : null; S.shown = {}; S.hint = {}; S.diag = {};
  S.lib.note = DB.notes[0] ? DB.notes[0].id : null;
}
A.backup = () => {
  const a = document.createElement('a'), d = new Date();
  a.href = URL.createObjectURL(new Blob([JSON.stringify(backupData(), null, 1)], { type: 'application/json' }));
  a.download = `exercitare-backup-${d.getFullYear()}${pad(d.getMonth() + 1)}${pad(d.getDate())}.json`; a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 2000); toast('备份文件已生成');
};
A.bkfile = el => {
  const f = el.files[0]; if (!f) return;
  const r = new FileReader();
  r.onload = () => {
    let d; try { d = JSON.parse(r.result); } catch (e) { toast('读不出这个文件，请选择 Exercitare 导出的 JSON 备份'); return; }
    const err = backupCheck(d); if (err) { toast(err); return; }
    S.tmp = { bk: d };
    confirmModal('从备份恢复？', `备份时间：${esc(String(d.exported_at).slice(0, 16).replace('T', ' '))}。其中有 ${d.mistakes.length} 道错题、${d.notes.length} 条笔记。恢复会替换当前的错题、笔记、标签、笔记本、整卷和计划。`, 'restore2', '恢复');
  };
  r.readAsText(f); el.value = '';
};
A.restore2 = () => { applyBackup(S.tmp.bk); closeModal(); touch(); render(); toast('已从备份恢复'); };

/* ---------- 教师端：布置与批改 ---------- */
const TST = { todo: ['未提交', 'st-u'], done: ['待批改', 'st-r'], graded: ['已批改', 'st-m'] };
function teachHTML() {
  const t = DB.teach, a = t.asg.find(x => x.id === S.tview) || t.asg[0];
  if (a) S.tview = a.id;
  const sub = a && a.subs[S.tsub], todo = a ? a.subs.filter(s => s.st === 'todo').length : 0;
  const okn = s => a.qs.filter((q, j) => s.picks[j] === 0).length;
  return `<div class="split ms"><div class="card sc col"><div class="cls"><span class="cls-i">${ic('users')}</span><div class="grow"><b>${esc(t.cls.name)}</b><span>我是任课老师 · ${t.cls.n} 名学生</span></div></div>
      <div class="row between"><h4 class="h4">我布置的作业</h4><button class="btn pri sm" data-a="tanew">${ic('plus')}布置作业</button></div>
      ${t.asg.map(x => `<button class="mi${a && x.id === a.id ? ' on' : ''}" data-a="tasel:${x.id}"><b>${esc(x.title)}</b><span>截止 ${esc(x.due)} · 已交 ${x.subs.filter(s => s.st !== 'todo').length} / ${x.subs.length}</span></button>`).join('')}
      <p class="mut sm">演示教师视角，学生和作答都是示例数据。</p></div>
    <div class="card sc" data-keep="tch">${a ? `<div class="row wrap"><h3 class="h2 grow">${esc(a.title)}</h3><button class="btn sm" data-a="tremind:${a.id}" ${todo && !a.reminded ? '' : 'disabled'}>${a.reminded ? '已催交' : `催交 ${todo} 人`}</button></div>
      <p class="mut sm">截止 ${esc(a.due)} · ${a.qs.length} 题</p>
      <div class="col">${a.subs.map((s, i) => `<button class="pk${i === S.tsub ? ' on' : ''}" data-a="tstu:${i}" ${s.st === 'todo' ? 'disabled' : ''}><span class="cls-i av2">${esc(s.name[0])}</span><span class="grow"><b>${esc(s.name)}</b><span>${s.st === 'todo' ? '还没有提交' : `自动判分 ${okn(s)} / ${a.qs.length}${s.score ? ` · 评分 ${esc(s.score)}` : ''}`}</span></span><span class="chip ${TST[s.st][1]}">${TST[s.st][0]}</span></button>`).join('')}</div>
      ${sub && sub.st !== 'todo' ? `<h4 class="h4">${esc(sub.name)} 的作答</h4>${a.qs.map((qid, j) => { const q = BANK(qid), good = sub.picks[j] === 0; return `<div class="aq"><p class="stem s2"><b>${j + 1}.</b> ${fmt(q.s)}</p><div class="row wrap"><span class="chip ${good ? 'st-m' : 'st-u'}">${good ? '答对' : '答错'}</span><span>学生的答案：${fmt(q.o[sub.picks[j]])}</span>${good ? '' : `<span class="mut">正确答案：${fmt(q.o[0])}</span>`}</div></div>`; }).join('')}
        <div class="g2f gr2"><label class="field"><span>评分</span><input id="tg-s" class="inp" value="${esc(sub.score || `${okn(sub)} / ${a.qs.length}`)}"></label><label class="field"><span>评语</span><input id="tg-n" class="inp" value="${esc(sub.note || '')}" placeholder="写给学生的话" data-enter="tgrade"></label></div>
        <div class="row end"><button class="btn pri" data-a="tgrade">${sub.st === 'graded' ? '更新批改' : '完成批改'}</button></div>` : '<p class="mut sm pad">选择一位已提交的学生，查看作答并批改。</p>'}` : `<div class="empty">${ic('file')}<p>还没有布置作业</p></div>`}</div></div>`;
}
A.tasel = id => { S.tview = id; S.tsub = null; render(); };
A.tstu = i => { S.tsub = +i; render(); };
A.tgrade = () => {
  const a = DB.teach.asg.find(x => x.id === S.tview), s = a.subs[S.tsub], sc = $('#tg-s').value.trim();
  if (!sc) { toast('请填写评分'); return; }
  s.st = 'graded'; s.score = sc; s.note = $('#tg-n').value.trim(); touch(); render(); toast(`已批改 ${s.name} 的作业`);
};
A.tremind = id => { const a = DB.teach.asg.find(x => x.id === id), n = a.subs.filter(s => s.st === 'todo').length; a.reminded = true; render(); toast(`已提醒 ${n} 位同学`); };
A.tanew = () => {
  const d = dOff(3), v = `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
  modal(`${mh('布置作业')}<div class="col form"><label class="field"><span>作业名称</span><input id="ta-t" class="inp" placeholder="例如：二次函数专项" data-enter="tasave"></label>
    <div class="g2f"><label class="field"><span>知识点</span><select id="ta-k" class="inp">${DB.kps.filter(k => DB.bank.some(q => q.kp === k.id)).map(k => `<option value="${k.id}">${esc(k.name)}（${DB.bank.filter(q => q.kp === k.id).length} 题）</option>`).join('')}</select></label>
      <label class="field"><span>截止日期</span><input id="ta-d" type="date" class="inp" value="${v}"></label></div>
    <p class="mut sm">会把题库里这个知识点的题目布置给全班 ${DB.teach.cls.n} 名学生。</p>
    <p class="err" id="ta-e" role="alert"></p><div class="row end"><button class="btn" data-a="close">取消</button><button class="btn pri" data-a="tasave">布置</button></div></div>`);
  $('#ta-t').focus();
};
A.tasave = () => {
  const title = $('#ta-t').value.trim(), dv = $('#ta-d').value, kp = $('#ta-k').value;
  if (!title) { $('#ta-e').textContent = '请填写作业名称。'; return; }
  if (!dv) { $('#ta-e').textContent = '请选择截止日期。'; return; }
  const [, mo, da] = dv.split('-').map(Number), names = DB.teach.asg[0] ? DB.teach.asg[0].subs.map(s => s.name) : [];
  const a = { id: 'ta' + (++SEQ), title, due: `${mo}月${da}日`, qs: DB.bank.filter(q => q.kp === kp).map(q => q.id), subs: names.map(name => ({ name, st: 'todo' })) };
  DB.teach.asg.unshift(a); S.tview = a.id; S.tsub = null; closeModal(); touch(); render(); toast('作业已布置');
};

/* ---------- 家庭：成员、共享、计划提议、学习账号 ---------- */
function familyHTML() {
  const f = DB.family, pm = [['report', '学习报告', '每周的学习时长与掌握度'], ['mistakes', '错题本', '错题内容与复习进度'], ['focus', '专注记录', '每次专注的时长'], ['plan', '学习计划', '每天的任务和完成情况']];
  const pst = { new: '等待你的决定', ok: '已采纳，已加入明天的计划', no: '已婉拒' };
  return `<div class="g2e fit2"><div class="col">
      <div class="card col"><h3 class="h3">家庭成员</h3>
        ${f.members.map(m => `<div class="cls"><span class="cls-i av2">${esc(m.name[0])}</span><div class="grow"><b>${esc(m.name)}</b><span>${esc(m.role)} · ${esc(m.since)}</span></div><button class="lnk" data-a="funbind:${m.id}">解除绑定</button></div>`).join('') || '<p class="mut">还没有绑定家庭成员。</p>'}
        <h4 class="h4">邀请家人</h4>${f.code ? `<div class="code"><b>${f.code}</b><span class="mut sm">10 分钟内有效。请家人在「家庭」里输入这组数字。（演示码，未真正生效）</span></div>` : '<p class="mut sm">生成一次性邀请码，家人输入后需要你再确认一次。</p>'}
        <button class="btn" data-a="fcode">${ic('plus')}${f.code ? '重新生成邀请码' : '生成邀请码'}</button></div>
      <div class="card col"><h3 class="h3">家长的计划提议</h3><p class="mut sm">提议只是建议，采纳、调整还是婉拒，都由你决定。</p>
        ${f.proposals.map(p => `<div class="cls wrap"><div class="grow"><b>${esc(p.text)}</b><span>${esc(p.from)} · 每天 ${p.mins} 分钟 · ${pst[p.st]}</span></div>${p.st === 'new' ? `<button class="btn sm pri" data-a="fpacc:${p.id}">采纳</button><button class="btn sm" data-a="fpadj:${p.id}">调整</button><button class="btn sm" data-a="fprej:${p.id}">婉拒</button>` : ''}</div>`).join('') || '<p class="mut">暂时没有提议。</p>'}</div></div>
    <div class="col">
      <div class="card col"><h3 class="h3">共享给家人的内容</h3><p class="mut sm">由你本人决定。关闭后，家人立即看不到对应的数据。</p>
        ${pm.map(([k, t, d]) => `<div class="row setr"><div class="grow"><b>${t}</b><span>${d}</span></div><button class="sw" role="switch" aria-checked="${f.perm[k]}" aria-label="共享${t}" data-a="fperm:${k}"></button></div>`).join('')}</div>
      <div class="card col"><h3 class="h3">独立学习账号</h3>
        <div class="row setr"><div class="grow"><b>${esc(f.acct.user)}</b><span>密码由你本人保管，家长不能查看或重置</span></div></div>
        <div class="row setr"><div class="grow"><b>恢复码</b><span>${f.acct.codes.length ? `共 ${f.acct.codes.length} 个，忘记密码时用任意一个重置` : '还没有恢复码。忘记密码后只能靠它找回账号'}</span></div><button class="btn sm" data-a="fcodes">${f.acct.codes.length ? '重新生成' : '生成恢复码'}</button></div>
        ${S.codesShown && f.acct.codes.length ? `<div class="codes">${f.acct.codes.map(c => `<span>${c}</span>`).join('')}</div><p class="mut sm">请现在抄写或截图保存，离开这一页后不再显示。重新生成会让旧的恢复码全部失效。（演示码）</p>` : ''}</div></div></div>`;
}
function acceptProposal(p) {
  const end = 20 * 60 + 30 + p.mins;
  p.st = 'ok'; DB.events.push({ id: 'e' + (++SEQ), d: 1, s: '20:30', e: `${pad(Math.floor(end / 60))}:${pad(end % 60)}`, title: `${p.title}（家长提议）`, type: 'practice', done: false });
  touch(); render(); toast('已采纳，并加入明天的计划');
}
A.fpacc = id => acceptProposal(DB.family.proposals.find(p => p.id === id));
A.fprej = id => { DB.family.proposals.find(p => p.id === id).st = 'no'; touch(); render(); };
A.fpadj = id => {
  const p = DB.family.proposals.find(x => x.id === id); S.tmp = { id };
  modal(`${mh('调整提议')}<p>${esc(p.text)}</p><label class="field"><span>每天的时长</span><select id="fp-m" class="inp">${[15, 20, 30, 45].map(n => `<option value="${n}" ${n === p.mins ? 'selected' : ''}>${n} 分钟</option>`).join('')}</select></label>
    <div class="row end"><button class="btn" data-a="close">取消</button><button class="btn pri" data-a="fpadj2">按调整后的时长采纳</button></div>`);
};
A.fpadj2 = () => { const p = DB.family.proposals.find(x => x.id === S.tmp.id); p.mins = +$('#fp-m').value; closeModal(); acceptProposal(p); };
A.fcodes = () => {
  const ch = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789', one = () => Array.from({ length: 8 }, (_, i) => (i === 4 ? '-' : '') + ch[Math.floor(Math.random() * ch.length)]).join('');
  DB.family.acct.codes = Array.from({ length: 6 }, one); S.codesShown = true; touch(); render();
};

/* ---------- 朗读与头像 ---------- */
const AVC = ['linear-gradient(140deg,#4ec9f5,#2b6ff7)', 'linear-gradient(140deg,#ffb3cc,#ff5a92)', 'linear-gradient(140deg,#fde28a,#f0a81c)', 'linear-gradient(140deg,#9be8b8,#1faa5c)', 'linear-gradient(140deg,#b9bcf5,#5a5fd6)'];
const avatar = (cls = '') => { const u = DB.user; return `<span class="av ${cls}" style="background:${u.img ? `url('${u.img}') center/cover` : AVC[u.av || 0]}">${u.img ? '' : esc(u.name[0])}</span>`; };
A.sav = i => { DB.user.av = +i; DB.user.img = ''; touch(); render(); };
A.savup = el => { const f = el.files[0]; if (!f || !/^image\//.test(f.type)) return; DB.user.img = URL.createObjectURL(f); touch(); render(); toast('头像已更新'); };
function stopSpeak() { if (window.speechSynthesis) speechSynthesis.cancel(); S.speaking = null; }
A.speak = id => {
  if (!window.speechSynthesis) { toast('这个浏览器不支持朗读'); return; }
  if (S.speaking === id) { stopSpeak(); render(); return; }
  stopSpeak();
  const s = SEC(id), u = new SpeechSynthesisUtterance(plain([s.title, s.lead, ...s.paras].join('。')));
  u.lang = 'zh-CN'; u.rate = 0.95;
  const done = () => { if (S.speaking === id) { S.speaking = null; if (S.page === 'library' && S.logged) render(); } };
  u.onend = done;
  u.onerror = e => { if (S.speaking === id && e.error !== 'canceled' && e.error !== 'interrupted') toast('朗读没有成功，请检查系统的语音设置'); done(); };
  S.speaking = id; speechSynthesis.speak(u); render();
};
