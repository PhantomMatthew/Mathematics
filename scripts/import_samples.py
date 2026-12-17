#!/usr/bin/env python3
"""把 samples/ 里的数学错题（照片 + 整理/答案文本）导入本地 devstack 后端。

数据来源（samples/）：
  20261212数学错题整理.md   75 道题的题干与对应照片编号
  20261212数学错题答案.md   每题的答案与解析
  20261212-math/*.jpg       原始照片（文件名里的 _NN_393 即「照片 NN」）

做的事：
  1. 登录（开发验证码从本地开发库读取，见 devapi.py），不存在的手机号会自动注册
  2. 创建 6 个模块标签（行程与时钟、循环小数与数论……）
  3. 压缩并上传照片（同一张照片上的多道题共用一次上传）
  4. 经 /sync/push 创建错题（与客户端录入走同一条协议），再用 confirm-ocr 写入题干/答案/解析并建立复习计划
所有 ID 由题号确定性生成，重复运行是幂等的。

用法：
  python3 scripts/import_samples.py                 # 导入全部 75 题（手机号默认 13800001212）
  python3 scripts/import_samples.py --limit 3       # 先试 3 题
  python3 scripts/import_samples.py --phone 138xxxxxxxx
  python3 scripts/import_samples.py --dry-run       # 只解析并打印，不访问后端
"""
import argparse
import datetime as dt
import io
import os
import re
import subprocess
import sys
import time
import urllib.request
import uuid

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import devapi  # noqa: E402

SAMPLES = os.path.join(devapi.ROOT, "samples")
PHOTOS = os.path.join(SAMPLES, "20261212-math")
QUESTIONS = os.path.join(SAMPLES, "20261212数学错题整理.md")
ANSWERS = os.path.join(SAMPLES, "20261212数学错题答案.md")
NS = uuid.UUID("c0a1f6a2-2026-4212-8d3a-0000000000aa")
SOURCE = "20261212 数学错题"
SUBJECT_MATH = 1

# 薄弱点分析文档里的 6 个模块：题号 → 模块，以及模块对应的小学课程框架知识点（最接近的一项）
MODULES = [
    ("行程与时钟", [2, 3, 4, 5, 6, 7, 34, 35, 36, 37, 38, 39, 63, 64, 67, 68], 4060),      # 速度时间与路程
    ("循环小数与数论", [8, 9, 10, 11, 40, 41, 42, 43], 4069),                               # 小数除法与近似商
    ("大数与数位规律", [1, 30, 31, 32, 33, 65, 66, 75], 2261),                              # 大数与近似数
    ("取整、估算与边界", list(range(17, 27)) + list(range(47, 58)) + [69, 70, 71], 4042),   # 估算与结果范围
    ("分数比较、裂项与求和", [12, 13, 14, 15, 16, 44, 45, 46], 2272),                       # 异分母分数加减
    ("工程与水池", [27, 28, 29, 58, 59, 60, 61, 62, 72, 73, 74], 2279),                     # 分数乘除与单位量
]


def det_id(*parts):
    return str(uuid.uuid5(NS, "/".join(str(p) for p in parts)))


def module_of(n):
    for name, nums, kp in MODULES:
        if n in nums:
            return name, kp
    raise ValueError(f"第 {n} 题不在任何模块里")


def parse_questions(text):
    """-> {n: {title, photos:[int], body}}"""
    out = {}
    parts = re.split(r"^## (?=\d+．)", text, flags=re.M)[1:]
    for p in parts:
        head, _, body = p.partition("\n")
        m = re.match(r"(\d+)．(.+?)（(.+?)）\s*$", head.strip())
        if m:
            n, title, note = int(m.group(1)), m.group(2).strip(), m.group(3)
        else:  # 例如「75．大数数字和（早期照片）」之外的无括号标题
            m = re.match(r"(\d+)．(.+)$", head.strip())
            n, title, note = int(m.group(1)), m.group(2).strip(), ""
        photos = [int(x) for x in re.findall(r"照片\s*(\d+)", note)]
        out[n] = {"title": title, "photos": photos, "note": note, "body": clean(body)}
    return out


