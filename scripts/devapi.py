"""本地开发后端（devstack）的 REST 小工具：登录、令牌缓存、请求封装。

仅用于本机联调：验证码直接从开发库 sms_codes 读取（只对 AUTH_DEV_MODE 的本地 devstack 有效，
不能指向生产环境）。令牌缓存在 .devstack/devapi-<手机号>.json（已被 .gitignore 的 .devstack 覆盖）。
"""
import json
import os
import subprocess
import time
import urllib.error
import urllib.request

# 本机 localhost 请求不得经系统代理（否则网关会返回 502）
urllib.request.install_opener(urllib.request.build_opener(urllib.request.ProxyHandler({})))

BASE = os.environ.get("MISTAKE_API", "http://localhost:9080")
DEVICE_ID = "11111111-2222-3333-4444-5555555512ab"
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
CACHE_DIR = os.path.join(ROOT, ".devstack")


class ApiError(Exception):
    def __init__(self, status, body):
        super().__init__(f"HTTP {status}: {str(body)[:300]}")
        self.status, self.body = status, body


def request(method, path, body=None, token=None, headers=None, raw=False, timeout=60):
    h = {"X-Device-Id": DEVICE_ID, "X-Protocol-Version": "1"}
    data = None
    if body is not None:
        h["Content-Type"] = "application/json"
        data = json.dumps(body, ensure_ascii=False).encode()
    if token:
        h["Authorization"] = "Bearer " + token
    h.update(headers or {})
    for attempt in range(8):
        req = urllib.request.Request(BASE + path, data=data, method=method, headers=h)
        try:
            with urllib.request.urlopen(req, timeout=timeout) as f:
                payload = f.read()
                if raw:
                    return f.status, payload
                return f.status, (json.loads(payload) if payload else None)
        except urllib.error.HTTPError as e:
            text = e.read().decode(errors="replace")
            # 限流：按 Retry-After（缺省指数退避）等待后重试，登录验证码的 429 由调用方处理
            if e.code == 429 and path != "/auth/sms-code" and attempt < 7:
                time.sleep(float(e.headers.get("Retry-After") or min(2 ** attempt * 0.5, 8)))
                continue
            try:
                text = json.loads(text)
            except ValueError:
                pass
            raise ApiError(e.code, text) from None


def _dev_code(phone):
    sql = (f"SELECT code FROM sms_codes WHERE phone='{phone}' AND consumed_at IS NULL "
           "AND expires_at>now() ORDER BY id DESC LIMIT 1")
    out = subprocess.check_output(
        ["docker", "exec", "-i", "mistake-pg", "psql", "-U", "postgres", "-d", "mistakes_dev", "-tAc", sql])
    return out.decode().strip()


def dev_code(phone):
    """读取该手机号最新的未消费验证码（需先调用 /auth/sms-code）。"""
    if not phone.isdigit() or len(phone) != 11:
        raise ValueError("手机号应为 11 位数字")
    return _dev_code(phone)


def login(phone, force=False):
    """返回 access_token。优先用缓存的令牌，过期则 refresh，再不行才走短信验证码登录。"""
    os.makedirs(CACHE_DIR, exist_ok=True)
    path = os.path.join(CACHE_DIR, f"devapi-{phone}.json")
    cached = {}
    if os.path.exists(path) and not force:
        cached = json.load(open(path))
        try:
            request("GET", "/users/me", token=cached.get("access_token"))
            return cached["access_token"]
        except ApiError:
            pass
        try:
            _, r = request("POST", "/auth/refresh", {"refresh_token": cached.get("refresh_token", "")})
            _save(path, r)
            return r["access_token"]
        except ApiError:
            pass
    for _ in range(3):
        try:
            request("POST", "/auth/sms-code", {"phone": phone})
        except ApiError as e:
            if e.status != 429:
                raise
            time.sleep(1)
        time.sleep(1)
        code = dev_code(phone)
        if code:
            break
    else:
        raise RuntimeError("没有取到验证码（60 秒重发限制内请稍后再试，或检查 devstack 是否已启动）")
    _, r = request("POST", "/auth/login", {"phone": phone, "code": code, "device_id": DEVICE_ID})
    _save(path, r)
    return r["access_token"]


def _save(path, r):
    with open(path, "w") as f:
        json.dump({"access_token": r["access_token"], "refresh_token": r["refresh_token"]}, f)
    os.chmod(path, 0o600)