def parse_answers(text):
    """-> {n: {answer, analysis}}"""
    out = {}
    parts = re.split(r"^## (?=\d+．)", text, flags=re.M)[1:]
    for p in parts:
        head, _, body = p.partition("\n")
        n = int(re.match(r"(\d+)．", head.strip()).group(1))
        body = clean(body)
        m = re.match(r"\*\*(答案[:：]?\s*)?(.+?)\*\*\s*", body, flags=re.S)
        if m:
            answer = m.group(2).strip().rstrip("。")
            analysis = body[m.end():].strip()
        else:
            first, _, rest = body.partition("\n\n")
            answer, analysis = first.strip(), rest.strip()
        out[n] = {"answer": answer, "analysis": analysis}
    return out


def clean(s):
    s = s.strip()
    s = re.sub(r"\n{3,}", "\n\n", s)
    return s


def photo_index():
    idx = {}
    for f in os.listdir(PHOTOS):
        m = re.search(r"_(\d+)_393\.jpg$", f)
        if m:
            idx[int(m.group(1))] = os.path.join(PHOTOS, f)
    # 第 75 题只有「早期照片」：文件名不带 _NN_393
    early = [f for f in os.listdir(PHOTOS) if f.endswith(".jpg") and not re.search(r"_\d+_393\.jpg$", f)]
    if early:
        idx[0] = os.path.join(PHOTOS, early[0])
    return idx


def load():
    q = parse_questions(open(QUESTIONS, encoding="utf-8").read())
    a = parse_answers(open(ANSWERS, encoding="utf-8").read())
    idx = photo_index()
    items = []
    for n in sorted(q):
        photos = q[n]["photos"] or ([0] if n == 75 else [])
        mod, kp = module_of(n)
        items.append({
            "n": n, "title": q[n]["title"], "photos": photos, "note": q[n]["note"], "stem": q[n]["body"],
            "answer": a.get(n, {}).get("answer", ""), "analysis": a.get(n, {}).get("analysis", ""),
            "module": mod, "kp": kp, "files": [idx[p] for p in photos if p in idx],
        })
    return items


def compress(path, max_edge=1800, quality=82):
    from PIL import Image, ImageOps
    im = ImageOps.exif_transpose(Image.open(path)).convert("RGB")
    im.thumbnail((max_edge, max_edge))
    buf = io.BytesIO()
    im.save(buf, "JPEG", quality=quality, optimize=True)
    return buf.getvalue()


def now():
    return dt.datetime.now(dt.timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")


def mutation(entity_type, entity_id, payload, op="create"):
    return {"mutation_id": det_id("mutation", entity_type, entity_id, op), "entity_type": entity_type,
            "entity_id": entity_id, "op": op, "base_seq": 0, "client_updated_at": now(), "payload": payload}


def push(token, mutations):
    """按协议批量推送（每批 ≤200）；返回 {entity_id: status}，有失败就抛错。"""
    out = {}
    for i in range(0, len(mutations), 25):
        _, r = devapi.request("POST", "/sync/push", {"scope": "user_data", "mutations": mutations[i:i + 25]}, token=token)
        for res in r["results"]:
            if res["status"] not in ("applied", "duplicate"):
                raise RuntimeError(f"推送失败：{res}")
            out[res["entity_id"]] = res["status"]
    return out


def upload(token, path):
    data = compress(path)
    _, sts = devapi.request("POST", "/uploads/sts", {"purpose": "mistake_image", "file_ext": "jpg"}, token=token)
    cred = sts["credential"]
    url = cred["url"]
    headers = {"Content-Type": "image/jpeg"}
    if "X-Amz-Signature" not in url:  # 本地盘模式需要 Bearer
        headers["Authorization"] = "Bearer " + token
    req = urllib.request.Request(url, data=data, method=cred.get("method", "PUT"), headers=headers)
    with urllib.request.urlopen(req, timeout=120) as f:
        if f.status >= 300:
            raise RuntimeError(f"上传失败 HTTP {f.status}")
    return sts["object_key"], len(data)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--phone", default="13800001212")
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--only", type=int, nargs="*", help="只导入这些题号")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--no-confirm", action="store_true", help="只创建，不 confirm-ocr")
    ap.add_argument("--due-now", action="store_true",
                    help="（仅本地开发库）把这些错题的复习计划改为立即到期；否则按算法首次复习在 1 天后")
    args = ap.parse_args()

    items = load()
    if args.only:
        items = [i for i in items if i["n"] in args.only]
    if args.limit:
        items = items[:args.limit]
    missing = [i["n"] for i in items if len(i["files"]) != len(i["photos"]) or not i["files"]]
    print(f"解析 {len(items)} 题；缺照片的题号：{missing or '无'}；缺答案：{[i['n'] for i in items if not i['answer']] or '无'}")
    if args.dry_run:
        for i in items[:5]:
            print(i["n"], i["module"], i["kp"], i["photos"], "|", i["stem"][:40].replace("\n", " "), "|", i["answer"][:30])
        return

    token = devapi.login(args.phone)
    print("已登录", args.phone)

    # 1. 模块标签
    tag_ids = {name: det_id("tag", name) for name, _, _ in MODULES}
    push(token, [mutation("tag", tag_ids[name], {"name": name, "type": "CUSTOM", "sort_order": order})
                 for order, (name, _, _) in enumerate(MODULES)])
    print("标签就绪：", ", ".join(tag_ids))

    # 2. 照片（每张只传一次）
    keys, done = {}, 0
    for it in items:
        for p, f in zip(it["photos"], it["files"]):
            if p not in keys:
                keys[p], size = upload(token, f)
                done += 1
                print(f"  上传 照片 {p or '早期'}（{size // 1024} KB）  [{done}]", flush=True)

    # 3. 错题（批量推送）
    muts = []
    for it in items:
        content = {"stem_text": it["stem"], "images": [keys[p] for p in it["photos"]],
                   "answer": it["answer"], "analysis": it["analysis"], "answer_type": "free"}
        muts.append(mutation("mistake", det_id("mistake", it["n"]), {
            "subject_id": SUBJECT_MATH, "content": content, "source": f"{SOURCE} · 第 {it['n']} 题 · {it['title']}",
            "difficulty": 3, "kp_ids": [it["kp"]], "tag_ids": [tag_ids[it["module"]]]}))
    status = push(token, muts)
    print(f"错题已推送：{len(status)} 题（新建 {sum(v == 'applied' for v in status.values())}，已存在 {sum(v == 'duplicate' for v in status.values())}）")

    # 4. 等 OCR（mock）处理完，再 confirm 写入真实题干并建立复习计划
    if not args.no_confirm:
        print("确认 OCR 结果并写入题干/答案/解析……")
        for it in items:
            mid = det_id("mistake", it["n"])
            _, m = devapi.request("GET", f"/mistakes/{mid}", token=token)
            content = dict(m["content"])
            content.update({"stem_text": it["stem"], "answer": it["answer"], "analysis": it["analysis"], "answer_type": "free"})
            try:
                devapi.request("POST", f"/mistakes/{mid}/confirm-ocr", {"content": content, "kp_ids": [it["kp"]], "accepted": True}, token=token)
                status = "已确认"
            except devapi.ApiError as e:
                status = f"确认失败 {e.status}: {str(e.body)[:120]}"
            if status != "已确认" or it["n"] % 15 == 0:
                print(f"  [{it['n']:>2}] {status}", flush=True)

    if args.due_now:
        # 复习计划由 mistake.confirmed 事件异步创建：等全部生成后再改到期时间
        ids = ",".join(f"'{det_id('mistake', it['n'])}'" for it in items)

        def psql(sql):
            out = subprocess.run(["docker", "exec", "-i", "mistake-pg", "psql", "-U", "postgres", "-d", "mistakes_dev", "-tAc", sql],
                                 capture_output=True, text=True)
            return (out.stdout or out.stderr).strip()

        print("等待复习计划生成（outbox relay 逐条同步投递，约每条 1 秒，最多等 10 分钟）……", flush=True)
        for i in range(600):
            have = psql(f"SELECT count(*) FROM review_plans WHERE mistake_id IN ({ids})")
            if have.isdigit() and int(have) >= len(items):
                break
            if i % 15 == 0:
                print(f"  已生成 {have}/{len(items)}", flush=True)
            time.sleep(1)
        print(f"复习计划已生成 {have}/{len(items)}")
        print("设为立即到期：", psql(f"UPDATE review_plans SET next_review_at = now() - interval '1 minute' WHERE mistake_id IN ({ids})"))
    print("完成。")


if __name__ == "__main__":
    main()
