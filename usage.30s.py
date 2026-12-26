#!/usr/bin/env python3
# TOKEI_COLLECTOR_REVISION=23
# <bitbar.title>AI Usage Bar</bitbar.title>
# <bitbar.version>v0.1</bitbar.version>
# <bitbar.author>local</bitbar.author>
# <bitbar.desc>本地 AI coding tools token / 缓存命中 / 花费 / 额度</bitbar.desc>
# <swiftbar.runInBash>false</swiftbar.runInBash>
#
# Collect local usage from Claude, Codex, Gemini / Antigravity, Pi,
# OpenCode, ZCode, and DeepSeek Harness.
import calendar
import contextlib
import errno
import gzip
import os
import sys
import glob
import hashlib
import json
import math
import re
import sqlite3
import subprocess
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import zlib
from datetime import datetime, timedelta, date, timezone
from pathlib import Path

HOME = os.path.expanduser("~")
_COLLECTOR_VERSION = "1.1.18"
APPDATA = os.environ.get("APPDATA") or os.path.join(HOME, "AppData", "Roaming")
LOCALAPPDATA = os.environ.get("LOCALAPPDATA") or os.path.join(HOME, "AppData", "Local")
_IS_WINDOWS = os.name == "nt"
_IS_LINUX = sys.platform.startswith("linux")
# Child tools must stay windowless when the task runs under pythonw.
_NO_WINDOW = {"creationflags": getattr(subprocess, "CREATE_NO_WINDOW", 0)} if _IS_WINDOWS else {}
_WINDOWS_ABS_PATH = re.compile(r"^(?:[A-Za-z]:[\\/]|\\\\)")

def _linux_xdg_path(env_name, *parts):
    if not _IS_LINUX:
        return None
    root = os.environ.get(env_name, "")
    if not os.path.isabs(root):
        fallback = (".config",) if env_name == "XDG_CONFIG_HOME" else (".local", "share")
        root = os.path.join(HOME, *fallback)
    return os.path.join(root, *parts)


def _is_abs_project_path(path):
    r"""会话记下的工作目录是不是绝对路径：POSIX 的 /…，Windows 的 C:\… 和 \\server\share。"""
    return isinstance(path, str) and (path.startswith("/") or bool(_WINDOWS_ABS_PATH.match(path)))


def _lock_file(fd):
    """独占锁住锁文件：macOS / Linux 用 flock，Windows 用 msvcrt.locking。

    msvcrt 拿不到锁时自己每秒重试、10 次后报 OSError；这里再多等几轮，仍拿不到就抛给
    调用方按「没加锁」处理，不至于把整轮采集卡死。
    """
    if _IS_WINDOWS:
        import msvcrt
        for _ in range(6):
            try:
                os.lseek(fd, 0, os.SEEK_SET)
                msvcrt.locking(fd, msvcrt.LK_LOCK, 1)
                return
            except OSError:
                continue
        raise OSError("timed out waiting for lock")
    import fcntl
    fcntl.flock(fd, fcntl.LOCK_EX)


def _unlock_file(fd):
    if _IS_WINDOWS:
        import msvcrt
        os.lseek(fd, 0, os.SEEK_SET)
        msvcrt.locking(fd, msvcrt.LK_UNLCK, 1)
        return
    import fcntl
    fcntl.flock(fd, fcntl.LOCK_UN)


def _expand_path(path):
    if not path:
        return None
    value = os.fspath(path).strip()
    return os.path.abspath(os.path.expandvars(os.path.expanduser(value))) if value else None


def _path_candidates(env_name, *defaults):
    values = []
    configured = os.environ.get(env_name, "")
    if configured:
        values.extend(configured.split(os.pathsep))
    values.extend(defaults)
    result = []
    seen = set()
    for value in values:
        path = _expand_path(value)
        if not path:
            continue
        key = os.path.normcase(os.path.realpath(path))
        if key not in seen:
            seen.add(key)
            result.append(path)
    return result


def _first_existing_file(paths):
    return next((path for path in paths if os.path.isfile(path)), None)


def _existing_dirs(paths):
    result = []
    seen = set()
    for path in paths:
        if not os.path.isdir(path):
            continue
        real = os.path.realpath(path)
        key = os.path.normcase(real)
        if key not in seen:
            seen.add(key)
            result.append(real)
    return result


CLAUDE_CONFIG_DIR = _expand_path(os.environ.get("CLAUDE_CONFIG_DIR")) or os.path.join(HOME, ".claude")
CLAUDE_DIR = os.path.join(CLAUDE_CONFIG_DIR, "projects")
CODEX_HOME = _expand_path(os.environ.get("CODEX_HOME")) or os.path.join(HOME, ".codex")
CODEX_DIR = os.path.join(CODEX_HOME, "sessions")
CODEX_ARCHIVED_DIR = os.path.join(CODEX_HOME, "archived_sessions")
CODEX_AUTH = os.path.join(CODEX_HOME, "auth.json")
CODEX_CONFIG = os.path.join(CODEX_HOME, "config.toml")
GEMINI_DIR = os.path.join(HOME, ".gemini", "tmp")
ANTIGRAVITY_DIR = os.path.join(HOME, ".gemini", "antigravity-cli", "conversations")
GEMINI_DIRS = _path_candidates(
    "TOKEI_GEMINI_DIR", GEMINI_DIR,
    ANTIGRAVITY_DIR,
    os.path.join(HOME, ".gemini", "antigravity", "conversations"),
    os.path.join(HOME, ".gemini", "antigravity-ide", "conversations"),
    os.path.join(HOME, ".gemini", "gemini-cli", "conversations"),
    *([os.environ["TOKEI_ANTIGRAVITY_DIR"]] if "TOKEI_ANTIGRAVITY_DIR" in os.environ else []))
DEEPSEEK_HARNESS_DIR = os.path.abspath(os.path.expanduser(os.environ.get(
    "TOKEI_DSH_DECOMPRESSED_DIR", os.path.join(HOME, ".tokei", "cache", "dsh-sessions"))))
# 与 Mac 端 DataLoader 的 TOKEI_DSH_DIR 一致：原始（未解压）会话目录。
DEEPSEEK_HARNESS_RAW_DIR = os.path.abspath(os.path.expanduser(os.environ.get(
    "TOKEI_DSH_DIR", os.path.join(HOME, ".dsh", "sessions"))))
OPENCODE_DATA_DIR = _expand_path(os.environ.get("OPENCODE_DATA_DIR")) or os.path.join(
    HOME, ".local", "share", "opencode")
OPENCODE_DIR = os.path.join(OPENCODE_DATA_DIR, "storage", "message")
OPENCODE_DB = _expand_path(os.environ.get("OPENCODE_DB")) or os.path.join(
    OPENCODE_DATA_DIR, "opencode.db")
OPENCODE_DATA_DIRS = _path_candidates(
    "TOKEI_OPENCODE_DATA_DIR", OPENCODE_DATA_DIR,
    os.path.join(HOME, "Library", "Application Support", "opencode"),
    os.path.join(APPDATA, "opencode"), os.path.join(LOCALAPPDATA, "opencode"),
    _linux_xdg_path("XDG_DATA_HOME", "opencode"))
ZCODE_DB = os.path.abspath(os.path.expanduser(os.environ.get(
    "TOKEI_ZCODE_DB", os.path.join(HOME, ".zcode", "cli", "db", "db.sqlite"))))
PI_AGENT_DIR = os.path.expanduser(os.environ.get("PI_CODING_AGENT_DIR", os.path.join(HOME, ".pi", "agent")))
PI_SESSION_DIR = os.path.expanduser(os.environ.get("PI_CODING_AGENT_SESSION_DIR", os.path.join(PI_AGENT_DIR, "sessions")))
OMP_SESSION_DIR = os.path.expanduser(os.environ.get(
    "OMP_CODING_AGENT_SESSION_DIR", os.path.join(HOME, ".omp", "agent", "sessions")))


BASE_DIR = os.path.dirname(os.path.abspath(__file__))
_USER_DIR = os.path.join(HOME, ".tokei")

def _writable_path(name):
    """优先用 ~/.tokei/ 下的可写副本,没有则用脚本同目录(开发模式)。"""
    user = os.path.join(_USER_DIR, name)
    if os.path.isfile(user):
        return user
    base = os.path.join(BASE_DIR, name)
    if os.path.isfile(base):
        # 安装版的资源目录只读（macOS 的 .app、Windows 的安装目录、Linux 的
        # /opt 或 /usr/lib），必须复制到 ~/.tokei 才能改价和写缓存；
        # 开发模式下仓库本身可写，直接用原地那份。
        if ".app/" in BASE_DIR or _IS_WINDOWS or (_IS_LINUX and not os.access(BASE_DIR, os.W_OK)):
            os.makedirs(_USER_DIR, exist_ok=True)
            import shutil; shutil.copy2(base, user)
            return user
        return base
    return os.path.join(_USER_DIR, name)

PRICING_FILE = _writable_path("pricing.json")
OVERRIDES_FILE = _writable_path("pricing_overrides.json")
OFFICIAL_PRICING_FILE = os.path.join(_USER_DIR, "pricing_official.json")
PRICING_UPDATE_STATE = os.path.join(_USER_DIR, "pricing_update_state.json")
_OPENAI_PRICING_URL = "https://developers.openai.com/api/docs/pricing.md"
CODEX_QUOTA_CACHE = _writable_path("codex_quota_cache.json")
CODEX_RESET_CARDS_CACHE = _writable_path("codex_reset_cards_cache.json")
CLAUDE_QUOTA_CACHE = _writable_path("claude_quota_cache.json")
PROVIDER_QUOTA_CACHE = _writable_path("provider_quota_cache.json")
ANTIGRAVITY_SCAN_CACHE = _writable_path("antigravity_scan_cache.json")
ANTIGRAVITY_CREDENTIALS_CACHE = _writable_path("antigravity_credentials.json")
# IDE 会把语言服务器的 pid / 端口 / CSRF 写进 daemon/ 下的 ls_*.json 或 hub_*.json；CLI 目前不写。
# 命令行走不通时靠这些文件兜底，读到之后仍要校验 pid 活着、端口真的在听。
ANTIGRAVITY_DAEMON_DIRS = (
    os.path.join(HOME, ".gemini", "antigravity", "daemon"),
    os.path.join(HOME, ".gemini", "antigravity-ide", "daemon"),
    os.path.join(HOME, ".gemini", "antigravity-backup", "daemon"),
)

# 每 1M token 美元单价。基准价来自 OpenRouter,外置在 pricing.json(由 --update-prices 同步);
# pricing_overrides.json 做本地修正(write1h / 别名 / 缺漏),一键更新不覆盖它。
# write5m / write1h = 5 分钟 / 1 小时 缓存写入价(OpenRouter 只给一档 cache_write=5m,
# Anthropic 的 1h 写派生为 2×输入价)。

# 内置兜底:pricing.json 缺失时仍能离线工作。常用直连模型按官方 API 价，
# 其余模型由 pricing.json 的 OpenRouter 目录补齐。
_DEFAULT_PRICES = {
    "anthropic/claude-fable-5.2":   {"in": 8.0,   "out": 40.0, "cache_read": 0.20,   "cache_write": 10.0},
    "anthropic/claude-fable-5.1":   {"in": 10.0,  "out": 50.0, "cache_read": 0.25,   "cache_write": 12.5, "write1h": 20.0},
    "anthropic/claude-sonnet-5":    {"in": 2.0,   "out": 10.0, "cache_read": 0.2,    "cache_write": 2.5},
    # OpenRouter 目录还没收录 Sonnet 5.5；官方价与 Sonnet 5 相同。收录后以目录为准。
    "anthropic/claude-sonnet-5.5":  {"in": 2.0,   "out": 10.0, "cache_read": 0.2,    "cache_write": 2.5},
    # Anthropic 官方价（2026-10-08 核对）。新一代刚发布时 OpenRouter 目录常常还没收录，
    # 查不到就会沿用上一代的价——Haiku 5.5 会被按 Haiku 4.5 计成 10 倍。收录后以目录为准。
    "anthropic/claude-opus-5.5":    {"in": 4.0,   "out": 20.0, "cache_read": 0.2,    "cache_write": 5.0},
    "anthropic/claude-haiku-5.5":   {"in": 0.1,   "out": 0.5,  "cache_read": 0.01,   "cache_write": 0.125},
    "anthropic/claude-opus-4.8":     {"in": 5.0,   "out": 25.0, "cache_read": 0.5,    "cache_write": 6.25},
    "anthropic/claude-sonnet-4.6":   {"in": 3.0,   "out": 15.0, "cache_read": 0.3,    "cache_write": 3.75},
    "anthropic/claude-haiku-4.5":    {"in": 1.0,   "out": 5.0,  "cache_read": 0.1,    "cache_write": 1.25},
    "openai/gpt-5.6-sol":            {"in": 4.0,   "out": 20.0, "cache_read": 0.4,    "cache_write": 5.0},
    "openai/gpt-5.6-terra":          {"in": 2.0,   "out": 12.0, "cache_read": 0.2,    "cache_write": 2.5},
    "openai/gpt-5.6-luna":           {"in": 0.2,   "out": 1.2,  "cache_read": 0.02,   "cache_write": 0.25},
    "openai/gpt-5.5":                {"in": 5.0,   "out": 30.0, "cache_read": 0.5,    "cache_write": 0.0},
    "openai/gpt-6-astra":            {"in": 10.0,  "out": 50.0, "cache_read": 1.0,    "cache_write": 12.5},
    "openai/gpt-6-sol":              {"in": 2.0,   "out": 10.0, "cache_read": 0.2,    "cache_write": 2.5},
    "openai/gpt-6.1-sol":            {"in": 2.0,   "out": 10.0, "cache_read": 0.1,    "cache_write": 2.5},
    "openai/gpt-6.1-terra":          {"in": 1.0,   "out": 5.0,  "cache_read": 0.05,   "cache_write": 1.25},
    "openai/gpt-6-luna":             {"in": 0.1,   "out": 0.5,  "cache_read": 0.01,   "cache_write": 0.125},
    "qwen/qwen3.8-max":              {"in": 2.0,   "out": 6.0,  "cache_read": 0.25,   "cache_write": 2.5},
    "qwen/qwen3.7-max":              {"in": 1.25,  "out": 3.75, "cache_read": 0.25,   "cache_write": 1.5625},
    "deepseek/deepseek-v4-pro":      {"in": 0.66,  "out": 1.98, "cache_read": 0.022,  "cache_write": 0.0},
    "google/gemini-3.5-flash":       {"in": 1.5,   "out": 9.0,  "cache_read": 0.15,   "cache_write": 0.0833},
    "google/gemini-3.1-pro-preview": {"in": 2.0,   "out": 12.0, "cache_read": 0.2,    "cache_write": 0.375},
    # Gemini 4 Standard API rates checked 2026-12-24 (post-Nov-30 standard rates
    # for Carbon/Argon, plus Neon and Helium).
    # https://aistudio.google.com/docs/pricing
    "google/gemini-4-carbon":      {"in": 4.0,   "out": 20.0, "cache_read": 0.2,    "cache_write": 0.0},
    "google/gemini-4-argon":       {"in": 4.0,   "out": 20.0, "cache_read": 0.2,    "cache_write": 0.0},
    "google/gemini-4-neon":        {"in": 3.0,   "out": 15.0, "cache_read": 0.15,   "cache_write": 0.0},
    "google/gemini-4-hydrogen":    {"in": 1.5,   "out": 7.5,  "cache_read": 0.075,  "cache_write": 0.0},
    "google/gemini-helium":        {"in": 1.5,   "out": 7.5,  "cache_read": 0.075,  "cache_write": 0.0},
    "x-ai/grok-4.6":                 {"in": 2.0,   "out": 6.0,  "cache_read": 0.5,    "cache_write": 0.0},
    "x-ai/grok-4.5":                 {"in": 2.0,   "out": 6.0,  "cache_read": 0.3,    "cache_write": 0.0},
    "tencent/hy3":                   {"in": 0.14,  "out": 0.58, "cache_read": 0.035,  "cache_write": 0.0},
    # 阶跃星辰还没有官方价目表，OpenRouter 也未上架；先用 Vercel AI Gateway /
    # EmpirioLabs 的公开价（2026-09-30 核对）。OpenRouter 一上架就以它为准。
    "stepfun/step-5-preview":        {"in": 1.0,   "out": 2.7,  "cache_read": 0.05,   "cache_write": 0.0},
    # MiniMax 官方按量价（platform.minimax.io，2026-09-30 核对）；OpenRouter 未收录 highspeed。
    "minimax/minimax-m2.7-highspeed": {"in": 0.6,  "out": 2.4,  "cache_read": 0.06,   "cache_write": 0.375},
    "tencent/hy3-preview":           {"in": 0.063, "out": 0.21, "cache_read": 0.021,  "cache_write": 0.0},
}

# DeepSeek Harness 的 deepseek-official 路由按官方直连价和调用时间计算。
# 2026-08-16 16:00 UTC 起工作日分峰谷时段；单位为 CNY / 1M tokens。
_DEEPSEEK_LEGACY_PRICES = {
    "deepseek-v4-pro": {
        "in": 3.0, "out": 6.0, "cache_read": 0.025, "cache_write": 0.0,
    },
    "deepseek-v4-flash": {
        "in": 1.0, "out": 2.0, "cache_read": 0.02, "cache_write": 0.0,
    },
}
_DEEPSEEK_CURRENT_PRICES = {
    "deepseek-v4-pro": {
        "off_peak": {"in": 4.5, "out": 13.5, "cache_read": 0.15, "cache_write": 0.0},
        "peak": {"in": 9.0, "out": 27.0, "cache_read": 0.30, "cache_write": 0.0},
    },
    "deepseek-v4-flash": {
        "off_peak": {"in": 1.5, "out": 4.5, "cache_read": 0.05, "cache_write": 0.0},
        "peak": {"in": 3.0, "out": 9.0, "cache_read": 0.10, "cache_write": 0.0},
    },
}
# Official CNY schedule: https://api-docs.deepseek.com/zh-cn/quick_start/pricing/
# September 10 announcement: effective at 04:00 UTC; Pro remains unchanged.
_DEEPSEEK_FLASH_20260910_PRICES = {
    "off_peak": {"in": 1.0, "out": 4.0, "cache_read": 0.02, "cache_write": 0.0},
    "peak": {"in": 2.0, "out": 8.0, "cache_read": 0.04, "cache_write": 0.0},
}
_DEEPSEEK_FLASH_20260910_START = datetime(2026, 9, 10, 4, tzinfo=timezone.utc)
_DEEPSEEK_NEW_PRICING_START = datetime(2026, 8, 16, 16, tzinfo=timezone.utc)


def _deepseek_official_model_id(model):
    model_id = (_normalize(model) or "").rsplit("/", 1)[-1]
    if model_id in ("deepseek-v4-pro", "deepseek-v4-pro-0813"):
        return "deepseek-v4-pro"
    if model_id in ("deepseek-v4-flash", "deepseek-v4-flash-0731",
                    "deepseek-v4-flash-vision-exp", "deepseek-flash", "deepseek-v4.1-flash"):
        return "deepseek-v4-flash"
    return None


def _deepseek_official_price(model, at=None):
    model_id = _deepseek_official_model_id(model)
    if model_id is None:
        return None
    if at is None:
        when = datetime.now(timezone.utc)
    elif isinstance(at, (int, float)):
        seconds = float(at) / 1000 if abs(float(at)) >= 100_000_000_000 else float(at)
        try:
            when = datetime.fromtimestamp(seconds, tz=timezone.utc)
        except (OSError, OverflowError, ValueError):
            return None
    elif isinstance(at, datetime):
        when = at.replace(tzinfo=timezone.utc) if at.tzinfo is None else at.astimezone(timezone.utc)
    else:
        return None
    if when < _DEEPSEEK_NEW_PRICING_START:
        price = _DEEPSEEK_LEGACY_PRICES.get(model_id)
        return dict(price) if price else None
    peak = when.weekday() < 5 and (1 <= when.hour < 4 or 6 <= when.hour < 10)
    schedule = _DEEPSEEK_CURRENT_PRICES.get(model_id, {})
    if model_id == "deepseek-v4-flash" and when >= _DEEPSEEK_FLASH_20260910_START:
        schedule = _DEEPSEEK_FLASH_20260910_PRICES
    price = schedule.get("peak" if peak else "off_peak")
    return dict(price) if price else None


def _load_json(path, default):
    try:
        with open(path, "r", encoding="utf-8") as f:
            return json.load(f)
    except Exception:
        return default


_PRICING_DB = _load_json(PRICING_FILE, {}).get("models", {})


def _valid_price_number(value):
    return (isinstance(value, (int, float)) and not isinstance(value, bool)
            and math.isfinite(value) and 0 <= value < 1_000_000)


def _load_official_pricing():
    payload = _load_json(OFFICIAL_PRICING_FILE, {})
    models = payload.get("models", {}) if isinstance(payload, dict) else {}
    if not isinstance(models, dict):
        return {}
    return {model: price for model, price in models.items()
            if isinstance(model, str) and model.startswith("openai/")
            and isinstance(price, dict) and price.get("source") == _OPENAI_PRICING_URL
            and all(_valid_price_number(price.get(k)) for k in ("in", "out", "cache_read"))
            and ("cache_write" not in price or _valid_price_number(price["cache_write"]))
            and price["in"] > 0 and price["out"] > 0}


_OFFICIAL_PRICING_DB = _load_official_pricing()

# 已安装版本会保留用户自己的 pricing_overrides.json。关键官方修正也随脚本内置，
# 这样升级后立即生效；用户仍可覆盖单价，已确认的官方别名保持固定映射。
_BUILTIN_OVERRIDE_MODELS = {
    # OpenAI Standard API rates, verified 2026-09-23 (Sol 6.1 09-30, Terra 6.1 10-27):
    # https://developers.openai.com/api/docs/pricing
    **{model: dict(_DEFAULT_PRICES[model]) for model in (
        "openai/gpt-6-astra", "openai/gpt-6-sol", "openai/gpt-6.1-sol",
        "openai/gpt-6.1-terra", "openai/gpt-6-luna",
    )},
    "openai/gpt-5.6-sol": {
        "in": 4.0, "out": 20.0, "cache_read": 0.4, "cache_write": 5.0,
    },
}
_ANTIGRAVITY_MODEL_ALIASES = {
    # https://antigravity.google/docs/models#orchestrator
    # The paid Pro planner is Argon; the Ultra planner is Carbon. Both use
    # Hydrogen for implementation. Preserve the logged role as the display name.
    "gemini-pro-orchestrator-g1-pro": "google/gemini-4-argon",
    "gemini-pro-orchestrator-argon": "google/gemini-4-argon",
    "gemini-pro-orchestrator": "google/gemini-4-carbon",
    "gemini-flash-worker-agy": "google/gemini-4-hydrogen",
}
_BUILTIN_OVERRIDE_ALIASES = {
    **_ANTIGRAVITY_MODEL_ALIASES,
    **{f"google/{alias}": model for alias, model in _ANTIGRAVITY_MODEL_ALIASES.items()},
    "gpt-5.6": "openai/gpt-5.6-sol",
    "gemini-4-helium": "google/gemini-helium",
    "google/gemini-4-helium": "google/gemini-helium",
    "qwen3.8-max-0902": "qwen/qwen3.8-max",
    "qwen3.8-max-2026-09-02": "qwen/qwen3.8-max",
    "qwen3.8-max-preview": "qwen/qwen3.8-max",
    "qwen3.8:27b": "qwen/qwen3.8-27b",
}


def _merge_pricing_overrides(overrides, official=None):
    overrides = overrides if isinstance(overrides, dict) else {}
    user_models = overrides.get("models")
    user_aliases = overrides.get("aliases")
    official = _OFFICIAL_PRICING_DB if official is None else official
    fields = ("in", "out", "cache_read", "cache_write")
    models = {model: dict(price) for model, price in _BUILTIN_OVERRIDE_MODELS.items()}
    for model, price in official.items():
        models[model] = {**models.get(model, {}),
                         **{key: price[key] for key in fields if key in price}}
    if isinstance(user_models, dict):
        for model, price in user_models.items():
            # 安装时复制的内置默认值允许被新核实的官方价更新；真正的自定义值仍优先。
            if model in official and price == _BUILTIN_OVERRIDE_MODELS.get(model):
                continue
            if isinstance(price, dict):
                models[model] = {**models.get(model, {}), **price}
    aliases = dict(user_aliases) if isinstance(user_aliases, dict) else {}
    aliases.update(_BUILTIN_OVERRIDE_ALIASES)
    return models, aliases


_OVERRIDES = _load_json(OVERRIDES_FILE, {})
_OV_MODELS, _OV_ALIASES = _merge_pricing_overrides(_OVERRIDES)


# 按单次请求提示长度分档的 Claude 模型：(提示 token 上限, 超出后整次请求的倍数)。
# 提示 = 输入 + 缓存读 + 缓存写。Haiku 5.5 超过 100K 后是 $0.50 / $2.50，缓存读写同比例。
_CLAUDE_LONG_PROMPT_TIERS = {
    "anthropic/claude-haiku-5.5": (100_000, 5.0),
}
# Anthropic Fast mode doubles Fable 5.2's token rates, including prompt caching.
_CLAUDE_FAST_PRICE_MULTIPLIERS = {
    "anthropic/claude-fable-5.2": 2.0,
}


def _effective_pricing_map(catalog=None, overrides=None, official=None):
    fields = ("in", "out", "cache_read", "cache_write", "write1h")
    catalog = catalog if isinstance(catalog, dict) else _PRICING_DB
    overrides = _OV_MODELS if overrides is None else overrides
    official = _OFFICIAL_PRICING_DB if official is None else official
    model_ids = set(_DEFAULT_PRICES) | set(catalog) | set(overrides)
    result = {}
    for model in model_ids:
        value = dict(_DEFAULT_PRICES.get(model, {}))
        value.update(catalog.get(model, {}))
        value.update(overrides.get(model, {}))
        result[model] = {field: value.get(field, 0.0) for field in fields}
        # 分档规则也算价格的一部分：规则变了，缓存里这个模型的成本要跟着重算。
        tier = _CLAUDE_LONG_PROMPT_TIERS.get(model)
        if tier:
            result[model]["long_prompt"] = list(tier)
        if model in _CLAUDE_FAST_PRICE_MULTIPLIERS:
            result[model]["fast_multiplier"] = _CLAUDE_FAST_PRICE_MULTIPLIERS[model]
        profile = official.get(model, {}).get("long_context")
        if profile:
            result[model]["long_context"] = profile
    return result


_PRICING_EFFECTIVE = _effective_pricing_map()


def _make_pricing_fingerprint():
    payload = {
        "prices": _PRICING_EFFECTIVE,
        "aliases": _OV_ALIASES,
        "deepseek_legacy": _DEEPSEEK_LEGACY_PRICES,
        "deepseek_current": _DEEPSEEK_CURRENT_PRICES,
        "deepseek_flash_20260910": _DEEPSEEK_FLASH_20260910_PRICES,
        "deepseek_flash_20260910_start": _DEEPSEEK_FLASH_20260910_START.isoformat(),
    }
    encoded = json.dumps(payload, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return hashlib.sha256(encoded).hexdigest()


_PRICING_FINGERPRINT = _make_pricing_fingerprint()
_BUILTIN_REPRICE_MODELS = (
    set(_BUILTIN_OVERRIDE_MODELS)
    | set(_BUILTIN_OVERRIDE_ALIASES)
    | set(_BUILTIN_OVERRIDE_ALIASES.values())
    | set(_CLAUDE_FAST_PRICE_MULTIPLIERS)
    | {
        "anthropic/claude-fable-5.1", "anthropic/claude-sonnet-5",
        "qwen/qwen3.8-max", "qwen/qwen3.8-27b", "x-ai/grok-4.6",
        "deepseek-v4-pro", "deepseek-v4-flash", "deepseek-v4-flash-vision-exp",
    }
)
_BUILTIN_REPRICE_MULTIPLIERS = {
    # OpenRouter previously supplied 2/10/0.2; current OpenAI direct rates are
    # exactly 2x for every token class, including long-context multipliers.
    "openai/gpt-5.6-sol": 2.0,
}

# 家族关键字 → 代表性 canonical id(精确匹配失败时回退)。
_FAMILY = [
    ("fable",    "anthropic/claude-fable-5.1"),
    ("opus",     "anthropic/claude-opus-4.8"),
    ("sonnet",   "anthropic/claude-sonnet-5"),
    ("haiku",    "anthropic/claude-haiku-4.5"),
    ("gpt-5",    "openai/gpt-5.6-sol"),
    ("qwen",     "qwen/qwen3.8-max"),
    ("deepseek", "deepseek/deepseek-v4-pro"),
    ("grok",     "x-ai/grok-4.6"),
    ("glm",      "z-ai/glm-5.2"),
    ("mimo",     "xiaomi/mimo-v2.5-pro"),
    ("hy3",      "tencent/hy3"),
]


_CATALOG_INDEX = None
# 版本线：前缀 + 主.次版本 + 档位后缀。minimax-m3.1-flash → ("minimax-m", (3, 1), "-flash")
_MODEL_LINE_RE = re.compile(r"^(.*?)(\d+)(?:\.(\d+))?((?:-[a-z][a-z0-9.]*)*)$")
_UNSTABLE_SUFFIX_RE = re.compile(r"(?:-(?:preview|latest|exp|\d{8}|\d{4}-\d{2}-\d{2}|\d{4}))+$")


def _model_line(name):
    """(前缀, 版本, 档位, 是否正式版)。preview / 日期这类后缀不算档位。"""
    base = _UNSTABLE_SUFFIX_RE.sub("", name)
    match = _MODEL_LINE_RE.match(base)
    if not match:
        return None
    version = (int(match.group(2)), int(match.group(3) or 0))
    return match.group(1), version, match.group(4), base == name


def _catalog_index():
    """价目表索引：按名字找条目、按版本线找上一个版本都用它。

    OpenRouter 自己的路由占位（openrouter/auto，价格 -1）和 :batch 之类的变体不参与。
    """
    global _CATALOG_INDEX
    if _CATALOG_INDEX is None:
        suffix, lines = {}, {}
        for catalog in (_DEFAULT_PRICES, _PRICING_DB, _OV_MODELS):
            for model_id, price in catalog.items():
                if ("/" not in model_id or ":" in model_id
                        or model_id.startswith("openrouter/") or not isinstance(price, dict)):
                    continue
                if (price.get("in") or 0) < 0 or (price.get("out") or 0) < 0:
                    continue
                provider, name = model_id.lower().rsplit("/", 1)
                suffix.setdefault(name, set()).add(model_id)
                line = _model_line(name)
                if line:
                    prefix, version, tier, stable = line
                    lines.setdefault(prefix, set()).add((provider, version, tier, stable, model_id))
        _CATALOG_INDEX = {"suffix": suffix, "lines": lines}
    return _CATALOG_INDEX


def _catalog_id_for_bare_name(name):
    """不带厂商前缀的模型名（hy4-preview、step-5-preview）到价目表里找同名条目。
    只认唯一匹配：两个厂商都有同名模型时说不清是哪家，宁可不认。"""
    matches = _catalog_index()["suffix"].get(name)
    return next(iter(matches)) if matches and len(matches) == 1 else None


def _predecessor_pricing_id(normalized):
    """价目表里没有这个模型时，沿用同一版本线上一个版本的价（用户的规则）。

    minimax-m3.1-flash-preview → minimax-m3；gpt-6.2-sol → gpt-6.1-sol；
    deepseek-v4.2-flash → deepseek-v4.1-flash。先找同档位（-flash / -sol）里版本不高于
    它的最近一个，没有再找同版本线的基础款；同版本时正式版优先于 preview。
    不带厂商前缀的名字只在所有候选都来自同一家时才认。
    """
    if not normalized:
        return None
    provider, _, name = normalized.lower().rpartition("/")
    line = _model_line(name)
    if not line:
        return None
    prefix, version, tier, _stable = line
    candidates = [c for c in _catalog_index()["lines"].get(prefix, ())
                  if c[1] <= version and (not provider or c[0] == provider)]
    if not provider and len({c[0] for c in candidates}) > 1:
        return None
    for wanted in dict.fromkeys((tier, "")):
        same_tier = [c for c in candidates if c[2] == wanted]
        if same_tier:
            return max(same_tier, key=lambda c: (c[1], c[3]))[4]
    return None


_CLAUDE_CONTEXT_SUFFIX_RE = re.compile(r"\[\d+[km]\]$", re.IGNORECASE)


def _claude_base_model(model):
    """剥离 Claude Code 写入 cost-state 的上下文窗口后缀（如 [1m]），与消息里的模型名对齐。"""
    if not isinstance(model, str):
        return model
    return _CLAUDE_CONTEXT_SUFFIX_RE.sub("", model.strip())


def _normalize(model: str):
    """本地 model 名 → OpenRouter canonical id。免费档去 :free 按基础价;preview 后缀保留。"""
    m = (model or "").strip().lower()
    if not m or m == "<synthetic>":
        return None
    m = re.sub(r"^custom[\w-]*:", "", m)             # Strip synthetic gateway prefixes.
    m = re.sub(r"\s+", "-", m)
    m = re.sub(r"[:\-]free$", "", m)                  # 免费档按基础价
    seg = m.rsplit("/", 1)[-1]
    if seg.startswith("muse-"):
        return "meta/" + seg                         # 网关前缀(如 vercel/meta/)剥离
    if "/" in m:
        return m                                      # 已是 OpenRouter 格式
    if m.startswith("claude"):
        m = _CLAUDE_CONTEXT_SUFFIX_RE.sub("", m)
        # 日期快照与 -latest 同基础版一个价：claude-opus-5-5-20260921 → claude-opus-5-5。
        # 不剥的话下一行会把「5-20260921」当成版本号，最后按家族兜底成别的型号计价。
        m = re.sub(r"-(?:\d{8}|latest)$", "", m)
        m = re.sub(r"-(\d+)-(\d+)$", r"-\1.\2", m)    # claude-opus-4-8 → claude-opus-4.8
        return "anthropic/" + m
    if re.match(r"(gpt|o\d|chatgpt)", m):
        return "openai/" + m
    if m.startswith("gemini"):
        return "google/" + m
    if m.startswith("grok"):
        return "x-ai/" + m
    if m.startswith("qwen"):
        return "qwen/" + m
    if m.startswith("deepseek"):
        return "deepseek/" + m
    if m.startswith("glm"):
        return "z-ai/" + m
    if m.startswith("muse-"):
        return "meta/" + m
    if m.startswith("mimo"):
        return "xiaomi/" + m
    if m.startswith("minimax"):
        return "minimax/" + m
    if m == "hy3":
        return "tencent/hy3"
    if m in ("hy3-preview", "hy3 preview"):
        return "tencent/hy3-preview"
    # 其余不带厂商前缀的，按名字到价目表（OpenRouter 为主）里找
    return _catalog_id_for_bare_name(m) or m


def _override_alias(model: str):
    value = (model or "").strip()
    return (_OV_ALIASES.get(value) or _OV_ALIASES.get(value.lower())
            or _OV_ALIASES.get(_normalize(value)))


def _resolve_id(model: str):
    """解析到 canonical id;未知按 opus 兜底(偏保守)。<synthetic> 返回 None。"""
    s = (model or "").strip()
    if not s or s.lower() == "<synthetic>":
        return None
    alias = _override_alias(s)
    if alias:
        return alias
    norm = _normalize(model)
    if norm and (norm in _OV_MODELS or norm in _PRICING_DB or norm in _DEFAULT_PRICES):
        return norm
    predecessor = _predecessor_pricing_id(norm)       # 沿用同一版本线上一个版本
    if predecessor:
        return predecessor
    low = s.lower()
    if "gemini" in low:                               # gemini 版本繁多,按 pro/flash 粗分回退
        return "google/gemini-3.1-pro-preview" if "pro" in low else "google/gemini-3.5-flash"
    for kw, rep in _FAMILY:
        if kw in low:
            return rep
    return "anthropic/claude-opus-4.8"


def _known_id_or_raw(model: str):
    """Return a canonical priced ID when known, preserving unknown model names."""
    s = (model or "").strip()
    if not s or s.lower() == "<synthetic>":
        return None
    alias = _override_alias(s)
    if alias:
        return alias
    norm = _normalize(s)
    if norm and (norm in _OV_MODELS or norm in _PRICING_DB or norm in _DEFAULT_PRICES):
        return norm
    low = s.lower()
    if "gemini" in low:
        return "google/gemini-3.1-pro-preview" if "pro" in low else "google/gemini-3.5-flash"
    for keyword, representative in _FAMILY:
        if keyword in low:
            return representative
    return s


def _model_identity_id(model: str):
    """Resolve only exact catalog identities; never guess an unknown model family."""
    s = (model or "").strip()
    if not s or s.lower() == "<synthetic>":
        return None
    alias = _override_alias(s)
    if alias:
        return alias
    norm = _normalize(s)
    if norm and (norm in _OV_MODELS or norm in _PRICING_DB or norm in _DEFAULT_PRICES):
        return norm
    for model_id, entry in _PRICING_DB.items():
        if not isinstance(entry, dict):
            continue
        slug = entry.get("canonical_slug")
        if isinstance(slug, str) and _normalize(slug) == norm:
            return model_id
    return s


def _exact_pricing_id(model: str):
    """Return a catalog pricing ID without family-based fallback."""
    if model and (model in _OV_MODELS or model in _PRICING_DB or model in _DEFAULT_PRICES):
        return model
    return None


def _has_known_price(model: str):
    return _pricing_id(model) is not None


def _in_catalog(model_id):
    return bool(model_id) and (model_id in _OV_MODELS or model_id in _PRICING_DB
                               or model_id in _DEFAULT_PRICES)


def _pricing_id(model: str):
    alias = _override_alias((model or "").strip())
    if _in_catalog(alias):
        return alias
    normalized = _normalize(model)
    if _in_catalog(normalized):
        return normalized
    # 价目表里没有：先沿用同一版本线上一个版本的价，再退到按家族的粗略代表
    predecessor = _predecessor_pricing_id(normalized)
    if predecessor:
        return predecessor
    canonical = _known_id_or_raw(model)
    if _in_catalog(canonical):
        return canonical
    # ZCode currently reports GLM-5.2, whose public price is not listed yet.
    # Use the documented GLM-5.1 equivalent until the pricing feed adds 5.2.
    normalized = _normalize(model)
    if normalized == "z-ai/glm-5.2" and "z-ai/glm-5.1" in _PRICING_DB:
        return "z-ai/glm-5.1"
    return None


def _pricing_model_keys(model):
    if not model:
        return set()
    raw = str(model).strip()
    candidates = {raw.lower()}
    normalized = _normalize(raw)
    if normalized:
        candidates.add(normalized.lower())
    resolved = _resolve_id(raw)
    if resolved:
        candidates.add(str(resolved).lower())
    return candidates


def _model_has_pricing_change(model, changed_models):
    changed = {str(value).strip().lower() for value in changed_models if value}
    return bool(_pricing_model_keys(model).intersection(changed))


def _pricing_change_multiplier(model, multipliers):
    normalized = {str(key).strip().lower(): value for key, value in multipliers.items()}
    for key in _pricing_model_keys(model):
        if key in normalized:
            try:
                return float(normalized[key])
            except (TypeError, ValueError):
                return None
    return None


def _cached_entry_has_pricing_change(entry, changed_models):
    if not isinstance(entry, dict):
        return False
    models = set()
    active_model = entry.get("active_model")
    if active_model:
        models.add(active_model)
    for field in ("days", "deduped_days"):
        days = entry.get(field)
        if not isinstance(days, dict):
            continue
        for day in days.values():
            if isinstance(day, dict) and isinstance(day.get("models"), dict):
                models.update(day["models"])
    if not models and isinstance(entry.get("events"), list):
        models.update(event.get("model") for event in entry["events"]
                      if isinstance(event, dict) and event.get("model"))
    return any(_model_has_pricing_change(model, changed_models) for model in models)


def _raw_price(model: str):
    """统一查价 → {in,out,cache_read,cache_write,write1h?}。<synthetic>→全 0。"""
    cid = _resolve_id(model)
    if cid is None:
        return {"in": 0.0, "out": 0.0, "cache_read": 0.0, "cache_write": 0.0}
    p = dict(_DEFAULT_PRICES.get(cid, {}))            # 内置兜底打底
    p.update(_PRICING_DB.get(cid, {}))                # OpenRouter 基准
    p.update(_OV_MODELS.get(cid, {}))                 # 本地覆盖优先
    out = {"in": p.get("in", 0.0), "out": p.get("out", 0.0),
           "cache_read": p.get("cache_read", 0.0), "cache_write": p.get("cache_write", 0.0)}
    if "write1h" in p:
        out["write1h"] = p["write1h"]
    elif cid.startswith("anthropic/"):                # Anthropic 1h 写 = 2×输入价
        out["write1h"] = out["in"] * 2
    return out


def price_for(model: str):
    """Claude 成本用:补 write5m/write1h 两档(write5m = OpenRouter cache_write)。"""
    p = _raw_price(model)
    return {"in": p["in"], "out": p["out"], "cache_read": p["cache_read"],
            "write5m": p["cache_write"], "write1h": p.get("write1h", p["cache_write"])}


def gemini_price(model: str):
    """Gemini 成本用:in/out/cache_read 取统一查价(OpenRouter 已分版本,比正则更准)。"""
    return _raw_price(model)


RANGE_KEYS = ["today", "yesterday", "week", "last_week", "month", "year", "all"]
TOKEN_FIELDS = ("in", "out", "cr", "cw", "reason")


def nice_model(m: str) -> str:
    """claude-opus-4-7 → Opus 4.7;<synthetic> → 合成;其它去前缀/-free 后美化。"""
    if not m or m == "<synthetic>":
        return "合成"
    if m == "unknown":
        return "未知"
    import re
    s = m.lower()
    for key, disp in (("fable", "Fable"), ("opus", "Opus"), ("sonnet", "Sonnet"),
                      ("haiku", "Haiku")):
        if key in s:
            # 新写法版本在家族名之后（opus-5-5 / opus-5.5 / opus-5，可能再带日期），
            # 老写法在之前（claude-3-5-sonnet）。版本段最多两位，日期不会被当成版本。
            mt = (re.search(rf"{key}[-_ ]?(\d{{1,2}})(?:[-.](\d{{1,2}}))?(?!\d)", s)
                  or re.search(rf"(\d{{1,2}})(?:[-.](\d{{1,2}}))?[-_ ]{key}", s))
            if not mt:
                return disp
            major, minor = mt.group(1), mt.group(2)
            return f"{disp} {major}.{minor}" if minor else f"{disp} {major}"
    if "gpt" in s:
        # Luna Reserve 的内部标识,展示为 Luna Reserve 而不是裸 GPT。
        if re.search(r"(?:^|[-_/ ])reserve(?:$|[-_/ ])", s):
            return "Luna Reserve"
        mt = re.search(r"gpt[- ]?(\d+(?:\.\d+)?)", s)
        version = mt.group(1) if mt else ""
        variant_labels = []
        for token, label in (("astra", "Astra"), ("sol", "Sol"), ("luna", "Luna"), ("terra", "Terra"),
                             ("mini", "Mini"), ("pro", "Pro")):
            if re.search(rf"(?:^|[-_/ ]){token}(?:$|[-_/ ])", s):
                variant_labels.append(label)
        suffix = f" {' '.join(variant_labels)}" if variant_labels else ""
        return f"GPT-{version}{suffix}" if version else "GPT"
    if "mimo" in s:
        name = m.split("/")[-1]
        version = re.sub(r"^mimo[- ]?v?", "", name, flags=re.I).strip()
        parts = [part for part in version.split("-") if part]
        if not parts:
            return "MiMo"
        head = "MiMo-V" + parts[0] if parts[0][0].isdigit() else "MiMo-" + parts[0]
        return "-".join([head] + [part.capitalize() for part in parts[1:]])
    if s.split("/")[-1].startswith("minimax"):
        # minimax/minimax-m3 → MiniMax M3，MiniMax-M2.7-highspeed → MiniMax M2.7 Highspeed
        rest = m.split("/")[-1][len("minimax"):]
        parts = [part for part in re.split(r"[-\s]+", rest) if part]
        return " ".join(["MiniMax"] + [part[:1].upper() + part[1:] for part in parts])
    # 日志里有「Hy4 preview」这种空格写法，和 hy4-preview 一样去掉后缀，同一个模型只有一个名字
    name = re.sub(r"[-: ](free|preview|latest)$", "", m.split("/")[-1], flags=re.I).replace("-", " ")
    return " ".join(w[:1].upper() + w[1:] if w[:1].isalpha() else w
                    for w in name.split())


def range_bounds():
    """返回今日/昨日/本周(周一起)/本月(1号起)/本年(1月1日起)的本地起点。"""
    now = datetime.now().astimezone()
    today = now.replace(hour=0, minute=0, second=0, microsecond=0)
    yesterday = today - timedelta(days=1)
    week = today - timedelta(days=today.weekday())   # 周一 0
    last_week_start = week - timedelta(days=7)       # 上周一
    month = today.replace(day=1)
    year = today.replace(month=1, day=1)
    return {"today": today, "yesterday": yesterday, "week": week,
            "last_week": last_week_start, "last_week_end": week, "month": month, "year": year}


def range_boundaries():
    """同步用:明确每个相对时间范围的日期边界,避免设备间按过期 range 误合并。"""
    b = range_bounds()
    next_month = (b["month"].replace(day=28) + timedelta(days=4)).replace(day=1)
    next_year = b["year"].replace(year=b["year"].year + 1)

    def day_s(dt):
        return dt.date().isoformat()

    return {
        "today": {"start": day_s(b["today"]), "end": day_s(b["today"] + timedelta(days=1))},
        "yesterday": {"start": day_s(b["yesterday"]), "end": day_s(b["today"])},
        "week": {"start": day_s(b["week"]), "end": day_s(b["week"] + timedelta(days=7))},
        "last_week": {"start": day_s(b["last_week"]), "end": day_s(b["week"])},
        "month": {"start": day_s(b["month"]), "end": day_s(next_month)},
        "year": {"start": day_s(b["year"]), "end": day_s(next_year)},
        "all": {"start": None, "end": None},
    }


def classify(dt, b):
    """给定本地化 dt,返回它命中的区间 key 列表(今日同时属本周/本月/本年)。"""
    return classify_date(dt.date(), b)


def classify_date(d, b):
    """给定本地日期,返回它命中的区间 key 列表。"""
    ks = ["all"]
    if d == b["today"].date():
        ks.append("today")
    if d == b["yesterday"].date():
        ks.append("yesterday")
    if d >= b["week"].date():
        ks.append("week")
    if b["last_week"].date() <= d < b["last_week_end"].date():
        ks.append("last_week")
    if d >= b["month"].date():
        ks.append("month")
    if d >= b["year"].date():
        ks.append("year")
    return ks


def parse_ts(s: str):
    if not isinstance(s, str):
        return None
    text = s.strip()
    if not text:
        return None
    normalized = text.replace("Z", "+00:00")
    try:
        return datetime.fromisoformat(normalized)
    except Exception:
        # Protobuf / RFC3339 timestamps can include >6 fractional digits (nanoseconds).
        trimmed = re.sub(r"(\.\d{6})\d+", r"\1", normalized)
        try:
            return datetime.fromisoformat(trimmed)
        except Exception:
            return None


def human(n: float) -> str:
    n = float(n)
    if n >= 1_000_000:
        return f"{n/1_000_000:.1f}M"
    if n >= 1_000:
        return f"{n/1_000:.0f}K"
    return f"{n:.0f}"


# ---------- 增量扫描缓存 ----------
import tempfile as _tempfile
import time as _time
_LEGACY_SCAN_CACHE_FILE = os.path.join(
    _tempfile.gettempdir(), "_tokei_scan_cache.json")
_SCAN_CACHE_DIR = os.environ.get("TOKEI_CACHE_DIR") or os.path.join(
    HOME, ".tokei", "cache")
_DEFAULT_SCAN_CACHE_FILE = os.path.join(
    _SCAN_CACHE_DIR, "scan_cache.json")
_SCAN_CACHE_FILE = _DEFAULT_SCAN_CACHE_FILE
_SCAN_CACHE_VERSION = 21
_SCAN_CACHE_MIGRATABLE_VERSION = 19
_CODEX_EVENT_CACHE_SUFFIX = ".codex-events"
_CODEX_PARSER_VERSION = 9
_CODEX_ACCOUNTING_VERSION = 7


# ---------- Codex Luna Reserve ----------
# Luna Reserve 是 OpenAI 给 Codex 的第二缸油:常规高级模型额度见底后,
# 会话切到 gpt-reserve(单独计量、单独重置),用完不影响主额度读数。
# 日志特征:turn_context/session_meta 的 payload.model 为 "gpt-reserve",
# token_count 事件的 rate_limits.limit_name 为 "gpt-reserve",
# limit_id 为 "base_model_inference"(主额度是 "codex")。
_CODEX_RESERVE_MODEL = "gpt-reserve"
_CODEX_RESERVE_LIMIT_NAMES = frozenset({"gpt-reserve"})
_CODEX_RESERVE_LIMIT_IDS = frozenset({"base_model_inference"})
# Reserve 按 Luna 级别计价(官方 API 价 $0.20/$1.20,见 pricing.json)。
_CODEX_RESERVE_PRICE_MODEL = "openai/gpt-5.6-luna"


def _codex_is_reserve_model(model):
    if not isinstance(model, str):
        return False
    m = model.strip().lower()
    if m == _CODEX_RESERVE_MODEL:
        return True
    # _known_id_or_raw 之后可能是 openai/gpt-reserve。
    return m.rsplit("/", 1)[-1] == _CODEX_RESERVE_MODEL


def _codex_is_reserve_limits(rl):
    if not isinstance(rl, dict):
        return False
    name = rl.get("limit_name")
    if isinstance(name, str) and name.strip().lower() in _CODEX_RESERVE_LIMIT_NAMES:
        return True
    limit_id = rl.get("limit_id")
    return isinstance(limit_id, str) and limit_id.strip() in _CODEX_RESERVE_LIMIT_IDS


_CODEX_SCAN_CHECKPOINT_INTERVAL = 5.0
_GEMINI_DAYS_CACHE_KEY = "_gemini_dashboard_days"


def _remove_codex_event_cache_dir():
    import shutil
    shutil.rmtree(f"{_SCAN_CACHE_FILE}{_CODEX_EVENT_CACHE_SUFFIX}", ignore_errors=True)


def _migrate_legacy_scan_cache():
    if (_SCAN_CACHE_FILE != _DEFAULT_SCAN_CACHE_FILE
            or os.path.exists(_SCAN_CACHE_FILE)
            or os.path.exists(os.path.join(_scan_shard_dir(), _SCAN_SHARD_MANIFEST))
            or not os.path.isfile(_LEGACY_SCAN_CACHE_FILE)):
        return

    import shutil
    directory = os.path.dirname(_SCAN_CACHE_FILE)
    os.makedirs(directory, mode=0o700, exist_ok=True)
    try:
        os.chmod(directory, 0o700)
    except OSError:
        pass

    fd, tmp = _tempfile.mkstemp(prefix=".scan-cache-", suffix=".json", dir=directory)
    try:
        os.close(fd)
        shutil.copyfile(_LEGACY_SCAN_CACHE_FILE, tmp)
        os.chmod(tmp, 0o600)
        legacy_events = f"{_LEGACY_SCAN_CACHE_FILE}{_CODEX_EVENT_CACHE_SUFFIX}"
        current_events = _codex_event_cache_dir()
        if os.path.isdir(legacy_events) and not os.path.exists(current_events):
            shutil.copytree(legacy_events, current_events)
            try:
                os.chmod(current_events, 0o700)
            except OSError:
                pass
        os.replace(tmp, _SCAN_CACHE_FILE)
    except Exception:
        try:
            os.unlink(tmp)
        except OSError:
            pass


# 扫描缓存按工具分片存（issue: 活跃使用时整份 16 MB 每 30 秒重写一次）。
#
#   scan_cache.d/manifest.json      清单：当前每个键用哪个分片文件，外加少量标量
#   scan_cache.d/<键>.<内容哈希>.json 分片：文件名带内容哈希，内容没变就不重写
#
# 清单最后原子替换，是唯一的提交点：采集器随时可能被 App 超时杀掉，分片写到一半也
# 不会出现「Codex 换了新值、定价记录还是旧的」这种跨键不一致（那会让成本被重复重算）。
# 不再被引用的旧分片过了宽限期才删：只读入口（数据面板等）可能还拿着上一份清单在读。
# 旧版单文件 scan_cache.json 仍能读，首次保存时迁过来；哪边更新以修改时间为准。
_SCAN_CACHE_TRANSIENT_KEYS = frozenset({"_dirty", "_keys"})
_SCAN_SHARD_MANIFEST = "manifest.json"
_SCAN_SHARD_GRACE = 120
# Claude、Codex 的缓存各有十几 MB，活跃时每轮都有一两个会话在变，整片重写一天要写几十 GB。
# 超过这个体量的工具缓存再按条目（会话文件路径）拆成固定数量的桶，各桶照样按内容哈希命名，
# 只重写变了的那几个桶；清单里这个工具记的是桶文件名列表。每个条目带着它在原字典里的位置，
# 读回时按位置排好：有的去重逻辑「先遇到的留下」，顺序必须和拆桶前一样。新增条目追加在末尾，
# 不挪动别的条目，只有删掉条目时后面的位置才整体前移（少见）。
_SCAN_SHARD_BUCKET_BYTES = 512 * 1024
_SCAN_SHARD_BUCKET_MIN_ENTRIES = 16
_SCAN_SHARD_BUCKETS = 256


def _scan_shard_dir():
    return os.path.splitext(_SCAN_CACHE_FILE)[0] + ".d"


def _scan_shard_name(key, payload):
    safe = re.sub(r"[^A-Za-z0-9_.-]", "_", key) or "_"
    return f"{safe}.{hashlib.sha1(payload).hexdigest()[:16]}.json"


def _scan_shard_payloads(key, value):
    """[(文件名, 内容)]：小的整片一个文件，大的按条目拆桶。"""
    def encode(data):
        return json.dumps(data, separators=(",", ":")).encode("utf-8")
    if isinstance(value, dict) and len(value) > _SCAN_SHARD_BUCKET_MIN_ENTRIES:
        import zlib
        buckets = {}
        for position, (item_key, item) in enumerate(value.items()):
            index = zlib.crc32(str(item_key).encode("utf-8")) % _SCAN_SHARD_BUCKETS
            buckets.setdefault(index, []).append([position, item_key, item])
        parts = [(index, encode({"items": bucket})) for index, bucket in sorted(buckets.items())]
        if sum(len(payload) for _, payload in parts) > _SCAN_SHARD_BUCKET_BYTES:
            return [(_scan_shard_name(f"{key}.b{index:03d}", payload), payload)
                    for index, payload in parts]
    payload = encode(value)
    return [(_scan_shard_name(key, payload), payload)]


def _read_scan_cache_file():
    """返回 (缓存, 是否需要重写)。清单与旧版单文件都在时取修改时间更新的那个。"""
    directory = _scan_shard_dir()
    manifest_path = os.path.join(directory, _SCAN_SHARD_MANIFEST)
    try:
        manifest_mtime = os.path.getmtime(manifest_path)
    except OSError:
        manifest_mtime = None
    try:
        legacy_mtime = os.path.getmtime(_SCAN_CACHE_FILE)
    except OSError:
        legacy_mtime = None
    if manifest_mtime is not None and (legacy_mtime is None or manifest_mtime >= legacy_mtime):
        with open(manifest_path, "r", encoding="utf-8") as f:
            manifest = json.load(f)
        cache = dict(manifest.get("meta") or {})
        damaged = False
        for key, names in (manifest.get("shards") or {}).items():
            try:
                if isinstance(names, list):
                    items = []
                    for name in names:
                        with open(os.path.join(directory, name), "r", encoding="utf-8") as f:
                            items.extend(json.load(f)["items"])
                    items.sort(key=lambda item: item[0])
                    value = {item_key: item for _, item_key, item in items}
                else:
                    with open(os.path.join(directory, names), "r", encoding="utf-8") as f:
                        value = json.load(f)
                cache[key] = value
            except (OSError, ValueError, TypeError, KeyError, IndexError):
                damaged = True  # 只丢这一个键（哪怕只坏了一个桶），下一轮重扫补上
        return cache, damaged
    with open(_SCAN_CACHE_FILE, "r", encoding="utf-8") as f:
        return json.load(f), True


def _write_sharded_scan_cache(cache):
    directory = _scan_shard_dir()
    os.makedirs(directory, mode=0o700, exist_ok=True)
    try:
        os.chmod(directory, 0o700)
    except OSError:
        pass

    def write(path, payload):
        fd, tmp = _tempfile.mkstemp(prefix=".tmp-", suffix=".json", dir=directory)
        try:
            with os.fdopen(fd, "wb") as f:
                f.write(payload)
            os.chmod(tmp, 0o600)
            os.replace(tmp, path)
        except Exception:
            try:
                os.unlink(tmp)
            except OSError:
                pass
            raise

    shards, meta = {}, {}
    for key, value in cache.items():
        if key in _SCAN_CACHE_TRANSIENT_KEYS:
            continue
        if not isinstance(value, (dict, list)):
            meta[key] = value
            continue
        names = []
        for name, payload in _scan_shard_payloads(key, value):
            path = os.path.join(directory, name)
            if not os.path.exists(path):
                write(path, payload)
            names.append(name)
        shards[key] = names if len(names) > 1 else names[0]
    write(os.path.join(directory, _SCAN_SHARD_MANIFEST),
          json.dumps({"format": 1, "shards": shards, "meta": meta},
                     separators=(",", ":")).encode("utf-8"))

    keep = {_SCAN_SHARD_MANIFEST}
    for names in shards.values():
        keep.update(names if isinstance(names, list) else [names])
    horizon = _time.time() - _SCAN_SHARD_GRACE
    for entry in os.scandir(directory):
        try:
            if entry.name not in keep and entry.stat().st_mtime < horizon:
                os.unlink(entry.path)
        except OSError:
            pass
    try:
        os.remove(_SCAN_CACHE_FILE)  # 已迁到分片
    except OSError:
        pass


def _remove_scan_cache_files():
    import shutil
    try:
        os.remove(_SCAN_CACHE_FILE)
    except OSError:
        pass
    shutil.rmtree(_scan_shard_dir(), ignore_errors=True)


def _load_scan_cache():
    _migrate_legacy_scan_cache()
    try:
        c, rewrite = _read_scan_cache_file()
        version = c.get("v")
        if version not in (_SCAN_CACHE_VERSION, _SCAN_CACHE_MIGRATABLE_VERSION):
            _remove_codex_event_cache_dir()
            return {"v": _SCAN_CACHE_VERSION, "_dirty": True}
        if version == _SCAN_CACHE_MIGRATABLE_VERSION:
            c["v"] = _SCAN_CACHE_VERSION
            c["_dirty"] = True
        else:
            c["_dirty"] = rewrite
        if c.get("_pricing_fingerprint") != _PRICING_FINGERPRINT:
            # Keep token caches intact. Claude/Codex reprice compact events in place;
            # other estimated-cost tools are recalculated from cached model totals.
            pending = set(c.get("_pricing_changed_models") or [])
            previous = c.get("_pricing_effective")
            multipliers = dict(c.get("_pricing_cost_multipliers") or {})
            if isinstance(previous, dict):
                for model in set(previous) | set(_PRICING_EFFECTIVE):
                    if previous.get(model) != _PRICING_EFFECTIVE.get(model):
                        pending.add(model)
            else:
                pending.update(_BUILTIN_REPRICE_MODELS)
                pending.update(_OFFICIAL_PRICING_DB)
                multipliers.update(_BUILTIN_REPRICE_MULTIPLIERS)
            previous_aliases = c.get("_pricing_aliases")
            if isinstance(previous_aliases, dict):
                for alias in set(previous_aliases) | set(_OV_ALIASES):
                    old_target = previous_aliases.get(alias)
                    new_target = _OV_ALIASES.get(alias)
                    if old_target != new_target:
                        pending.update(value for value in (alias, old_target, new_target) if value)
            c["_pricing_changed"] = True
            c["_pricing_changed_models"] = sorted(str(value) for value in pending)
            c["_pricing_cost_multipliers"] = multipliers
            c["_dirty"] = True
        c["_keys"] = {k for k in c if not k.startswith("_")}
        return c
    except Exception:
        _remove_codex_event_cache_dir()
        return {"v": _SCAN_CACHE_VERSION, "_dirty": True,
                "_pricing_fingerprint": _PRICING_FINGERPRINT,
                "_pricing_effective": _PRICING_EFFECTIVE,
                "_pricing_aliases": _OV_ALIASES}


def _save_scan_cache(cache):
    prev_keys = cache.pop("_keys", set())
    current_keys = {k for k in cache if not k.startswith("_")}
    dirty = cache.pop("_dirty", False) or current_keys != prev_keys
    if not dirty:
        return
    cache["v"] = _SCAN_CACHE_VERSION
    try:
        _write_sharded_scan_cache(cache)
    except Exception:
        pass


# ---------- 持久账本(来源快照 + 旧版每日高水位兼容) ----------
# 目的:CLI(如 Claude Code 默认 30 天清理)删除旧日志后,历史用量不再缩水。
# 已接入来源标识的扫描器保留每个来源的日快照，缺失来源与新增来源可同时累计。
# 仅有日汇总的旧数据保留无法归属的余额，不能反推升级前已丢失的调用明细。
# 独立于 scan cache 的版本机制,永不因解析器/缓存升级而失效。
_LEDGER_FILE = os.path.join(HOME, ".tokei", "ledger.json")
_LEDGER_VERSION = 1
_LEDGER_FIELDS = ("in", "out", "cr", "cw", "reason", "cached", "cost")


_LEDGER_CACHE = {"data": None, "dirty": False, "urgent": False}
# 只有今天的数变了时，距上次落盘不到这么久就先不写：今天的日志都还在，晚几分钟入账不丢数，
# 省得活跃时每 30 秒把整份账本（约 1 MB）重写一遍。历史天的变化、迁移照旧立刻写。
_LEDGER_TODAY_FLUSH_INTERVAL = 600


def _ledger_mark_dirty(days=None):
    _LEDGER_CACHE["dirty"] = True
    today = date.today().isoformat()
    if days is None or any(day != today for day in days):
        _LEDGER_CACHE["urgent"] = True


def _load_ledger():
    if _LEDGER_CACHE["data"] is not None:
        return _LEDGER_CACHE["data"]
    _LEDGER_CACHE["data"] = _load_ledger_from_disk()
    return _LEDGER_CACHE["data"]


def _load_ledger_from_disk():
    try:
        with open(_LEDGER_FILE, "r", encoding="utf-8") as f:
            ledger = json.load(f)
        if isinstance(ledger, dict) and ledger.get("v") == _LEDGER_VERSION:
            return ledger
    except (OSError, json.JSONDecodeError, ValueError):
        pass
    # 自愈:本地账本缺失/损坏时,从同步仓中本机快照的 _ledger 备份恢复
    try:
        cfg = _load_tokei_config() or {}
        device = (cfg.get("device_id") or "").strip()
        sync_dir = (cfg.get("sync_dir") or "").strip()
        if device and sync_dir:
            snap_path = os.path.join(os.path.expanduser(sync_dir), f"{device}.json")
            with open(snap_path, "r", encoding="utf-8") as f:
                backup = json.load(f).get("_ledger")
            if (isinstance(backup, dict) and backup.get("v") == _LEDGER_VERSION
                    and backup.get("tools")):
                _save_ledger(backup)
                return backup
    except Exception:
        pass
    return {"v": _LEDGER_VERSION, "tools": {}}


def ledger_flush():
    """把内存账本变更落盘:短锁内与磁盘最新状态做天级高水位合并后原子写。
    每轮扫描只调一次,替代此前每工具一次的 15 轮锁+读+写(性能回归根因)。"""
    if not _LEDGER_CACHE["dirty"] or _LEDGER_CACHE["data"] is None:
        return
    if not _LEDGER_CACHE.get("urgent") and _LEDGER_TODAY_FLUSH_INTERVAL > 0:
        try:
            if _time.time() - os.path.getmtime(_LEDGER_FILE) < _LEDGER_TODAY_FLUSH_INTERVAL:
                return
        except OSError:
            pass
    lock_fd = None
    try:
        os.makedirs(os.path.dirname(_LEDGER_FILE), mode=0o700, exist_ok=True)
        lock_fd = os.open(f"{_LEDGER_FILE}.lock", os.O_CREAT | os.O_RDWR, 0o600)
        _lock_file(lock_fd)
    except OSError:
        if lock_fd is not None:
            os.close(lock_fd)
        lock_fd = None
    try:
        fresh = _load_ledger_from_disk()
        memo = _LEDGER_CACHE["data"]
        for schema_key, schema_tool in _ledger_schema_keys():
            memo_schema = int(memo.get(schema_key, 0) or 0)
            if memo_schema > int(fresh.get(schema_key, 0) or 0):
                fresh.setdefault("tools", {})[schema_tool] = dict(
                    memo.get("tools", {}).get(schema_tool, {}))
                fresh[schema_key] = memo_schema
        for tool, days in memo.get("tools", {}).items():
            # Keep retired collectors' records on disk without merging their old schema.
            if tool not in _USAGE_LEDGER_TOOLS:
                continue
            stored = fresh["tools"].setdefault(tool, {})
            for dk, day in days.items():
                kept = stored.get(dk)
                if (tool == "codex" and kept
                        and _ledger_record_version(day) > _ledger_record_version(kept)):
                    # Reserve attribution upgrades may lower Codex totals. Replace the
                    # old mixed day before source merging can recreate its remainder.
                    stored[dk] = day
                elif day.get("_sources") is not None:
                    stored[dk] = _ledger_merge_sources(kept, day["_sources"], tool)
                    for key in ("projects", "sessions"):
                        if isinstance(day.get(key), list):
                            stored[dk][key] = sorted(set(stored[dk].get(key) or []) | set(day[key]))
                elif (tool == "opencode" and kept
                        and _ledger_token_sum(kept, tool) > _ledger_token_sum(day, tool)):
                    continue  # Preserve concurrent historical snapshots too.
                elif tool == "codex" and kept and "_sources" not in kept:
                    stored[dk] = _codex_legacy_day(day if _ledger_source_preferred(day, kept) else kept)
                elif (kept is None
                        or _ledger_record_version(day) > _ledger_record_version(kept)
                        or (_ledger_record_version(day) == _ledger_record_version(kept)
                            and _ledger_day_total(day) >= _ledger_day_total(kept))):
                    # 总量相同也写：模型名规范化、补上速度字段这类更新要能落盘，
                    # 不然对账每轮都认为这天变了
                    stored[dk] = day
        _save_ledger(fresh)
        _LEDGER_CACHE["data"] = fresh
        _LEDGER_CACHE["dirty"] = False
        _LEDGER_CACHE["urgent"] = False
    finally:
        if lock_fd is not None:
            try:
                _unlock_file(lock_fd)
            except OSError:
                pass
            os.close(lock_fd)


# _sources 保留多少天。
#
# 它记的是「当天这笔用量分别来自哪个会话」，只有当前扫描还能重新看到那些会话时
# 才需要——用来在会话贡献变化时替换而不是重复累加。更老的日子永远不会再被扫到，
# 明细只是每次 compute 都被递归遍历一遍再整份写回：实测 codex 的 _sources 占了
# 整个账本 1.56 MB 里的 1.2 MB，对应 _ledger_values 的 9.7 万次调用。
#
# 收拢只丢来源明细，当天的合计值原样保留；万一某天又出现在实时扫描里，
# _ledger_merge_sources 本来就有「没有 _sources 的老记录」那条 legacy 分支兜底。
_LEDGER_SOURCES_RETAIN_DAYS = 45


def _prune_ledger_sources(ledger, today=None):
    """把过了保留期的天的 _sources 收拢掉，合计值不动。返回是否有改动。"""
    today = today or date.today()
    cutoff = (today - timedelta(days=_LEDGER_SOURCES_RETAIN_DAYS)).isoformat()
    pruned = False
    for tool, days in (ledger.get("tools") or {}).items():
        if tool not in _USAGE_LEDGER_TOOLS or not isinstance(days, dict):
            continue
        for day_key, day in days.items():
            if day_key >= cutoff or not isinstance(day, dict):
                continue
            if day.pop("_sources", None) is not None:
                pruned = True
    return pruned


def _save_ledger(ledger):
    _prune_ledger_sources(ledger)
    tmp = None
    try:
        directory = os.path.dirname(_LEDGER_FILE)
        os.makedirs(directory, mode=0o700, exist_ok=True)
        fd, tmp = _tempfile.mkstemp(prefix=".ledger-", suffix=".json", dir=directory)
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(ledger, f, separators=(',', ':'))
        os.chmod(tmp, 0o600)
        os.replace(tmp, _LEDGER_FILE)
    except Exception:
        if tmp:
            try:
                os.unlink(tmp)
            except OSError:
                pass


def _ledger_day_total(day):
    """字段无关的当日体量:累加所有数值字段(cost/cost_cny 除外),适配任意工具的 day 结构。"""
    return sum(float(v) for k, v in day.items()
               if isinstance(v, (int, float)) and not isinstance(v, bool)
               and k not in ("cost", "cost_cny") and not k.startswith("_"))


# 这些工具的旧版本遇到没有公开价的模型会按 Opus 兜底价估美元，账本里存着这些
# 猜出来的成本（本机见过一个工具被多算四百美元）。迁一次，之后新记录本身就对。
# 2：不带厂商前缀的模型名改按名字到价目表里查价，v1 清零的行有了价就按价补回。
# 3：价目表里没有的沿用同一版本线上一个版本的价。
_UNPRICED_COST_SCHEMA = 3


def _reprice_unpriced_costs(day):
    """Replace outdated Pi estimates while preserving authoritative costs."""
    models = day.get("models")
    if isinstance(models, dict):
        for name, usage in models.items():
            if not isinstance(usage, dict):
                continue
            old = float(usage.get("cost", 0) or 0)
            price_id = _pricing_id(name)
            if not price_id:
                new = 0.0
            elif old > 0:
                continue
            else:
                p = _raw_price(price_id)
                out = usage.get("out", 0)
                new = (usage.get("in", 0) * p["in"] + out * p["out"]
                       + usage.get("cr", 0) * p["cache_read"]
                       + usage.get("cw", 0) * p["cache_write"]) / 1e6
            if new != old:
                usage["cost"] = new
                day["cost"] = max(float(day.get("cost", 0) or 0) + new - old, 0.0)
    for source in (day.get("_sources") or {}).values():
        if isinstance(source, dict):
            _reprice_unpriced_costs(source)


def _prepare_unpriced_cost_ledger(tool):
    ledger = _load_ledger()
    schema_key = f"{tool}_unpriced_schema"
    if ledger.get(schema_key) == _UNPRICED_COST_SCHEMA:
        return
    for day in ledger.setdefault("tools", {}).get(tool, {}).values():
        if isinstance(day, dict):
            _reprice_unpriced_costs(day)
    ledger[schema_key] = _UNPRICED_COST_SCHEMA
    _ledger_mark_dirty()


def _ledger_schema_keys():
    """需要整体迁移的工具账本：(schema 键, 工具)。迁移后的成本可能更低，
    落盘时不能被磁盘上的旧高水位合并回去。"""
    return [("pi_unpriced_schema", "pi")]


def _ledger_record_version(day):
    """Return the schema version for a persisted daily record.

    ``_cost_version`` is retained for existing collectors.  New parsers can use
    the broader ``_ledger_version`` when a deduplication or token-accounting
    change must replace an older high-water value, even when the new total is
    lower.
    """
    if not isinstance(day, dict):
        return 0
    value = day.get("_ledger_version", day.get("_cost_version", 0))
    return int(value) if isinstance(value, (int, float)) and not isinstance(value, bool) else 0


# 账本天的 token 口径:白名单直加字段。cached 不单独相加——所有记录 cached 的工具
# (codex/gemini)其 cached 均为 in 的子集,计完整 in 即已"含 cached",
# 再加一次会重复计数。est/calls/duration/tools/turns/sessions 等计数字段永远不算 token。
# Codex 的 reason 也是 out 子集，由 _ledger_token_sum 按工具排除。
_USAGE_LEDGER_TOOLS = ("claude", "codex", "codex_reserve", "gemini", "zcode",
                       "pi", "deepseek_harness", "opencode")
_LEDGER_TOKEN_FIELDS = ("in", "out", "cr", "cw", "reason", "thoughts")


def _ledger_token_sum(day, tool=None):
    tok = 0
    for field in _LEDGER_TOKEN_FIELDS:
        if tool in ("codex", "codex_reserve") and field == "reason":
            continue
        value = day.get(field)
        if isinstance(value, (int, float)) and not isinstance(value, bool):
            tok += int(value)
    return tok


def _ledger_perf_values(left, right, subtract=False):
    """账本里的 perf：逐模型把 o/g/n 和 TTFT 直方图直接相加（或相减），
    不走通用的逐键递归——每天每个来源都带一份直方图，递归是账本合并里最贵的一段。"""
    left = left if isinstance(left, dict) else {}
    right = right if isinstance(right, dict) else {}
    sign = -1 if subtract else 1
    result = {}
    for model in left.keys() | right.keys():
        a, b = left.get(model), right.get(model)
        a = a if isinstance(a, dict) else {}
        b = b if isinstance(b, dict) else {}
        stats = {}
        for field in ("o", "n"):
            value = int(a.get(field, 0) or 0) + sign * int(b.get(field, 0) or 0)
            stats[field] = max(value, 0)
        if "en" in a or "en" in b:
            stats["en"] = max(int(a.get("en", 0) or 0) + sign * int(b.get("en", 0) or 0), 0)
        stats["g"] = max(round(float(a.get("g", 0) or 0) + sign * float(b.get("g", 0) or 0), 3), 0.0)
        for key in ("th", "t"):
            hist_a, hist_b = a.get(key), b.get(key)
            if not hist_a and not hist_b:
                continue
            hist = dict(hist_a) if isinstance(hist_a, dict) else {}
            for bucket, count in (hist_b.items() if isinstance(hist_b, dict) else ()):
                hist[bucket] = hist.get(bucket, 0) + sign * count
            hist = {bucket: count for bucket, count in hist.items() if count > 0}
            if hist:
                stats[key] = hist
        result[model] = stats
    return result


def _ledger_values(left, right, subtract=False):
    """Combine JSON day counters, including model/hour details; never sum metadata."""
    result = {}
    for key in left.keys() | right.keys():
        if key == "_sources":
            continue
        a, b = left.get(key), right.get(key)
        if key == "perf":
            result[key] = _ledger_perf_values(a, b, subtract)
        elif isinstance(a, dict) or isinstance(b, dict):
            result[key] = _ledger_values(a if isinstance(a, dict) else {},
                                         b if isinstance(b, dict) else {}, subtract)
        elif key.startswith("_"):
            result[key] = max(a or 0, b or 0)
        elif isinstance(a, (int, float)) or isinstance(b, (int, float)):
            result[key] = max((a or 0) - (b or 0), 0) if subtract else (a or 0) + (b or 0)
        elif key == "hours":
            aa, bb = a or [0] * 24, b or [0] * 24
            result[key] = [max(x-y, 0) if subtract else x+y for x, y in zip(aa, bb)]
        elif isinstance(a, (list, set)) or isinstance(b, (list, set)):
            result[key] = sorted(set(a or []) - set(b or []) if subtract else set(a or []) | set(b or []))
        elif a is not None or b is not None:
            result[key] = a if subtract else b if b is not None else a
    return result


def _ledger_source_preferred(candidate, kept):
    if kept is None:
        return True
    revision = lambda value: (value.get("_accounting_version", 0), _ledger_record_version(value))
    return (revision(candidate) > revision(kept) or
            (revision(candidate) == revision(kept) and
             _ledger_day_total(candidate) >= _ledger_day_total(kept)))


def _codex_legacy_day(day):
    """Keep historical totals, but do not invent attribution for an old remainder."""
    day = dict(day)
    inp, out = day.get("in", 0), day.get("out", 0)
    day["cached"] = min(day.get("cached", 0), inp)
    day["reason"] = min(day.get("reason", 0), out)
    expected = {"in": inp - day["cached"], "out": out, "cr": day["cached"],
                "cw": 0, "reason": day["reason"], "cost": day.get("cost", 0)}
    models = day.get("models") or {}
    if any(sum(v.get(k, 0) for v in models.values()) != expected[k] for k in TOKEN_FIELDS):
        day["models"] = {"unknown": expected} if inp + out or expected["cost"] else {}
    hours = day.get("hours") or []
    if sum(hours) > inp + out:
        day["hours"] = [0] * 24  # Unreliable old hour allocation is explicitly absent.
    return day


def _ledger_merge_sources(kept, current, tool=None):
    """Retain absent sources and replace known sources, never max the whole day."""
    kept = kept or {}
    sources = dict(kept.get("_sources") or {})
    if "_sources" not in kept and kept:
        live = {}
        for snapshot in current.values():
            live = _ledger_values(live, snapshot)
        # v1 had no provenance. Preserve only its unattributed remainder, not
        # the whole old total plus all currently visible sessions.
        sources["legacy"] = _perf_drop_empty(_ledger_values(kept, live, subtract=True))
    for source, snapshot in current.items():
        authoritative_codex_source = (
            tool in ("codex", "codex_reserve")
            and snapshot.get("_accounting_version", 0) >= _CODEX_ACCOUNTING_VERSION
        )
        if authoritative_codex_source or _ledger_source_preferred(snapshot, sources.get(source)):
            sources[source] = snapshot
    # A fully reconstructed token remainder has no remaining token-priced cost.
    # This also repairs orphan USD from an earlier aggregate-to-CNY migration.
    if (tool == "deepseek_harness" and "legacy" in sources
            and current and any(day.get("cost_cny", 0) > 0 for day in current.values())
            and _ledger_token_sum(kept, tool) > 0
            and _ledger_token_sum(sources["legacy"], tool) == 0):
        legacy = sources["legacy"] = dict(sources["legacy"])
        legacy["cost"] = 0.0
        legacy["cost_cny"] = 0.0
        legacy["models"] = {}
    if tool == "codex" and "legacy" in sources:
        sources["legacy"] = _codex_legacy_day(sources["legacy"])
    result = {}
    for snapshot in sources.values():
        result = _ledger_values(result, snapshot)
    result["_sources"] = sources
    return result


def _ledger_file_sources(file_cache, identity_field=None, accounting_version=1):
    """Per-file contributions after scanner deduplication; logical IDs survive moves."""
    sources = {}
    for path, entry in file_cache.items():
        if not isinstance(entry, dict) or not entry.get("days"):
            continue
        identity = (identity_field(path, entry) if callable(identity_field) else
                    entry.get(identity_field) if identity_field else None)
        target = sources.setdefault(str(identity or path), {})
        for dk, day in entry["days"].items():
            target[dk] = _ledger_values(target.get(dk, {}), day)
            if dk in (entry.get("day_hours") or {}):
                target[dk]["hours"] = list(entry["day_hours"][dk])
            target[dk]["_accounting_version"] = accounting_version
    return sources


def _ledger_add_record_source(sources, identity, day_key, record, hour=None):
    days = sources.setdefault(str(identity), {})
    contribution = {
        field: record.get(field, 0)
        for field in (*TOKEN_FIELDS, "cost", "cost_cny", "credits")
    }
    if record.get("models"):
        contribution["models"] = record["models"]
    elif record.get("model"):
        contribution["models"] = {record["model"]: dict(contribution)}
    if isinstance(hour, int) and 0 <= hour < 24:
        contribution["hours"] = [0] * 24
        contribution["hours"][hour] = token_total(record)
    days[day_key] = _ledger_values(days.get(day_key, {}), contribution)


def _ledger_same(left, right, skip=()):
    """账本里同一天的两份值是否相同。浮点允许末位误差：来源「先减后加」会差一个 ulp，
    不能因此认为这天变了、把整份账本重写一遍。"""
    if isinstance(left, dict) and isinstance(right, dict):
        return all(_ledger_same(left.get(key), right.get(key))
                   for key in (left.keys() | right.keys()) if key not in skip)
    if (isinstance(left, float) or isinstance(right, float)) and \
            isinstance(left, (int, float)) and isinstance(right, (int, float)):
        return math.isclose(left, right, rel_tol=1e-9, abs_tol=1e-12)
    return left == right


def ledger_reconcile(tool, live_days, source_days=None):
    """对账:live_days={day: day_dict}(现存日志实时聚合,任意字段结构)。

    返回 {day: day_data} 的完整视图:
    - 实时值 >= 账本值的天:以实时为准,并把账本刷新到实时(高水位上移)
    - 实时值 < 账本值的天(日志被部分/全部清理):返回账本存档值
    - 账本独有的天(日志已整体消失):账本兜底
    天级整取整用,不做字段级混合,天然避免重复计数。
    纯内存操作;落盘由 compute() 末尾的 ledger_flush() 统一完成(锁内高水位合并)。"""
    ledger = _load_ledger()
    stored = ledger["tools"].setdefault(tool, {})
    dirty = False
    changed_days = set()
    merged = {}
    # 日志中偶发的坏时间戳(如 2024-01-08)不入账本,防止污染永久数据
    max_day = (date.today() + timedelta(days=1)).isoformat()
    # 过了保留期的天落盘时会裁掉 _sources，下一轮对账又加回来；只差这一项不算改动，
    # 否则这些天每轮都「变了」，账本每 30 秒整份重写一次
    source_cutoff = (date.today() - timedelta(days=_LEDGER_SOURCES_RETAIN_DAYS)).isoformat()
    if source_days is not None:
        by_day = {}
        for source, days in source_days.items():
            source_id = hashlib.sha256(str(source).encode()).hexdigest()
            for dk, day in days.items():
                by_day.setdefault(dk, {})[source_id] = _ledger_values({}, day)
        for dk in stored.keys() | live_days.keys() | by_day.keys():
            kept = stored.get(dk)
            current = by_day.get(dk, {})
            if not current:
                value = kept if kept is not None else live_days.get(dk, {})
                if tool == "codex" and kept:
                    value = (_ledger_merge_sources(kept, {}, tool) if "_sources" in kept
                             else _codex_legacy_day(kept))
                    if value != kept:
                        stored[dk] = value
                        dirty = True
                        changed_days.add(dk)
                merged[dk] = value
                continue
            kept_sources = kept.get("_sources") if isinstance(kept, dict) else None
            if isinstance(kept_sources, dict) and all(
                    kept_sources.get(source_id) == snapshot
                    for source_id, snapshot in current.items()):
                # 这一天的来源一个没变（通常只有今天在变）：合并结果就是账本里那份，
                # 不必每轮把每一天的所有来源重新相加
                value = dict(kept)
            else:
                value = _ledger_merge_sources(kept, current, tool)
            # Preserve non-counter attribution supplied by the scanner.
            for key in ("projects", "sessions"):
                live = live_days.get(dk, {}).get(key)
                if isinstance(live, (list, set)):
                    value[key] = sorted(set(value.get(key) or []) | set(live))
            merged[dk] = value
            if "2025-01-01" <= dk <= max_day and kept != value:
                old_day = kept is not None and dk < source_cutoff and "_sources" not in kept
                if kept is not None and _ledger_same(kept, value, ("_sources",) if old_day else ()):
                    continue
                stored[dk] = value
                dirty = True
                changed_days.add(dk)
        if dirty:
            _ledger_mark_dirty(changed_days)
        return merged
    for dk, live in live_days.items():
        kept = stored.get(dk)
        kept_version = _ledger_record_version(kept)
        live_version = _ledger_record_version(live)
        # An aggregate OpenCode day cannot distinguish repricing from deleted
        # logs. Keep its historical snapshot until the full token total returns.
        if (tool == "opencode" and kept
                and _ledger_token_sum(kept, tool) > _ledger_token_sum(live, tool)):
            merged[dk] = kept
            continue
        if (kept and kept_version > live_version
                or (kept and kept_version == live_version
                    and _ledger_day_total(kept) > _ledger_day_total(live))):
            merged[dk] = kept
        else:
            merged[dk] = live
            if not ("2025-01-01" <= dk <= max_day):
                continue
            snapshot = {k: v for k, v in live.items()
                        if not isinstance(v, set)}
            if kept is None or not _ledger_same(kept, snapshot):
                stored[dk] = snapshot
                dirty = True
                changed_days.add(dk)
    for dk, kept in stored.items():
        if dk not in merged:
            merged[dk] = kept          # 日志已整体消失的天:账本兜底
    if dirty:
        _ledger_mark_dirty(changed_days)
    return merged


def ledger_touch(tool):
    """确保账本 tools 中存在该工具的键(暂无数据时写空占位),标记 scanner 已接入。"""
    try:
        ledger = _load_ledger()
        if tool not in ledger.get("tools", {}):
            ledger.setdefault("tools", {})[tool] = {}
            _ledger_mark_dirty()
    except Exception:
        pass


def _with_scan_cache_lock(fn):
    def locked(*args, **kwargs):
        lock_path = f"{_SCAN_CACHE_FILE}.lock"
        lock_dir = os.path.dirname(lock_path)
        if lock_dir:
            os.makedirs(lock_dir, exist_ok=True)
        lock_fd = os.open(lock_path, os.O_WRONLY | os.O_CREAT, 0o600)
        try:
            try:
                _lock_file(lock_fd)
            except OSError:
                return fn(*args, **kwargs)  # 拿不到锁也照常执行，与没有平台锁时一致
            try:
                return fn(*args, **kwargs)
            finally:
                _unlock_file(lock_fd)
        finally:
            os.close(lock_fd)
    return locked


def _cache_dashboard_days(cache, key, days):
    def serializable(value):
        if isinstance(value, dict):
            return {str(k): serializable(v) for k, v in value.items()}
        if isinstance(value, set):
            return sorted(serializable(v) for v in value)
        if isinstance(value, (list, tuple)):
            return [serializable(v) for v in value]
        return value

    payload = serializable(days if isinstance(days, dict) else {})
    if cache.get(key) != payload:
        cache[key] = payload
        cache["_dirty"] = True


def _empty_claude():
    ranges = {k: {"in": 0, "out": 0, "cr": 0, "cw": 0, "cost": 0.0,
                  "models": {}, "sessions": set()} for k in RANGE_KEYS}
    return {"ranges": ranges, "cur": {"in": 0, "out": 0, "cr": 0, "cw": 0, "name": "-"}}


def _empty_codex():
    def _blank():
        return {k: {"in": 0, "cached": 0, "out": 0, "reason": 0,
                    "cost": 0.0, "sessions": set(), "models": {}} for k in RANGE_KEYS}
    return {"ranges": _blank(), "reserve_ranges": _blank(),
            "reserve_quota": None, "limits": None, "plan": None,
            "limits_updated": None, "limits_consumed": None}


def _empty_gemini():
    ranges = {k: {"in": 0, "out": 0, "cached": 0, "thoughts": 0,
                  "cost": 0.0, "models": {}, "sessions": set()} for k in RANGE_KEYS}
    return {"ranges": ranges, "days": {}}


def _empty_token_bucket():
    return {"in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0,
            "cost": 0.0, "credits": 0.0, "sessions": set(), "models": {}}


def _empty_token_day():
    return {"in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0,
            "cost": 0.0, "credits": 0.0, "models": {}, "hours": [0] * 24}


def _empty_token_ranges():
    return {k: _empty_token_bucket() for k in RANGE_KEYS}


def _empty_opencode():
    return {"ranges": _empty_token_ranges()}


def _empty_pi():
    return _empty_opencode()


def _empty_deepseek_harness():
    return _empty_opencode()


def _empty_zcode():
    return _empty_opencode()


def token_total(day):
    return sum(day.get(k, 0) for k in TOKEN_FIELDS)


def _sqlite_ro_uri(path):
    return Path(path).resolve().as_uri() + "?mode=ro"


def _sqlite_open_readonly(path, timeout=5.0, module=None):
    """只读打开 SQLite 库，WAL 库被写方 checkpoint 清掉侧车后仍可打开。

    工具干净退出（如 ZCode）会 checkpoint 并删除 -wal/-shm 侧车，但主库文件头仍是
    WAL 模式，mode=ro 连接重建 wal-index 需要写权限，会直接 OperationalError。
    此时主库文件已包含全部已提交行，降级 immutable=1 绕过 wal-index 即可打开；
    侧车仍存在且非空时保持普通只读连接——immutable 会忽略 WAL，读到旧数据。
    """
    module = module or sqlite3
    try:
        conn = module.connect(_sqlite_ro_uri(path), uri=True, timeout=timeout)
        conn.execute("SELECT 1")
        return conn
    except module.OperationalError:
        try:
            has_pending_wal = os.path.getsize(str(path) + "-wal") > 0
        except OSError:
            has_pending_wal = False
        if has_pending_wal:
            raise
        conn = module.connect(_sqlite_ro_uri(path) + "&immutable=1", uri=True, timeout=timeout)
        conn.execute("SELECT 1")
        return conn


def _sqlite_signature(path):
    parts = []
    # SHM 的 mtime 会被只读 SQLite 连接更新，不能作为数据变化信号。
    for candidate in (path, path + "-wal"):
        try:
            stat = os.stat(candidate)
        except OSError:
            continue
        parts.append(f"{candidate}:{stat.st_mtime_ns}:{stat.st_size}")
    return "|".join(parts) or None


def _iter_cached_token_days(tool_cache):
    for entry in tool_cache.values():
        if not isinstance(entry, dict):
            continue
        for day_key, day in entry.get("days", {}).items():
            if isinstance(day, dict):
                yield day_key, day
        day = entry.get("day")
        if isinstance(day, dict) and day.get("date"):
            yield day["date"], day


# ---------- 平均输出速度 / TTFT 中位数 ----------
# 每个请求一个样本：输出 token、生成秒数、TTFT（拿得到才有）。按「天 × 模型」累加进
# day["perf"]，跟着按会话合并和账本一起走——_ledger_values 对嵌套字典逐项相加，正好是对的。
# 生成秒数：拿得到首字时间就从首字算到输出结束（纯生成），拿不到就从请求开始算（端到端）。
# 平均输出速度 = 输出 token 总数 ÷ 生成总秒数，存累加值 o/g/n，合并后再相除，是精确的。
# TTFT 有长尾（排队、压缩上下文能等上几十秒），平均值会被少数请求拉高，所以取中位数：
# 存成按 5% 等比分桶的直方图 "th"，桶内插值得到近似中位数，跨天、跨设备可直接相加。
_PERF_MIN_OUTPUT = 20       # 输出太少的请求，时间基本都花在网络和排队上，速度没有意义
_PERF_MAX_TPS = 3000.0      # 比这还快说明时间戳不可信
_PERF_MAX_SECONDS = 1800.0  # 单个请求超过半小时，多半是中途挂起或时间戳错位
_PERF_MAX_TTFT = 120.0
_PERF_TTFT_BASE = 0.05      # 第 0 桶是 [0, 0.05)，第 k 桶是 [0.05×1.05^(k-1), 0.05×1.05^k)
_PERF_TTFT_RATIO = 1.05
# 早期缓存和账本里 TTFT 存的是粗分桶 "t"，按桶中点折进细分桶；对应日志重读后就换成精确值
_PERF_LEGACY_TTFT_EDGES = (0.2, 0.4, 0.6, 0.8, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0, 3.5, 4.0,
                           5.0, 6.0, 8.0, 10.0, 15.0, 20.0, 30.0, 45.0, 60.0, 120.0)


def _perf_ttft_bucket(seconds):
    import math
    if seconds < _PERF_TTFT_BASE:
        return 0
    return int(math.floor(math.log(seconds / _PERF_TTFT_BASE) / math.log(_PERF_TTFT_RATIO))) + 1


def _perf_ttft_bounds(bucket):
    if bucket <= 0:
        return 0.0, _PERF_TTFT_BASE
    return (_PERF_TTFT_BASE * _PERF_TTFT_RATIO ** (bucket - 1),
            _PERF_TTFT_BASE * _PERF_TTFT_RATIO ** bucket)


def _perf_add(perf, model, out_tokens, gen_seconds, ttft_seconds=None, *, includes_wait=False):
    try:
        out = int(out_tokens or 0)
        gen = float(gen_seconds or 0)
    except (TypeError, ValueError, OverflowError):
        return False
    if out < _PERF_MIN_OUTPUT or not 0.2 < gen <= _PERF_MAX_SECONDS or out / gen > _PERF_MAX_TPS:
        return False
    stats = perf.setdefault(model or "unknown", {"o": 0, "g": 0.0, "n": 0})
    stats["o"] += out
    stats["g"] = round(stats["g"] + gen, 3)
    stats["n"] += 1
    if includes_wait:
        stats["en"] = stats.get("en", 0) + 1
    try:
        ttft = float(ttft_seconds) if ttft_seconds is not None else None
    except (TypeError, ValueError):
        ttft = None
    if ttft is not None and 0 <= ttft <= _PERF_MAX_TTFT:
        hist = stats.setdefault("th", {})
        bucket = str(_perf_ttft_bucket(ttft))
        hist[bucket] = hist.get(bucket, 0) + 1
    return True


def _perf_merge(dst, src):
    for model, stats in (src or {}).items():
        if not isinstance(stats, dict):
            continue
        target = dst.setdefault(model, {"o": 0, "g": 0.0, "n": 0})
        target["o"] += int(stats.get("o", 0) or 0)
        target["g"] = round(target["g"] + float(stats.get("g", 0) or 0), 3)
        target["n"] += int(stats.get("n", 0) or 0)
        if stats.get("en"):
            target["en"] = int(target.get("en", 0) or 0) + int(stats["en"])
        for key in ("th", "t"):
            for bucket, count in (stats.get(key) or {}).items():
                hist = target.setdefault(key, {})
                hist[bucket] = hist.get(bucket, 0) + count
    return dst


def _perf_drop_empty(day):
    """账本里「旧记录减去现有日志」得到的余量：请求数减到 0 的速度统计没有意义，去掉。"""
    perf = day.get("perf") if isinstance(day, dict) else None
    if isinstance(perf, dict):
        kept = {model: stats for model, stats in perf.items()
                if isinstance(stats, dict) and int(stats.get("n", 0) or 0) > 0}
        if kept:
            day["perf"] = kept
        else:
            day.pop("perf", None)
    return day


def _perf_ttft_histogram(stats):
    """细分桶直方图；旧的粗分桶按桶中点折进来，但 TTFT 样本数不会超过请求数。"""
    hist = {int(bucket): int(count or 0) for bucket, count in (stats.get("th") or {}).items()
            if int(count or 0) > 0}
    room = int(stats.get("n", 0) or 0) - sum(hist.values())
    edges = _PERF_LEGACY_TTFT_EDGES
    for bucket, count in sorted((stats.get("t") or {}).items(), key=lambda item: int(item[0])):
        count = min(int(count or 0), room)
        if count <= 0:
            continue
        index = int(bucket)
        low = edges[index - 1] if 0 < index <= len(edges) else 0.0
        fine = _perf_ttft_bucket((low + edges[min(index, len(edges) - 1)]) / 2)
        hist[fine] = hist.get(fine, 0) + count
        room -= count
    return hist


def _perf_ttft_median(hist):
    buckets = sorted((bucket, count) for bucket, count in hist.items() if count > 0)
    total = sum(count for _, count in buckets)
    if not total:
        return None

    def at_rank(rank):
        seen = 0
        for bucket, count in buckets:
            if seen + count >= rank:
                low, high = _perf_ttft_bounds(bucket)
                return low + (high - low) * ((rank - seen - 0.5) / count)
            seen += count

    # Even sample counts need both middle observations, including when they
    # fall in different buckets. Odd counts use the same rank twice.
    return round((at_rank((total + 1) // 2) + at_rank((total + 2) // 2)) / 2, 2)


def _perf_summary(perf, name=None):
    """{"tps", "ttft", "n", "o", "g", "tn", "th", "models": {显示名: {...}}}；没有样本时为 None。

    tps 是平均输出速度，ttft 是 TTFT 中位数；o/g/th 是算出它们的累加值，App 合并多台设备时用。
    每个模型的名字要和这个工具的模型行一致：默认按 _format_token_models 的归并与标准名；
    模型行直接用原始名起名的（Claude、Gemini）传 name=nice_model。"""
    if name is None:
        # 和模型行同一套归并与标准名，名字才对得上（App 匹配时再忽略大小写和标点）
        representatives = _model_merge_representatives(perf or {})
        name = lambda model: nice_model(_model_identity_id(representatives.get(model, model))
                                        or representatives.get(model, model))
    total, by_name = {}, {}
    for model, stats in (perf or {}).items():
        _perf_merge(total, {"*": stats})
        _perf_merge(by_name, {name(model): stats})

    def one(stats):
        if not stats or not stats.get("g"):
            return None
        hist = _perf_ttft_histogram(stats)
        return {"tps": round(stats["o"] / stats["g"], 1), "ttft": _perf_ttft_median(hist),
                "n": stats["n"], "o": stats["o"], "g": round(stats["g"], 3),
                "tn": sum(hist.values()), "th": {str(bucket): hist[bucket] for bucket in sorted(hist)},
                "en": min(int(stats.get("en", 0) or 0), stats["n"])}

    overall = one(total.get("*"))
    if not overall:
        return None
    overall["models"] = {model: value for model, value in
                         ((model, one(stats)) for model, stats in by_name.items()) if value}
    return overall


def _add_model_usage(models, model, inp=0, out=0, cr=0, cw=0, reason=0,
                     cost=0.0, credits=0.0, cost_cny=0.0):
    if not model:
        return
    mm = models.setdefault(model, {"in": 0, "out": 0, "cr": 0, "cw": 0,
                                    "reason": 0, "cost": 0.0, "credits": 0.0,
                                    "cost_cny": 0.0})
    mm["in"] += int(inp or 0); mm["out"] += int(out or 0)
    mm["cr"] += int(cr or 0); mm["cw"] += int(cw or 0); mm["reason"] += int(reason or 0)
    mm["cost"] += float(cost or 0)
    mm["credits"] = float(mm.get("credits", 0) or 0) + float(credits or 0)
    mm["cost_cny"] = mm.get("cost_cny", 0.0) + float(cost_cny or 0)


def _add_token_usage(target, inp=0, out=0, cr=0, cw=0, reason=0, cost=0.0,
                     model=None, credits=0.0, cost_cny=0.0):
    target["in"] += int(inp or 0); target["out"] += int(out or 0)
    target["cr"] += int(cr or 0); target["cw"] += int(cw or 0); target["reason"] += int(reason or 0)
    target["cost"] += float(cost or 0)
    target["credits"] = float(target.get("credits", 0.0) or 0.0) + float(credits or 0)
    target["cost_cny"] = target.get("cost_cny", 0.0) + float(cost_cny or 0)
    _add_model_usage(target.get("models", {}), model, inp, out, cr, cw, reason, cost,
                     credits=credits, cost_cny=cost_cny)


def _merge_token_day(bucket, day, session=None):
    if session is not None:
        bucket["sessions"].add(session)
    _add_token_usage(bucket, day.get("in", 0), day.get("out", 0), day.get("cr", 0),
                     day.get("cw", 0), day.get("reason", 0), day.get("cost", 0),
                     credits=day.get("credits", 0), cost_cny=day.get("cost_cny", 0))
    if day.get("perf"):
        _perf_merge(bucket.setdefault("perf", {}), day["perf"])
    for model, mv in day.get("models", {}).items():
        _add_model_usage(bucket["models"], model, mv.get("in", 0), mv.get("out", 0),
                         mv.get("cr", 0), mv.get("cw", 0), mv.get("reason", 0),
                         mv.get("cost", 0), credits=mv.get("credits", 0),
                         cost_cny=mv.get("cost_cny", 0))


def _merge_live_token_day(agg, day):
    """跨文件合并同日数据(token 字段/models/hours,均 JSON 兼容),用作 ledger 的 live_days。"""
    _add_token_usage(agg, day.get("in", 0), day.get("out", 0), day.get("cr", 0),
                     day.get("cw", 0), day.get("reason", 0), day.get("cost", 0),
                     credits=day.get("credits", 0), cost_cny=day.get("cost_cny", 0))
    if day.get("perf"):
        _perf_merge(agg.setdefault("perf", {}), day["perf"])
    for model, mv in (day.get("models") or {}).items():
        _add_model_usage(agg["models"], model, mv.get("in", 0), mv.get("out", 0),
                         mv.get("cr", 0), mv.get("cw", 0), mv.get("reason", 0),
                         mv.get("cost", 0), credits=mv.get("credits", 0),
                         cost_cny=mv.get("cost_cny", 0))
    hours = day.get("hours")
    if isinstance(hours, list):
        agg_hours = agg.setdefault("hours", [0] * 24)
        for hour, amount in enumerate(hours[:24]):
            agg_hours[hour] += amount


def _format_token_models(models, include_prices=True, price_model=None):
    # Raw log aliases can resolve to the same SwiftUI row ID. Merge before
    # sorting, preserving accumulated costs rather than repricing usage.
    # price_model：该工具算成本时实际用的查价规则。给了就按它展示单价，
    # 这样没有公开价、按别的模型估算的行也能看到是按什么价算的（pref）。
    # 先把同一模型的不同写法（裸名 / 带 provider、大小写、「.」与「-」）合成一行
    canonical_models = {}
    for model, usage in _merge_model_identities(models).items():
        model_id = _model_identity_id(model)
        merged = canonical_models.setdefault(model_id, {})
        for field in ("in", "out", "cr", "cw", "reason", "cost", "cost_cny", "credits"):
            merged[field] = merged.get(field, 0) + usage.get(field, 0)
    result = []
    sort_key = (lambda kv: -kv[1].get("cost", 0)) if include_prices else (
        lambda kv: -token_total(kv[1]))
    for model_id, v in sorted(canonical_models.items(), key=sort_key):
        if not include_prices:
            price_id = None
        elif price_model is not None:
            price_id = price_model(model_id) if model_id else None
            price_id = _pricing_id(price_id) or price_id
        else:
            price_id = _pricing_id(model_id) if model_id else None
        p = _raw_price(price_id) if price_id else {
            "in": 0.0, "out": 0.0, "cache_read": 0.0, "cache_write": 0.0}
        # 单价不是这个模型自己的（查不到公开价，按别的模型估算）时注明参照
        estimated_from = (nice_model(price_id)
                          if price_id and _model_identity_id(price_id) != model_id else None)
        result.append({"model_id": model_id, "name": nice_model(model_id),
                       "in": v.get("in", 0), "out": v.get("out", 0),
                        "cr": v.get("cr", 0), "cw": v.get("cw", 0), "reason": v.get("reason", 0),
                        "cost": v.get("cost", 0), "cost_cny": v.get("cost_cny", 0),
                        "credits": v.get("credits", 0),
                        "pin": 0 if v.get("cost_cny") else p["in"],
                        "pout": 0 if v.get("cost_cny") else p["out"],
                        "pcr": 0 if v.get("cost_cny") else p["cache_read"],
                        "pref": None if v.get("cost_cny") else estimated_from})
    return result


def _safe_scan(name, fn, fallback, errors):
    try:
        return fn()
    except Exception as e:
        errors[name] = f"{type(e).__name__}: {e}"
        return fallback()


# ---------- Claude Code ----------
# Claude Code 的网页搜索按 $10 / 1,000 次计费。
_CLAUDE_WEB_SEARCH_USD = 0.01


def _claude_event_cost(event):
    model = event.get("model")
    p = price_for(model)
    inp = int(event.get("in", 0) or 0)
    out = int(event.get("out", 0) or 0)
    cr = int(event.get("cr", 0) or 0)
    cw = int(event.get("cw", 0) or 0)
    w5 = event.get("cw5")
    w1 = event.get("cw1")
    if w5 is None and w1 is None:
        write_cost = cw / 1e6 * p["write5m"]
    else:
        write_cost = (int(w5 or 0) / 1e6 * p["write5m"]
                      + int(w1 or 0) / 1e6 * p["write1h"])
    cost = (inp / 1e6 * p["in"] + out / 1e6 * p["out"]
            + cr / 1e6 * p["cache_read"] + write_cost)
    tier = _CLAUDE_LONG_PROMPT_TIERS.get(_resolve_id(model))
    if tier and not event.get("side") and inp + cr + cw > tier[0]:
        cost *= tier[1]
    if event.get("fast") is True:
        cost *= _CLAUDE_FAST_PRICE_MULTIPLIERS.get(_model_identity_id(model), 1.0)
    return cost + int(event.get("ws") or 0) * _CLAUDE_WEB_SEARCH_USD


def _reprice_claude_events(file_cache, changed_models):
    changed = False
    for entry in file_cache.values():
        if not _cached_entry_has_pricing_change(entry, changed_models):
            continue
        for event in entry.get("events", []):
            if not isinstance(event, dict):
                continue
            cost = _claude_event_cost(event)
            if not math.isclose(float(event.get("cost", 0) or 0), cost,
                                rel_tol=0.0, abs_tol=1e-12):
                event["cost"] = cost
                changed = True
    return changed


def _claude_event_total(event):
    return sum(int(event.get(key, 0) or 0) for key in ("in", "out", "cr", "cw"))


def _prefer_claude_event(candidate, existing):
    candidate_sidechain = bool(candidate.get("sidechain"))
    existing_sidechain = bool(existing.get("sidechain"))
    if candidate_sidechain != existing_sidechain:
        return existing_sidechain
    candidate_total = _claude_event_total(candidate)
    existing_total = _claude_event_total(existing)
    if candidate_total != existing_total:
        return candidate_total > existing_total
    candidate_cost = float(candidate.get("cost", 0) or 0)
    existing_cost = float(existing.get("cost", 0) or 0)
    if candidate_cost != existing_cost:
        return candidate_cost > existing_cost
    return candidate.get("wf", 0) > existing.get("wf", 0)


def _dedupe_claude_events(file_events):
    selected = []
    exact = {}
    by_message = {}

    for source, event in file_events:
        message_id = event.get("mid")
        request_id = event.get("request_id")
        index = None
        exact_key = None
        if message_id:
            exact_key = ("message", message_id, request_id)
            index = exact.get(exact_key)
            if index is None:
                for candidate_index in by_message.get(message_id, []):
                    existing = selected[candidate_index][1]
                    if event.get("sidechain") or existing.get("sidechain"):
                        index = candidate_index
                        break
        elif event.get("event_id"):
            exact_key = ("event", event["event_id"])
            index = exact.get(exact_key)

        if index is not None:
            if _prefer_claude_event(event, selected[index][1]):
                selected[index] = (source, event)
                if exact_key is not None:
                    exact[exact_key] = index
            continue

        index = len(selected)
        selected.append((source, event))
        if exact_key is not None:
            exact[exact_key] = index
        if message_id:
            by_message.setdefault(message_id, []).append(index)
    return selected


_CLAUDE_SIDE_FIELDS = ("in", "out", "cr", "cw", "cw5", "cw1", "ws")
_CLAUDE_ACCOUNTING_VERSION = 2


def _claude_normalize_cost_usage(usage):
    """把 cost-state 的 modelUsage 按基础模型名合并（如 claude-opus-5-5[1m] → claude-opus-5-5）。"""
    merged = {}
    for raw_model, u in (usage or {}).items():
        if not isinstance(u, dict):
            continue
        model = _claude_base_model(raw_model) or raw_model
        cur = merged.get(model)
        if cur is None:
            merged[model] = dict(u)
        else:
            for key in _CLAUDE_SIDE_FIELDS:
                cur[key] = int(cur.get(key, 0) or 0) + int(u.get(key, 0) or 0)
            if "cost_usd" in cur and "cost_usd" in u:
                cur["cost_usd"] = cur["cost_usd"] + u["cost_usd"]
            else:
                cur.pop("cost_usd", None)
    return merged


def _claude_cost_usage_total(usage):
    return sum(
        int((u or {}).get(key, 0) or 0)
        for u in (usage or {}).values()
        for key in ("in", "out", "cr", "cw")
    )


def _claude_usage_le(before, after):
    return all(
        int((after.get(model) or {}).get(key, 0) or 0) >= int(u.get(key, 0) or 0)
        for model, u in before.items()
        for key in _CLAUDE_SIDE_FIELDS
    )


def _claude_event_dedup_key(event):
    mid = event.get("mid")
    if mid:
        return ("message", mid, event.get("request_id"))
    event_id = event.get("event_id")
    if event_id:
        return ("event", event_id)
    return None


def _claude_subagent_parent(path):
    """<项目>/<会话ID>/subagents/agent-*.jsonl → <项目>/<会话ID>.jsonl；不是子代理文件返回 None。"""
    folder = os.path.dirname(path)
    if os.path.basename(folder) != "subagents":
        return None
    return os.path.dirname(folder) + ".jsonl"


def _claude_inherited_cost_states(file_cache, subs):
    """识别跨文件续接会话：新日志沿用原会话 startTime 且首条非空 cost-state 延续原会话累计值时，
    返回 {新文件路径: (续接前快照, 续接前时刻, 已被原快照覆盖的消息去重键集合)}。"""
    records = {}
    by_start = {}
    for path, entry in file_cache.items():
        if not isinstance(entry, dict):
            continue
        states = sorted((s for s in entry.get("costs") or [] if isinstance(s, dict)),
                        key=lambda s: s.get("line", 0))
        if not states:
            continue
        own = [e for e in entry.get("events", []) if isinstance(e, dict)]
        keys = set()
        earliest = None
        for e in own:
            key = _claude_event_dedup_key(e)
            if key is not None:
                keys.add(key)
            dt = parse_ts(e.get("timestamp", ""))
            if dt is not None:
                ts = dt.timestamp()
                earliest = ts if earliest is None else min(earliest, ts)
        norm_states = []
        for s in states:
            usage = _claude_normalize_cost_usage(s.get("usage"))
            st = s.get("start_time")
            norm_states.append((s, usage, st))
            if isinstance(st, int) and not isinstance(st, bool) and st > 0:
                by_start.setdefault(st, set()).add(path)
        records[path] = {"states": norm_states, "own": own, "keys": keys,
                         "earliest": earliest, "dir": os.path.dirname(path)}

    inherited = {}
    for path, rec in records.items():
        first = next(((s, u, st) for s, u, st in rec["states"] if u), None)
        if first is None:
            continue
        first_state, first_usage, start_time = first
        if not (isinstance(start_time, int) and not isinstance(start_time, bool) and start_time > 0):
            continue
        siblings = by_start.get(start_time)
        if not siblings or len(siblings) < 2:
            continue
        first_at = first_state.get("at")
        first_tot = _claude_cost_usage_total(first_usage)
        best = None
        predecessors = []
        for other_path in siblings:
            if other_path == path:
                continue
            other = records[other_path]
            if other["dir"] != rec["dir"] and not (rec["keys"] & other["keys"]):
                continue
            for cand_state, cand_usage, cand_st in other["states"]:
                if cand_st != start_time:
                    continue
                if not any(int(u.get(k, 0) or 0) > 0
                           for u in cand_usage.values() for k in _CLAUDE_SIDE_FIELDS):
                    continue
                if not _claude_usage_le(cand_usage, first_usage):
                    continue
                cand_at = cand_state.get("at")
                if cand_at is not None and first_at is not None and cand_at > first_at:
                    continue
                cand_tot = _claude_cost_usage_total(cand_usage)
                strictly_before = (
                    cand_tot < first_tot
                    or (cand_at is not None and first_at is not None and cand_at < first_at)
                    or (cand_tot == first_tot and (
                        other["earliest"] if other["earliest"] is not None else math.inf, other_path
                    ) < (
                        rec["earliest"] if rec["earliest"] is not None else math.inf, path
                    ))
                )
                if not strictly_before:
                    continue
                rank = (cand_tot, cand_at if cand_at is not None else -math.inf,
                        -(other["earliest"] or 0.0), other_path)
                predecessors.append((other_path, cand_state, cand_tot))
                if best is None or rank > best[0]:
                    best = (rank, other_path, cand_state, cand_usage)
        if best is None:
            continue
        best_tot, _, _, _ = best[0]
        _, _, best_state, best_usage = best
        covered_keys = set()
        for pred_path, pred_state, pred_tot in predecessors:
            if pred_tot > best_tot:
                continue
            pred_line = pred_state.get("line", 0)
            pred_at = pred_state.get("at")
            for e in records[pred_path]["own"]:
                if e.get("line", 0) < pred_line:
                    key = _claude_event_dedup_key(e)
                    if key is not None:
                        covered_keys.add(key)
            if pred_at is not None:
                for e in subs.get(pred_path, ()):
                    dt = parse_ts(e.get("timestamp", ""))
                    if dt is not None and dt.timestamp() <= pred_at:
                        key = _claude_event_dedup_key(e)
                        if key is not None:
                            covered_keys.add(key)
        inherited[path] = (best_usage, best_state.get("at"), covered_keys)
    return inherited


def _claude_side_events(path, entry, sub_events=(), initial_base=None,
                        initial_at=None, inherited_keys=None):
    """把会话的 cost-state 行换算成侧调用事件。

    Claude Code 只把主对话的回复写成 assistant 消息。Haiku 替主模型搜索、读网页，主模型压缩上下文
    这类调用不落成消息，用量只出现在会话结束时写的 cost-state 行里：按模型累计，续聊时从上一行恢复后
    接着累加。逐段计算：本段增量 = 这一行 − 上一行（有数回落说明没有恢复、重新计数，整行就是本段），
    减去本段里已经按消息记过的用量（含同会话子代理文件里同一时段的消息），剩下的记成一条侧调用事件，
    时间取本段最后读到的时刻。账本沿用同一份日志的来源标识，重扫不会重复入账。"""
    states = sorted((s for s in entry.get("costs") or [] if isinstance(s, dict)),
                    key=lambda s: s.get("line", 0))
    if not states:
        return []
    own = [e for e in entry.get("events", []) if isinstance(e, dict)]
    timed_subs = []
    for e in sub_events:
        dt = parse_ts(e.get("timestamp", ""))
        if dt is not None:
            timed_subs.append((dt.timestamp(), e))
    name = os.path.basename(path)
    result = []
    prev = _claude_normalize_cost_usage(initial_base) if initial_base else {}
    prev_line, prev_at = 0, initial_at
    skip_keys = set(inherited_keys) if inherited_keys else set()
    for state in states:
        line, at = state.get("line", 0), state.get("at")
        usage = _claude_normalize_cost_usage(state.get("usage"))
        if not usage and prev_line == 0 and prev:
            continue
        restart = any(
            int((usage.get(model) or {}).get(key, 0)) < int(before.get(key, 0))
            for model, before in prev.items() for key in _CLAUDE_SIDE_FIELDS)
        base = {} if restart else prev
        segment = [
            e for e in own
            if prev_line < e.get("line", 0) < line
            and (restart or _claude_event_dedup_key(e) not in skip_keys)
        ]
        if at is not None:
            segment += [
                e for t, e in timed_subs
                if (prev_at is None or t > prev_at) and t <= at
                and (restart or _claude_event_dedup_key(e) not in skip_keys)
            ]
        logged = {}
        for _, e in _dedupe_claude_events((path, e) for e in segment):
            model_key = _claude_base_model(e.get("model") or "unknown") or "unknown"
            total = logged.setdefault(model_key, dict.fromkeys(_CLAUDE_SIDE_FIELDS, 0))
            for key in _CLAUDE_SIDE_FIELDS:
                total[key] += int(e.get(key) or 0)
            total["cost"] = total.get("cost", 0.0) + e["cost"]
        for model, now in usage.items():
            before = base.get(model) or {}
            spent = {key: int(now.get(key, 0)) - int(before.get(key, 0))
                     for key in _CLAUDE_SIDE_FIELDS}
            done = logged.get(model) or {}
            side = {key: max(0, spent[key] - int(done.get(key, 0)))
                    for key in ("in", "out", "cr", "cw", "ws")}
            if at is None or not any(side.values()):
                continue
            event = {key: side[key] for key in ("in", "out", "cr", "cw")}
            # 先扣掉已知的消息缓存档位。剩余用量缺少档位时，未分类部分按 5m 计价。
            w5 = max(0, spent["cw5"] - done.get("cw5", 0))
            w1 = max(0, spent["cw1"] - done.get("cw1", 0))
            if w5 + w1 > 0 and event["cw"]:
                # 消息未记录档位时，两档剩余量可能超过实际剩余总量。
                event["cw1"] = (round(event["cw"] * w1 / (w5 + w1))
                                if w5 + w1 > event["cw"] else w1)
                event["cw5"] = event["cw"] - event["cw1"]
            else:
                event["cw5"] = event["cw1"] = None
            event.update({
                "model": model, "ws": side["ws"], "cwd": None, "mid": None, "request_id": None,
                "event_id": f"cost-state:{name}:{line}:{model}", "sidechain": False, "side": True,
                "timestamp": datetime.fromtimestamp(at, timezone.utc).isoformat(), "line": line})
            event["cost"] = _claude_event_cost(event)
            # 长提示门槛按单次请求判断。会话汇总只提供合计，用 CLI 的
            # 分模型成本差补足可能的分档费用，缺少可信差值时沿用基础价。
            if _resolve_id(model) in _CLAUDE_LONG_PROMPT_TIERS:
                latest_cost = now.get("cost_usd")
                previous_cost = before.get("cost_usd") if before else 0.0
                if latest_cost is not None and previous_cost is not None:
                    remaining_cost = latest_cost - previous_cost - done.get("cost", 0.0)
                    if remaining_cost >= event["cost"] - 1e-9:
                        event["cost"] = max(event["cost"], remaining_cost)
            result.append(event)
        prev, prev_line, prev_at = usage, line, at
        skip_keys = set()
    return result


def _claude_events_with_side(file_cache):
    """[(路径, 事件)]：各文件的消息事件，加上由 cost-state 换算出的侧调用事件（记在主会话文件名下）。"""
    subs = {}
    for path, entry in file_cache.items():
        parent = _claude_subagent_parent(path)
        if parent and isinstance(entry, dict):
            subs.setdefault(parent, []).extend(
                e for e in entry.get("events", []) if isinstance(e, dict))
    inherited = _claude_inherited_cost_states(file_cache, subs)
    pairs = []
    for path, entry in file_cache.items():
        if not isinstance(entry, dict):
            continue
        for event in entry.get("events", []):
            pairs.append((path, event))
        init_base, init_at, init_keys = inherited.get(path, (None, None, None))
        for event in _claude_side_events(path, entry, subs.get(path, ()),
                                         initial_base=init_base, initial_at=init_at,
                                         inherited_keys=init_keys):
            pairs.append((path, event))
    return pairs


# 1：每个请求附上计时（生成秒数、首字延迟），升级后整份重扫一次补上历史。
# 2：请求起点沿父链跳过附件行，找到真正触发请求的用户消息或工具结果。
# 3：记下会话结束时写入的 cost-state 行，补上未写成消息的侧调用用量。
# 4：缓存分模型成本快照，并把已记录的搜索费计入消息成本。
# 5：保留消息中明确归属到模型的 WebFetch 次数。
# 6：读取消息实际使用的 Fast 模式，以便对 Fable 5.2 分开计价。
# 7：记录 cost-state 的 startTime，并剥离 [1m] 等上下文后缀以正确计算续接与长上下文会话的侧调用。
_CLAUDE_PERF_VERSION = 7
# 顶层的 uuid 和 timestamp 紧挨着，正文里的引号都是转义过的，所以这个模式只会命中顶层字段。
# 用它取用户消息、工具结果这些行的写入时间，不必整行解析大段的工具输出。
_CLAUDE_LINE_TIME = re.compile(r'"uuid"\s*:\s*"([0-9a-f-]{36})"\s*,\s*"timestamp"\s*:\s*"([^"]+)"')
# 附件行（系统提醒、待办提示等）顶层固定是 "type":"attachment","uuid":…；parentUuid 是每行第一个键。
_CLAUDE_ATTACHMENT_LINE = re.compile(r'"type"\s*:\s*"attachment"\s*,\s*"uuid"\s*:\s*"([0-9a-f-]{36})"')
_CLAUDE_LINE_PARENT = re.compile(r'^\{"parentUuid"\s*:\s*"([0-9a-f-]{36})"')


def _claude_note_time(when, line, via=None):
    """when：触发请求的行（用户消息、工具结果）→ 写入时刻。

    附件有时在回复到达时才写，时间比真正发请求晚，不能当起点：记进 via（附件 → 上一行），
    算起点时沿父链跳过去。"""
    match = _CLAUDE_LINE_TIME.search(line)
    if not match:
        return
    attachment = _CLAUDE_ATTACHMENT_LINE.search(line)
    if via is not None and attachment and attachment.group(1) == match.group(1):
        parent = _CLAUDE_LINE_PARENT.match(line)
        via[match.group(1)] = parent.group(1) if parent else None
        return
    dt = parse_ts(match.group(2))
    if dt:
        when[match.group(1)] = dt.timestamp()


# 活跃的长会话文件动辄几十上百 MB，不再每轮从头解析：记下最后一条用户消息（提问或工具结果）
# 的位置作为切点，下一轮保留切点之前的事件，从切点往后重新解析。一次请求的所有行都在触发它的
# 那条消息之后，从这里切开不会劈开任何请求，计时也照样完整。切点那一行带指纹，文件被改写、
# 截断或指纹对不上就退回整份解析。用户消息行顶层的键序固定，行首就能认出来，不用整行解析。
_CLAUDE_USER_LINE = re.compile(
    r'^\{"parentUuid":(?:"[0-9a-f-]{36}"|null),"isSidechain":false,'
    r'(?:"\w+":(?:"[^"\\]*"|true|false|null|-?\d+),)*?"type":"user"')


def _claude_cost_state(line, line_number, at):
    """会话结束时的 cost-state 行 → {line, at, usage: {模型: 累计用量}, start_time?}；不是就返回 None。"""
    try:
        o = json.loads(line)
    except Exception:
        return None
    usage = o.get("modelUsage") if isinstance(o, dict) and o.get("type") == "cost-state" else None
    if not isinstance(usage, dict):
        return None
    models = {}
    for model, u in usage.items():
        if not isinstance(u, dict):
            continue
        try:
            model_usage = {
                key: int(u.get(field) or 0) for key, field in (
                    ("in", "inputTokens"), ("out", "outputTokens"),
                    ("cr", "cacheReadInputTokens"), ("cw", "cacheCreationInputTokens"),
                    ("cw5", "cacheCreationEphemeral5mInputTokens"),
                    ("cw1", "cacheCreationEphemeral1hInputTokens"),
                    ("ws", "webSearchRequests"))}
        except (TypeError, ValueError, OverflowError):
            return None
        cost = u.get("costUSD")
        if (not o.get("hasUnknownModelCost") and isinstance(cost, (int, float))
                and not isinstance(cost, bool) and 0 <= cost < math.inf):
            model_usage["cost_usd"] = cost
        base_model = _claude_base_model(model) or model
        prev_model = models.get(base_model)
        if prev_model is None:
            models[base_model] = model_usage
        else:
            for key in _CLAUDE_SIDE_FIELDS:
                prev_model[key] += model_usage[key]
            if "cost_usd" in prev_model and "cost_usd" in model_usage:
                prev_model["cost_usd"] += model_usage["cost_usd"]
            else:
                prev_model.pop("cost_usd", None)
    state = {"line": line_number, "at": at, "usage": models}
    start_time = o.get("startTime")
    if (isinstance(start_time, (int, float)) and not isinstance(start_time, bool)
            and math.isfinite(start_time) and start_time > 0):
        state["start_time"] = int(start_time)
    return state


def _claude_parse_lines(handle, offset, line_number, events, when, via, costs=None):
    """从二进制句柄当前位置往下逐行解析，和以前按文本整份读一样处理每一行（包括没写完的
    最后一行）；切点只取写完整的用户消息行，切点之后的内容下一轮总会重新解析。
    costs 收集 cost-state 行；它本身没有时间戳，取此前读到的最晚时刻作为写入时刻。

    返回 (项目目录, 切点, 读到的字节偏移)；切点是最后一条用户消息行的 [偏移, 行号, 指纹]。"""
    proj = None
    cut = None
    last_at = None
    for raw in handle:
        line_number += 1
        line = raw.decode("utf-8", "ignore")
        if raw.endswith(b"\n") and _CLAUDE_USER_LINE.match(line):
            cut = [offset, line_number, hashlib.sha1(raw).hexdigest()[:16]]
        offset += len(raw)
        if costs is not None and '"cost-state"' in line and raw.endswith(b"\n"):
            seen = [t for t in (last_at, max(when.values()) if when else None) if t is not None]
            state = _claude_cost_state(line, line_number, max(seen) if seen else None)
            if state:
                costs.append(state)
                continue
        if '"usage"' not in line:
            _claude_note_time(when, line, via)
            continue
        u = _claude_usage(line, want_dt=True)
        if not u:
            _claude_note_time(when, line, via)
            continue
        if u.get("event_id"):
            when[u["event_id"]] = u["dt"].timestamp()
        last_at = u["dt"].timestamp() if last_at is None else max(last_at, u["dt"].timestamp())
        event = {
            "in": u["in"], "out": u["out"], "cr": u["cr"], "cw": u["cw"],
            "cw5": u.get("cw5"), "cw1": u.get("cw1"), "ws": u.get("ws", 0),
            "cost": u["cost"], "model": u.get("model") or "unknown",
            "cwd": u.get("cwd"), "mid": u.get("mid"),
            "request_id": u.get("request_id"), "event_id": u.get("event_id"),
            "sidechain": bool(u.get("sidechain")), "timestamp": u["dt"].isoformat(),
            "line": line_number,
            "parent": u.get("parent"), "think_ms": u.get("think_ms"),
        }
        if u["wf"]:
            event["wf"] = u["wf"]
        if u.get("fast"):
            event["fast"] = True
        events.append(event)
        if proj is None and u.get("cwd"):
            proj = u["cwd"]
    return proj, cut, offset


def _claude_parse_file(path, entry, size):
    """(事件, 项目目录, 切点, 已解析到的偏移, cost-state 行)；能从上次的切点续读就续读。"""
    cut = entry.get("cut") if isinstance(entry, dict) else None
    with open(path, "rb") as handle:
        if (cut and entry.get("perf_v") == _CLAUDE_PERF_VERSION
                and isinstance(entry.get("end"), int) and size >= entry["end"]):
            handle.seek(cut[0])
            if hashlib.sha1(handle.readline()).hexdigest()[:16] == cut[2]:
                handle.seek(cut[0])
                events, when, via, costs = [], {}, {}, []
                proj, new_cut, end = _claude_parse_lines(handle, cut[0], cut[1] - 1,
                                                         events, when, via, costs)
                _claude_attach_perf(events, when, via)
                kept = [event for event in entry.get("events", []) if event.get("line", 0) < cut[1]]
                kept_costs = [state for state in entry.get("costs") or []
                              if isinstance(state, dict) and state.get("line", 0) < cut[1]]
                return (kept + events, entry.get("proj") or proj, new_cut or cut, end,
                        kept_costs + costs)
            handle.seek(0)
        events, when, via, costs = [], {}, {}, []
        proj, cut, end = _claude_parse_lines(handle, 0, 0, events, when, via, costs)
        _claude_attach_perf(events, when, via)
        return events, proj, cut, end, costs


def _claude_request_start(parent, when, via):
    for _ in range(64):
        if parent in when:
            return when[parent]
        if parent not in via:
            return None
        parent = via[parent]
    return None


def _claude_attach_perf(events, when, via=None):
    """给同一个请求的每条事件附上计时 [生成秒数, 首字延迟]。

    请求从触发它的那条消息（第一段输出沿 parentUuid 往上、跳过附件后的用户提问或工具结果）
    写入时开始，到最后一段输出写入时结束。新版 Claude Code 的思考段带 thinkingDurationMs：思考段写入时刻
    减去它就是第一个 token 到达的时刻——有它就算纯生成速度和首字延迟，没有就只能算端到端。
    """
    by_request = {}
    for event in events:
        key = event.get("request_id") or event.get("mid")
        if key:
            by_request.setdefault(key, []).append(event)
    for group in by_request.values():
        times = []
        for event in group:
            dt = parse_ts(event.get("timestamp", ""))
            times.append(dt.timestamp() if dt else None)
        known = [t for t in times if t is not None]
        if not known:
            continue
        end = max(known)
        first = None
        for event, at in zip(group, times):
            if event.get("think_ms") and at is not None:
                first = at - float(event["think_ms"]) / 1000
                break
        start = _claude_request_start(group[0].get("parent"), when, via or {})
        gen = ttft = None
        if first is not None and end > first:
            gen = end - first
            if start is not None and first >= start:
                ttft = first - start
        elif start is not None and end > start:
            gen = end - start
        if gen:
            timing = [round(gen, 3), round(ttft, 3) if ttft is not None else None]
            for event in group:
                event["perf"] = timing
    for event in events:
        event.pop("parent", None)
        event.pop("think_ms", None)


def _merge_claude_model(models, name, usage):
    model = models.setdefault(name, {"in": 0, "out": 0, "cr": 0, "cw": 0, "cost": 0.0})
    for key in ("in", "out", "cr", "cw", "cost", "ws", "wf"):
        value = usage.get(key, 0)
        if value:
            model[key] = model.get(key, 0) + value


def scan_claude(bounds, cache):
    fc = cache.setdefault("claude", {})
    changed = False
    if (cache.get("_pricing_changed")
            and _reprice_claude_events(fc, cache.get("_pricing_changed_models") or [])):
        changed = True
    B = {k: {"in": 0, "out": 0, "cr": 0, "cw": 0, "cost": 0.0, "models": {}, "sessions": set()}
         for k in RANGE_KEYS}
    cur_file, cur_mtime = None, -1.0
    if not os.path.isdir(CLAUDE_DIR):
        if fc:
            fc.clear()
            cache["_dirty"] = True
        return {"ranges": B, "cur": {"in": 0, "out": 0, "cr": 0, "cw": 0, "name": "-"}}

    today_d = bounds["today"].date()
    yest_d = bounds["yesterday"].date()
    week_d = bounds["week"].date()
    lw_start_d = bounds["last_week"].date()
    lw_end_d = bounds["last_week_end"].date()
    month_d = bounds["month"].date()
    year_d = bounds["year"].date()

    stale = set(fc.keys())

    for f in glob.glob(os.path.join(CLAUDE_DIR, "**", "*.jsonl"), recursive=True):
        stale.discard(f)
        try:
            st = os.stat(f)
        except OSError:
            continue
        mtime, size = st.st_mtime, st.st_size
        if mtime > cur_mtime:
            cur_mtime = mtime
            cur_file = f
        sig = f"{mtime}:{size}"
        entry = fc.get(f)
        # v5 里只有含 Fable 5.2 的文件需要重新读取原日志，补出请求的 Fast 状态；
        # v6 里只有含 cost-state 的文件需要重读补出 startTime 与基础模型归一化。
        if entry and entry.get("perf_v") in (5, 6):
            needs_fast = (entry.get("perf_v") == 5
                          and _cached_entry_has_pricing_change(
                              {"events": entry.get("events")}, _CLAUDE_FAST_PRICE_MULTIPLIERS))
            needs_costs = bool(entry.get("costs"))
            if not needs_fast and not needs_costs:
                entry["perf_v"] = _CLAUDE_PERF_VERSION
                changed = True
        if (not entry or entry.get("sig") != sig
                or entry.get("perf_v") != _CLAUDE_PERF_VERSION):
            try:
                events, proj, cut, end, costs = _claude_parse_file(f, entry, size)
            except OSError:
                continue
            events = [event for _, event in _dedupe_claude_events((f, item) for item in events)]
            fc[f] = {"sig": sig, "events": events, "proj": proj, "perf_v": _CLAUDE_PERF_VERSION,
                     "cut": cut, "end": end, "costs": costs}
            changed = True

    for p in stale:
        fc.pop(p, None)
        changed = True

    selected_events = _dedupe_claude_events(_claude_events_with_side(fc))

    aggregates = {
        path: {"days": {}, "hours": [0] * 24, "day_hours": {}, "dh": set(),
               "proj": entry.get("proj")}
        for path, entry in fc.items()
    }
    for path, event in selected_events:
        dt = parse_ts(event.get("timestamp", ""))
        if dt is None:
            continue
        dt = dt.astimezone()
        day_key = dt.date().isoformat()
        aggregate = aggregates[path]
        if not aggregate["proj"] and event.get("cwd"):
            aggregate["proj"] = event["cwd"]
        day = aggregate["days"].setdefault(
            day_key, {"in": 0, "out": 0, "cr": 0, "cw": 0, "cost": 0.0, "models": {}})
        day["in"] += event["in"]; day["out"] += event["out"]
        day["cr"] += event["cr"]; day["cw"] += event["cw"]
        day["cost"] += event["cost"]
        model = event.get("model") or "unknown"
        _merge_claude_model(day["models"], model, event)
        timing = event.get("perf")
        if timing:
            _perf_add(day.setdefault("perf", {}), model, event["out"], timing[0],
                      timing[1] if len(timing) > 1 else None)
        amount = _claude_event_total(event)
        aggregate["hours"][dt.hour] += amount
        aggregate["day_hours"].setdefault(day_key, [0] * 24)[dt.hour] += amount
        aggregate["dh"].add(f"{day_key}:{dt.hour}")

    for path, aggregate in aggregates.items():
        entry = fc[path]
        values = {
            "days": aggregate["days"], "hours": aggregate["hours"],
            "day_hours": aggregate["day_hours"], "dh": sorted(aggregate["dh"]),
            "proj": aggregate["proj"],
        }
        for key, value in values.items():
            if entry.get(key) != value:
                entry[key] = value
                changed = True

    if changed:
        cache["_dirty"] = True

    # Assembly: per-day → range buckets
    def classify(d):
        ks = ["all"]
        if d == today_d: ks.append("today")
        if d == yest_d: ks.append("yesterday")
        if d >= week_d: ks.append("week")
        if lw_start_d <= d < lw_end_d: ks.append("last_week")
        if d >= month_d: ks.append("month")
        if d >= year_d: ks.append("year")
        return ks

    live_days = {}
    day_projects = {}
    for f, entry in fc.items():
        proj_name = os.path.basename((entry.get("proj") or "").rstrip("/"))
        for dk, day in entry.get("days", {}).items():
            agg = live_days.setdefault(
                dk, {"in": 0, "out": 0, "cr": 0, "cw": 0, "cost": 0.0, "models": {}})
            agg["in"] += day["in"]; agg["out"] += day["out"]
            agg["cr"] += day["cr"]; agg["cw"] += day["cw"]; agg["cost"] += day["cost"]
            if proj_name:
                day_projects.setdefault(dk, set()).add(proj_name)
            for name, model_usage in day["models"].items():
                _merge_claude_model(agg["models"], name, model_usage)
            if day.get("perf"):
                _perf_merge(agg.setdefault("perf", {}), day["perf"])
            # 会话数只能来自现存日志(被清日志无从归属)
            try:
                d = date.fromisoformat(dk)
            except ValueError:
                continue
            for k in classify(d):
                B[k]["sessions"].add(f)
    # 项目名随天入账本(list 会被 snapshot 原样存档;_ledger_day_total 只加数值,不受影响),
    # 日志被清理后回顾页仍能回答"那天在干什么"。
    for dk, names in day_projects.items():
        live_days[dk]["projects"] = sorted(names)

    claude_sources = _ledger_file_sources(
        fc, lambda path, _: os.path.basename(path),
        accounting_version=_CLAUDE_ACCOUNTING_VERSION)
    # 仍在盘上的会话升级到新版口径后，若某天不再产生事件（例如旧版虚增的 [1m]/续接侧调用），
    # 用同来源 ID 的新版空记录替换旧版快照；已删除日志仍保留在账本中。
    stored_claude = _load_ledger()["tools"].get("claude") or {}
    if stored_claude:
        live_identities = {}
        for path, entry in fc.items():
            if not isinstance(entry, dict):
                continue
            ident = os.path.basename(path)
            live_identities.setdefault(ident, set()).update((entry.get("days") or {}).keys())
        for ident, live_day_keys in live_identities.items():
            source_id = hashlib.sha256(str(ident).encode()).hexdigest()
            for dk, kept in stored_claude.items():
                if dk in live_day_keys or not isinstance(kept, dict):
                    continue
                prev_src = (kept.get("_sources") or {}).get(source_id)
                if (isinstance(prev_src, dict)
                        and prev_src.get("_accounting_version", 0) < _CLAUDE_ACCOUNTING_VERSION):
                    claude_sources.setdefault(ident, {})[dk] = {
                        "_accounting_version": _CLAUDE_ACCOUNTING_VERSION,
                    }

    for dk, day in ledger_reconcile("claude", live_days, claude_sources).items():
        try:
            d = date.fromisoformat(dk)
        except ValueError:
            continue
        for k in classify(d):
            b = B[k]
            b["in"] += day.get("in", 0); b["out"] += day.get("out", 0)
            b["cr"] += day.get("cr", 0); b["cw"] += day.get("cw", 0)
            b["cost"] += day.get("cost", 0.0)
            for name, model_usage in (day.get("models") or {}).items():
                _merge_claude_model(b["models"], name, model_usage)
            if day.get("perf"):
                _perf_merge(b.setdefault("perf", {}), day["perf"])

    # Current session: sum all days of the most recently modified file
    cur_in = cur_out = cur_cr = cur_cw = 0
    if cur_file:
        entry = fc.get(cur_file)
        if entry:
            for day in entry.get("days", {}).values():
                cur_in += day["in"]; cur_out += day["out"]
                cur_cr += day["cr"]; cur_cw += day["cw"]

    return {
        "ranges": B,
        "cur": {"in": cur_in, "out": cur_out, "cr": cur_cr, "cw": cur_cw,
                "name": os.path.basename(cur_file)[:8] if cur_file else "-"},
    }


def _claude_usage(line, want_dt=False):
    try:
        o = json.loads(line)
    except Exception:
        return None
    if o.get("type") != "assistant":
        return None
    dt = None
    if want_dt:
        # timestamp 是 UTC,转本地用于区间归类
        dt = parse_ts(o.get("timestamp", ""))
        if dt is None:
            return None
        dt = dt.astimezone()
    msg = o.get("message", {})
    u = msg.get("usage")
    if not u:
        return None
    inp = u.get("input_tokens", 0) or 0
    out = u.get("output_tokens", 0) or 0
    cr = u.get("cache_read_input_tokens", 0) or 0
    cw = u.get("cache_creation_input_tokens", 0) or 0
    cc = u.get("cache_creation") or {}
    w5 = cc.get("ephemeral_5m_input_tokens")
    w1 = cc.get("ephemeral_1h_input_tokens")
    server_tools = u.get("server_tool_use")
    if not isinstance(server_tools, dict):
        server_tools = {}
    searches = server_tools.get("web_search_requests")
    fetches = server_tools.get("web_fetch_requests")
    res = {"in": inp, "out": out, "cr": cr, "cw": cw, "cw5": w5, "cw1": w1,
           "ws": searches if type(searches) is int and searches > 0 else 0,
           "wf": fetches if type(fetches) is int and fetches > 0 else 0,
           "model": msg.get("model"), "cwd": o.get("cwd"), "mid": msg.get("id"),
           "request_id": o.get("requestId") or o.get("request_id"),
           "event_id": o.get("uuid"), "sidechain": o.get("isSidechain") is True,
           "parent": o.get("parentUuid"), "think_ms": o.get("thinkingDurationMs")}
    if u.get("speed") == "fast":
        res["fast"] = True
    res["cost"] = _claude_event_cost(res)
    if want_dt:
        res["dt"] = dt
    return res


# ---------- Codex ----------
# TTL 曾等于 App 的 30s 刷新间隔,缓存每轮刚好过期 —— 等于每次刷新都真打一次官方
# 接口(约 2880 次/天)。额度对应的是周窗口,变化很慢,拉长到 5 分钟没有感知差别。
_CODEX_QUOTA_TTL = 300
_CODEX_QUOTA_FALLBACK_TTL = 300
# 额度耗尽、还没到重置时刻时放慢到每小时查一次。不直接睡到重置：
# 官方提前重置、升级套餐、充值 Credits 都得靠这次复查才看得到。
_QUOTA_EXHAUSTED_RECHECK_TTL = 3600
_CODEX_USAGE_URL = "https://chatgpt.com/backend-api/wham/usage"
_CODEX_USAGE_MAX_RESPONSE_BYTES = 256 * 1024
_CODEX_RESET_CARDS_URL = "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits"
_CODEX_RESET_CARDS_REFRESH_INTERVAL = 6 * 3600
_CODEX_RESET_CARDS_RETRY_INTERVAL = 6 * 3600
_CODEX_RESET_CARDS_MAX_RESPONSE_BYTES = 256 * 1024


def _atomic_write_json(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    import tempfile
    fd, tmp = tempfile.mkstemp(prefix=".tmp-", suffix=".json", dir=os.path.dirname(path))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False, separators=(",", ":"))
        os.replace(tmp, path)
    except Exception:
        try:
            os.remove(tmp)
        except OSError:
            pass
        raise


def _window_from_codex_live(window):
    if not isinstance(window, dict):
        return None
    used = window.get("used_percent")
    reset_at = window.get("reset_at")
    reset_after = window.get("reset_after_seconds")
    if reset_at is None and reset_after is not None:
        reset_at = int(datetime.now().timestamp() + float(reset_after))
    out = {}
    if used is not None:
        out["used_percent"] = float(used)
    if window.get("limit_window_seconds") is not None:
        out["window_minutes"] = int(round(float(window["limit_window_seconds"]) / 60))
    if reset_at is not None:
        out["resets_at"] = int(reset_at)
    return out or None


def _codex_live_to_limits(data):
    rl = (data or {}).get("rate_limit") or {}
    primary = _window_from_codex_live(rl.get("primary_window"))
    secondary = _window_from_codex_live(rl.get("secondary_window"))
    if not primary and not secondary:
        return None
    return {
        "limit_id": "codex",
        "limit_name": None,
        "primary": primary,
        "secondary": secondary,
        "credits": data.get("credits"),
        "plan_type": data.get("plan_type"),
        "rate_limit_reached_type": rl.get("rate_limit_reached_type"),
    }


def _codex_limits_have_active_window(limits, now_epoch=None):
    now = float(now_epoch if now_epoch is not None else datetime.now().timestamp())
    for slot_name in ("primary", "secondary"):
        slot = (limits or {}).get(slot_name) or {}
        reset = slot.get("resets_at")
        try:
            if reset is not None and float(reset) > now:
                return True
        except (TypeError, ValueError, OverflowError):
            continue
    return False


def _codex_limits_exhausted_reset_at(limits, now_epoch=None):
    """额度耗尽且有未来的重置时刻时返回最早重置时间戳；未耗尽返回 None。

    当 5h 窗口或周配额已用满 (used_percent >= 100) 时，在重置之前官方接口
    并不会提前释放额度，期间每 5 分钟重复请求既毫无意义又容易招致 429。
    有正额度 Credits 垫底时不视为耗尽。
    任一窗口已过重置时刻也返回 None：那一格的读数已经失真，得去刷新。
    """
    if not isinstance(limits, dict):
        return None
    credits = limits.get("credits")
    if isinstance(credits, dict) and credits.get("has_credits"):
        try:
            if float(credits.get("balance") or 0) > 0:
                return None
        except (TypeError, ValueError):
            pass
    now = float(now_epoch if now_epoch is not None else datetime.now().timestamp())
    exhausted_resets = []
    future_resets = []
    for slot_name in ("primary", "secondary"):
        slot = limits.get(slot_name) or {}
        used = slot.get("used_percent")
        reset = slot.get("resets_at")
        try:
            if reset is None:
                continue
            reset_epoch = float(reset)
            if reset_epoch <= now:
                return None
            future_resets.append(reset_epoch)
            if used is not None and float(used) >= 100.0:
                exhausted_resets.append(reset_epoch)
        except (TypeError, ValueError, OverflowError):
            continue
    if not exhausted_resets and limits.get("rate_limit_reached_type"):
        exhausted_resets = future_resets
    return min(exhausted_resets) if exhausted_resets else None


def _cached_codex_live_limits(max_age, allow_active_window=False, account_key=None,
                              auth_key=None, now_epoch=None):
    cached = _load_json(CODEX_QUOTA_CACHE, {})
    fetched_at = cached.get("fetched_at")
    limits = cached.get("limits")
    if not fetched_at or not limits:
        return None
    cached_account_key = cached.get("account_key")
    if account_key and cached_account_key and cached_account_key != account_key:
        return None
    cached_auth_key = cached.get("auth_key")
    if auth_key and cached_auth_key and cached_auth_key != auth_key:
        return None
    now = float(now_epoch if now_epoch is not None else datetime.now().timestamp())
    try:
        fetched_at = float(fetched_at)
    except (TypeError, ValueError, OverflowError):
        return None
    age = now - fetched_at
    if _codex_limits_exhausted_reset_at(limits, now_epoch=now) is not None:
        max_age = max(max_age, _QUOTA_EXHAUSTED_RECHECK_TTL)
    if age > max_age and not (
            allow_active_window and _codex_limits_have_active_window(limits, now_epoch=now)):
        return None
    return limits, cached.get("plan"), fetched_at


def _codex_live_snapshot_is_current(live_updated, local_updated):
    if live_updated is None or not local_updated:
        return True
    local_epoch = _iso_to_epoch(local_updated)
    if local_epoch is None:
        return True
    try:
        return float(live_updated) >= local_epoch
    except (TypeError, ValueError, OverflowError):
        return False


def _decode_jwt_claims(token):
    if not isinstance(token, str) or token.count(".") < 2:
        return {}
    try:
        import base64
        payload = token.split(".")[1]
        payload += "=" * (-len(payload) % 4)
        decoded = json.loads(base64.urlsafe_b64decode(payload))
        return decoded if isinstance(decoded, dict) else {}
    except Exception:
        return {}


def _codex_config():
    """→ {"model_provider": str|None, "model_providers": [名字]};读不到返回空。

    tomllib 是 3.11+ 才有的,而没装 Homebrew Python 的机器会落到 /usr/bin/python3
    (macOS 自带 3.9),模块级 import 会让整个脚本崩掉 —— 所以惰性导入 + 最小回退。
    """
    try:
        with open(CODEX_CONFIG, "rb") as f:
            raw = f.read(64 * 1024)
    except OSError:
        return {}
    try:
        import tomllib
    except ImportError:
        # 3.9 回退:只认顶层 model_provider = "x" 和 [model_providers.x] 段名。
        text = raw.decode("utf-8", errors="ignore")
        hit = re.search(r'^\s*model_provider\s*=\s*["\']([^"\']+)["\']', text, re.M)
        return {
            "model_provider": hit.group(1) if hit else None,
            "model_providers": re.findall(
                r'^\s*\[\s*model_providers\.([^\]\s.]+)', text, re.M),
        }
    try:
        data = tomllib.loads(raw.decode("utf-8", errors="ignore")) or {}
    except Exception:
        return {}
    provider = data.get("model_provider")
    return {
        "model_provider": provider if isinstance(provider, str) else None,
        "model_providers": list((data.get("model_providers") or {}).keys()),
    }


def _codex_is_custom_provider():
    """True 表示 Codex 已切到非 OpenAI 的 provider(cc Switch 之类)。

    只认显式声明:光有 [model_providers.x] 段、但没把 model_provider 指过去的用户
    仍在用官方额度,误判会把他们的额度卡整块藏掉。
    """
    provider = _codex_config().get("model_provider")
    return bool(provider) and provider != "openai"


def _codex_auth_context(auth):
    if not isinstance(auth, dict):
        return {}
    nested = auth.get("tokens")
    tokens = nested if isinstance(nested, dict) else {}

    def value(*names):
        for source in (tokens, auth):
            for name in names:
                item = source.get(name)
                if isinstance(item, str) and item:
                    return item
        return None

    access_token = value("access_token", "accessToken")
    if not access_token:
        return {}
    id_token = value("id_token", "idToken")
    claims = _decode_jwt_claims(access_token)
    id_claims = _decode_jwt_claims(id_token)
    auth_claim = claims.get("https://api.openai.com/auth")
    id_auth_claim = id_claims.get("https://api.openai.com/auth")
    auth_claim = auth_claim if isinstance(auth_claim, dict) else {}
    id_auth_claim = id_auth_claim if isinstance(id_auth_claim, dict) else {}
    account_id = value("account_id", "accountId")
    account_id = account_id or auth_claim.get("chatgpt_account_id")
    account_id = account_id or id_auth_claim.get("chatgpt_account_id")
    identity = account_id or claims.get("sub") or id_claims.get("sub") or access_token
    return {
        "access_token": access_token,
        "account_id": str(account_id) if account_id else None,
        "account_key": hashlib.sha256(str(identity).encode("utf-8")).hexdigest(),
        "auth_key": hashlib.sha256(access_token.encode("utf-8")).hexdigest(),
    }


def fetch_codex_live_limits():
    if os.environ.get("TOKEI_CODEX_LIVE_QUOTA") == "0":
        return None
    # When the user has switched to a third-party provider (cc Switch, etc.),
    # the official OpenAI quota endpoint is no longer relevant. Skip it and
    # clear any stale cached official quota so the dashboard falls back to
    # showing only token usage/cost.
    if _codex_is_custom_provider():
        try:
            if os.path.exists(CODEX_QUOTA_CACHE):
                os.remove(CODEX_QUOTA_CACHE)
        except Exception:
            pass
        return None
    auth = _load_json(CODEX_AUTH, {})
    auth_context = _codex_auth_context(auth)
    access_token = auth_context.get("access_token")
    account_key = auth_context.get("account_key")
    auth_key = auth_context.get("auth_key")
    if not access_token or not account_key:
        return None
    cached = _cached_codex_live_limits(
        _CODEX_QUOTA_TTL, account_key=account_key, auth_key=auth_key)
    if cached:
        return cached
    cache_state = _load_json(CODEX_QUOTA_CACHE, {})
    # 失败退避:网络不可达(如公司代理拦截)时 5 分钟内不再联网重试,
    # 否则每轮 30s 刷新都会白等约 6s 超时
    last_failure = cache_state.get("last_failure_at", 0)
    if cache_state.get("account_key") not in (None, account_key):
        last_failure = 0
    if cache_state.get("account_key") == account_key \
            and cache_state.get("auth_key") not in (None, auth_key):
        last_failure = 0
    try:
        failure_is_recent = (
            bool(last_failure)
            and datetime.now().timestamp() - float(last_failure) < 300)
    except (TypeError, ValueError, OverflowError):
        failure_is_recent = False
    if failure_is_recent:
        return _cached_codex_live_limits(
            _CODEX_QUOTA_FALLBACK_TTL, allow_active_window=True,
            account_key=account_key)
    try:
        import urllib.request
        from urllib.parse import urlparse
        req = urllib.request.Request(_CODEX_USAGE_URL)
        req.add_header("Accept", "application/json")
        req.add_header("User-Agent", "Tokei")
        req.add_unredirected_header("Authorization", f"Bearer {access_token}")
        account_id = auth_context.get("account_id")
        if account_id:
            req.add_unredirected_header("ChatGPT-Account-Id", account_id)
        with urllib.request.urlopen(req, timeout=3) as res:
            final_url = urlparse(res.geturl())
            if final_url.scheme != "https" or final_url.hostname != "chatgpt.com":
                raise ValueError("unexpected Codex usage redirect")
            raw = res.read(_CODEX_USAGE_MAX_RESPONSE_BYTES + 1)
        if len(raw) > _CODEX_USAGE_MAX_RESPONSE_BYTES:
            raise ValueError("Codex usage response is too large")
        data = json.loads(raw)
        limits = _codex_live_to_limits(data)
        if not limits:
            raise ValueError("invalid Codex usage response")
        plan = data.get("plan_type")
        fetched_at = datetime.now().timestamp()
        _atomic_write_json(CODEX_QUOTA_CACHE, {
            "fetched_at": fetched_at,
            "limits": limits,
            "plan": plan,
            "account_key": account_key,
            "auth_key": auth_key,
            "source": "live",
        })
        return limits, plan, fetched_at
    except Exception:
        try:
            state = _load_json(CODEX_QUOTA_CACHE, {})
            if state.get("account_key") not in (None, account_key):
                state = {}
            state["last_failure_at"] = datetime.now().timestamp()
            state["account_key"] = account_key
            state["auth_key"] = auth_key
            _atomic_write_json(CODEX_QUOTA_CACHE, state)
        except Exception:
            pass
        return _cached_codex_live_limits(
            _CODEX_QUOTA_FALLBACK_TTL, allow_active_window=True,
            account_key=account_key)


def _normalize_codex_reset_cards(data, now_epoch):
    if not isinstance(data, dict) or not isinstance(data.get("credits"), list):
        return None
    expires = []
    for credit in data["credits"]:
        if not isinstance(credit, dict) or credit.get("status") != "available":
            continue
        if credit.get("is_supported_by_plan") is False:
            continue
        expires_at = parse_ts(credit.get("expires_at") or "")
        if expires_at is None:
            continue
        epoch = int(expires_at.timestamp())
        if epoch > now_epoch:
            expires.append(epoch)
    ordered = sorted(expires)
    return {
        "count": len(ordered),
        "expires": ordered,
        "updated": int(now_epoch),
    }


def _cached_codex_reset_cards(state, now_epoch):
    cards = state.get("cards") if isinstance(state, dict) else None
    if not isinstance(cards, dict):
        return {}
    expires = []
    for value in cards.get("expires") or []:
        try:
            epoch = int(value)
        except (TypeError, ValueError, OverflowError):
            continue
        if epoch > now_epoch:
            expires.append(epoch)
    expires.sort()
    return {
        "count": len(expires),
        "expires": expires,
        "updated": cards.get("updated"),
    }


def _codex_reset_cards_next_attempt(cards, now_epoch):
    next_daily = int(now_epoch + _CODEX_RESET_CARDS_REFRESH_INTERVAL)
    expires = []
    for value in cards.get("expires") or []:
        try:
            epoch = int(value)
        except (TypeError, ValueError, OverflowError):
            continue
        if epoch > now_epoch:
            expires.append(epoch)
    return min(next_daily, min(expires) + 60) if expires else next_daily


def _save_codex_reset_cards_state(state):
    try:
        _atomic_write_json(CODEX_RESET_CARDS_CACHE, state)
        os.chmod(CODEX_RESET_CARDS_CACHE, 0o600)
    except Exception:
        pass


def fetch_codex_reset_cards(now_epoch=None):
    """Return available reset-card expirations with a persistent low-frequency cache."""
    if os.environ.get("TOKEI_CODEX_LIVE_QUOTA") == "0":
        return {}
    # 重置卡是 OpenAI 账号级资产,不随 CLI 当前指向的 provider 变化 —— 临时切到
    # 第三方中转的人手上那几张卡还在,切回来就要用,所以这里不按 provider 屏蔽。
    now_epoch = int(datetime.now().timestamp()) if now_epoch is None else int(now_epoch)
    auth = _load_json(CODEX_AUTH, {})
    auth_context = _codex_auth_context(auth)
    access_token = auth_context.get("access_token")
    account_key = auth_context.get("account_key")
    auth_key = auth_context.get("auth_key")
    if not access_token or not account_key or not auth_key:
        return {}

    state = _load_json(CODEX_RESET_CARDS_CACHE, {})
    if not isinstance(state, dict) or state.get("account_key") != account_key:
        state = {"account_key": account_key, "auth_key": auth_key}
    elif state.get("auth_key") and state.get("auth_key") != auth_key:
        # Codex refreshed or replaced the token after an auth failure. Retry once now.
        state["next_attempt_at"] = 0
        state.pop("last_error", None)
    state["auth_key"] = auth_key
    cached = _cached_codex_reset_cards(state, now_epoch)
    try:
        next_attempt_at = int(state.get("next_attempt_at") or 0)
    except (TypeError, ValueError, OverflowError):
        next_attempt_at = 0
    # Older versions cached successful responses for 24 hours. Clamp that saved
    # deadline so newly granted cards become visible after upgrading.
    try:
        last_success_at = int(state.get("fetched_at") or cached.get("updated") or 0)
    except (TypeError, ValueError, OverflowError):
        last_success_at = 0
    if next_attempt_at and last_success_at:
        next_attempt_at = min(
            next_attempt_at,
            last_success_at + _CODEX_RESET_CARDS_REFRESH_INTERVAL,
        )
    if now_epoch < next_attempt_at:
        return cached

    try:
        import urllib.request
        from urllib.parse import urlparse
        request = urllib.request.Request(_CODEX_RESET_CARDS_URL)
        request.add_header("Accept", "application/json")
        request.add_header("User-Agent", "Tokei")
        request.add_unredirected_header("Authorization", f"Bearer {access_token}")
        account_id = auth_context.get("account_id")
        if account_id:
            request.add_unredirected_header("ChatGPT-Account-Id", str(account_id))
        with urllib.request.urlopen(request, timeout=3) as response:
            final_url = urlparse(response.geturl())
            if final_url.scheme != "https" or final_url.hostname != "chatgpt.com":
                raise ValueError("unexpected Codex reset-card redirect")
            raw = response.read(_CODEX_RESET_CARDS_MAX_RESPONSE_BYTES + 1)
        if len(raw) > _CODEX_RESET_CARDS_MAX_RESPONSE_BYTES:
            raise ValueError("Codex reset-card response is too large")
        cards = _normalize_codex_reset_cards(json.loads(raw), now_epoch)
        if cards is None:
            raise ValueError("invalid Codex reset-card response")
        state = {
            "account_key": account_key,
            "auth_key": auth_key,
            "fetched_at": now_epoch,
            "last_attempt_at": now_epoch,
            "next_attempt_at": _codex_reset_cards_next_attempt(cards, now_epoch),
            "cards": cards,
        }
        _save_codex_reset_cards_state(state)
        return cards
    except Exception as exc:
        status = getattr(exc, "code", None)
        if status in (401, 403):
            state["last_error"] = "auth"
        elif status in (404, 410):
            state["last_error"] = "unsupported"
        else:
            state["last_error"] = "request"
        state["last_attempt_at"] = now_epoch
        retry_interval = (
            _CODEX_RESET_CARDS_REFRESH_INTERVAL
            if status in (404, 410)
            else _CODEX_RESET_CARDS_RETRY_INTERVAL
        )
        state["next_attempt_at"] = now_epoch + retry_interval
        _save_codex_reset_cards_state(state)
        return cached


def _codex_event_key(event):
    if not isinstance(event, list) or len(event) < 11:
        return None
    total_values = event[2:6]
    if not all(value is not None for value in total_values):
        return None
    return tuple(event[2:10])


def _codex_events_match(left, right):
    if len(left) > 12 and left[12] and len(right) > 12 and right[12]:
        return left[12] == right[12]
    key = _codex_event_key(left)
    return key is not None and key == _codex_event_key(right)


def _codex_event_cache_dir():
    return f"{_SCAN_CACHE_FILE}{_CODEX_EVENT_CACHE_SUFFIX}"


_REALPATH_MEMO = {}


def _realpath_memo(path):
    """同一轮采集里同一个路径只解析一次：realpath 要沿路径逐级 lstat，几千个会话文件每轮
    解析两遍就是几万次系统调用。采集器每轮是新进程，不会用到过期的结果。"""
    real = _REALPATH_MEMO.get(path)
    if real is None:
        real = _REALPATH_MEMO[path] = os.path.realpath(path)
    return real


def _realpath_in_dir(path):
    """目录的 realpath 复用，文件本身是软链接时才单独解析；结果与 os.path.realpath 相同。"""
    if os.path.islink(path):
        return _realpath_memo(path)
    directory, name = os.path.split(path)
    return os.path.join(_realpath_memo(directory), name)


def _codex_event_cache_path(file_path):
    normalized = os.path.normcase(_realpath_memo(file_path))
    digest = hashlib.sha256(normalized.encode("utf-8", errors="surrogatepass")).hexdigest()
    return os.path.join(_codex_event_cache_dir(), f"{digest}.jsonl")


def _codex_event_cache_has_expected_events(file_path, expected_count):
    """Validate a shortened sidecar without loading its events into memory."""
    if expected_count < 0:
        return False
    count = 0
    last_byte = b""
    try:
        with open(_codex_event_cache_path(file_path), "rb", buffering=0) as handle:
            while True:
                chunk = handle.read(1024 * 1024)
                if not chunk:
                    break
                count += chunk.count(b"\n")
                if count > expected_count:
                    return False
                last_byte = chunk[-1:]
    except OSError:
        return False
    return count == expected_count and (expected_count == 0 or last_byte == b"\n")


def _codex_event_cache_ready(file_path, entry, repair_short=False):
    if not isinstance(entry, dict) or entry.get("event_count") is None:
        return False
    try:
        expected_size = int(entry.get("event_cache_size", -1))
        actual_size = os.path.getsize(_codex_event_cache_path(file_path))
    except (OSError, TypeError, ValueError):
        return False
    if expected_size < 0:
        return False
    if actual_size >= expected_size:
        return True
    if not repair_short:
        return False
    try:
        expected_count = int(entry.get("event_count", -1))
    except (TypeError, ValueError):
        return False
    if not _codex_event_cache_has_expected_events(file_path, expected_count):
        return False
    # Repricing can make serialized floating-point costs a few bytes shorter.
    # The event count proves the atomic sidecar is complete, so retain it and
    # repair the append boundary instead of reparsing the source rollout.
    entry["event_cache_size"] = actual_size
    return True


def _codex_write_event_cache(file_path, events):
    directory = _codex_event_cache_dir()
    os.makedirs(directory, mode=0o700, exist_ok=True)
    try:
        os.chmod(directory, 0o700)
    except OSError:
        pass
    destination = _codex_event_cache_path(file_path)
    fd, tmp = _tempfile.mkstemp(prefix=".codex-events-", suffix=".jsonl", dir=directory)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            for event in events:
                handle.write(json.dumps(event, ensure_ascii=False, separators=(",", ":")))
                handle.write("\n")
        os.chmod(tmp, 0o600)
        os.replace(tmp, destination)
        return os.path.getsize(destination)
    except Exception:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def _codex_append_event_cache(file_path, events, expected_size):
    destination = _codex_event_cache_path(file_path)
    with open(destination, "r+b") as handle:
        current_size = os.fstat(handle.fileno()).st_size
        if current_size < expected_size:
            raise OSError("Codex event cache is shorter than its committed size")
        handle.truncate(expected_size)
        handle.seek(expected_size)
        for event in events:
            payload = json.dumps(event, ensure_ascii=False, separators=(",", ":"))
            handle.write(payload.encode("utf-8"))
            handle.write(b"\n")
        return handle.tell()


def _codex_remove_event_cache(file_path):
    try:
        os.remove(_codex_event_cache_path(file_path))
    except OSError:
        pass


def _codex_clear_event_cache(file_cache):
    for file_path in list(file_cache):
        _codex_remove_event_cache(file_path)
    file_cache.clear()


def _iter_codex_cached_events(file_path, start_index=0, limit=None):
    emitted = 0
    with open(_codex_event_cache_path(file_path), "r", encoding="utf-8") as handle:
        for index, line in enumerate(handle):
            if index < start_index:
                continue
            if limit is not None and emitted >= limit:
                break
            try:
                event = json.loads(line)
            except (TypeError, ValueError):
                raise OSError("Codex event cache contains invalid JSON")
            if not isinstance(event, list):
                raise OSError("Codex event cache contains an invalid event")
            emitted += 1
            yield event


def _codex_event_metadata(events):
    keys = []
    first_ts = None
    last_ts = None
    for event in events:
        if first_ts is None and event:
            first_ts = str(event[0])
        if event:
            last_ts = str(event[0])
        if len(keys) < 2:
            key = _codex_event_key(event)
            if key is not None:
                keys.append(list(key))
    return {
        "event_count": len(events),
        "first_keys": keys,
        "first_event_ts": first_ts,
        "last_event_ts": last_ts,
    }


def _codex_days_from_cached_events(file_path, start_index=0, event_count=None, seen_responses=None):
    days = {}
    limit = None if event_count is None else max(int(event_count) - start_index, 0)
    for event in _iter_codex_cached_events(
            file_path, start_index=start_index, limit=limit):
        response_id = event[12] if len(event) > 12 else None
        if seen_responses is not None and response_id:
            if response_id in seen_responses:
                continue
            seen_responses.add(response_id)
        _codex_add_event(days, event)
    return days


def _codex_entry_prefix_key(entry):
    values = entry.get("first_keys") or []
    if len(values) < 2:
        return None
    try:
        return tuple(values[0]), tuple(values[1])
    except TypeError:
        return None


def _codex_cached_prefix_match_count(
        child_path, parent_path, child_count=None, parent_count=None):
    count = 0
    child_events = _iter_codex_cached_events(child_path, limit=child_count)
    parent_events = _iter_codex_cached_events(parent_path, limit=parent_count)
    for child, parent in zip(child_events, parent_events):
        if not _codex_events_match(child, parent):
            break
        count += 1
    return count


def _codex_cached_burst_count(file_path, start_index, event_count):
    burst_second = None
    count = 0
    for event in _iter_codex_cached_events(
            file_path, start_index=start_index,
            limit=max(int(event_count) - start_index, 0)):
        if not event:
            break
        if len(event) > 12 and event[12]:
            break  # Identified responses are real calls, even in the same second.
        event_second = str(event[0])[:19]
        if burst_second is None:
            burst_second = event_second
        elif event_second != burst_second:
            break
        count += 1
    return count if count >= 5 else 0


def _codex_cached_drop_count(file_path, entry, file_cache):
    by_sid = {
        candidate.get("session_id"): (path, candidate)
        for path, candidate in file_cache.items()
        if candidate.get("session_id")
    }
    event_count = int(entry.get("event_count", 0) or 0)
    drop_count = 0
    prefix_open = False

    parent = by_sid.get(entry.get("forked_from_id"))
    if parent and parent[0] != file_path:
        drop_count = _codex_cached_prefix_match_count(
            file_path, parent[0], event_count, parent[1].get("event_count"))
        prefix_open = drop_count > 0 and drop_count == event_count

    prefix_key = _codex_entry_prefix_key(entry)
    if drop_count == 0 and prefix_key is not None and event_count >= 2:
        child_first_ts = str(entry.get("first_event_ts") or "")
        best = 0
        for parent_path, parent_entry in file_cache.items():
            if parent_path == file_path or _codex_entry_prefix_key(parent_entry) != prefix_key:
                continue
            parent_first_ts = str(parent_entry.get("first_event_ts") or "")
            if not parent_first_ts or parent_first_ts >= child_first_ts:
                continue
            best = max(best, _codex_cached_prefix_match_count(
                file_path, parent_path, event_count, parent_entry.get("event_count")))
        if best >= 2:
            drop_count = best
            prefix_open = drop_count == event_count

    burst_count = _codex_cached_burst_count(file_path, drop_count, event_count)
    if burst_count:
        drop_count += burst_count

    if event_count < 2 and not entry.get("forked_from_id"):
        prefix_open = True
    elif entry.get("forked_from_id") and parent is None:
        prefix_open = True
    return min(drop_count, event_count), prefix_open


def _codex_migrate_event_cache(file_cache):
    if not any(isinstance(entry, dict) and "events" in entry for entry in file_cache.values()):
        return False

    canonical = _codex_canonical_file_cache(file_cache)
    drops = _codex_replayed_event_indexes(canonical)
    days_by_file = _codex_deduped_days(canonical)
    prepared = {}
    for file_path, entry in file_cache.items():
        events = entry.get("events") or []
        cache_size = _codex_write_event_cache(file_path, events)
        metadata = _codex_event_metadata(events)
        skipped = drops.get(file_path, set())
        drop_count = 0
        while drop_count in skipped:
            drop_count += 1
        prepared[file_path] = {
            **metadata,
            "event_cache_size": cache_size,
            "drop_count": drop_count,
            "dedupe_open": bool(drop_count and drop_count == len(events)),
            "deduped_days": days_by_file.get(file_path, {}),
            "canonical": file_path in canonical,
        }

    for file_path, entry in file_cache.items():
        entry.update(prepared[file_path])
        entry["days"] = entry["deduped_days"] if entry["canonical"] else {}
        entry.pop("events", None)
    return True


def _codex_price_model(model):
    """Codex 一个模型实际按哪个价计：成本和卡片上的单价都用它，两边才对得上。"""
    if _codex_is_reserve_model(model):
        # Reserve 单独计量,按 Luna 级别计价,不吃 gpt-5.5 兜底。
        return _CODEX_RESERVE_PRICE_MODEL
    # 没有公开价的（如自动审批用的 codex-auto-review）按 gpt-5.5 估算
    return model if _has_known_price(model) else "openai/gpt-5.5"


def _codex_estimated_cost(model, inp, cached, out):
    priced_model = _codex_price_model(model)
    base = _raw_price(priced_model)
    price_id = _pricing_id(priced_model)
    profile = _OFFICIAL_PRICING_DB.get(price_id, {}).get("long_context")
    overrides = _OVERRIDES if isinstance(_OVERRIDES, dict) else {}
    custom_models = overrides.get("models")
    custom = custom_models.get(price_id) if isinstance(custom_models, dict) else None
    if (isinstance(profile, dict)
            and (custom is None or custom == _BUILTIN_OVERRIDE_MODELS.get(price_id))
            and isinstance(profile.get("threshold"), int) and 0 < profile["threshold"] <= 10_000_000
            and all(_valid_price_number(profile.get(k)) for k in ("in", "out", "cache_read"))):
        tier = profile if inp > profile["threshold"] else base
        return ((inp - cached) * tier["in"] + cached * tier["cache_read"]
                + out * tier["out"]) / 1e6
    high_context = inp > 272_000
    input_price = base["in"] * (2 if high_context else 1)
    output_price = base["out"] * (1.5 if high_context else 1)
    cache_price = base["cache_read"] * (2 if high_context else 1)
    return ((inp - cached) / 1e6 * input_price + cached / 1e6 * cache_price
            + out / 1e6 * output_price)


def _scale_codex_cached_days(entry, changed_models, multipliers):
    days = []
    seen = set()
    for field in ("days", "deduped_days"):
        values = entry.get(field)
        if not isinstance(values, dict):
            continue
        for day in values.values():
            if isinstance(day, dict) and id(day) not in seen:
                seen.add(id(day))
                days.append(day)

    targets = []
    for day in days:
        models = day.get("models")
        if not isinstance(models, dict):
            continue
        for model, usage in models.items():
            if not _model_has_pricing_change(model, changed_models):
                continue
            multiplier = _pricing_change_multiplier(model, multipliers)
            if multiplier is None:
                return None
            targets.append((usage, multiplier))
    if not targets:
        return None

    updated = set()
    for usage, multiplier in targets:
        if id(usage) in updated:
            continue
        usage["cost"] = float(usage.get("cost", 0) or 0) * multiplier
        updated.add(id(usage))
    for day in days:
        models = day.get("models") or {}
        if isinstance(models, dict):
            day["cost"] = sum(float(value.get("cost", 0) or 0)
                              for value in models.values() if isinstance(value, dict))
    return True


def _reprice_codex_event_caches(file_cache, changed_models, multipliers=None):
    multipliers = multipliers if isinstance(multipliers, dict) else {}
    changed = False
    for file_path, entry in file_cache.items():
        if not _cached_entry_has_pricing_change(entry, changed_models):
            continue
        scaled = _scale_codex_cached_days(entry, changed_models, multipliers)
        if scaled:
            changed = True
            continue
        if not _codex_event_cache_ready(file_path, entry):
            continue
        try:
            count = int(entry.get("event_count", 0) or 0)
            events = list(_iter_codex_cached_events(file_path, limit=count))
            for event in events:
                if len(event) < 11:
                    raise OSError("Codex event cache contains a short event")

            days = {}
            drop_count = min(max(int(entry.get("drop_count", 0) or 0), 0), len(events))
            for event in events[drop_count:]:
                _codex_add_event(days, event)
            if entry.get("deduped_days") != days:
                entry["deduped_days"] = days
            expected_days = days if entry.get("canonical") else {}
            if entry.get("days") != expected_days:
                entry["days"] = expected_days
            changed = True
        except (OSError, TypeError, ValueError):
            # Let the normal scanner rebuild only this damaged entry from its source.
            _codex_remove_event_cache(file_path)
            entry["event_cache_size"] = -1
            changed = True
    return changed


def _codex_day():
    return {"in": 0, "cached": 0, "out": 0, "reason": 0,
            "cost": 0.0, "models": {}, "hours": [0] * 24,
            "model_hours": {}}


def _codex_add_event(days, event):
    dk = event[1]
    li, lc, lo, lr, _ = event[6:11]
    model = event[11] if len(event) > 11 else None
    cost = _codex_estimated_cost(model, li, lc, lo)
    day = days.setdefault(dk, _codex_day())
    day["in"] += li
    day["cached"] += lc
    day["out"] += lo
    day["reason"] += lr
    day["cost"] += cost
    _add_model_usage(day["models"], model, max(li - lc, 0), lo, lc, 0, lr, cost)
    if len(event) > 13 and event[13]:
        _perf_add(day.setdefault("perf", {}), model, lo, event[13],
                  event[14] if len(event) > 14 else None)
    try:
        hour = datetime.fromisoformat(event[0]).astimezone().hour
        amount = li + lo
        day["hours"][hour] += amount
        model_hours = day.setdefault("model_hours", {}).setdefault(model, [0] * 24)
        model_hours[hour] += amount
    except (TypeError, ValueError):
        pass


def _codex_day_has_usage(day):
    return bool(day.get("models")) or any(day.get(key, 0) for key in (
        "in", "cached", "out", "reason", "cost"))


def _codex_split_day(day):
    """Split one parsed Codex day without losing event-level hour attribution."""
    main, reserve = _codex_day(), _codex_day()
    models = day.get("models") or {}
    if not models:
        for key in ("in", "cached", "out", "reason", "cost"):
            main[key] = day.get(key, 0)
        main["hours"] = list((day.get("hours") or [0] * 24)[:24])
        main["hours"] += [0] * (24 - len(main["hours"]))
        return main, reserve

    model_hours = day.get("model_hours") or {}
    for model, stats in (day.get("perf") or {}).items():
        target = reserve if _codex_is_reserve_model(model) else main
        _perf_merge(target.setdefault("perf", {}), {model: stats})
    for model, usage in models.items():
        target = reserve if _codex_is_reserve_model(model) else main
        li = usage.get("in", 0)
        lc = usage.get("cr", 0)
        lo = usage.get("out", 0)
        lr = usage.get("reason", 0)
        cost = usage.get("cost", 0)
        target["in"] += li + lc
        target["cached"] += lc
        target["out"] += lo
        target["reason"] += lr
        target["cost"] += cost
        _add_model_usage(target["models"], model, li, lo, lc,
                         usage.get("cw", 0), lr, cost)
        allocated = model_hours.get(model)
        if isinstance(allocated, list):
            for hour, amount in enumerate(allocated[:24]):
                target["hours"][hour] += amount

    # v7 writes model_hours for mixed days. A day whose models all belong to one
    # bucket remains unambiguous even when loaded from an older split ledger.
    if not model_hours:
        has_reserve = any(_codex_is_reserve_model(model) for model in models)
        has_main = any(not _codex_is_reserve_model(model) for model in models)
        if has_reserve != has_main:
            target = reserve if has_reserve else main
            target["hours"] = list((day.get("hours") or [0] * 24)[:24])
            target["hours"] += [0] * (24 - len(target["hours"]))
    return main, reserve


def _codex_split_sources(file_cache):
    main_days, reserve_days = {}, {}
    main_sources, reserve_sources = {}, {}
    main_sessions, reserve_sessions = {}, {}
    for path, entry in file_cache.items():
        if not isinstance(entry, dict):
            continue
        identity = str(entry.get("session_id") or path)
        for dk, day in (entry.get("days") or {}).items():
            main, reserve = _codex_split_day(day)
            has_main = _codex_day_has_usage(main)
            has_reserve = _codex_day_has_usage(reserve)
            if has_main:
                main_days[dk] = _ledger_values(main_days.get(dk, {}), main)
                main_sessions.setdefault(dk, set()).add(identity)
            if has_reserve:
                reserve_days[dk] = _ledger_values(reserve_days.get(dk, {}), reserve)
                reserve_sessions.setdefault(dk, set()).add(identity)
            if has_main:
                source_days = main_sources.setdefault(identity, {})
                source_days[dk] = _ledger_values(source_days.get(dk, {}), main)
                source_days[dk]["_accounting_version"] = _CODEX_ACCOUNTING_VERSION
                source_days[dk]["_ledger_version"] = _CODEX_ACCOUNTING_VERSION
            if has_reserve:
                source_days = reserve_sources.setdefault(identity, {})
                source_days[dk] = _ledger_values(source_days.get(dk, {}), reserve)
                source_days[dk]["_accounting_version"] = _CODEX_ACCOUNTING_VERSION
                source_days[dk]["_ledger_version"] = _CODEX_ACCOUNTING_VERSION
    return main_days, reserve_days, main_sources, reserve_sources, main_sessions, reserve_sessions


def _codex_migrate_mixed_ledger(main_sources, reserve_sources):
    """Replace pre-split Codex source snapshots using the reconstructed v7 split."""
    stored = _load_ledger().setdefault("tools", {}).setdefault("codex", {})
    main_by_day, reserve_by_day = {}, {}
    for target, sources in ((main_by_day, main_sources), (reserve_by_day, reserve_sources)):
        for identity, days in sources.items():
            source_id = hashlib.sha256(str(identity).encode()).hexdigest()
            for dk, day in days.items():
                target.setdefault(dk, {})[source_id] = day

    changed = False
    for dk, reserve_current in reserve_by_day.items():
        kept = stored.get(dk)
        if not isinstance(kept, dict):
            continue
        main_current = main_by_day.get(dk, {})
        if "_sources" not in kept:
            actual = {}
            for source_id in main_current.keys() | reserve_current.keys():
                actual = _ledger_values(actual, main_current.get(source_id, {}))
                actual = _ledger_values(actual, reserve_current.get(source_id, {}))
            legacy = _codex_legacy_day(_ledger_values(kept, actual, subtract=True))
            legacy["_accounting_version"] = _CODEX_ACCOUNTING_VERSION
            legacy["_ledger_version"] = _CODEX_ACCOUNTING_VERSION
            sources = {"legacy": legacy} if _codex_day_has_usage(legacy) else {}
        else:
            sources = dict(kept.get("_sources") or {})

        for source_id, reserve_snapshot in reserve_current.items():
            replacement = main_current.get(source_id)
            if replacement is None:
                replacement = {"_accounting_version": _CODEX_ACCOUNTING_VERSION,
                               "_ledger_version": _CODEX_ACCOUNTING_VERSION}
            # The current v7 event cache is authoritative for this visible source.
            # Replace even at the same accounting version so an incremental
            # response-first backfill can move usage out of the main ledger.
            if sources.get(source_id) != replacement:
                sources[source_id] = replacement

        result = {}
        for snapshot in sources.values():
            result = _ledger_values(result, snapshot)
        result["_sources"] = sources
        result["_ledger_version"] = _CODEX_ACCOUNTING_VERSION
        if kept != result:
            stored[dk] = result
            changed = True
    if changed:
        _ledger_mark_dirty()


def _codex_accounted_days(cache, reserve=False):
    """Use the retained main or Reserve day/model/hour counters."""
    live = {}
    for entry in cache.get("codex", {}).values():
        if not isinstance(entry, dict):
            continue
        for dk, day in (entry.get("days") or {}).items():
            main, reserve_day = _codex_split_day(day)
            selected = reserve_day if reserve else main
            if _codex_day_has_usage(selected):
                live[dk] = _ledger_values(live.get(dk, {}), selected)
    tool = "codex_reserve" if reserve else "codex"
    for dk, kept in _load_ledger().get("tools", {}).get(tool, {}).items():
        if dk not in live or _ledger_day_total(kept) >= _ledger_day_total(live[dk]):
            live[dk] = kept
    return live


def _codex_reclassify_reserve_event(event):
    if not isinstance(event, list) or len(event) < 12:
        return False
    li, lc, lo = event[6], event[7], event[8]
    cost = _codex_estimated_cost(_CODEX_RESERVE_MODEL, li, lc, lo)
    if event[11] == _CODEX_RESERVE_MODEL and event[10] == cost:
        return False
    event[10] = cost
    event[11] = _CODEX_RESERVE_MODEL
    return True


def _codex_backfill_reserve_mirror(file_path, events, entry, mirror):
    """Route a response already emitted before its Reserve legacy mirror."""
    candidates = events
    cached = False
    if not candidates and isinstance(entry, dict):
        try:
            candidates = list(_iter_codex_cached_events(file_path))
            cached = True
        except OSError:
            return False
    for event in reversed(candidates):
        if len(event) > 9 and list(event[6:10]) == mirror:
            changed = _codex_reclassify_reserve_event(event)
            if changed and cached:
                entry["event_cache_size"] = _codex_write_event_cache(file_path, candidates)
            return changed
    return False


def _codex_link_segment_mirrors(file_cache):
    """Give dual-written events one response ID across resumed thread segments."""
    groups = {}
    for path, entry in file_cache.items():
        if isinstance(entry, dict):
            groups.setdefault(entry.get("session_id") or path, []).append(path)

    changed_paths = set()
    for paths in groups.values():
        if len(paths) < 2:
            continue
        loaded = {}
        identified = {}
        try:
            for path in paths:
                events = list(_iter_codex_cached_events(path))
                loaded[path] = events
                for event in events:
                    key = _codex_event_key(event)
                    response_id = event[12] if len(event) > 12 else None
                    if key is not None and response_id:
                        identified.setdefault(key, (response_id, event, path))
        except OSError:
            continue

        for path, events in loaded.items():
            for event in events:
                key = _codex_event_key(event)
                response_id = event[12] if len(event) > 12 else None
                match = identified.get(key)
                if key is None or response_id or match is None:
                    continue
                matched_id, response_event, response_path = match
                while len(event) <= 12:
                    event.append(None)
                event[12] = matched_id
                changed_paths.add(path)
                if (_codex_is_reserve_model(event[11])
                        or _codex_is_reserve_model(response_event[11])):
                    if _codex_reclassify_reserve_event(event):
                        changed_paths.add(path)
                    if _codex_reclassify_reserve_event(response_event):
                        changed_paths.add(response_path)

        for path in changed_paths.intersection(paths):
            entry = file_cache[path]
            entry["event_cache_size"] = _codex_write_event_cache(path, loaded[path])
    return changed_paths


def _codex_prefix_match_count(child_events, parent_events):
    n = 0
    while n < len(child_events) and n < len(parent_events):
        if not _codex_events_match(child_events[n], parent_events[n]):
            break
        n += 1
    return n


def _codex_replayed_event_indexes(file_cache):
    by_sid = {}
    ordered = []
    for file_path, entry in file_cache.items():
        events = entry.get("events") or []
        if events:
            ordered.append((file_path, entry))
        sid = entry.get("session_id")
        if sid:
            by_sid[sid] = (file_path, entry)

    drops = {}
    for file_path, entry in ordered:
        parent = by_sid.get(entry.get("forked_from_id"))
        if not parent or parent[0] == file_path:
            continue
        n = _codex_prefix_match_count(entry.get("events") or [], parent[1].get("events") or [])
        if n:
            drops.setdefault(file_path, set()).update(range(n))

    # Some Codex replay files do not carry fork metadata. Only use this
    # heuristic for longer matching prefixes; a one-event match can be a real
    # independent session with the same usage numbers.
    prefix_candidates = {}
    for file_path, entry in ordered:
        events = entry.get("events") or []
        if len(events) < 2:
            continue
        first = _codex_event_key(events[0])
        second = _codex_event_key(events[1])
        if first is not None and second is not None:
            prefix_candidates.setdefault((first, second), []).append((file_path, entry))

    for file_path, entry in ordered:
        if drops.get(file_path):
            continue
        child_events = entry.get("events") or []
        if len(child_events) < 2:
            continue
        first = _codex_event_key(child_events[0])
        second = _codex_event_key(child_events[1])
        if first is None or second is None:
            continue
        child_first_ts = child_events[0][0]
        best = 0
        for parent_path, parent_entry in prefix_candidates.get((first, second), []):
            if parent_path == file_path:
                continue
            parent_events = parent_entry.get("events") or []
            if not parent_events or parent_events[0][0] >= child_first_ts:
                continue
            best = max(best, _codex_prefix_match_count(child_events, parent_events))
        if best >= 2:
            drops.setdefault(file_path, set()).update(range(best))

    # 兜底:文件开头同一秒内 ≥5 条 token 事件必是回放转储(真实 API 一秒内
    # 不可能完成 5 次响应)。覆盖从父会话中段(如 compact 后)分叉、
    # 累计值与父文件开头对不上导致前缀匹配失效的场景。
    for file_path, entry in ordered:
        events = entry.get("events") or []
        if len(events) < 5:
            continue
        already = drops.get(file_path, set())
        start = 0
        while start in already:
            start += 1
        if start + 4 >= len(events):
            continue
        first_ev = events[start]
        if not isinstance(first_ev, list) or not first_ev:
            continue
        burst_sec = str(first_ev[0])[:19]
        n = start
        while n < len(events):
            ev = events[n]
            if not isinstance(ev, list) or not ev or str(ev[0])[:19] != burst_sec:
                break
            n += 1
        if n - start >= 5:
            drops.setdefault(file_path, set()).update(range(start, n))
    return drops


def _codex_deduped_days(file_cache):
    """Return per-file daily usage after removing copied rollout prefixes."""
    drops = _codex_replayed_event_indexes(file_cache)
    days_by_file = {}
    for file_path, entry in file_cache.items():
        skip = drops.get(file_path, set())
        for event_index, event in enumerate(entry.get("events", [])):
            if event_index in skip or _codex_event_key(event) is None:
                if event_index in skip:
                    continue
                if not isinstance(event, list) or len(event) < 11:
                    continue
            _codex_add_event(days_by_file.setdefault(file_path, {}), event)
    return days_by_file


_CODEX_MODEL_RECORD_TYPES = {"turn_context", "session_meta"}
_CODEX_USAGE_RECORD_MARKERS = (
    b'"token_count"', b'"token_usage_record"', b'"task_started"',
    b'"turn_context"', b'"session_meta"',
)


def _codex_decode_json_string(raw):
    try:
        if b"\\" not in raw:
            return raw.decode("utf-8")
        return json.loads(b'"' + raw + b'"')
    except Exception:
        return raw.decode("utf-8", errors="ignore")


def _codex_probe_record_header(data):
    """Read selected JSON fields from a bounded record prefix.

    Codex adds top-level metadata fields over time. This structural probe tracks
    object depth instead of depending on serialized key order, while leaving
    large unrelated JSONL records bounded by the caller's prefix limits.
    """
    timestamp = None
    root_type = None
    payload_type = None
    model = None
    pending_keys = {}
    containers = []
    payload_depth = None
    depth = 0
    i = 0
    size = len(data)

    while i < size:
        ch = data[i]
        if ch in b" \t\r\n":
            i += 1
            continue

        if ch == 0x22:  # JSON string
            start = i + 1
            i = start
            while i < size:
                if data[i] == 0x5C:  # escape
                    i += 2
                    continue
                if data[i] == 0x22:
                    break
                i += 1
            if i >= size:
                break

            value = _codex_decode_json_string(bytes(data[start:i]))
            i += 1
            lookahead = i
            while lookahead < size and data[lookahead] in b" \t\r\n":
                lookahead += 1
            if lookahead < size and data[lookahead] == 0x3A:  # colon
                pending_keys[depth] = value
                i = lookahead + 1
                continue

            key = pending_keys.pop(depth, None)
            if depth == 1:
                if key == "timestamp":
                    timestamp = value
                elif key == "type":
                    root_type = value
            elif payload_depth is not None and depth == payload_depth:
                if key == "type":
                    payload_type = value
                elif key == "model":
                    model = value
            i = lookahead
            continue

        if ch in (0x7B, 0x5B):  # object or array open
            parent_depth = depth
            key = pending_keys.pop(parent_depth, None)
            containers.append(ch)
            depth += 1
            if ch == 0x7B and parent_depth == 1 and key == "payload":
                payload_depth = depth
            i += 1
            continue

        if ch in (0x7D, 0x5D):  # object or array close
            pending_keys.pop(depth, None)
            if payload_depth == depth:
                payload_depth = None
            if containers:
                containers.pop()
            depth = max(0, depth - 1)
            i += 1
            continue

        if ch == 0x2C:  # comma
            pending_keys.pop(depth, None)
        i += 1

    return timestamp, root_type, payload_type, model


# 计时用的两类记录只认行首，不走逐字符的字段探测：每个会话里它们占了大半行数。
# {"timestamp":"…"(,"ordinal":N),"type":"response_item","payload":{"type":"function_call_output"…
_CODEX_FAST_HEADER = re.compile(
    rb'^\{"timestamp":"([^"]+)"(?:,"ordinal":\d+)?,"type":"(\w+)","payload":\{"type":"(\w+)"')
_CODEX_TRIGGER_TYPES = {
    (b"response_item", b"function_call_output"), (b"response_item", b"custom_tool_call_output"),
    (b"event_msg", b"user_message"),
}
# 模型开始往外吐字的项。工具执行（CommandExecution、FileChange…）的起止是工具耗时，不算。
_CODEX_OUTPUT_ITEM = re.compile(rb'"item":\{"type":"(Reasoning|AgentMessage)"')
_CODEX_ITEM_STARTED = re.compile(rb'"started_at_ms":(\d+)')


class _CodexZstdStream:
    """Normalize decoder errors and own an optional CLI decoder process."""

    def __init__(self, inner, process=None):
        self._inner = inner
        self._process = process

    def _read(self, method, n):
        try:
            data = getattr(self._inner, method)(n)
            if self._process is not None and (not data and n != 0 or n < 0):
                status = self._process.wait(timeout=1)
                if status:
                    raise OSError(f"zstd decoder exited with status {status}")
            return data
        except OSError:
            raise
        except Exception as exc:
            raise OSError(str(exc)) from exc

    def read(self, n=-1):
        return self._read("read", n)

    def readline(self, n=-1):
        return self._read("readline", n)

    def __enter__(self):
        return self

    def __exit__(self, *exc_info):
        try:
            self._inner.close()
        finally:
            process = self._process
            if process is not None and process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=1)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=1)


def _open_zstd_stream(path):
    """Open a zstd-compressed file as a binary stream (stdlib 3.14+ / zstandard / zstd CLI)."""
    stream = None
    try:
        from compression import zstd as _zstd  # Python 3.14+
        stream = _zstd.open(path, "rb")
    except Exception:
        stream = None
    if stream is None:
        source = None
        try:
            import io
            import zstandard as _zstandard
            source = open(path, "rb", buffering=0)
            stream = io.BufferedReader(
                _zstandard.ZstdDecompressor().stream_reader(source))
        except Exception:
            if source is not None:
                source.close()
            stream = None
    if stream is not None:
        return _CodexZstdStream(stream)
    import shutil
    candidates = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd", "/usr/bin/zstd"]
    path_exe = shutil.which("zstd")
    if path_exe:
        candidates.append(path_exe)
    for exe in dict.fromkeys(candidates):
        if not os.path.exists(exe):
            continue
        try:
            process = subprocess.Popen([exe, "-dc", "--", path],
                                       stdout=subprocess.PIPE,
                                       stderr=subprocess.DEVNULL, **_NO_WINDOW)
        except OSError:
            continue
        return _CodexZstdStream(process.stdout, process)
    raise OSError("no zstd decoder available")


def _open_codex_rollout(path):
    """Open a rollout without rewriting the compressed source."""
    path = os.fspath(path)
    if not path.endswith(".zst"):
        return open(path, "rb", buffering=0)
    return _open_zstd_stream(path)


def _iter_codex_usage_records(path, chunk_size=64 * 1024, header_limit=1024,
                              model_limit=64 * 1024, start_offset=0, end_offset=None):
    """Yield model changes and token records without buffering unrelated large JSONL lines.

    另外为计时产出两类记录：("trigger", 时间戳)——工具结果或用户消息写入，下一个请求从这里
    开始；("item", started_at_ms)——模型开始输出思考或回复的时刻。"""
    item_tail = None
    # Recent permission profiles put payload.model beyond the old 4 KB prefix.
    # Keep model probing bounded so large instructions never require full buffering.
    prefix = bytearray()
    candidate = None
    kind = None

    with _open_codex_rollout(path) as fh:
        if start_offset:
            fh.seek(start_offset)
        while True:
            if end_offset is not None:
                remaining = end_offset - fh.tell()
                if remaining <= 0:
                    break
                chunk = fh.read(min(chunk_size, remaining))
            else:
                chunk = fh.read(chunk_size)
            if not chunk:
                break

            start = 0
            while start < len(chunk):
                newline = chunk.find(b"\n", start)
                end = len(chunk) if newline < 0 else newline
                piece = memoryview(chunk)[start:end]

                if kind == "token":
                    candidate.extend(piece)
                elif kind == "item":
                    item_tail = (item_tail + bytes(piece))[-200:]
                elif kind == "model":
                    take = min(len(piece), model_limit - len(prefix))
                    prefix.extend(piece[:take])
                    _, _, _, model = _codex_probe_record_header(prefix)
                    if model:
                        yield "model", model
                        prefix = bytearray()
                        kind = "ignore"
                    elif len(prefix) >= model_limit:
                        prefix = bytearray()
                        kind = "ignore"
                elif kind is None and len(prefix) < header_limit:
                    take = min(len(piece), header_limit - len(prefix))
                    prefix.extend(piece[:take])
                    fast = _CODEX_FAST_HEADER.match(prefix)
                    if fast and (fast.group(2), fast.group(3)) in _CODEX_TRIGGER_TYPES:
                        yield "trigger", fast.group(1).decode("ascii", "ignore")
                        prefix = bytearray()
                        kind = "ignore"
                        if newline < 0:
                            break
                        prefix = bytearray()
                        candidate = None
                        kind = None
                        start = newline + 1
                        continue
                    if (fast and fast.group(3) == b"item_completed"
                            and _CODEX_OUTPUT_ITEM.search(prefix)):
                        # started_at_ms 在行尾，只留最后一小段，不缓冲整行思考内容
                        item_tail = (bytes(prefix) + bytes(piece[take:]))[-200:]
                        prefix = bytearray()
                        kind = "item"
                        if newline < 0:
                            break
                        started = _CODEX_ITEM_STARTED.search(item_tail)
                        if started:
                            yield "item", int(started.group(1))
                        item_tail = None
                        candidate = None
                        kind = None
                        start = newline + 1
                        continue
                    if any(marker in prefix for marker in _CODEX_USAGE_RECORD_MARKERS):
                        timestamp, root_type, payload_type, model = (
                            _codex_probe_record_header(prefix)
                        )
                    else:
                        timestamp = root_type = payload_type = model = None
                    if timestamp and (root_type == "token_usage_record" or
                            (root_type == "event_msg" and payload_type in ("token_count", "task_started"))):
                        candidate = prefix
                        prefix = bytearray()
                        kind = "token"
                        if take < len(piece):
                            candidate.extend(piece[take:])
                    elif timestamp and root_type in _CODEX_MODEL_RECORD_TYPES:
                        kind = "model"
                        if take < len(piece):
                            extra = min(len(piece) - take, model_limit - len(prefix))
                            prefix.extend(piece[take:take + extra])
                        _, _, _, model = _codex_probe_record_header(prefix)
                        if model:
                            yield "model", model
                            prefix = bytearray()
                            kind = "ignore"
                    elif (root_type is not None
                          and root_type not in _CODEX_MODEL_RECORD_TYPES
                          and (root_type != "event_msg"
                               or (payload_type is not None
                                   and payload_type != "token_count"))):
                        prefix = bytearray()
                        kind = "ignore"
                    elif len(prefix) >= header_limit:
                        prefix = bytearray()
                        kind = "ignore"

                if newline < 0:
                    break

                if candidate is not None:
                    yield "token", bytes(candidate)
                if kind == "item" and item_tail:
                    started = _CODEX_ITEM_STARTED.search(item_tail)
                    if started:
                        yield "item", int(started.group(1))
                    item_tail = None
                prefix = bytearray()
                candidate = None
                kind = None
                start = newline + 1

    if candidate is not None:
        yield "token", bytes(candidate)


def _codex_complete_offset(path, size, chunk_size=64 * 1024):
    """Return the byte offset after the last complete JSONL record."""
    if size <= 0:
        return 0
    try:
        with open(path, "rb", buffering=0) as fh:
            fh.seek(size - 1)
            if fh.read(1) == b"\n":
                return size
            position = size
            while position > 0:
                start = max(0, position - chunk_size)
                fh.seek(start)
                data = fh.read(position - start)
                newline = data.rfind(b"\n")
                if newline >= 0:
                    return start + newline + 1
                position = start
    except OSError:
        return 0
    return 0


def _codex_offset_guard(path, offset, guard_size=4096):
    if offset <= 0:
        return ""
    try:
        import hashlib
        with open(path, "rb", buffering=0) as fh:
            start = max(0, offset - guard_size)
            fh.seek(start)
            data = fh.read(offset - start)
        return hashlib.sha256(data).hexdigest()
    except OSError:
        return None


def _iter_codex_token_lines(path, chunk_size=64 * 1024, header_limit=4 * 1024):
    """Compatibility iterator for callers that only need token_count records."""
    for kind, value in _iter_codex_usage_records(path, chunk_size, header_limit):
        if kind == "token":
            yield value


# 每轮扫描最多回填多少个会话的项目路径。
#
# cwd 就在会话文件第 0 行，但光是打开一个文件就要约 10ms——几千个历史会话
# 合起来是几十秒，不能让升级后的第一次刷新扛下来。所以分摊到多轮，并且
# 按最近活跃优先：项目足迹本来就按 last_active 排序，用户看得见的那几行
# 第一轮就补齐，长尾在后台几分钟内自然补完。
_CODEX_PROJECT_BACKFILL_PER_SCAN = 150
# 只给这么多天内活跃过的会话补项目路径。
#
# 打开一个会话文件约 10ms，几千个历史会话合起来是几十秒；而项目足迹按最近活跃
# 排序，几个月前的会话补上了也排在看不见的地方。超出这个窗口的条目写空串占位，
# 之后不再重试——宁可老项目缺席，也不让每轮扫描替它们反复开文件。
_CODEX_PROJECT_BACKFILL_DAYS = 60


def _codex_session_cwd(path, max_lines=8, max_line_bytes=128 * 1024):
    """会话的工作目录。cwd 在文件头部的 session_meta 记录里，所以只读前几行——
    为了一个字段重解析几千个会话文件是不值当的。

    只认 session_meta 那一行：按 cwd 匹配会一路扫到后面的大事件行上去,
    几千个会话累计起来就是几十秒。"""
    try:
        with _open_codex_rollout(path) as fh:
            for _ in range(max_lines):
                line = fh.readline(max_line_bytes)
                if not line:
                    break
                if b'"session_meta"' not in line:
                    continue
                try:
                    record = json.loads(line.decode("utf-8", errors="ignore"))
                except Exception:
                    continue
                payload = record.get("payload")
                cwd = payload.get("cwd") if isinstance(payload, dict) else record.get("cwd")
                if isinstance(cwd, str) and _is_abs_project_path(cwd):
                    return cwd
    except OSError:
        return None
    return None


def _codex_session_meta(path, max_lines=20, max_line_bytes=2 * 1024 * 1024):
    try:
        with _open_codex_rollout(path) as fh:
            for _ in range(max_lines):
                line = fh.readline(max_line_bytes)
                if not line:
                    break
                if b'"session_meta"' not in line:
                    continue
                try:
                    o = json.loads(line.decode("utf-8", errors="ignore"))
                except Exception:
                    continue
                if o.get("type") != "session_meta":
                    continue
                meta = o.get("payload") or {}
                parent_id = meta.get("forked_from_id") or meta.get("parent_thread_id")
                if not parent_id:
                    source = meta.get("source") or {}
                    subagent = source.get("subagent") if isinstance(source, dict) else None
                    spawn = subagent.get("thread_spawn") if isinstance(subagent, dict) else None
                    if isinstance(spawn, dict):
                        parent_id = spawn.get("parent_thread_id")
                # 分页续页（history_mode=paginated）用 history_base 标明接在哪一页之后。
                history_base = meta.get("history_base")
                if not isinstance(history_base, dict) or not history_base:
                    history_base = None
                return meta.get("id") or meta.get("session_id"), parent_id, history_base
    except OSError:
        pass
    return None, None, None


def _codex_rollout_files():
    roots = _existing_dirs(
        _path_candidates("TOKEI_CODEX_DIR", CODEX_DIR) +
        _path_candidates("TOKEI_CODEX_ARCHIVED_DIR", CODEX_ARCHIVED_DIR)
    )
    files = []
    seen = set()
    for root in roots:
        paths = glob.glob(os.path.join(root, "**", "rollout-*.jsonl"), recursive=True)
        # Codex Desktop compacts old rollouts to zstd ('legacy_to_paginated_v1').
        paths += glob.glob(os.path.join(root, "**", "rollout-*.jsonl.zst"), recursive=True)
        for path in sorted(paths):
            real = _realpath_in_dir(path)
            key = os.path.normcase(real)
            if key not in seen and os.path.isfile(real):
                seen.add(key)
                files.append(real)
    return files


_CODEX_UNKNOWN = object()


def _codex_page_key(path, entry):
    """同一会话里「这是哪一页」。

    Codex Desktop 会把一个长会话分页写成多个文件，续页的 session_meta 带
    history_base（接在第几条之后）。同一页的镜像（sessions/ 与 archived_sessions/
    各一份）history_base 相同；不同续页各不相同；第一页没有 history_base。
    早先缓存的条目没存这个字段，用到时再读一次文件头补上。
    """
    if "history_base" not in entry:
        entry["history_base"] = _codex_session_meta(path)[2]
    base = entry.get("history_base")
    return json.dumps(base, sort_keys=True) if isinstance(base, dict) else None


def _codex_canonical_file_cache(file_cache):
    """Keep resumed segments; discard only copies covered by another segment.

    有 response_ids 的文件按 id 覆盖去重；没有 id 的旧式文件无法逐条比对，
    同一会话、同一页只留最完整的一份。续页各是一页，不会被当成前一页的副本丢掉。
    """
    canonical = {}
    groups = {}
    for path, entry in file_cache.items():
        if not isinstance(entry, dict):
            continue
        sid = entry.get("session_id")
        key = ("session", str(sid)) if sid else ("rollout", os.path.basename(path))
        groups.setdefault(key, []).append((path, entry))
    def score(item):
        entry = item[1]
        events = entry.get("events") or []
        timestamps = [str(e[0]) for e in events if isinstance(e, list) and e]
        return (int(entry.get("event_count", len(events)) or 0),
                str(entry.get("last_event_ts") or max(timestamps, default="")),
                int(entry.get("parsed_size", 0) or 0))
    for copies in groups.values():
        covered = set()
        legacy_pages = set()
        # 只有同一会话里有两个以上无 id 的文件时才需要分页，平常不碰文件。
        paged = sum(1 for _, entry in copies if not entry.get("response_ids")) > 1
        for path, entry in sorted(copies, key=score, reverse=True):
            ids = set(entry.get("response_ids") or [])
            if ids:
                if ids <= covered:
                    continue
                covered.update(ids)
            else:
                page = _codex_page_key(path, entry) if paged else None
                if page in legacy_pages:
                    continue
                legacy_pages.add(page)
            canonical[path] = entry
    return canonical


# 计时是后来加的：旧缓存里的事件没有它。不为此整体重扫 33GB 历史，而是每轮挑最近几天
# 改动过、还没带计时的会话，从新到旧重解析一小批，几十轮刷新后最近一周就补齐了。
# 3：TTFT 改存细分桶直方图，取中位数。
_CODEX_PERF_VERSION = 3
_CODEX_PERF_BACKFILL_DAYS = 7
_CODEX_PERF_BACKFILL_BYTES = 120 * 1024 * 1024


def _codex_perf_backfill_targets(file_cache, paths, now=None):
    now = _time.time() if now is None else now
    candidates = []
    for path in paths:
        entry = file_cache.get(path)
        if not isinstance(entry, dict) or entry.get("perf_v") == _CODEX_PERF_VERSION:
            continue
        try:
            st = os.stat(path)
        except OSError:
            continue
        if now - st.st_mtime <= _CODEX_PERF_BACKFILL_DAYS * 86400:
            candidates.append((st.st_mtime, st.st_size, path))
    targets, budget = set(), _CODEX_PERF_BACKFILL_BYTES
    for _mtime, size, path in sorted(candidates, reverse=True):
        if targets and size > budget:
            break
        targets.add(path)   # 第一个文件再大也补，否则超大会话永远轮不到
        budget -= size
    return targets


def scan_codex(bounds, cache, local_only=False):
    ledger_touch("codex")
    fc = cache.setdefault("codex", {})
    if _codex_migrate_event_cache(fc):
        cache["_dirty"] = True
    if (cache.get("_pricing_changed")
            and _reprice_codex_event_caches(
                fc, cache.get("_pricing_changed_models") or [],
                cache.get("_pricing_cost_multipliers") or {})):
        cache["_dirty"] = True
    B = {k: {"in": 0, "cached": 0, "out": 0, "reason": 0, "cost": 0.0,
             "sessions": set(), "models": {}}
         for k in RANGE_KEYS}
    rollout_files = _codex_rollout_files()
    today_d = bounds["today"].date()
    yest_d = bounds["yesterday"].date()
    week_d = bounds["week"].date()
    lw_start_d = bounds["last_week"].date()
    lw_end_d = bounds["last_week_end"].date()
    month_d = bounds["month"].date()
    year_d = bounds["year"].date()

    cur_file, cur_mtime = None, -1.0
    stale = set(fc.keys())
    dedupe_paths = set()
    active_root = os.path.realpath(CODEX_DIR) if os.path.isdir(CODEX_DIR) else None
    next_checkpoint = _time.monotonic() + _CODEX_SCAN_CHECKPOINT_INTERVAL
    perf_backfill = _codex_perf_backfill_targets(fc, rollout_files)

    for f in rollout_files:
        stale.discard(f)
        try:
            st = os.stat(f)
        except OSError:
            continue
        mtime, size = st.st_mtime, st.st_size
        is_zst = f.endswith(".zst")
        try:
            is_active = active_root is not None and os.path.commonpath((f, active_root)) == active_root
        except ValueError:
            is_active = False
        if is_active and mtime > cur_mtime:
            cur_mtime = mtime
            cur_file = f
        sig = f"{st.st_mtime_ns}:{size}"
        entry = fc.get(f)
        previous_event_cache_size = (
            entry.get("event_cache_size") if isinstance(entry, dict) else None
        )
        event_cache_ready = _codex_event_cache_ready(f, entry, repair_short=True)
        if (event_cache_ready and isinstance(entry, dict)
                and entry.get("event_cache_size") != previous_event_cache_size):
            cache["_dirty"] = True
        if (not entry or entry.get("sig") != sig
                or entry.get("parser_version") != _CODEX_PARSER_VERSION
                or entry.get("accounting_version") != _CODEX_ACCOUNTING_VERSION
                or not event_cache_ready or f in perf_backfill):
            # Compressed rollouts are immutable snapshots: always parse them whole
            # (offsets would refer to compressed bytes, not records).
            complete_offset = None if is_zst else _codex_complete_offset(f, size)
            file_id = f"{st.st_dev}:{st.st_ino}"
            append_from = None
            if (isinstance(entry, dict) and f not in perf_backfill and not is_zst
                    and entry.get("parser_version") == _CODEX_PARSER_VERSION
                    and entry.get("accounting_version") == _CODEX_ACCOUNTING_VERSION):
                old_offset = int(entry.get("parsed_size", 0) or 0)
                if (entry.get("file_id") == file_id and old_offset <= complete_offset
                        and entry.get("parsed_guard") == _codex_offset_guard(f, old_offset)
                        and event_cache_ready):
                    append_from = old_offset

            if append_from is None:
                events = []
                session_id, forked_from_id, history_base = _codex_session_meta(f)
                file_limits = None; file_limits_ts = None; file_plan = None
                file_g_limits = None; file_g_ts = None; file_g_plan = None
                file_r_limits = None; file_r_ts = None
                file_last_total = None
                prev_total_key = None
                file_model = None
                response_ids = set()
                pending_responses = []
                last_legacy_snapshot = None
                perf_trigger = perf_first = None
                parse_start = 0
            else:
                events = []
                session_id = entry.get("session_id")
                forked_from_id = entry.get("forked_from_id")
                # 老缓存没有这个键时保持「未知」，由 _codex_page_key 按需补读。
                history_base = entry.get("history_base", _CODEX_UNKNOWN)
                file_limits = entry.get("limits"); file_limits_ts = entry.get("limits_ts")
                file_plan = entry.get("plan")
                file_g_limits = entry.get("g_limits"); file_g_ts = entry.get("g_ts")
                file_g_plan = entry.get("g_plan")
                file_r_limits = entry.get("reserve_limits"); file_r_ts = entry.get("reserve_limits_ts")
                file_last_total = entry.get("last_total")
                previous = entry.get("prev_total_key")
                prev_total_key = tuple(previous) if isinstance(previous, (list, tuple)) else None
                file_model = entry.get("active_model")
                response_ids = set(entry.get("response_ids") or [])
                pending_responses = list(entry.get("pending_responses") or [])
                last_legacy_snapshot = entry.get("last_legacy_snapshot")
                perf_trigger, perf_first = (list(entry.get("perf_state") or []) + [None, None])[:2]
                parse_start = append_from

            try:
                for record_kind, record in _iter_codex_usage_records(
                        f, start_offset=parse_start, end_offset=complete_offset):
                    if record_kind == "model":
                        file_model = record
                        continue
                    if record_kind == "trigger":
                        # 工具结果 / 用户消息写入：下一个请求从这一刻开始
                        trigger_ts = parse_ts(record)
                        if trigger_ts:
                            perf_trigger = int(trigger_ts.timestamp() * 1000)
                            perf_first = None
                        continue
                    if record_kind == "item":
                        # 模型开始输出思考或回复；一个请求取最早的那一刻作为首字时间
                        if (perf_trigger is None or record >= perf_trigger) and (
                                perf_first is None or record < perf_first):
                            perf_first = record
                        continue
                    try:
                        o = json.loads(record.decode("utf-8", errors="ignore"))
                    except Exception:
                        continue
                    ts = parse_ts(o.get("timestamp", ""))
                    if not ts:
                        continue
                    payload = o.get("payload") or {}
                    if payload.get("type") == "task_started":
                        pending_responses = []
                        last_legacy_snapshot = None
                        perf_trigger = int(ts.timestamp() * 1000)
                        perf_first = None
                        continue
                    is_response = o.get("type") == "token_usage_record"
                    response_id = None
                    if is_response:
                        usage = payload.get("usage") or {}
                        if not isinstance(usage, dict):
                            continue
                        # Persist the mirror across incremental scans split between the
                        # authoritative record and its legacy token_count notification.
                        response_usage = [usage.get(k, 0) or 0 for k in (
                            "input_tokens", "cached_input_tokens", "output_tokens", "reasoning_output_tokens")]
                        raw_id = payload.get("response_id")
                        response_id = hashlib.sha256(str(raw_id).encode()).hexdigest() if raw_id else None
                        if response_id and response_id in response_ids:
                            continue
                        if response_id:
                            response_ids.add(response_id)
                        response_total = payload.get("thread_token_usage") or {}
                        snapshot_key = [response_total.get(k, 0) or 0 for k in (
                            "input_tokens", "cached_input_tokens", "output_tokens", "reasoning_output_tokens")] + response_usage
                        if response_total and snapshot_key == last_legacy_snapshot:
                            # Attach identity to the legacy event already counted, so
                            # overlapping runtime segments can deduplicate it too.
                            prior_events = events
                            if not prior_events and append_from is not None:
                                prior_events = list(_iter_codex_cached_events(f))
                            if (response_id and prior_events
                                    and list(prior_events[-1][2:10]) == snapshot_key):
                                prior_events[-1][12] = response_id
                                if prior_events is not events:
                                    entry["event_cache_size"] = _codex_write_event_cache(f, prior_events)
                                    dedupe_paths.add(f)
                            last_legacy_snapshot = None
                            continue  # Legacy-first dual write, already counted.
                        pending_responses.append(response_usage)
                        owner = payload.get("thread_id")
                        if owner and session_id and owner != session_id:
                            continue  # A fork copied a parent's response and its mirror.
                        info = {"last_token_usage": usage,
                                "total_token_usage": payload.get("thread_token_usage") or {}}
                    else:
                        info = payload.get("info") or {}
                    last = info.get("last_token_usage") or {}
                    total = info.get("total_token_usage") or {}
                    total_key = None
                    duplicate_total = False
                    if total:
                        total_key = (total.get("input_tokens", 0) or 0,
                                     total.get("cached_input_tokens", 0) or 0,
                                     total.get("output_tokens", 0) or 0,
                                     total.get("reasoning_output_tokens", 0) or 0)
                        duplicate_total = not is_response and total_key == prev_total_key
                        prev_total_key = total_key
                        file_last_total = total
                    if not is_response and last:
                        mirror = [last.get(k, 0) or 0 for k in (
                            "input_tokens", "cached_input_tokens", "output_tokens", "reasoning_output_tokens")]
                        last_legacy_snapshot = list(total_key or (None,) * 4) + mirror
                        if mirror in pending_responses:
                            duplicate_total = True
                            pending_responses.remove(mirror)
                            if _codex_is_reserve_limits(payload.get("rate_limits")):
                                if _codex_backfill_reserve_mirror(f, events, entry, mirror):
                                    dedupe_paths.add(f)
                    rl = (o.get("payload") or {}).get("rate_limits")
                    if ts and rl:
                        ts_iso = ts.isoformat()
                        if file_g_ts is None or ts_iso > file_g_ts:
                            file_g_ts = ts_iso
                            file_g_limits = rl
                            file_g_plan = rl.get("plan_type")
                        if rl.get("limit_id") == "codex" and (file_limits_ts is None or ts_iso > file_limits_ts):
                            file_limits_ts = ts_iso
                            file_limits = rl
                            file_plan = rl.get("plan_type")
                        # Reserve 是第二缸油:额度独立展示,不混入主额度读数。
                        if _codex_is_reserve_limits(rl) and (file_r_ts is None or ts_iso > file_r_ts):
                            file_r_ts = ts_iso
                            file_r_limits = rl
                    # Codex may emit the same cumulative snapshot twice; in that case
                    # last_token_usage is repeated too, so counting it again overstates usage.
                    if ts and last and not duplicate_total:
                        dk = ts.astimezone().date().isoformat()
                        li = last.get("input_tokens", 0) or 0
                        lc = last.get("cached_input_tokens", 0) or 0
                        lo = last.get("output_tokens", 0) or 0
                        lr = last.get("reasoning_output_tokens", 0) or 0
                        # 无模型字段(老版本 CLI 日志/截断会话)标为 unknown,不冒充 gpt-5.5;
                        # 计费仍按 gpt-5.5 保守估算(下行 price_model 兜底)
                        model = _model_identity_id(file_model) or "unknown"
                        # 同一文件可先走主额度后切 Reserve:事件级额度优先于文件级模型。
                        if _codex_is_reserve_limits(rl):
                            model = _CODEX_RESERVE_MODEL
                        cost = _codex_estimated_cost(model, li, lc, lo)
                        totals = total_key if total_key is not None else (None, None, None, None)
                        # 这个请求的计时：有首字时间就算纯生成（并给出首字延迟），否则算端到端
                        end_ms = ts.timestamp() * 1000
                        gen = ttft = None
                        if perf_first is not None and end_ms > perf_first:
                            gen = round((end_ms - perf_first) / 1000, 3)
                            if perf_trigger is not None and perf_first >= perf_trigger:
                                ttft = round((perf_first - perf_trigger) / 1000, 3)
                        elif perf_trigger is not None and end_ms > perf_trigger:
                            gen = round((end_ms - perf_trigger) / 1000, 3)
                        # timestamp, local day, cumulative usage, incremental usage, cost,
                        # model, response id, generation seconds, time to first token
                        if li or lc or lo or lr:
                            events.append([ts.isoformat(), dk, *totals, li, lc, lo, lr, cost, model,
                                           response_id, gen, ttft])
                            perf_trigger = perf_first = None
            except OSError:
                continue

            if append_from is None:
                event_cache_size = _codex_write_event_cache(f, events)
                metadata = _codex_event_metadata(events)
                deduped_days = {}
                drop_count = 0
                dedupe_open = True
                was_canonical = False
                dedupe_paths.add(f)
            else:
                event_cache_size = _codex_append_event_cache(
                    f, events, int(entry.get("event_cache_size", 0) or 0))
                metadata = {
                    "event_count": int(entry.get("event_count", 0) or 0) + len(events),
                    "first_keys": entry.get("first_keys") or [],
                    "first_event_ts": entry.get("first_event_ts"),
                    "last_event_ts": (
                        str(events[-1][0]) if events else entry.get("last_event_ts")
                    ),
                }
                if len(metadata["first_keys"]) < 2 and metadata["event_count"]:
                    prefix_events = list(_iter_codex_cached_events(f, limit=2))
                    prefix_metadata = _codex_event_metadata(prefix_events)
                    metadata["first_keys"] = prefix_metadata["first_keys"]
                    metadata["first_event_ts"] = prefix_metadata["first_event_ts"]
                deduped_days = entry.get("deduped_days")
                if not isinstance(deduped_days, dict):
                    deduped_days = dict(entry.get("days") or {})
                drop_count = int(entry.get("drop_count", 0) or 0)
                dedupe_open = bool(entry.get("dedupe_open"))
                was_canonical = bool(entry.get("canonical"))
                if dedupe_open:
                    dedupe_paths.add(f)
                else:
                    for event in events:
                        _codex_add_event(deduped_days, event)

            fc[f] = {
                "sig": sig, "days": entry.get("days", {}) if isinstance(entry, dict) else {},
                "deduped_days": deduped_days,
                "session_id": session_id, "forked_from_id": forked_from_id,
                "limits": file_limits, "limits_ts": file_limits_ts, "plan": file_plan,
                "g_limits": file_g_limits, "g_ts": file_g_ts, "g_plan": file_g_plan,
                "reserve_limits": file_r_limits, "reserve_limits_ts": file_r_ts,
                "last_total": file_last_total, "prev_total_key": prev_total_key,
                "active_model": file_model, "parser_version": _CODEX_PARSER_VERSION,
                "accounting_version": _CODEX_ACCOUNTING_VERSION,
                "response_ids": sorted(response_ids), "pending_responses": pending_responses,
                "last_legacy_snapshot": last_legacy_snapshot,
                "perf_state": [perf_trigger, perf_first],
                # 整份解析过的才带全了计时；只续读过新增部分的，旧事件还没有
                "perf_v": (_CODEX_PERF_VERSION if append_from is None
                           else (entry.get("perf_v") if isinstance(entry, dict) else None)),
                "file_id": file_id, "parsed_size": complete_offset,
                "parsed_guard": (None if complete_offset is None
                                 else _codex_offset_guard(f, complete_offset)),
                "event_cache_size": event_cache_size,
                "event_count": metadata["event_count"],
                "first_keys": metadata["first_keys"],
                "first_event_ts": metadata["first_event_ts"],
                "last_event_ts": metadata["last_event_ts"],
                "drop_count": drop_count, "dedupe_open": dedupe_open,
                "canonical": was_canonical,
                "dedupe_peers": entry.get("dedupe_peers") if isinstance(entry, dict) else None,
            }
            if history_base is not _CODEX_UNKNOWN:
                fc[f]["history_base"] = history_base
            cache["_dirty"] = True
            if _time.monotonic() >= next_checkpoint:
                _save_scan_cache(cache)
                next_checkpoint = _time.monotonic() + _CODEX_SCAN_CHECKPOINT_INTERVAL

    for p in stale:
        fc.pop(p, None)
        _codex_remove_event_cache(p)
        cache["_dirty"] = True

    linked_paths = _codex_link_segment_mirrors(fc)
    if linked_paths:
        dedupe_paths.update(linked_paths)
    # 项目路径按需补齐,让 Codex 参与项目足迹与回顾页。没读到也写空串占位,
    # 免得每轮扫描都为同一批读不出 cwd 的会话重复开文件。
    horizon = (datetime.now() - timedelta(days=_CODEX_PROJECT_BACKFILL_DAYS)).isoformat()
    pending, skipped = [], []
    for f, entry in fc.items():
        if not isinstance(entry, dict) or "proj" in entry:
            continue
        stamp = str(entry.get("last_event_ts") or "")
        (pending if stamp >= horizon else skipped).append((stamp, f, entry))
    if pending or skipped:
        # 窗口外的直接占位，不开文件；窗口内的最近活跃优先，按轮次上限分摊。
        for _, _f, entry in skipped:
            entry["proj"] = ""
        pending.sort(reverse=True)
        for _, f, entry in pending[:_CODEX_PROJECT_BACKFILL_PER_SCAN]:
            entry["proj"] = _codex_session_cwd(f) or ""
        cache["_dirty"] = True

    # A session can briefly exist in active and archived directories together.
    # Select the more complete copy before applying fork/replay deduplication.
    canonical_fc = _codex_canonical_file_cache(fc)
    for f, entry in fc.items():
        is_canonical = f in canonical_fc
        if is_canonical and not entry.get("canonical"):
            dedupe_paths.add(f)
        if entry.get("canonical") != is_canonical:
            entry["canonical"] = is_canonical
            cache["_dirty"] = True

    # Different runtime segments can overlap responses while sharing a thread ID.
    # Rebuild these groups together so a warm scan cannot retain a stale duplicate.
    session_groups = {}
    for path, entry in canonical_fc.items():
        session_groups.setdefault(entry.get("session_id") or path, []).append(path)
    shared_seen = {}
    for sid, paths in session_groups.items():
        peers = sorted(paths)
        for path in paths:
            entry = canonical_fc[path]
            if entry.get("dedupe_peers") != peers:
                entry["dedupe_peers"] = peers
                dedupe_paths.add(path)
                cache["_dirty"] = True
        if len(paths) > 1:
            seen = set()
            for path in paths:
                shared_seen[path] = seen
                dedupe_paths.add(path)

    for f in sorted(dedupe_paths):
        entry = canonical_fc.get(f)
        if entry is None:
            continue
        try:
            drop_count, dedupe_open = _codex_cached_drop_count(f, entry, canonical_fc)
            deduped_days = _codex_days_from_cached_events(
                f, start_index=drop_count, event_count=entry.get("event_count"),
                seen_responses=shared_seen.get(f))
        except OSError:
            _codex_clear_event_cache(fc)
            cache["_dirty"] = True
            raise
        if (entry.get("drop_count") != drop_count or
                entry.get("dedupe_open") != dedupe_open or
                entry.get("deduped_days") != deduped_days):
            entry["drop_count"] = drop_count
            entry["dedupe_open"] = dedupe_open
            entry["deduped_days"] = deduped_days
            cache["_dirty"] = True

    for f, entry in fc.items():
        days = entry.get("deduped_days", {}) if f in canonical_fc else {}
        if entry.get("days") != days:
            entry["days"] = days
            cache["_dirty"] = True

    # Assembly: per-day → range buckets
    def _codex_range_keys(d):
        ks = ["all"]
        if d == today_d: ks.append("today")
        if d == yest_d: ks.append("yesterday")
        if d >= week_d: ks.append("week")
        if lw_start_d <= d < lw_end_d: ks.append("last_week")
        if d >= month_d: ks.append("month")
        if d >= year_d: ks.append("year")
        return ks

    (live_days, live_reserve_days, main_sources, reserve_sources,
     main_sessions, reserve_sessions) = _codex_split_sources(canonical_fc)
    _codex_migrate_mixed_ledger(main_sources, reserve_sources)

    merged_days = ledger_reconcile("codex", live_days, main_sources)
    merged_reserve_days = ledger_reconcile(
        "codex_reserve", live_reserve_days, reserve_sources)

    def _assemble_codex_ranges(target, days, sessions):
        for dk, day in days.items():
            try:
                d = date.fromisoformat(dk)
            except ValueError:
                continue
            for key in _codex_range_keys(d):
                bucket = target[key]
                bucket["in"] += day.get("in", 0)
                bucket["cached"] += day.get("cached", 0)
                bucket["out"] += day.get("out", 0)
                bucket["reason"] += day.get("reason", 0)
                bucket["cost"] += day.get("cost", 0.0)
                bucket["sessions"].update(sessions.get(dk, ()))
                for model, usage in (day.get("models") or {}).items():
                    _add_model_usage(
                        bucket["models"], model, usage.get("in", 0),
                        usage.get("out", 0), usage.get("cr", 0),
                        usage.get("cw", 0), usage.get("reason", 0),
                        usage.get("cost", 0))
                if day.get("perf"):
                    _perf_merge(bucket.setdefault("perf", {}), day["perf"])

    _assemble_codex_ranges(B, merged_days, main_sessions)

    # Reserve is independently attributed down to source, session, day and hour.
    RB = {k: {"in": 0, "cached": 0, "out": 0, "reason": 0, "cost": 0.0,
              "sessions": set(), "models": {}}
          for k in RANGE_KEYS}
    _assemble_codex_ranges(RB, merged_reserve_days, reserve_sessions)

    # Find latest limits across all cached files
    latest_limits = None; latest_ts = None; plan_type = None
    reserve_limits = None; reserve_ts = None
    g_limits = None; g_ts = None
    for entry in fc.values():
        if entry.get("limits_ts"):
            if latest_ts is None or entry["limits_ts"] > latest_ts:
                latest_ts = entry["limits_ts"]
                latest_limits = entry["limits"]
                plan_type = entry["plan"]
        if entry.get("reserve_limits_ts"):
            if reserve_ts is None or entry["reserve_limits_ts"] > reserve_ts:
                reserve_ts = entry["reserve_limits_ts"]
                reserve_limits = entry["reserve_limits"]
        if entry.get("g_ts"):
            if g_ts is None or entry["g_ts"] > g_ts:
                g_ts = entry["g_ts"]
                g_limits = entry["g_limits"]

    selected_limits_ts = latest_ts
    if (latest_limits is None and g_limits is not None
            and not _codex_is_reserve_limits(g_limits)):
        latest_limits = g_limits
        plan_type = (g_limits or {}).get("plan_type")
        selected_limits_ts = g_ts

    # 读数时间:live 真正胜出时用抓取时刻,否则用日志里那条记录的时间。
    # live_updated 只在 if live 分支内有定义,先在外面兜底。
    limits_updated = _iso_to_epoch(selected_limits_ts)
    live = None if local_only else fetch_codex_live_limits()
    if live:
        live_limits, live_plan, live_updated = live
        if _codex_live_snapshot_is_current(live_updated, selected_limits_ts):
            latest_limits = live_limits
            plan_type = live_plan or (live_limits or {}).get("plan_type") or plan_type
            limits_updated = int(live_updated)

    # 窗口翻篇后本机又消耗了多少 —— 用来区分「确实回满了」和「读数已经失真」。
    # now_epoch=0 让映射函数只做槽位归类,不触发过期处理。
    slots = _codex_quota_values(latest_limits, now_epoch=0)
    limits_consumed = {
        "p5": _codex_used_since(merged_days, slots["r5"]),
        "pw": _codex_used_since(merged_days, slots["rw"]),
    }

    # For third-party providers the official OpenAI quota is not meaningful,
    # and stale limits from older sessions must not be shown.
    if _codex_is_custom_provider():
        latest_limits = None
        reserve_limits = None
        plan_type = None

    cur_total = None
    if cur_file:
        entry = fc.get(cur_file)
        if entry:
            cur_total = entry.get("last_total")

    reserve_quota = None
    if reserve_limits:
        r_primary = (reserve_limits.get("primary") or {})
        is_week = r_primary.get("window_minutes") == 7 * 24 * 60
        pct_key, reset_key = ("pw", "rw") if is_week else ("p5", "r5")
        initial = _codex_quota_values(reserve_limits, now_epoch=0)
        consumed = _codex_used_since(merged_reserve_days, initial[reset_key])
        normalized = _codex_quota_values(
            reserve_limits, consumed={pct_key: consumed})
        reserve_quota = {
            "used_percent": normalized[pct_key],
            "resets_at": normalized[reset_key],
            "window_minutes": r_primary.get("window_minutes"),
            "plan": reserve_limits.get("plan_type"),
            "updated": _iso_to_epoch(reserve_ts),
            "stale": normalized[f"{pct_key}_stale"],
        }

    return {
        "ranges": B,
        "reserve_ranges": RB,
        "reserve_quota": reserve_quota,
        "cur_total": cur_total,
        "limits": latest_limits,
        "plan": plan_type,
        "limits_updated": limits_updated,
        "limits_consumed": limits_consumed,
    }


def _codex_used_since(days, since_epoch):
    """since_epoch 之后本机消耗的 codex token;拿不到就返回 None。

    账本里 in 已含 cached,所以口径是 in+out(与 hours 一致)。起始那天按 hours[24]
    从重置小时切起;宁可把重置那个整点全算进来,也不要漏报消耗——漏报会让一份
    已经失真的额度读数被当成"还满着"。
    """
    if not isinstance(days, dict) or not since_epoch:
        return None
    try:
        start = datetime.fromtimestamp(float(since_epoch))
    except (TypeError, ValueError, OverflowError, OSError):
        return None
    start_day = start.date().isoformat()
    total = 0
    for dk, day in days.items():
        if not isinstance(day, dict) or dk < start_day:
            continue
        whole_day = int(day.get("in", 0) or 0) + int(day.get("out", 0) or 0)
        if dk > start_day:
            total += whole_day
            continue
        hours = day.get("hours") or []
        # 没有小时分布(老账本条目)就整天算,保守方向是宁多勿少
        total += sum(int(h or 0) for h in hours[start.hour:24]) if hours else whole_day
    return total


def _codex_quota_values(limits, now_epoch=None, consumed=None):
    """Map Codex rate-limit slots by duration; primary/secondary roles can change.

    consumed = {"p5": n, "pw": n}:该窗口 resets_at 之后本机又消耗了多少 token。
    """
    values = {"p5": None, "pw": None, "r5": None, "rw": None,
              "p5_stale": False, "pw_stale": False}
    for slot_name in ("primary", "secondary"):
        slot = (limits or {}).get(slot_name) or {}
        if not slot:
            continue
        minutes = slot.get("window_minutes")
        # Older logs use primary=5h and secondary=7d. Newer plans may expose
        # the 7d window as primary with no secondary, so duration is canonical.
        is_week = minutes == 7 * 24 * 60 or (minutes is None and slot_name == "secondary")
        pct_key, reset_key = ("pw", "rw") if is_week else ("p5", "r5")
        values[pct_key] = slot.get("used_percent")
        values[reset_key] = slot.get("resets_at")

    now_epoch = now_epoch if now_epoch is not None else int(datetime.now().timestamp())
    for pct_key, reset_key in (("p5", "r5"), ("pw", "rw")):
        reset = values[reset_key]
        if not reset or now_epoch <= reset:
            continue
        # 窗口已经翻篇。此后一个 token 都没用 = 确实回满了;用过 = 这份读数已经
        # 失真,标出来让界面说"已过期"。谎报满额比承认不知道危险得多(issue #63)。
        if (consumed or {}).get(pct_key) == 0:
            values[pct_key] = 0.0
            values[reset_key] = None
        elif values[pct_key] is not None:
            values[f"{pct_key}_stale"] = True
    return values


# ---------- Gemini / Antigravity CLI ----------
# 日志:
# - Gemini CLI: ~/.gemini/tmp/<projectHash>/chats/{session-*.json,session-*.jsonl,<parent>/*.jsonl}
#   assistant 行 type=="gemini",tokens={input,output,cached,thoughts,total}
# - Antigravity CLI: ~/.gemini/antigravity-cli/conversations/<uuid>.db
# - T3 Code ACP: <T3 home>/userdata/providers/antigravity/<profile>/antigravity-acp/conversations/<uuid>.db
#   gen_metadata 表存储 protobuf 逐步生成指标(包含 input, output, cached, thoughts, model, start_time)
def _t3_antigravity_db_files():
    home = _expand_path(os.environ.get("T3CODE_HOME")) or os.path.join(HOME, ".t3")
    providers = os.path.join(os.path.realpath(home), "userdata", "providers", "antigravity")
    if os.path.normcase(os.path.realpath(providers)) != os.path.normcase(providers):
        return
    for profile in glob.iglob(os.path.join(glob.escape(providers), "*")):
        conversations = os.path.join(profile, "antigravity-acp", "conversations")
        if os.path.normcase(os.path.realpath(conversations)) != os.path.normcase(conversations):
            continue
        # Profile discovery only reads the provider's direct SQLite files.
        for path in glob.iglob(os.path.join(glob.escape(conversations), "*.db")):
            if os.path.normcase(os.path.realpath(path)) == os.path.normcase(path):
                yield path


def _gemini_session_files():
    files = list(_t3_antigravity_db_files())
    roots = _path_candidates("TOKEI_GEMINI_DIR", GEMINI_DIR, *GEMINI_DIRS)
    patterns = []
    for root in roots:
        root = glob.escape(root)
        patterns.extend((
            os.path.join(root, "*.db"),
            os.path.join(root, "**", "*.db"),
            os.path.join(root, "*", "chats", "session-*.json"),
            os.path.join(root, "*", "chats", "**", "*.jsonl"),
            os.path.join(root, "**", "session-*.json"),
            os.path.join(root, "**", "session-*.jsonl"),
        ))
    for pattern in patterns:
        files.extend(glob.glob(pattern, recursive=True))
    canonical = (os.path.realpath(path) for path in files if os.path.isfile(path)
                 and os.path.basename(path).casefold() != "conversation_summaries.db")
    return sorted({os.path.normcase(path): path for path in canonical}.values())


_PROTO_VARINT_MAX_BYTES = 10  # protobuf 规范:64 位整数最多 10 个字节


def _decode_proto_varint(data, offset):
    """坏数据不封顶会让 val 长成百万位大整数,每轮 |= 都是 O(n),整体退化成 O(n²)。"""
    val = 0
    shift = 0
    for _ in range(_PROTO_VARINT_MAX_BYTES):
        if offset >= len(data):
            break
        b = data[offset]
        offset += 1
        val |= (b & 0x7F) << shift
        if not (b & 0x80):
            return val, offset
        shift += 7
    raise ValueError("varint 超过 64 位,当坏数据处理")


def _parse_proto_fields(data):
    i = 0
    fields = []
    while i < len(data):
        try:
            key, i = _decode_proto_varint(data, i)
            field_num = key >> 3
            wire_type = key & 0x7
            if wire_type == 0:
                val, i = _decode_proto_varint(data, i)
            elif wire_type == 2:
                length, i = _decode_proto_varint(data, i)
                # 越界不能靠切片静默截短:截出来的碎片会被当成合法子消息继续解析。
                if length < 0 or i + length > len(data):
                    break
                val = data[i:i + length]
                i += length
            elif wire_type in (1, 5):
                width = 8 if wire_type == 1 else 4
                if i + width > len(data):
                    break
                val = data[i:i + width]
                i += width
            else:
                break
        except Exception:
            break
        fields.append((field_num, wire_type, val))
    return fields


# gen_metadata.data 的字段号是逆向出来的,没有官方 schema:
# 1 = 单次生成记录,其中 19=模型名,
#     4={2:输入(不含缓存), 3:输出(含思考), 5:缓存读, 9:思考, 10:回复},本机 38/38 条满足 3 = 9 + 10,
#     11=首字延迟、12=首字到结束的流式时长(google.protobuf.Duration{1:秒, 2:纳秒}),
# 9→4→1 = 生成开始时间(秒)。Google 一改编号这里就会静默解出错数,所以下面做了上界校验。
# 思考在首字之后的流式阶段生成:本机 33 条思考 ≥1000 的记录里,流式时长随思考量线性增长,
# (思考 + 回复) / 流式时长稳定在 ~110–150 tok/s,而只算回复会在 1–90 tok/s 间乱跳。
# 所以速度 = (思考 + 回复) / 流式时长,首字延迟里不含思考。
_ANTIGRAVITY_MAX_TOKENS = 100_000_000  # 单次生成的 token 上界,超了就是解析错位
_ANTIGRAVITY_MIN_TS = 1_577_836_800    # 2020-01-01,更早的时间戳必然是错位


def _proto_duration_seconds(data):
    seconds = nanos = 0
    for fn, wt, value in _parse_proto_fields(data):
        if wt == 0 and fn == 1:
            seconds = value
        elif wt == 0 and fn == 2:
            nanos = value
    return seconds + nanos / 1e9


def _antigravity_gen_step(record, fallback_ts=None):
    """解一条生成记录 → (model, input, output, cached, thoughts, ts_sec, timing);解不出返回 None。

    output 只算回复部分（字段 4.3 已含思考，再加 thoughts 会算两遍）；
    timing = (首字延迟秒, 流式秒)，记录里没有就是 None。"""
    model = "unknown"
    inp = out = cached = thoughts = 0
    response = None
    ts_sec = None
    ttft = stream = None
    for sfn, swt, sval in _parse_proto_fields(record):
        if sfn in (11, 12) and swt == 2:
            value = _proto_duration_seconds(sval)
            if sfn == 11:
                ttft = value
            else:
                stream = value
        elif sfn == 19 and swt == 2:
            try:
                model = sval.decode("utf-8")
            except UnicodeDecodeError:
                pass
        elif sfn == 4 and swt == 2:
            for tfn, twt, tval in _parse_proto_fields(sval):
                if twt != 0:
                    continue
                if tfn == 2:
                    inp = tval
                elif tfn == 3:
                    out = tval
                elif tfn == 5:
                    cached = tval
                elif tfn == 9:
                    thoughts = tval
                elif tfn == 10:
                    response = tval
        elif sfn == 9 and swt == 2:
            for tfn, twt, tval in _parse_proto_fields(sval):
                if tfn == 4 and twt == 2:
                    for stfn, stwt, stval in _parse_proto_fields(tval):
                        if stfn == 1 and stwt == 0:
                            ts_sec = stval
    # 账本是逐日高水位,虚高数字一旦写进去就永久留着且无法纠正 —— 宁可丢也不能记错。
    if not isinstance(ts_sec, int) or not (_ANTIGRAVITY_MIN_TS <= ts_sec <= 1 << 34):
        ts_sec = fallback_ts
    if not isinstance(ts_sec, int) or not (_ANTIGRAVITY_MIN_TS <= ts_sec <= 1 << 34):
        return None
    if max(inp, out, cached, thoughts) > _ANTIGRAVITY_MAX_TOKENS:
        return None
    if not model or len(model) > 120 or not model.isprintable():
        model = "unknown"
    out = response if response is not None else max(out - thoughts, 0)
    timing = (ttft, stream) if ttft is not None and stream is not None else None
    return model, inp, out, cached, thoughts, ts_sec, timing


def _decode_packed_varints(data):
    values = []
    offset = 0
    while offset < len(data):
        value, offset = _decode_proto_varint(data, offset)
        values.append(value)
    return values


def _antigravity_step_timestamp(metadata):
    """Current Antigravity stores a google.protobuf.Timestamp in steps.metadata field 1."""
    for field_num, wire_type, value in _parse_proto_fields(metadata or b""):
        if field_num != 1 or wire_type != 2:
            continue
        for sub_num, sub_wire, sub_value in _parse_proto_fields(value):
            if sub_num == 1 and sub_wire == 0 \
                    and _ANTIGRAVITY_MIN_TS <= sub_value <= 1 << 34:
                return sub_value
    return None


def _load_antigravity_db(path):
    """从 Antigravity conversations/*.db 的 gen_metadata 表解析逐步 token 用量"""
    events = []
    max_ts = ""
    sid = os.path.splitext(os.path.basename(path))[0]
    conn = None
    try:
        conn = _sqlite_open_readonly(path, timeout=1)
        rows = conn.execute("SELECT idx, data FROM gen_metadata ORDER BY idx ASC").fetchall()
        try:
            step_rows = conn.execute("SELECT idx, metadata FROM steps").fetchall()
        except sqlite3.Error:
            step_rows = []
        try:
            ids = conn.execute("SELECT DISTINCT cascade_id FROM trajectory_meta "
                               "WHERE cascade_id IS NOT NULL LIMIT 2").fetchall()
        except sqlite3.Error:
            ids = []  # Legacy databases use the conversation filename as their ID.
        if len(ids) == 1 and isinstance(ids[0][0], str) and ids[0][0].strip():
            sid = ids[0][0].strip()
    except Exception:
        return None
    finally:
        if conn is not None:
            conn.close()

    step_timestamps = {
        int(step_idx): timestamp
        for step_idx, metadata in step_rows
        if (timestamp := _antigravity_step_timestamp(metadata)) is not None
    }

    for idx, data in rows:
        if not data:
            continue
        fields = _parse_proto_fields(data)
        referenced_steps = []
        for fn, wt, val in fields:
            if fn == 2 and wt == 2:
                try:
                    referenced_steps.extend(_decode_packed_varints(val))
                except ValueError:
                    pass
        fallback_ts = next((step_timestamps.get(step_idx) for step_idx in referenced_steps
                            if step_timestamps.get(step_idx) is not None), None)
        record_index = 0
        for fn, wt, val in fields:
            if fn != 1 or wt != 2:
                continue
            # 逐条兜异常:一行坏数据不该把同一个库里的好数据一起带走。
            try:
                step = _antigravity_gen_step(val, fallback_ts=fallback_ts)
            except Exception:
                step = None
            if step is None:
                continue
            model, inp, out, cached, thoughts, ts_sec, timing = step
            iso_ts = datetime.fromtimestamp(ts_sec, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
            if iso_ts > max_ts:
                max_ts = iso_ts
            events.append({
                "timing": list(timing) if timing else None,
                "id": f"{sid}.db:{idx}:{record_index}",
                "timestamp": iso_ts,
                "model": model,
                "tokens": {
                    "input": inp + cached,
                    "output": out,
                    "cached": cached,
                    "thoughts": thoughts,
                },
            })
            record_index += 1

    if not events:
        return None
    return {
        "sid": sid,
        "db_identity_checked": True,
        "updated": max_ts,
        "rank": 3,
        "events": events,
    }


def _gemini_apply_messages(message_map, messages, replace=False):
    if replace:
        message_map.clear()
    if isinstance(messages, dict):
        messages = [messages]
    if not isinstance(messages, list):
        return
    for message in messages:
        if not isinstance(message, dict):
            continue
        message_id = message.get("id")
        if message_id:
            message_map[str(message_id)] = message


def _load_gemini_usage_file(path):
    if path.endswith(".db"):
        return _load_antigravity_db(path)
    metadata = {}
    messages = {}
    rank = 2 if path.endswith(".jsonl") else 1
    try:
        if rank == 1:
            with open(path, "r", encoding="utf-8", errors="ignore") as handle:
                record = json.load(handle)
            if not isinstance(record, dict):
                return None
            metadata.update(record)
            _gemini_apply_messages(messages, record.get("messages"))
        else:
            with open(path, "r", encoding="utf-8", errors="ignore") as handle:
                for line in handle:
                    try:
                        record = json.loads(line)
                    except Exception:
                        continue
                    if not isinstance(record, dict):
                        continue
                    rewind_id = record.get("$rewindTo")
                    if isinstance(rewind_id, str):
                        keys = list(messages)
                        if rewind_id in messages:
                            for message_id in keys[keys.index(rewind_id):]:
                                messages.pop(message_id, None)
                        else:
                            messages.clear()
                        continue
                    if isinstance(record.get("id"), str):
                        messages[record["id"]] = record
                        continue
                    updates = record.get("$set")
                    if isinstance(updates, dict):
                        if isinstance(updates.get("messages"), list):
                            _gemini_apply_messages(messages, updates["messages"], replace=True)
                        metadata.update(updates)
                        continue
                    pushed = record.get("$push")
                    if isinstance(pushed, dict):
                        _gemini_apply_messages(messages, pushed.get("messages"))
                        continue
                    if isinstance(record.get("sessionId"), str):
                        metadata.update(record)
                        _gemini_apply_messages(messages, record.get("messages"))
    except OSError:
        return None

    events = []
    for message_id, message in messages.items():
        tokens = message.get("tokens")
        if message.get("type") != "gemini" or not isinstance(tokens, dict):
            continue
        timestamp = message.get("timestamp")
        if not timestamp:
            continue
        events.append({
            "id": message_id,
            "timestamp": timestamp,
            "model": message.get("model") or "unknown",
            "tokens": {
                "input": int(tokens.get("input", 0) or 0),
                "output": int(tokens.get("output", 0) or 0),
                "cached": int(tokens.get("cached", 0) or 0),
                "thoughts": int(tokens.get("thoughts", 0) or 0),
            },
        })
    return {
        "sid": metadata.get("sessionId") or os.path.basename(path),
        "updated": metadata.get("lastUpdated") or "",
        "rank": rank,
        "events": events,
    }


# 1：Antigravity 的输出不再重复计入思考 token，并带上首字延迟与流式时长。
# 3：TTFT 改存细分桶直方图，取中位数。
# 账本按「取大」合并，修正后更小的数要靠版本号才能替换掉旧记录。
_GEMINI_PARSE_VERSION = 3
# Pricing migration is independent of token parsing: existing source DBs may
# contain only part of a retained day and must not replace its historical total.
_ANTIGRAVITY_ROLE_PRICING_VERSION = 1


def _gemini_event_cost(model, inp, out, cached, thoughts):
    price = gemini_price(model)
    return (max(inp - cached, 0) * price["in"]
            + cached * price["cache_read"]
            + (out + thoughts) * price["out"]) / 1e6


def _reprice_antigravity_day(day):
    if day.get("_role_pricing_version", 0) >= _ANTIGRAVITY_ROLE_PRICING_VERSION:
        return False
    delta = 0.0
    matched = False
    for model, usage in (day.get("models") or {}).items():
        normalized = _normalize(model)
        if not normalized or normalized.removeprefix("google/") not in _ANTIGRAVITY_MODEL_ALIASES:
            continue
        cost = _gemini_event_cost(model, usage.get("in", 0), usage.get("out", 0),
                                  usage.get("cached", 0), usage.get("thoughts", 0))
        delta += cost - usage.get("cost", 0)
        usage["cost"] = cost
        matched = True
    if matched:
        day["cost"] = max(day.get("cost", 0) + delta, 0.0)
        day["_role_pricing_version"] = _ANTIGRAVITY_ROLE_PRICING_VERSION
    return matched


def _reprice_antigravity_ledger():
    """Correct retained role-model costs even when the source DB was removed."""
    changed_days = set()
    for dk, day in _load_ledger().get("tools", {}).get("gemini", {}).items():
        for record in (day, *(day.get("_sources") or {}).values()):
            if _reprice_antigravity_day(record):
                changed_days.add(dk)
    if changed_days:
        _ledger_mark_dirty(changed_days)


def scan_gemini(bounds, cache):
    _reprice_antigravity_ledger()
    ledger_touch("gemini")
    fc = cache.setdefault("gemini", {})
    files = _gemini_session_files()

    stale = set(fc)
    for path in files:
        stale.discard(path)
        try:
            stat = os.stat(path)
        except OSError:
            continue
        # SQLite 的新数据可能全在 -wal 里,主库 mtime/size 一动不动 —— 只看主库会永不刷新。
        is_db = path.endswith(".db")
        signature = (_sqlite_signature(path) if is_db
                     else f"{stat.st_mtime_ns}:{stat.st_size}")
        entry = fc.get(path)
        if (entry and entry.get("sig") == signature and entry.get("v") == _GEMINI_PARSE_VERSION
                and (not is_db or entry.get("db_identity_checked"))):
            continue
        parsed = _load_gemini_usage_file(path)
        if parsed is None:
            continue
        parsed["v"] = _GEMINI_PARSE_VERSION
        parsed["sig"] = signature
        parsed["mtime"] = stat.st_mtime_ns
        fc[path] = parsed
        cache["_dirty"] = True

    _remember_antigravity_quota_usage(fc)
    for path in stale:
        fc.pop(path, None)
        cache["_dirty"] = True

    sessions = {}
    for path, entry in fc.items():
        sid = entry.get("sid") or path
        score = (int(entry.get("rank", 0)), entry.get("updated") or "", int(entry.get("mtime", 0)))
        current = sessions.get(sid)
        if current is None or score > current[0]:
            sessions[sid] = (score, entry)

    source_days = {}
    live_sessions = {}
    for sid, (_, entry) in sessions.items():
        session_days = source_days.setdefault(sid, {})
        for event in entry.get("events", []):
            dt = parse_ts(event.get("timestamp", ""))
            if dt is None:
                continue
            dt = dt.astimezone()
            tokens = event.get("tokens") or {}
            model = event.get("model") or "unknown"
            inp = int(tokens.get("input", 0) or 0)
            out = int(tokens.get("output", 0) or 0)
            cached = int(tokens.get("cached", 0) or 0)
            thoughts = int(tokens.get("thoughts", 0) or 0)
            cost = _gemini_event_cost(model, inp, out, cached, thoughts)
            day_key = dt.date().isoformat()
            day = session_days.setdefault(
                day_key, {"in": 0, "out": 0, "cached": 0, "thoughts": 0,
                          "cost": 0.0, "models": {}, "hours": [0] * 24,
                          "_ledger_version": _GEMINI_PARSE_VERSION,
                          "_role_pricing_version": _ANTIGRAVITY_ROLE_PRICING_VERSION})
            live_sessions.setdefault(day_key, set()).add(sid)
            timing = event.get("timing")
            if timing:
                _perf_add(day.setdefault("perf", {}), model, out + thoughts, timing[1], timing[0])
            day["in"] += inp; day["out"] += out; day["cached"] += cached
            day["thoughts"] += thoughts; day["cost"] += cost
            day["hours"][dt.hour] += inp + out + thoughts
            model_usage = day["models"].setdefault(
                model, {"in": 0, "out": 0, "cached": 0, "thoughts": 0, "cost": 0.0})
            model_usage["in"] += inp; model_usage["out"] += out
            model_usage["cached"] += cached; model_usage["thoughts"] += thoughts
            model_usage["cost"] += cost

    B = {k: {"in": 0, "out": 0, "cached": 0, "thoughts": 0, "cost": 0.0,
             "models": {}, "sessions": set()}
         for k in RANGE_KEYS}
    # 会话数只能来自现存日志(被清日志无从归属)
    for dk, sids in live_sessions.items():
        try:
            d = date.fromisoformat(dk)
        except ValueError:
            continue
        for key in classify_date(d, bounds):
            B[key]["sessions"].update(sids)

    days = {}
    for dk, day in ledger_reconcile("gemini", {}, source_days).items():
        try:
            d = date.fromisoformat(dk)
        except ValueError:
            continue
        days[dk] = {key: value for key, value in day.items() if key != "_sources"}
        for key in classify_date(d, bounds):
            bucket = B[key]
            bucket["in"] += day.get("in", 0); bucket["out"] += day.get("out", 0)
            bucket["cached"] += day.get("cached", 0)
            bucket["thoughts"] += day.get("thoughts", 0); bucket["cost"] += day.get("cost", 0)
            if day.get("perf"):
                _perf_merge(bucket.setdefault("perf", {}), day["perf"])
            for model, usage in (day.get("models") or {}).items():
                model_usage = bucket["models"].setdefault(
                    model, {"in": 0, "out": 0, "cached": 0,
                            "thoughts": 0, "cost": 0.0})
                for field in ("in", "out", "cached", "thoughts"):
                    model_usage[field] += usage.get(field, 0)
                model_usage["cost"] += usage.get("cost", 0)
    return {"ranges": B, "days": days}


def _tokei_config():
    cfg = _load_json(os.path.join(_USER_DIR, "config.json"), {})
    return cfg if isinstance(cfg, dict) else {}


# Antigravity queries an already-running loopback language server.
_PROVIDER_QUOTA_TTL = 300
_PROVIDER_QUOTA_FALLBACK_TTL = 3600
_PROVIDER_QUOTA_MAX_RESPONSE_BYTES = 2 * 1024 * 1024
_PROVIDER_QUOTA_CACHE_LOCK = threading.Lock()
def _antigravity_quota_enabled():
    override = os.environ.get("TOKEI_ANTIGRAVITY_QUOTA")
    if override in ("0", "1"):
        return override == "1"
    return bool(_tokei_config().get("antigravity_quota_enabled", True))


def _provider_number(value):
    if isinstance(value, bool):
        return None
    if isinstance(value, (int, float)):
        number = float(value)
    elif isinstance(value, str):
        try:
            number = float(value.strip())
        except (TypeError, ValueError):
            return None
    else:
        return None
    return number if math.isfinite(number) else None


def _provider_integer(value):
    number = _provider_number(value)
    return int(number) if number is not None and number.is_integer() else None


def _provider_percent(value):
    number = _provider_number(value)
    return round(max(0.0, min(100.0, number)), 6) if number is not None else None


def _first_present(mapping, *keys):
    if not isinstance(mapping, dict):
        return None
    for key in keys:
        value = mapping.get(key)
        if value is not None:
            return value
    return None


def _provider_epoch(value):
    if isinstance(value, dict):
        value = _first_present(value, "seconds", "epochSeconds", "epoch_seconds")
    number = _provider_number(value)
    if number is not None:
        if number > 100_000_000_000:
            number /= 1000.0
        return int(number) if number > 0 else None
    parsed = parse_ts(value) if isinstance(value, str) else None
    if parsed:
        epoch = int(parsed.timestamp())
        return epoch if epoch > 0 else None
    return None


def _provider_window(window_id, title, used_pct=None, reset=None, window_minutes=None,
                     detail=None, usage_known=True):
    return {
        "id": str(window_id),
        "title": str(title),
        "used_pct": _provider_percent(used_pct),
        "reset": _provider_epoch(reset),
        "window_minutes": int(window_minutes) if isinstance(window_minutes, (int, float))
        and window_minutes > 0 else None,
        "detail": str(detail) if detail else None,
        "usage_known": bool(usage_known),
    }


def _provider_credential_marker(provider, *parts):
    material = "\0".join(str(part or "") for part in (provider,) + parts)
    return hashlib.sha256(material.encode("utf-8")).hexdigest()


def _provider_quota_exhausted_reset_at(quota, now_epoch=None):
    """Return the earliest exhausted reset while all known windows remain active."""
    if not isinstance(quota, dict):
        return None
    now = float(now_epoch if now_epoch is not None else datetime.now().timestamp())
    exhausted_resets = []
    for window in quota.get("windows") or []:
        if not isinstance(window, dict):
            continue
        # A model-specific limit must not slow polling for other usable models.
        if window.get("scope") == "model":
            continue
        used = _provider_number(window.get("used_pct"))
        reset_epoch = _provider_number(window.get("reset"))
        # Another window may reset before the exhausted window does.
        if reset_epoch is not None and reset_epoch <= now:
            return None
        if used is not None and used >= 100.0 and reset_epoch is not None:
            exhausted_resets.append(reset_epoch)
    return min(exhausted_resets) if exhausted_resets else None


def _cached_provider_quota(provider, marker, max_age, now_epoch=None, stale=False):
    with _PROVIDER_QUOTA_CACHE_LOCK:
        root = _load_json(PROVIDER_QUOTA_CACHE, {})
    entry = (root.get("providers") or {}).get(provider) if isinstance(root, dict) else None
    if not isinstance(entry, dict) or entry.get("marker") != marker:
        return None
    fetched_at = _provider_number(entry.get("fetched_at"))
    quota = entry.get("quota")
    now_epoch = int(now_epoch if now_epoch is not None else datetime.now().timestamp())
    if fetched_at is None or not isinstance(quota, dict):
        return None
    age = now_epoch - int(fetched_at)
    if age < -300:
        return None
    exhausted_until = _provider_quota_exhausted_reset_at(quota, now_epoch=now_epoch)
    # Exhaustion slows polling, but recheck at least hourly for changed limits.
    if max_age is not None and exhausted_until is not None and age < 3600:
        max_age = max(max_age, 3600)
    if max_age is not None and age > max_age:
        return None
    out = json.loads(json.dumps(quota))
    if stale:
        out["stale"] = True
        out["source"] = "cache"
    return out


def _save_provider_quota_cache(provider, marker, quota, fetched_at=None):
    if not isinstance(quota, dict) or not quota.get("available"):
        return
    with _PROVIDER_QUOTA_CACHE_LOCK:
        root = _load_json(PROVIDER_QUOTA_CACHE, {})
        if not isinstance(root, dict):
            root = {}
        providers = root.get("providers")
        if not isinstance(providers, dict):
            providers = {}
        providers[provider] = {
            "marker": marker,
            "fetched_at": int(fetched_at if fetched_at is not None else datetime.now().timestamp()),
            "quota": quota,
        }
        root = {"version": 1, "providers": providers}
        try:
            _atomic_write_json(PROVIDER_QUOTA_CACHE, root)
            os.chmod(PROVIDER_QUOTA_CACHE, 0o600)
        except OSError:
            pass


def _provider_quota_failure_is_recent(provider, marker, backoff_seconds, now_epoch=None):
    with _PROVIDER_QUOTA_CACHE_LOCK:
        root = _load_json(PROVIDER_QUOTA_CACHE, {})
    entry = (root.get("providers") or {}).get(provider) if isinstance(root, dict) else None
    if not isinstance(entry, dict) or entry.get("marker") != marker:
        return False
    last_failure = _provider_number(entry.get("last_failure_at"))
    if last_failure is None:
        return False
    now = float(now_epoch if now_epoch is not None else datetime.now().timestamp())
    return -300 <= now - last_failure < backoff_seconds


def _record_provider_quota_failure(provider, marker, now_epoch=None):
    now = int(now_epoch if now_epoch is not None else datetime.now().timestamp())
    with _PROVIDER_QUOTA_CACHE_LOCK:
        root = _load_json(PROVIDER_QUOTA_CACHE, {})
        if not isinstance(root, dict):
            root = {}
        providers = root.get("providers")
        if not isinstance(providers, dict):
            providers = {}
        existing = providers.get(provider)
        if isinstance(existing, dict) and existing.get("marker") == marker:
            entry = dict(existing)
        else:
            entry = {"marker": marker}
        entry["last_failure_at"] = now
        providers[provider] = entry
        root = {"version": 1, "providers": providers}
        try:
            _atomic_write_json(PROVIDER_QUOTA_CACHE, root)
            os.chmod(PROVIDER_QUOTA_CACHE, 0o600)
        except OSError:
            pass


def _provider_json_request(url, *, headers=None, method="GET", body=None, timeout=5,
                           max_bytes=_PROVIDER_QUOTA_MAX_RESPONSE_BYTES,
                           allow_insecure_loopback_tls=False):
    import ipaddress
    import ssl
    import urllib.error
    import urllib.request
    from urllib.parse import urlsplit

    raw_body = None
    request_headers = dict(headers or {})
    if body is not None:
        raw_body = json.dumps(body, separators=(",", ":")).encode("utf-8")
        request_headers.setdefault("Content-Type", "application/json")
    request_headers.setdefault("Accept", "application/json")
    request = urllib.request.Request(
        url, data=raw_body, headers=request_headers, method=method)
    context = None
    parsed = urlsplit(url)
    if allow_insecure_loopback_tls and parsed.scheme == "https" \
            and parsed.hostname in {"127.0.0.1", "::1", "localhost"}:
        context = ssl._create_unverified_context()
    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, req, fp, code, msg, response_headers, new_url):
            return None

    handlers = [NoRedirect()]
    # Local capability headers must never be routed through environment/system proxies.
    try:
        loopback = ipaddress.ip_address(parsed.hostname).is_loopback
    except ValueError:
        loopback = parsed.hostname == "localhost"
    if loopback:
        handlers.append(urllib.request.ProxyHandler({}))
    if context is not None:
        handlers.append(urllib.request.HTTPSHandler(context=context))
    opener = urllib.request.build_opener(*handlers)
    try:
        with opener.open(request, timeout=timeout) as response:
            data = response.read(max_bytes + 1)
    except urllib.error.HTTPError as error:
        status = error.code
        error.close()
        raise RuntimeError(f"HTTP {status}") from error
    if len(data) > max_bytes:
        raise ValueError("provider response too large")
    try:
        return json.loads(data.decode("utf-8"))
    except (UnicodeDecodeError, ValueError) as error:
        raise ValueError("provider response was not valid JSON") from error


def _windows_process_alive(pid):
    # Windows 上 os.kill(pid, 0) 会结束进程；只查询进程状态。
    import ctypes
    from ctypes import wintypes
    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
    kernel.OpenProcess.restype = wintypes.HANDLE
    kernel.GetExitCodeProcess.argtypes = [wintypes.HANDLE, ctypes.POINTER(wintypes.DWORD)]
    kernel.GetExitCodeProcess.restype = wintypes.BOOL
    kernel.CloseHandle.argtypes = [wintypes.HANDLE]
    handle = kernel.OpenProcess(0x1000, False, pid)
    if not handle:
        return ctypes.get_last_error() == 5
    try:
        code = wintypes.DWORD()
        return bool(kernel.GetExitCodeProcess(handle, ctypes.byref(code)) and code.value == 259)
    finally:
        kernel.CloseHandle(handle)


# ----- Antigravity loopback quota -----

# 没装/没开 Antigravity 时 ps 全表扫描恒为空,但每 30 秒一个 tick 都要付一次
# spawn(30ms+)。扫空后在这段时间内不重扫;90 秒也把新启动 Antigravity 的
# 发现延迟压在两三个 tick 内。
_ANTIGRAVITY_SCAN_MISS_TTL = 90


def _antigravity_extract_flag(command, flag):
    match = re.search(re.escape(flag) + r"(?:=|\s+)([^\s]+)", command, re.I)
    return match.group(1) if match else None


def _antigravity_process_kind(command):
    lower = command.lower()
    # Windows 的命令行常带引号："C:\…\language_server_windows_x64.exe" --csrf_token …
    language_server = re.search(
        r"(^|[/\\])language(?:_|-)server(?:[_-][a-z0-9]+)*(?:\.exe)?\"?(?:\s|$)", lower)
    app_match = ("--app_data_dir" in lower and "antigravity" in lower) or any(
        marker in lower for marker in ("antigravity.app/", "/gemini.app/",
                                       "antigravity ide.app/"))
    if language_server and app_match:
        return "ide"
    if re.search(r"(^|[/\\])(antigravity-cli|antigravity_cli|agy)(?:\.exe)?\"?(?:\s|[/\\]|$)", lower):
        return "cli"
    return None


def _antigravity_process_infos(output, daemon_hub_pids=()):
    results = []
    for line in str(output or "").splitlines():
        match = re.match(r"^\s*(\d+)\s+(.+)$", line)
        if not match:
            continue
        pid, command = int(match.group(1)), match.group(2)
        kind = _antigravity_process_kind(command)
        if not kind:
            continue
        csrf = _antigravity_extract_flag(command, "--csrf_token")
        hub_https_port = None
        # Hub 2.x 把 CSRF 移到语言服务自身的环境变量;HTTPS 端口 0 表示动态分配。
        if kind == "ide" and not csrf:
            if (_antigravity_extract_flag(command, "--subclient_type") == "hub" and
                    re.search(r"(?:^|\s)--standalone(?:=true)?(?:\s|$)", command, re.I)):
                port = _provider_integer(_antigravity_extract_flag(command, "--https_server_port"))
                if port is not None and 0 <= port <= 65535:
                    hub_https_port = port
            if hub_https_port is None and pid not in daemon_hub_pids:
                continue
        extension_port = _provider_integer(
            _antigravity_extract_flag(command, "--extension_server_port"))
        if extension_port is not None and not 0 < extension_port <= 65535:
            extension_port = None
        results.append({
            "pid": pid, "kind": kind, "csrf_token": csrf or "",
            "hub_https_port": hub_https_port,
            "needs_hub_daemon": kind == "ide" and not csrf and hub_https_port is None,
            "extension_port": extension_port,
            "extension_csrf_token": _antigravity_extract_flag(
                command, "--extension_server_csrf_token"),
        })
    return results


def _antigravity_scan_recently_empty(now_epoch=None):
    """上一轮 ps 扫空后的 TTL 内直接判定没跑,省掉每 tick 一次 ps 进程。"""
    root = _load_json(ANTIGRAVITY_SCAN_CACHE, {})
    empty_at = _provider_number(root.get("empty_at")) if isinstance(root, dict) else None
    if empty_at is None:
        return False
    now = int(now_epoch if now_epoch is not None else datetime.now().timestamp())
    return 0 <= now - int(empty_at) < _ANTIGRAVITY_SCAN_MISS_TTL


def _record_antigravity_scan(found, now_epoch=None):
    if found:
        try:
            os.remove(ANTIGRAVITY_SCAN_CACHE)
        except OSError:
            pass
        return
    try:
        _atomic_write_json(ANTIGRAVITY_SCAN_CACHE, {
            "empty_at": int(now_epoch if now_epoch is not None else datetime.now().timestamp()),
        })
    except OSError:
        pass


def _windows_powershell(script, timeout=10):
    """跑一段 PowerShell，按 UTF-8 取回输出；没装、超时或出错都返回空串。"""
    command = "[Console]::OutputEncoding=[Text.Encoding]::UTF8;" + script
    try:
        result = subprocess.run(
            ["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", command],
            capture_output=True, timeout=timeout, check=False, **_NO_WINDOW)
    except (OSError, subprocess.SubprocessError):
        return ""
    return result.stdout.decode("utf-8", errors="replace")


def _antigravity_proc_env(pid):
    """读取指定进程的环境变量字典（支持 macOS 与 Linux）。"""
    if not pid or pid <= 0:
        return {}
    if not _IS_WINDOWS and sys.platform == "darwin":
        try:
            import ctypes, ctypes.util
            libc = ctypes.CDLL(ctypes.util.find_library("c"))
            mib = (ctypes.c_int * 3)(1, 49, int(pid))  # CTL_KERN = 1, KERN_PROCARGS2 = 49
            size = ctypes.c_size_t(0)
            if libc.sysctl(mib, 3, None, ctypes.byref(size), None, 0) != 0:
                return {}
            buf = ctypes.create_string_buffer(size.value)
            if libc.sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0:
                return {}
            raw = buf.raw
            if len(raw) < 8:
                return {}
            argc = int.from_bytes(raw[:4], byteorder="little")
            pos = 4
            end = raw.find(b"\0", pos)
            if end == -1:
                return {}
            pos = end
            while pos < len(raw) and raw[pos] == 0:
                pos += 1
            for _ in range(argc):
                end = raw.find(b"\0", pos)
                if end == -1:
                    break
                pos = end + 1
            env = {}
            while pos < len(raw):
                end = raw.find(b"\0", pos)
                if end == -1:
                    break
                entry = raw[pos:end]
                if entry:
                    try:
                        line = entry.decode("utf-8", "ignore")
                        if "=" in line:
                            k, v = line.split("=", 1)
                            env[k] = v
                    except Exception:
                        pass
                pos = end + 1
            return env
        except Exception:
            return {}
    elif not _IS_WINDOWS and sys.platform.startswith("linux"):
        try:
            with open(f"/proc/{int(pid)}/environ", "rb") as f:
                raw = f.read()
            env = {}
            for entry in raw.split(b"\0"):
                if not entry:
                    continue
                try:
                    line = entry.decode("utf-8", "ignore")
                    if "=" in line:
                        k, v = line.split("=", 1)
                        env[k] = v
                except Exception:
                    pass
            return env
        except Exception:
            return {}
    return {}


def _discover_antigravity_credentials(processes=None):
    """发现并缓存 Antigravity 的 CSRF Token 与服务端口。"""
    # 1. 优先读取系统环境变量 (如由 agy 子进程或当前终端环境启动)
    token = os.environ.get("ANTIGRAVITY_CSRF_TOKEN")
    addr = os.environ.get("ANTIGRAVITY_LS_ADDRESS")
    if token:
        port = _provider_integer(addr.split(":")[-1]) if addr and ":" in addr else None
        return {p["pid"]: (token, port) for p in (processes or [])} or {0: (token, port)}

    # 2. 读取持久化凭据缓存
    cached_root = _load_json(ANTIGRAVITY_CREDENTIALS_CACHE, {})
    cached_creds = cached_root.get("credentials") if isinstance(cached_root, dict) and isinstance(cached_root.get("credentials"), dict) else {}

    discovered = {}
    missing_procs = []
    for proc in (processes or []):
        pid_str = str(proc.get("pid"))
        if pid_str in cached_creds:
            c = cached_creds[pid_str]
            if isinstance(c, dict) and c.get("token"):
                discovered[proc["pid"]] = (c.get("token"), c.get("port"))
                continue
        missing_procs.append(proc)

    # 3. 检查进程自身环境 (针对 cli 进程)
    for proc in missing_procs:
        env = _antigravity_proc_env(proc.get("pid"))
        t = env.get("ANTIGRAVITY_CSRF_TOKEN")
        a = env.get("ANTIGRAVITY_LS_ADDRESS")
        if t:
            port = _provider_integer(a.split(":")[-1]) if a and ":" in a else None
            discovered[proc["pid"]] = (t, port)

    # 4. 如果还有进程未找到 CSRF token，扫描当前系统上运行的进程环境
    needed = [p for p in (processes or []) if p["pid"] not in discovered]
    if needed and not _IS_WINDOWS and sys.platform == "darwin":
        try:
            import ctypes, ctypes.util
            libc = ctypes.CDLL(ctypes.util.find_library("c"))
            out = subprocess.run(["/bin/ps", "-ax", "-o", "pid="],
                                 capture_output=True, text=True, timeout=2, check=False).stdout
            pids = [int(p) for p in out.split() if p.isdigit()]
            for p in pids:
                mib = (ctypes.c_int * 3)(1, 49, p)
                size = ctypes.c_size_t(0)
                if libc.sysctl(mib, 3, None, ctypes.byref(size), None, 0) != 0:
                    continue
                buf = ctypes.create_string_buffer(size.value)
                if libc.sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0:
                    continue
                raw = buf.raw
                if b"ANTIGRAVITY_CSRF_TOKEN=" not in raw:
                    continue
                t, a = None, None
                for part in raw.split(b"\0"):
                    if part.startswith(b"ANTIGRAVITY_CSRF_TOKEN="):
                        t = part.split(b"=", 1)[1].decode("utf-8", "ignore")
                    elif part.startswith(b"ANTIGRAVITY_LS_ADDRESS="):
                        a = part.split(b"=", 1)[1].decode("utf-8", "ignore")
                if t:
                    port = _provider_integer(a.split(":")[-1]) if a and ":" in a else None
                    for proc in needed:
                        discovered[proc["pid"]] = (t, port)
                    discovered[0] = (t, port)
                    break
        except Exception:
            pass
    elif needed and not _IS_WINDOWS and sys.platform.startswith("linux"):
        try:
            import glob
            for env_path in glob.glob("/proc/[0-9]*/environ"):
                try:
                    with open(env_path, "rb") as f:
                        raw = f.read()
                    if b"ANTIGRAVITY_CSRF_TOKEN=" not in raw:
                        continue
                    t, a = None, None
                    for part in raw.split(b"\0"):
                        if part.startswith(b"ANTIGRAVITY_CSRF_TOKEN="):
                            t = part.split(b"=", 1)[1].decode("utf-8", "ignore")
                        elif part.startswith(b"ANTIGRAVITY_LS_ADDRESS="):
                            a = part.split(b"=", 1)[1].decode("utf-8", "ignore")
                    if t:
                        port = _provider_integer(a.split(":")[-1]) if a and ":" in a else None
                        for proc in needed:
                            discovered[proc["pid"]] = (t, port)
                        discovered[0] = (t, port)
                        break
                except (OSError, IOError):
                    continue
        except Exception:
            pass

    return discovered


def _antigravity_pid_alive(pid):
    try:
        pid = int(pid)
    except (TypeError, ValueError):
        return False
    if pid <= 0:
        return False
    if _IS_WINDOWS:
        return _windows_process_alive(pid)
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except OSError:
        return False
    return True


def _antigravity_port_open(port):
    """端口上有没有活着的进程在听。只用来否掉过期 LS 地址,不做服务识别。"""
    import socket
    try:
        port = int(port)
    except (TypeError, ValueError):
        return False
    if not 0 < port <= 65535:
        return False
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=0.25):
            return True
    except OSError:
        return False


def _load_antigravity_hub_daemon(path):
    max_bytes = 64 * 1024
    if os.path.islink(path) or not os.path.isfile(path):
        return {}
    try:
        with open(path, "rb") as handle:
            data = handle.read(max_bytes + 1)
        if len(data) <= max_bytes:
            return json.loads(data)
    except (OSError, ValueError, RecursionError):
        pass
    return {}


def _antigravity_daemon_credentials():
    """IDE 的 daemon 发现文件里有 pid/端口/CSRF;命令行拿不到 token 时用它兜底。"""
    found = []
    for directory in ANTIGRAVITY_DAEMON_DIRS:
        for path in (glob.glob(os.path.join(directory, "ls_*.json"))
                     + glob.glob(os.path.join(directory, "hub_*.json"))):
            is_hub = os.path.basename(path).startswith("hub_")
            data = _load_antigravity_hub_daemon(path) if is_hub else _load_json(path, {})
            if not isinstance(data, dict):
                continue
            pid = _provider_integer(data.get("pid"))
            token = data.get("csrfToken")
            if not pid or not isinstance(token, str) or not token:
                continue
            if is_hub and (len(token) > 1024 or not token.isascii() or not token.isprintable()):
                continue
            if not _antigravity_pid_alive(pid):
                continue
            endpoints = [(scheme, port) for scheme in ("https", "http")
                         if (port := _provider_integer(data.get(f"{scheme}Port")))
                         and 0 < port <= 65535]
            if not endpoints:
                continue
            entry = {"pid": pid, "token": token,
                     "ports": [port for _, port in endpoints], "path": path}
            if is_hub:
                entry["hub_endpoints"] = endpoints
            found.append(entry)
    return found


def _antigravity_merge_daemon_processes(processes, daemons):
    """daemon 文件里 pid 还活着且端口在听的进程,即使 ps 没认出来也补进列表。"""
    by_pid = {proc["pid"]: proc for proc in processes}
    for entry in daemons:
        pid = entry["pid"]
        proc = by_pid.get(pid)
        if "hub_endpoints" in entry and (proc is None or proc.get("kind") != "ide"):
            continue
        if not _antigravity_pid_alive(pid):
            continue
        listening = proc.get("ports") if proc is not None else None
        if listening is None:
            listening = _antigravity_listening_ports(pid)
        live_ports = [port for port in entry["ports"] if port in listening]
        if not live_ports:
            continue
        if proc is None:
            proc = {
                "pid": pid, "kind": "ide", "csrf_token": "",
                "extension_port": None, "extension_csrf_token": None,
                "ports": listening, "daemon_ports": live_ports,
            }
            processes.append(proc)
            by_pid[pid] = proc
        else:
            proc["ports"] = listening
        if not proc.get("csrf_token"):
            proc["csrf_token"] = entry["token"]
            if "hub_endpoints" in entry:
                proc["daemon_hub_endpoints"] = [
                    (scheme, port) for scheme, port in entry["hub_endpoints"] if port in live_ports
                ]
        if not proc.get("daemon_ports"):
            proc["daemon_ports"] = live_ports
    return processes


def _antigravity_attach_credentials(processes, discovered):
    """把发现的 token 挂到进程上;LS 端口已经没了的旧 token 直接丢弃。"""
    candidates = {}
    for proc in processes:
        token, port = discovered.get(proc["pid"], discovered.get(0, (None, None)))
        if token and not proc.get("csrf_token"):
            candidates[proc["pid"]] = (token, port)
    # 没有候选 token 就不必为每个进程跑一次 lsof;端点那边用到时会自己补。
    if candidates:
        for proc in processes:
            if proc.get("ports") is None:
                proc["ports"] = _antigravity_listening_ports(proc["pid"])
        live_ports = set()
        for proc in processes:
            live_ports.update(proc.get("ports") or [])
        for proc in processes:
            token, port = candidates.get(proc["pid"], (None, None))
            if not token:
                continue
            stale = bool(port) and port not in live_ports and not _antigravity_port_open(port)
            if stale:
                continue
            proc["csrf_token"] = token
            if port:
                proc["ls_port"] = port
    saved = {}
    for proc in processes:
        if proc.get("csrf_token"):
            saved[str(proc["pid"])] = {
                "token": proc["csrf_token"], "port": proc.get("ls_port")}
    return saved


def _antigravity_drop_credentials(pid):
    """token 被服务端判无效时只删这一条,别把别的进程(比如 IDE)的凭据一起清掉。"""
    try:
        root = _load_json(ANTIGRAVITY_CREDENTIALS_CACHE, {})
        credentials = root.get("credentials") if isinstance(root, dict) else None
        if not isinstance(credentials, dict):
            return
        if credentials.pop(str(pid), None) is None:
            return
        _atomic_write_json(ANTIGRAVITY_CREDENTIALS_CACHE, {
            "credentials": credentials,
            "updated": int(datetime.now().timestamp()),
        })
    except OSError:
        pass


def _antigravity_error_priority(error):
    """401/403 是凭据问题,比 SSL/连接错误更值得往上抛。"""
    text = str(error or "")
    if "HTTP 401" in text or "HTTP 403" in text:
        return 3
    if isinstance(error, TimeoutError) or "timed out" in text.lower():
        return 2
    return 1


def _antigravity_running_processes(now_epoch=None):
    if _antigravity_scan_recently_empty(now_epoch):
        return []
    if _IS_WINDOWS:
        # Windows 上的 `ps -ax -o pid=,command=`：每行「pid 命令行」。
        output = _windows_powershell(
            "Get-CimInstance Win32_Process | Where-Object CommandLine | "
            "ForEach-Object { '{0} {1}' -f $_.ProcessId, $_.CommandLine }")
    else:
        try:
            output = subprocess.run(
                ["/bin/ps", "-ax", "-o", "pid=,command="],
                capture_output=True, text=True, timeout=2, check=False).stdout
        except (OSError, subprocess.SubprocessError):
            return []
    daemons = _antigravity_daemon_credentials()
    processes = _antigravity_process_infos(
        output, {entry["pid"] for entry in daemons if "hub_endpoints" in entry})
    if daemons:
        processes = _antigravity_merge_daemon_processes(processes, daemons)
    processes = [proc for proc in processes
                 if not proc.get("needs_hub_daemon") or proc.get("daemon_hub_endpoints")]
    if processes:
        legacy_processes = []
        for proc in processes:
            if proc.get("hub_https_port") is None:
                # Hub daemon credentials, like Hub environment credentials, stay in memory.
                if not proc.get("daemon_hub_endpoints"):
                    legacy_processes.append(proc)
                continue
            # 新版 Hub 只读取该 LS 的环境变量。凭据留在内存，不进入旧版缓存。
            env = _antigravity_proc_env(proc["pid"])
            if token := env.get("ANTIGRAVITY_SERVER_CSRF_TOKEN"):
                proc["csrf_token"] = token
                proc.pop("daemon_hub_endpoints", None)
        credentials_to_save = {}
        if legacy_processes:
            discovered = _discover_antigravity_credentials(legacy_processes)
            credentials_to_save = _antigravity_attach_credentials(legacy_processes, discovered)
        # 每次扫描都整份重写,顺手把已经退出的进程凭据清掉。
        try:
            _atomic_write_json(ANTIGRAVITY_CREDENTIALS_CACHE, {
                "credentials": credentials_to_save,
                "updated": int(now_epoch if now_epoch is not None else datetime.now().timestamp()),
            })
        except OSError:
            pass
    _record_antigravity_scan(bool(processes), now_epoch)
    return processes


def _antigravity_listening_ports(pid):
    if _IS_WINDOWS:
        output = _windows_powershell(
            f"Get-NetTCPConnection -State Listen -OwningProcess {int(pid)} "
            "-ErrorAction SilentlyContinue | ForEach-Object { $_.LocalPort }")
        return sorted({int(value) for value in re.findall(r"^\s*(\d+)\s*$", output, re.M)})
    lsof = next((path for path in ("/usr/sbin/lsof", "/usr/bin/lsof")
                 if os.path.isfile(path) and os.access(path, os.X_OK)), None)
    if not lsof:
        return []
    try:
        result = subprocess.run(
            [lsof, "-nP", "-iTCP", "-sTCP:LISTEN", "-a", "-p", str(pid)],
            capture_output=True, text=True, timeout=2, check=False)
    except (OSError, subprocess.SubprocessError):
        return []
    return sorted({int(value) for value in re.findall(r":(\d+)\s+\(LISTEN\)", result.stdout)})


def _antigravity_endpoints(process):
    endpoints = []
    csrf = process.get("csrf_token") or ""
    if hub_endpoints := process.get("daemon_hub_endpoints"):
        return [(scheme, port, csrf, True) for scheme, port in hub_endpoints] if csrf else []
    hub_port = process.get("hub_https_port")
    if hub_port is not None:
        if not csrf:
            return []
        ports = process.get("ports")
        if ports is None:
            ports = _antigravity_listening_ports(process["pid"])
        return [("https", port, csrf, True) for port in ports if hub_port in (0, port)]
    requires_csrf = bool(csrf)
    extension_port = process.get("extension_port")
    if extension_port:
        for token in (process.get("extension_csrf_token"), csrf):
            if token is not None:
                endpoints.append(("http", extension_port, token, True))
    ports = process.get("ports")
    ports = list(ports if ports is not None else _antigravity_listening_ports(process["pid"]))
    for port in process.get("daemon_ports") or []:
        if port not in ports:
            ports.insert(0, port)
    ls_port = process.get("ls_port")
    # 拿不到监听表(Windows / 没有 lsof)时保留旧行为;拿到了就只信真实在听的端口,
    # 否则环境里残留的旧 LS 地址会被一遍遍重试,真正的 401 反而被 SSL 错误盖住。
    if ls_port and ls_port not in ports and not ports:
        ports.insert(0, ls_port)
    for port in ports:
        endpoints.append(("http", port, csrf, requires_csrf))
        endpoints.append(("https", port, csrf, requires_csrf))
    unique = []
    for endpoint in endpoints:
        if endpoint not in unique:
            unique.append(endpoint)
    return unique


def _antigravity_request(endpoint, path, body):
    scheme, port, csrf, requires_csrf = endpoint
    headers = {
        "Connect-Protocol-Version": "1",
        "Content-Type": "application/json",
    }
    if requires_csrf and csrf:
        headers["X-Codeium-Csrf-Token"] = csrf
    return _provider_json_request(
        f"{scheme}://127.0.0.1:{port}{path}", headers=headers, method="POST", body=body,
        timeout=2, allow_insecure_loopback_tls=True)


def _antigravity_remaining(value):
    if isinstance(value, (int, float, str)) and not isinstance(value, bool):
        number = _provider_number(value)
        return max(0.0, min(1.0, number)) if number is not None else None
    if not isinstance(value, dict):
        return None
    raw = _first_present(value, "remainingFraction", "remaining_fraction")
    if raw is None and value.get("case") in ("remainingFraction", "remaining_fraction"):
        raw = value.get("value")
    number = _provider_number(raw)
    return max(0.0, min(1.0, number)) if number is not None else None


_ANTIGRAVITY_QUOTA_WINDOWS = (
    ("gemini-weekly", "Gemini 周", 10080),
    ("gemini-5h", "Gemini 5h", 300),
    ("3p-weekly", "Claude/GPT 周", 10080),
    ("3p-5h", "Claude/GPT 5h", 300),
)
_ANTIGRAVITY_SHARED_GEMINI_NAMES = frozenset({
    ("gemini",),
    ("gemini", "models"),
    ("google", "gemini"),
    ("google", "gemini", "models"),
})


def _antigravity_slug(text):
    return re.sub(r"[^a-z0-9]+", "-", str(text or "").lower()).strip("-")


def _antigravity_bucket_cadence(bucket):
    cadence = " ".join(
        str(_first_present(bucket, key) or "")
        for key in ("window", "bucketId", "id", "displayName", "name")
    ).lower().replace("_", "-")
    if any(marker in cadence for marker in ("weekly", "week", "7d")):
        return "weekly", "周", 10080
    if any(marker in cadence for marker in ("5h", "5-hour", "five hour",
                                            "five-hour", "session")):
        return "5h", "5h", 300
    if any(marker in cadence for marker in ("monthly", "month", "30d")):
        return "monthly", "月", 43200
    if any(marker in cadence for marker in ("daily", "day", "24h", "1d")):
        return "daily", "24h", 1440
    return None, None, None


def _antigravity_bucket_window(window_id, title, minutes, bucket, *, scope=None):
    # Connect JSON flattens the oneof; older clients wrap `remaining`.
    remaining = _antigravity_remaining(bucket)
    if remaining is None:
        remaining = _antigravity_remaining(bucket.get("remaining"))
    reset = _first_present(bucket, "resetTime", "reset_time", "resetsAt", "resetAt")
    row = _provider_window(
        window_id, title,
        (1 - remaining) * 100 if remaining is not None else None,
        reset, minutes,
        "暂时无法读取" if remaining is None else None,
        usage_known=remaining is not None)
    if scope:
        row["scope"] = scope
    return row


def _normalize_antigravity_quota_summary(payload, updated=None):
    root = payload.get("response") if isinstance(payload, dict) \
        and isinstance(payload.get("response"), dict) else payload
    groups = root.get("groups") if isinstance(root, dict) and isinstance(root.get("groups"), list) else []
    buckets = {}
    dynamic_buckets = {}
    for group in groups:
        if not isinstance(group, dict):
            continue
        raw_display = str(_first_present(group, "displayName", "name", "id") or "").strip()
        display = raw_display.lower()
        display_words = tuple(re.findall(r"[a-z0-9]+", display))
        if "gemini" in display and "argon" in display:
            family = "gemini-argon"
        elif display_words in _ANTIGRAVITY_SHARED_GEMINI_NAMES:
            family = "gemini"
        elif any(name in display for name in ("claude", "gpt", "third")):
            family = "3p"
        else:
            family = None
        for bucket in group.get("buckets") or []:
            if not isinstance(bucket, dict) or bucket.get("disabled") is True:
                continue
            cadence_id, cadence_label, minutes = _antigravity_bucket_cadence(bucket)
            if family in ("gemini", "3p"):
                if cadence_id in ("weekly", "5h"):
                    buckets.setdefault(f"{family}-{cadence_id}", bucket)
                continue
            if family == "gemini-argon":
                if cadence_id == "weekly":
                    buckets.setdefault("gemini-argon-weekly", bucket)
                    continue
                if cadence_id:
                    dynamic_buckets.setdefault(
                        f"gemini-argon-{cadence_id}",
                        (f"Gemini 4 Argon {cadence_label}", minutes, bucket))
                continue
            if not cadence_id:
                fallback_cadence = _antigravity_slug(
                    _first_present(bucket, "window", "bucketId", "id", "displayName", "name"))
                if not fallback_cadence:
                    continue
                cadence_id = fallback_cadence
                cadence_label = str(_first_present(bucket, "window", "displayName", "name") or "").strip()
            slug = (_antigravity_slug(raw_display)
                    or _antigravity_slug(_first_present(bucket, "bucketId", "id"))
                    or (hashlib.sha256(raw_display.encode("utf-8")).hexdigest()[:8] if raw_display else ""))
            if not slug:
                continue
            bucket_key = slug if slug.endswith(f"-{cadence_id}") else f"{slug}-{cadence_id}"
            label = raw_display or str(_first_present(bucket, "displayName", "name", "bucketId", "id") or slug)
            title = (f"{label} {cadence_label}".strip()
                     if cadence_label and not label.lower().endswith(cadence_label.lower())
                     else label)
            dynamic_buckets.setdefault(bucket_key, (title, minutes, bucket))
    rows = []
    # Keep shared quotas separate from explicitly reported model quota groups.
    # Missing windows stay unknown; a model quota cannot stand in for a shared one.
    if buckets:
        windows = list(_ANTIGRAVITY_QUOTA_WINDOWS)
        if "gemini-argon-weekly" in buckets:
            windows.append(("gemini-argon-weekly", "Gemini 4 Argon 周", 10080))
        for bucket_id, title, minutes in windows:
            bucket = buckets.get(bucket_id, {})
            rows.append(_antigravity_bucket_window(
                "antigravity-" + bucket_id, title, minutes, bucket,
                scope="model" if bucket_id == "gemini-argon-weekly" else None))
    for bucket_key, (title, minutes, bucket) in dynamic_buckets.items():
        rows.append(_antigravity_bucket_window(
            "antigravity-" + bucket_key, title, minutes, bucket, scope="model"))
    return {
        "available": bool(rows),
        "plan": None, "account": None, "windows": rows, "details": [],
        "source": "antigravity-local",
        "updated": int(updated if updated is not None else datetime.now().timestamp()),
        "stale": False,
    }


def _antigravity_user_identity(payload):
    if not isinstance(payload, dict):
        return {}
    status = payload.get("userStatus") if isinstance(payload.get("userStatus"), dict) else payload
    tier = status.get("userTier") if isinstance(status.get("userTier"), dict) else {}
    plan_status = status.get("planStatus") if isinstance(status.get("planStatus"), dict) else {}
    plan_info = plan_status.get("planInfo") if isinstance(plan_status.get("planInfo"), dict) else {}
    plan = next((value.strip() for value in (
        tier.get("name"), plan_info.get("planName"), plan_info.get("planDisplayName"),
        plan_info.get("displayName"), plan_info.get("productName"),
        plan_info.get("planShortName")) if isinstance(value, str) and value.strip()), None)
    account = status.get("email") if isinstance(status.get("email"), str) else None
    return {"plan": plan, "account": account}


def _fetch_antigravity_process_quota():
    paths = {
        "summary": "/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary",
        "status": "/exa.language_server_pb.LanguageServerService/GetUserStatus",
    }
    metadata = {"metadata": {
        "ideName": "antigravity", "extensionName": "antigravity",
        "ideVersion": "unknown", "locale": "en",
    }}
    last_error = None
    for process in _antigravity_running_processes():
        endpoints = _antigravity_endpoints(process)
        if not endpoints:
            continue
        marker = _provider_credential_marker(
            "antigravity", "quota-summary-v5", process.get("pid"),
            process.get("csrf_token"), endpoints)
        cached = _cached_provider_quota("antigravity", marker, _PROVIDER_QUOTA_TTL)
        if cached:
            return cached
        process_error = None
        for endpoint in endpoints:
            try:
                summary_payload = _antigravity_request(
                    endpoint, paths["summary"], {"forceRefresh": True})
                quota = _normalize_antigravity_quota_summary(summary_payload)
                if quota.get("available"):
                    try:
                        identity_payload = _antigravity_request(endpoint, paths["status"], metadata)
                        identity = _antigravity_user_identity(identity_payload)
                        quota["plan"] = identity.get("plan")
                        quota["account"] = identity.get("account")
                    except Exception:
                        pass
                    _save_provider_quota_cache("antigravity", marker, quota)
                    return quota
            except Exception as error:
                if process_error is None or (
                        _antigravity_error_priority(error)
                        > _antigravity_error_priority(process_error)):
                    process_error = error
        if process_error is not None:
            # 只有服务端明确说凭据无效才丢弃;SSL/超时说明不了 token 好坏。
            if _antigravity_error_priority(process_error) >= 3:
                _antigravity_drop_credentials(process.get("pid"))
            if last_error is None or (
                    _antigravity_error_priority(process_error)
                    > _antigravity_error_priority(last_error)):
                last_error = process_error
        fallback = _cached_provider_quota(
            "antigravity", marker, _PROVIDER_QUOTA_FALLBACK_TTL, stale=True)
        if fallback:
            return fallback
    if last_error:
        raise last_error
    return {}


# T3 Code runs Antigravity as short-lived `antigravity agentapi` sessions whose
# language server keeps its CSRF token in memory, so there is no loopback server
# to ask between (or even during) turns. `agy usage --json` (agy >= 1.5.22) is the
# officially supported probe; T3 Code's own limits panel uses it the same way.
_ANTIGRAVITY_USAGE_TIMEOUT = 25
_ANTIGRAVITY_USAGE_MAX_BYTES = 256 * 1024
# Credentials from the caller's environment must not override the copied sign-in.
_ANTIGRAVITY_USAGE_DROPPED_ENV = frozenset({
    "GEMINI_API_KEY", "GOOGLE_API_KEY", "GOOGLE_APPLICATION_CREDENTIALS",
    "GOOGLE_CLOUD_PROJECT", "GOOGLE_CLOUD_LOCATION", "GOOGLE_CLOUD_QUOTA_PROJECT",
    "GOOGLE_GENAI_USE_VERTEXAI", "GCLOUD_PROJECT", "CLOUDSDK_CORE_PROJECT",
    "AGY_ACP_CCPA_PROJECT", "AGY_ACP_ENABLE_OAUTH", "GEMINI_HOME",
    "AGY_ACP_FORCE_FILE_STORAGE", "AGY_CLI_DISABLE_AUTO_UPDATE", "BROWSER",
    "PYTHONUNBUFFERED", "ELECTRON_RUN_AS_NODE", "CHROME_CRASHPAD_PIPE_NAME",
})


def _t3_home():
    return os.path.realpath(_expand_path(os.environ.get("T3CODE_HOME")) or os.path.join(HOME, ".t3"))


def _t3_antigravity_profiles():
    """Signed-in T3 Antigravity profiles, most recently refreshed sign-in first."""
    root = os.path.join(_t3_home(), "userdata", "providers", "antigravity")
    profiles = []
    for profile in glob.glob(os.path.join(glob.escape(root), "*")):
        token = os.path.join(profile, "antigravity-acp", "antigravity-oauth-token")
        if os.path.islink(token) or not os.path.isfile(token):
            continue
        try:
            profiles.append((os.path.getmtime(token), profile, token))
        except OSError:
            continue
    return [(profile, token) for _mtime, profile, token in sorted(profiles, reverse=True)]


def _t3_antigravity_executable():
    """Newest T3-managed Antigravity CLI; T3 keeps older versions side by side."""
    pattern = os.path.join(glob.escape(_t3_home()), "tools", "antigravity-acp", "*", "versions", "*", "antigravity*")
    found = []
    for path in glob.glob(pattern):
        if os.path.basename(path).lower() not in ("antigravity", "antigravity.exe"):
            continue
        if not os.path.isfile(path) or not os.access(path, os.X_OK):
            continue
        try:
            found.append((os.path.getmtime(path), path))
        except OSError:
            continue
    return max(found)[1] if found else None


def _antigravity_token_email(token_path):
    data = _load_json(token_path, {})
    email = data.get("id_token_email") if isinstance(data, dict) else None
    return email.strip() if isinstance(email, str) and "@" in email else None


def _antigravity_account_key(account):
    """Stable, non-reversible account identity for matching synced readings."""
    if not isinstance(account, str) or not account.strip():
        return None
    return hashlib.sha256(account.strip().casefold().encode("utf-8")).hexdigest()[:16]


def _antigravity_cli_usage_summary(payload):
    """Map `agy usage --json` onto the language server's quota summary shape."""
    if not isinstance(payload, dict) or payload.get("status") != "SUCCESS":
        return None
    command = payload.get("command")
    data = command.get("data") if isinstance(command, dict) and command.get("name") == "usage" else None
    groups = data.get("groups") if isinstance(data, dict) else None
    if not isinstance(groups, list):
        return None
    summary = []
    for group in groups:
        if not isinstance(group, dict):
            continue
        buckets = []
        for bucket in group.get("buckets") or []:
            if not isinstance(bucket, dict):
                continue
            # An untouched window reports 1970-01-01 instead of a reset time.
            reset = _provider_epoch(_first_present(bucket, "reset_time", "resetTime", "resetsAt", "resetAt"))
            mapped = {
                "bucketId": _first_present(bucket, "id", "bucketId"),
                "displayName": _first_present(bucket, "name", "displayName"),
                "window": bucket.get("window"),
                "remainingFraction": _first_present(bucket, "remaining_fraction", "remainingFraction"),
                "resetTime": reset,
            }
            if bucket.get("remaining") is not None:
                mapped["remaining"] = bucket.get("remaining")
            if bucket.get("disabled") is True:
                mapped["disabled"] = True
            buckets.append(mapped)
        summary.append({
            "displayName": _first_present(group, "name", "displayName", "id"),
            "buckets": buckets,
        })
    return {"groups": summary}


def _run_antigravity_usage(executable, token_path):
    """Run `agy usage --json` against a private copy of one sign-in.

    agy reads its sign-in from $HOME/.gemini and may refresh it in place, so it
    runs in a throwaway home: the T3 session's token file is never written, and
    no credential copy outlives the call.
    """
    import shutil
    import tempfile
    os.makedirs(_USER_DIR, mode=0o700, exist_ok=True)
    home = tempfile.mkdtemp(prefix="antigravity-usage-", dir=_USER_DIR)
    try:
        cli_dir = os.path.join(home, ".gemini", "antigravity-cli")
        os.makedirs(cli_dir, mode=0o700)
        copied = os.path.join(cli_dir, "antigravity-oauth-token")
        shutil.copyfile(token_path, copied)
        os.chmod(copied, 0o600)
        env = {key: value for key, value in os.environ.items()
               if key.upper() not in _ANTIGRAVITY_USAGE_DROPPED_ENV}
        env.update({
            "HOME": home, "USERPROFILE": home,
            # Keeps agy from trying to open a browser for sign-in.
            "SSH_CONNECTION": os.environ.get("SSH_CONNECTION") or "127.0.0.1 0 127.0.0.1 0",
            "AGY_ACP_FORCE_FILE_STORAGE": "1",
            "AGY_CLI_DISABLE_AUTO_UPDATE": "true",
        })
        result = subprocess.run(
            [executable, "usage", "--json"], cwd=home, env=env, stdin=subprocess.DEVNULL,
            capture_output=True, timeout=_ANTIGRAVITY_USAGE_TIMEOUT, check=False, **_NO_WINDOW)
        if result.returncode != 0:
            message = result.stderr.decode("utf-8", "replace")
            if re.search(r"please sign in", message, re.I):
                raise RuntimeError("Antigravity 未登录")
            if 'unexpected argument "usage"' in message:
                raise RuntimeError("Antigravity CLI 版本过旧，需要 1.5.22 或更新")
            raise RuntimeError(f"agy usage 退出码 {result.returncode}")
        if len(result.stdout) > _ANTIGRAVITY_USAGE_MAX_BYTES:
            raise RuntimeError("agy usage 输出过大")
        return json.loads(result.stdout.decode("utf-8"))
    finally:
        shutil.rmtree(home, ignore_errors=True)


def fetch_t3_antigravity_quota():
    executable = _t3_antigravity_executable()
    if not executable:
        return {}
    last_error = None
    for profile, token_path in _t3_antigravity_profiles():
        # Keyed by profile and CLI build, not the token, which T3 rewrites on refresh.
        account_key = _antigravity_account_key(_antigravity_token_email(token_path))
        marker = _provider_credential_marker("antigravity-t3", "agy-usage-v2", profile, executable,
                                             account_key or "")
        cached = _cached_provider_quota("antigravity-t3", marker, _PROVIDER_QUOTA_TTL)
        if cached:
            return cached
        try:
            summary = _antigravity_cli_usage_summary(_run_antigravity_usage(executable, token_path))
            quota = _normalize_antigravity_quota_summary(summary or {})
        except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
            last_error = error
            quota = {}
        if quota.get("available"):
            quota["account"] = _antigravity_token_email(token_path)
            quota["source"] = "antigravity-t3"
            _save_provider_quota_cache("antigravity-t3", marker, quota)
            return quota
        fallback = _cached_provider_quota(
            "antigravity-t3", marker, _PROVIDER_QUOTA_FALLBACK_TTL, stale=True)
        if fallback:
            return fallback
    if last_error:
        raise last_error
    return {}


def fetch_antigravity_quota():
    """Prefer a running app/CLI language server, then T3 Code's sign-in."""
    process_error = None
    try:
        local = _fetch_antigravity_process_quota()
    except Exception as error:
        local, process_error = {}, error
    if local and not local.get("stale"):
        return local
    t3_error = None
    try:
        t3 = fetch_t3_antigravity_quota()
    except Exception as error:
        t3, t3_error = {}, error
    if t3 and (not t3.get("stale") or not local):
        return t3
    if local:
        return local
    if process_error or t3_error:
        raise process_error or t3_error
    return {}


def _local_antigravity_account_key(quota):
    """This device's Antigravity account, even when its quota could not be read."""
    key = _antigravity_account_key((quota or {}).get("account"))
    if key:
        return key
    keys = {_antigravity_account_key(_antigravity_token_email(path))
            for _, path in _t3_antigravity_profiles()}
    if len(keys) > 1 or None in keys or (quota or {}).get("available"):
        raise RuntimeError("Antigravity 本机账号不明确，已暂停同步额度")
    return next(iter(keys), None)


def _antigravity_reading_key(reading):
    if isinstance(reading, dict):
        key = reading.get("account_key")
        if isinstance(key, str) and re.fullmatch("[0-9a-f]{16}", key):
            return key
    return None


def _antigravity_payload_key(payload):
    quota = (payload or {}).get("antigravity") or {}
    if quota.get("source") == "peer":
        return _antigravity_reading_key(quota)
    return _antigravity_account_key(quota.get("account"))


_ANTIGRAVITY_PEER_MAX_AGE = 20 * 60


def _sync_antigravity_quota(quota):
    """The account-wide reading other devices may chart: no email, plan or readout details."""
    if (not isinstance(quota, dict) or not quota.get("available") or quota.get("stale")
            or quota.get("source") == "peer"):
        return None
    updated = _provider_epoch(quota.get("updated"))
    windows = [{key: row[key] for key in ("id", "title", "used_pct", "reset", "window_minutes", "scope")
                if key in row}
               for row in quota.get("windows") or []
               if isinstance(row, dict) and row.get("usage_known") is not False
               and row.get("used_pct") is not None]
    key = _antigravity_account_key(quota.get("account"))
    if not updated or not windows or not key:
        return None
    return {"updated": updated, "account_key": key,
            "windows": windows}


def _antigravity_peer_windows(reading):
    rows = []
    if not isinstance(reading.get("windows"), list):
        return rows
    for row in reading["windows"]:
        if (not isinstance(row, dict) or row.get("usage_known") is False
                or not str(row.get("id") or "").startswith("antigravity-")):
            continue
        window = _provider_window(row["id"], row.get("title") or row["id"], row.get("used_pct"),
                                  row.get("reset"), row.get("window_minutes"))
        if window["used_pct"] is None:
            continue
        if row.get("scope") == "model":
            window["scope"] = "model"
        rows.append(window)
    return rows


def _peer_antigravity_quota(account_key=None, now=None, *, report_conflict=False):
    """Use only an exact match, or a single identifiable account when signed out."""
    keys = set()
    now = int(now if now is not None else time.time())
    best = None
    for device, snapshot in _sync_peer_snapshots():
        reading = snapshot.get("_antigravity_quota")
        if not isinstance(reading, dict):
            continue
        updated = reading.get("updated")
        if type(updated) is not int or not now - _ANTIGRAVITY_PEER_MAX_AGE <= updated <= now + 300:
            continue
        peer_key = _antigravity_reading_key(reading)
        if not peer_key:
            continue
        rows = _antigravity_peer_windows(reading)
        if not rows:
            continue
        keys.add(peer_key)
        if account_key and peer_key != account_key:
            continue
        if best is None or updated > best[0]:
            best = (updated, device, reading, rows)
    if (not account_key and len(keys) > 1) or (keys and best is None):
        if report_conflict:
            raise RuntimeError("Antigravity 同步账号冲突，请在本机登录要查看的账号")
        return None
    if best is None:
        return None
    updated, device, reading, rows = best
    return {"available": True, "plan": None, "account": None, "windows": rows, "details": [],
            "source": "peer", "account_key": reading["account_key"],
            "device": device, "updated": updated, "stale": False}


def scan_antigravity_quota():
    if not _antigravity_quota_enabled():
        return {}
    error = None
    try:
        quota = fetch_antigravity_quota()
    except Exception as failure:
        quota, error = {}, failure
    if not quota.get("available") or quota.get("stale"):
        # The quota is account-wide: another device that can read it is as good
        # as this one, and it keeps this device's quota history continuous.
        peer = _peer_antigravity_quota(_local_antigravity_account_key(quota), report_conflict=True)
        if peer:
            return peer
    if error:
        raise error
    return quota


def _pi_session_dirs():
    dirs = [
        PI_SESSION_DIR,
        os.path.join(PI_AGENT_DIR, "sessions"),
        os.path.join(HOME, ".pi", "agent", "sessions"),
        OMP_SESSION_DIR,
    ]
    out = []
    for d in dirs:
        d = os.path.realpath(os.path.abspath(os.path.expanduser(d)))
        if d not in out:
            out.append(d)
    return out


def _pi_model_id(msg):
    model = msg.get("model", "") or ""
    provider = msg.get("provider", "") or ""
    if provider and model and "/" not in model:
        return f"{provider}/{model}"
    return model or provider or "unknown"


# 经网关（如 magpie）选路由组时，会话里有两个模型名：message.model 是「请求的」，
# 可能是 group/<id> 这种分组名，根本不是一个模型；responseModel 是回包里厂商报的、
# 真正作答的那个。归因和计价都按后者，取不到再退回请求名。
# 厂商有时把真实名报成 auto 之类（「我自己挑了一个」），说不出是哪个模型，也不采用。
_MODEL_PLACEHOLDERS = {"auto", "default", "unknown", "none"}


def _names_model(model):
    """这个名字是否点出了一个具体模型（分组名、占位值都不算）。"""
    s = (model or "").strip()
    if not s or s.startswith("group/"):
        return False
    return s.rsplit("/", 1)[-1].lower() not in _MODEL_PLACEHOLDERS


def _pi_served_model(msg):
    """pi-ai 系消息里真正作答的模型；裸名补上 provider 前缀，好和带前缀的写法归并。"""
    served = msg.get("responseModel") if isinstance(msg, dict) else None
    served = served.strip() if isinstance(served, str) else ""
    if not served:
        return ""
    provider = msg.get("provider")
    provider = provider.strip() if isinstance(provider, str) else ""
    if provider and "/" not in served and not served.startswith("group/"):
        return f"{provider}/{served}"
    return served


def _served_identity(served, requested):
    """真实名优先、请求名兜底；都没有就是 unknown。"""
    served = (served or "").strip()
    if _names_model(served):
        return served
    return (requested or "").strip() or "unknown"


def _has_model_provider(model):
    s = (model or "").strip()
    return "/" in s and not s.startswith("group/")


def _model_merge_key(model):
    """同一模型不同写法的归并键：只吸收 provider 前缀有无、大小写、「.」与「-」。

    版本日期不吸收（带日期的和基础版是两个模型）；分组名原样保留、不参与归并。"""
    s = (model or "").strip().lower()
    if not s or s == "unknown" or s.startswith("group/"):
        return s
    return s.rsplit("/", 1)[-1].replace(".", "-")


def _model_merge_representatives(models):
    """{原始名: 代表名}：同一归并键下优先用带 provider 的写法，否则用最先出现的。"""
    chosen = {}
    for model in models:
        key = _model_merge_key(model)
        current = chosen.get(key)
        if current is None or (_has_model_provider(model) and not _has_model_provider(current)):
            chosen[key] = model
    return {model: chosen[_model_merge_key(model)] for model in models}


def _merge_model_identities(models):
    """把同一模型的不同写法（见 _model_merge_key）合成一行，用量逐项相加。"""
    representatives = _model_merge_representatives(models)
    merged = {}
    for model, usage in models.items():
        target = merged.setdefault(representatives[model], {})
        for field, value in usage.items():
            if isinstance(value, (int, float)) and not isinstance(value, bool):
                target[field] = target.get(field, 0) + value
    return merged


def _pi_usage_int(usage, *fields):
    for field in fields:
        if field in usage and usage[field] is not None:
            return int(usage[field] or 0)
    return 0


def _pi_stream_seconds(persisted, started):
    """pi-ai 系（Pi）：message.timestamp 是开始流式请求的时刻
    （毫秒），外层记录的 timestamp 是这条回复写入的时刻。两者之差是端到端耗时。"""
    end = parse_ts(persisted) if isinstance(persisted, str) else None
    if isinstance(started, (int, float)) and not isinstance(started, bool):
        start = started / 1000 if started > 1e11 else float(started)
    else:
        parsed = parse_ts(started) if isinstance(started, str) else None
        start = parsed.timestamp() if parsed else None
    if end is None or start is None:
        return None
    seconds = end.timestamp() - start
    return seconds if 0.2 < seconds <= _PERF_MAX_SECONDS else None


def _pi_request_timing(record, message):
    """Prefer recorded request timing (Pi-compatible clients use milliseconds).

    Standard Pi sessions only preserve request-start and persistence timestamps.
    Their rate includes first-token wait and must stay marked as end-to-end.
    Clients that persist duration/ttft can supply generation time directly.
    """
    def milliseconds(value):
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            return None
        return value / 1000 if math.isfinite(value) and value >= 0 else None

    duration = milliseconds(message.get("duration"))
    ttft = milliseconds(message.get("ttft"))
    if duration is not None and 0.2 < duration <= _PERF_MAX_SECONDS:
        if ttft is not None and ttft < duration:
            return duration - ttft, ttft, False
        return duration, None, True
    seconds = _pi_stream_seconds(record.get("timestamp"), message.get("timestamp"))
    return (seconds, None, True) if seconds else None


def _pi_usage_cost(u, model):
    cost_obj = u.get("cost") or {}
    total = float(cost_obj.get("total", 0) or 0)
    if total > 0:
        return total
    parts = sum(float(cost_obj.get(k, 0) or 0) for k in ("input", "output", "cacheRead", "cacheWrite"))
    if parts > 0:
        return parts
    # 日志没带成本、模型也没有公开价时不估美元（以前落到 Opus 兜底价）
    price_id = _pricing_id(model)
    if not price_id:
        return 0.0
    p = _raw_price(price_id)
    inp = _pi_usage_int(u, "input")
    out = _pi_usage_int(u, "output")
    cr = _pi_usage_int(u, "cacheRead", "cache_read")
    cw = _pi_usage_int(u, "cacheWrite", "cache_write")
    return inp / 1e6 * p["in"] + out / 1e6 * p["out"] + cr / 1e6 * p["cache_read"] + cw / 1e6 * p["cache_write"]


# 解析口径版本。1：没有公开价的模型不再按 Opus 兜底价估美元。
# 2：不带厂商前缀的模型名按名字到价目表里查价。3：没有的沿用上一个版本的价。
# 4：附上每条回复的端到端耗时。
# 5：经网关选路由组时按回包里真正作答的模型归因（responseModel）。
# 6：优先读取 duration/ttft；标准 Pi 的时间戳差标为含首字等待的端到端速率。
_PI_PARSER_VERSION = 6


def scan_pi(bounds, cache):
    _prepare_unpriced_cost_ledger("pi")
    ledger_touch("pi")
    fc = cache.setdefault("pi", {})
    changed = False
    B = _empty_token_ranges()

    roots = [d for d in _pi_session_dirs() if os.path.isdir(d)]
    if not roots:
        if fc:
            fc.clear()
            cache["_dirty"] = True
        return {"ranges": B}

    seen_files = set()
    for root in roots:
        seen_files.update(glob.glob(os.path.join(root, "**", "*.jsonl"), recursive=True))
    stale = set(fc.keys())

    for f in sorted(seen_files):
        stale.discard(f)
        try:
            st = os.stat(f)
        except OSError:
            continue
        sig = f"{st.st_mtime}:{st.st_size}"
        entry = fc.get(f)
        if not entry or entry.get("sig") != sig or entry.get("parser") != _PI_PARSER_VERSION:
            days = {}
            proj = None
            sid = os.path.basename(f)
            try:
                with open(f, "r", encoding="utf-8", errors="ignore") as fh:
                    for line in fh:
                        if '"usage"' not in line and '"type":"session"' not in line and '"type": "session"' not in line:
                            continue
                        try:
                            o = json.loads(line)
                        except Exception:
                            continue
                        if o.get("type") == "session":
                            sid = o.get("id") or sid
                            proj = o.get("cwd") or proj
                            continue
                        if o.get("type") != "message":
                            continue
                        msg = o.get("message") or {}
                        if msg.get("role") != "assistant":
                            continue
                        u = msg.get("usage") or {}
                        if not u:
                            continue
                        dt = parse_ts(o.get("timestamp") or msg.get("timestamp") or "")
                        if dt is None:
                            continue
                        inp = _pi_usage_int(u, "input")
                        out = _pi_usage_int(u, "output")
                        cr = _pi_usage_int(u, "cacheRead", "cache_read")
                        cw = _pi_usage_int(u, "cacheWrite", "cache_write")
                        reason = _pi_usage_int(u, "reasoning", "reason", "reasoningTokens")
                        model = _served_identity(_pi_served_model(msg), _pi_model_id(msg))
                        cost = _pi_usage_cost(u, model)
                        if inp + out + cr + cw + reason == 0 and cost <= 0:
                            continue
                        dk = dt.astimezone().date().isoformat()
                        day = days.setdefault(dk, _empty_token_day())
                        _add_token_usage(day, inp, out, cr, cw, reason, cost, model)
                        timing = _pi_request_timing(o, msg)
                        if timing:
                            seconds, ttft, includes_wait = timing
                            _perf_add(day.setdefault("perf", {}), model, out, seconds, ttft,
                                      includes_wait=includes_wait)
                        day["hours"][dt.astimezone().hour] += inp + out + cr + cw + reason
            except OSError:
                continue
            fc[f] = {"sig": sig, "parser": _PI_PARSER_VERSION,
                     "days": days, "proj": proj, "sid": sid}
            changed = True

    for p in stale:
        fc.pop(p, None)
        changed = True

    live_days = {}
    for f, entry in fc.items():
        session = entry.get("sid") or f
        for dk, day in entry.get("days", {}).items():
            try:
                d = date.fromisoformat(dk)
            except ValueError:
                continue
            _merge_live_token_day(live_days.setdefault(dk, _empty_token_day()), day)
            # 会话数只能来自现存日志(被清日志无从归属)
            for k in classify_date(d, bounds):
                B[k]["sessions"].add(session)

    for dk, day in ledger_reconcile("pi", live_days, _ledger_file_sources(
            fc, "sid", accounting_version=_PI_PARSER_VERSION)).items():
        try:
            d = date.fromisoformat(dk)
        except ValueError:
            continue
        for k in classify_date(d, bounds):
            _merge_token_day(B[k], day)
    if changed:
        cache["_dirty"] = True
    return {"ranges": B}


_DEEPSEEK_HARNESS_COST_VERSION = 7


def _deepseek_harness_usage_record(item, fallback_model="", fallback_provider="deepseek-official"):
    if not isinstance(item, dict):
        return None
    event_type = item.get("type")
    data = item.get("data") or {}
    if not isinstance(data, dict):
        return None

    priority = 0
    usage = None
    model = fallback_model
    provider = fallback_provider
    if event_type == "assistant/message":
        usage = data.get("usage")
        message = data.get("message") or {}
        source = message.get("source") or {} if isinstance(message, dict) else {}
        if isinstance(source, dict):
            model = source.get("model") or model
            provider = source.get("provider") or provider
            # source.model 是「请求的」，经网关时可能是 group/<id>；真正作答的记在 replayState
            replay = source.get("replayState") or source.get("replay_state")
            response = replay.get("response") if isinstance(replay, dict) else None
            served = (response.get("responseModel") or response.get("response_model")) \
                if isinstance(response, dict) else None
            if isinstance(served, str) and _names_model(served.strip()):
                model = served.strip()
        priority = 2
    elif event_type == "assistant/chunk":
        chunk = data.get("chunk") or {}
        if isinstance(chunk, dict) and chunk.get("type") == "usage":
            usage = chunk.get("usage")
            priority = 1
    if not isinstance(usage, dict):
        return None

    timestamp = item.get("time")
    try:
        dt = datetime.fromtimestamp(int(timestamp) / 1000).astimezone()
    except (TypeError, ValueError, OSError, OverflowError):
        return None
    try:
        turn = int(data.get("turn"))
        step = int(data.get("step"))
    except (TypeError, ValueError):
        return None

    inp = max(int(usage.get("inputTokens", 0) or 0), 0)
    raw_out = max(int(usage.get("outputTokens", 0) or 0), 0)
    cr = max(int(usage.get("cacheReadTokens", 0) or 0), 0)
    cw = max(int(usage.get("cacheWriteTokens", 0) or 0), 0)
    reason = min(max(int(usage.get("reasoningTokens", 0) or 0), 0), raw_out)
    out = raw_out - reason
    if inp + raw_out + cr + cw <= 0:
        return None
    model = str(model or "deepseek-v4-pro")
    provider = str(provider or "")
    cost = 0.0
    price = (_deepseek_official_price(model, dt) if provider == "deepseek-official" else None)
    official_cny = price is not None
    if price is None:
        price_id = _pricing_id(model)
        price = _raw_price(price_id) if price_id else None
    if price:
        cost = (inp / 1e6 * price["in"] + raw_out / 1e6 * price["out"]
                + cr / 1e6 * price["cache_read"] + cw / 1e6 * price["cache_write"])
    return {
        "date": dt.strftime("%Y-%m-%d"), "hour": dt.hour, "ts": int(timestamp),
        "turn": turn, "step": step, "priority": priority, "model": model,
        "provider": provider,
        "in": inp, "out": out, "cr": cr, "cw": cw, "reason": reason,
        "cost": 0.0 if official_cny else cost,
        "cost_cny": cost if official_cny else 0.0,
    }


def _iter_deepseek_harness_records(file_cache):
    records = []
    for path, entry in file_cache.items():
        if not isinstance(entry, dict):
            continue
        session = str(entry.get("sid") or path)
        for record in entry.get("records", []):
            if isinstance(record, dict):
                records.append((record.get("ts", 0), path, entry, session, record))
    records.sort(key=lambda value: (value[0], value[1]))
    seen = set()
    for _, path, entry, session, record in records:
        key = (session, record.get("turn"), record.get("step"))
        if key in seen:
            continue
        seen.add(key)
        yield path, entry, record


class _DshZstdLines:
    """Iterate a zstd-compressed DeepSeek Harness session as decoded lines."""

    def __init__(self, stream):
        self._stream = stream

    def __enter__(self):
        return self

    def __exit__(self, *exc_info):
        return self._stream.__exit__(*exc_info)

    def __iter__(self):
        while True:
            raw = self._stream.readline()
            if not raw:
                break
            yield raw.decode("utf-8", "ignore")


def _open_dsh_session(path):
    """Open a harness session for line iteration; raw .jsonl.zstd streams through zstd."""
    if path.endswith(".zstd"):
        return _DshZstdLines(_open_zstd_stream(path))
    return open(path, "r", encoding="utf-8", errors="ignore")


def scan_deepseek_harness(bounds, cache):
    ledger_touch("deepseek_harness")
    fc = cache.setdefault("deepseek_harness", {})
    B = _empty_token_ranges()
    # macOS App 先把 ~/.dsh/sessions 解压到 DEEPSEEK_HARNESS_DIR 再增量扫描；
    # 其余平台没有原生解压方，退回直接流式读原始 .jsonl.zstd。缓存签名按源文件
    # 的 mtime/size，未变更的会话不会重复解压解析。
    if os.path.isdir(DEEPSEEK_HARNESS_DIR):
        source_dir = DEEPSEEK_HARNESS_DIR
        pattern = "**/*.jsonl"
    elif os.path.isdir(DEEPSEEK_HARNESS_RAW_DIR):
        source_dir = DEEPSEEK_HARNESS_RAW_DIR
        pattern = "**/*.jsonl.zstd"
    else:
        if fc:
            fc.clear()
            cache["_dirty"] = True
        return {"ranges": B}

    files = set(glob.glob(os.path.join(source_dir, pattern), recursive=True))
    stale = set(fc.keys())
    for path in sorted(files):
        stale.discard(path)
        try:
            st = os.stat(path)
        except OSError:
            continue
        sig = f"{st.st_mtime_ns}:{st.st_size}"
        if (isinstance(fc.get(path), dict) and fc[path].get("sig") == sig
                and fc[path].get("cost_version") == _DEEPSEEK_HARNESS_COST_VERSION):
            continue

        name = os.path.basename(path)
        if name.endswith(".zstd"):
            name = name[: -len(".zstd")]
        session_id = os.path.splitext(name)[0]
        project = ""
        current_model = "deepseek-v4-pro"
        current_provider = "deepseek-official"
        candidates = {}
        # 每个 step 的请求开始、第一个内容块、流结束时间（毫秒），重试时从重试那一刻重新算
        timing = {}
        try:
            with _open_dsh_session(path) as handle:
                for line in handle:
                    if '"type"' not in line or not any(value in line for value in (
                            '"session"', '"request/header"', '"step/start"',
                            '"llm/retry-started"', '"assistant/chunk"', '"assistant/message"')):
                        continue
                    try:
                        item = json.loads(line)
                    except (TypeError, ValueError):
                        continue
                    event_type = item.get("type")
                    if event_type in ("step/start", "llm/retry-started", "assistant/chunk"):
                        data = item.get("data") or {}
                        chunk = (data.get("chunk") or {}) if isinstance(data, dict) else {}
                        kind = chunk.get("type") if isinstance(chunk, dict) else None
                        moment = item.get("time")
                        if (isinstance(data, dict) and isinstance(moment, (int, float))
                                and (event_type != "assistant/chunk"
                                     or kind in ("block-start", "finish"))):
                            step_timing = timing.setdefault(
                                (data.get("turn"), data.get("step")), {})
                            if event_type != "assistant/chunk":
                                step_timing.clear()
                                step_timing["start"] = moment
                            elif kind == "block-start":
                                step_timing.setdefault("first", moment)
                            else:
                                step_timing["end"] = moment
                        if event_type != "assistant/chunk" or kind != "usage":
                            continue
                    if event_type == "session":
                        session_id = str(item.get("id") or session_id)
                        project = item.get("cwd") or project
                        continue
                    if event_type == "request/header":
                        data = item.get("data") or {}
                        header = data.get("header") or {} if isinstance(data, dict) else {}
                        config = header.get("config") or {} if isinstance(header, dict) else {}
                        if isinstance(config, dict):
                            current_model = config.get("model") or current_model
                            current_provider = config.get("provider") or current_provider
                        continue
                    record = _deepseek_harness_usage_record(
                        item, current_model, current_provider)
                    if record is None:
                        continue
                    key = (record["turn"], record["step"])
                    previous = candidates.get(key)
                    if previous is None or record["priority"] >= previous["priority"]:
                        candidates[key] = record
        except OSError:
            continue
        for (turn, step), record in candidates.items():
            step_timing = timing.get((turn, step)) or {}
            start, first = step_timing.get("start"), step_timing.get("first")
            end = step_timing.get("end") or record["ts"]
            if start is not None and first is not None and start <= first <= end:
                record["gen"] = (end - first) / 1000
                record["ttft"] = (first - start) / 1000
            elif start is not None and start < end:
                record["gen"] = (end - start) / 1000
        records = sorted(candidates.values(), key=lambda record: record["ts"])
        fc[path] = {"sig": sig, "records": records, "proj": project, "sid": session_id,
                    "cost_version": _DEEPSEEK_HARNESS_COST_VERSION}
        cache["_dirty"] = True

    for path in stale:
        fc.pop(path, None)
        cache["_dirty"] = True

    days = {}
    ledger_sources = {}
    sessions = {}
    day_projects = {}
    for path, entry, record in _iter_deepseek_harness_records(fc):
        _ledger_add_record_source(ledger_sources, entry.get("sid") or path,
                                  record["date"], record, record.get("hour"))
        day = days.setdefault(record["date"], _empty_token_day())
        _add_token_usage(day, record["in"], record["out"], record["cr"], record["cw"],
                         record["reason"], record["cost"], record["model"],
                         cost_cny=record.get("cost_cny", 0))
        day["hours"][record["hour"]] += token_total(record)
        if record.get("gen"):
            for target in (day, ledger_sources[str(entry.get("sid") or path)][record["date"]]):
                _perf_add(target.setdefault("perf", {}), record["model"],
                          record["out"] + record["reason"], record["gen"], record.get("ttft"))
        session = str(entry.get("sid") or "unknown")
        sessions.setdefault(record["date"], set()).add(session)
        project = entry.get("proj") or ""
        project_name = os.path.basename(project.rstrip("/"))
        if project_name:
            day_projects.setdefault(record["date"], set()).add(project_name)
    for day_key, names in day_projects.items():
        days[day_key]["projects"] = sorted(names)
    for day in days.values():
        day["_cost_version"] = _DEEPSEEK_HARNESS_COST_VERSION
    for source in ledger_sources.values():
        for day in source.values():
            day["_cost_version"] = _DEEPSEEK_HARNESS_COST_VERSION

    for day_key, day in days.items():
        try:
            day_date = date.fromisoformat(day_key)
        except ValueError:
            continue
        for range_key in classify_date(day_date, bounds):
            B[range_key]["sessions"].update(sessions.get(day_key, set()))

    for day_key, day in ledger_reconcile("deepseek_harness", days, ledger_sources).items():
        try:
            day_date = date.fromisoformat(day_key)
        except ValueError:
            continue
        for range_key in classify_date(day_date, bounds):
            _merge_token_day(B[range_key], day)
    return {"ranges": B}


# ---------- OpenCode ----------
# SQLite: ~/.local/share/opencode/opencode.db；旧版 JSON 作为补充来源。
# JSON 文件: ~/.local/share/opencode/storage/message/<session>/msg_*.json
# 每条 assistant 消息有 tokens{input,output,reasoning,cache{read,write}} + cost + modelID。
# V2（session_message 表）的助手消息角色在行的 type 列，模型是 {id, providerID}
# 引用，tokens / cost 与 V1 同形。迁移过来的历史两张表都有，同一条消息 ID 相同。
# 4：数据库里的每一步附上计时（首字延迟、生成时间）。
# 6：TTFT 改存细分桶直方图，取中位数。
# 7：V2 消息（session_message）里的 firstToken / streamed 也计入 TTFT 和速度。
_OPENCODE_COST_CACHE_VERSION = 7


_OPENCODE_GO_USAGE_URL = "https://opencode.ai/inference/go/v1/usage"
_OPENCODE_GO_QUOTA_TTL = 300
_OPENCODE_GO_QUOTA_FALLBACK_TTL = 3600
_OPENCODE_GO_QUOTA_FAILURE_BACKOFF = 300
_OPENCODE_GO_QUOTA_MAX_RESPONSE_BYTES = 256 * 1024
_OPENCODE_GO_QUOTA_WINDOWS = (
    ("rolling", "opencode-go-5h", "5h", 300),
    ("weekly", "opencode-go-weekly", "周", 10080),
    ("monthly", "opencode-go-monthly", "月", 43200),
)


def _opencode_data_dirs():
    configured = _expand_path(os.environ.get("OPENCODE_DATA_DIR"))
    defaults = ([configured] if configured else []) + [OPENCODE_DATA_DIR, *OPENCODE_DATA_DIRS]
    return _path_candidates("TOKEI_OPENCODE_DATA_DIR", *defaults)


def _opencode_config_dirs():
    configured = _expand_path(os.environ.get("OPENCODE_CONFIG_DIR"))
    xdg = _expand_path(os.environ.get("XDG_CONFIG_HOME"))
    defaults = (
        ([configured] if configured else [])
        + ([os.path.join(xdg, "opencode")] if xdg else [])
        + [os.path.join(HOME, ".config", "opencode")]
        + _opencode_data_dirs()
    )
    return _path_candidates("TOKEI_OPENCODE_CONFIG_DIR", *defaults)


def _opencode_db_paths():
    configured_db = _expand_path(os.environ.get("OPENCODE_DB"))
    if configured_db:
        return [os.path.realpath(configured_db)] if os.path.isfile(configured_db) else []
    data_dirs = _opencode_data_dirs()
    direct = [OPENCODE_DB] + [os.path.join(root, "opencode.db") for root in data_dirs]
    database = _first_existing_file(direct)
    if database:
        return [os.path.realpath(database)]
    for parent in [os.path.dirname(OPENCODE_DB)] + data_dirs:
        channels = []
        for path in sorted(glob.glob(os.path.join(parent, "opencode-*.db"))):
            name = os.path.basename(path)
            channel = name[len("opencode-"):-len(".db")]
            if channel and all(ch.isalnum() or ch in "._-" for ch in channel):
                channels.append(os.path.realpath(path))
        if channels:
            return [channels[0]]
    return []


def _opencode_json_dirs():
    data_dirs = _opencode_data_dirs()
    defaults = [OPENCODE_DIR] + [os.path.join(root, "storage", "message") for root in data_dirs]
    return _existing_dirs(_path_candidates("TOKEI_OPENCODE_DIR", *defaults))


def _opencode_go_quota_enabled():
    override = os.environ.get("TOKEI_OPENCODE_GO_QUOTA")
    if override in ("0", "1"):
        return override == "1"
    return bool(_tokei_config().get("opencode_go_quota_enabled", True))


def _opencode_resolve_secret_value(value):
    if not isinstance(value, str):
        return None
    text = value.strip()
    if not text or any(ch in text for ch in "\r\n\x00"):
        return None
    match = re.fullmatch(r"\{env:([A-Za-z_][A-Za-z0-9_]*)\}", text)
    if match:
        resolved = os.environ.get(match.group(1), "").strip()
        return resolved if resolved and not any(ch in resolved for ch in "\r\n\x00") else None
    if text.startswith("{") and text.endswith("}"):
        return None
    return text


def _opencode_extract_auth_key(entry):
    if isinstance(entry, str):
        return _opencode_resolve_secret_value(entry)
    if not isinstance(entry, dict):
        return None
    for key in ("key", "apiKey", "api_key", "token", "access", "access_token"):
        resolved = _opencode_resolve_secret_value(entry.get(key))
        if resolved:
            return resolved
    return None


def _opencode_go_api_key():
    """Discover local OpenCode Go API key from env or OpenCode auth/config files."""
    direct = _opencode_resolve_secret_value(os.environ.get("OPENCODE_GO_API_KEY"))
    if direct:
        return direct
    auth_files = [
        path for root in _opencode_data_dirs()
        for path in (os.path.join(root, "auth.json"),)
        if os.path.isfile(path)
    ]
    auth_payloads = []
    for path in auth_files:
        try:
            if os.path.getsize(path) > 1024 * 1024:
                continue
        except OSError:
            continue
        data = _load_json(path, {})
        if isinstance(data, dict):
            auth_payloads.append(data)
            token = _opencode_extract_auth_key(data.get("opencode-go"))
            if token:
                return token
    for root in _opencode_config_dirs():
        for name in ("opencode.json", "config.json"):
            path = os.path.join(root, name)
            if not os.path.isfile(path):
                continue
            try:
                if os.path.getsize(path) > 1024 * 1024:
                    continue
            except OSError:
                continue
            cfg = _load_json(path, {})
            if not isinstance(cfg, dict):
                continue
            providers = cfg.get("provider") or cfg.get("providers")
            if not isinstance(providers, dict):
                continue
            go_cfg = providers.get("opencode-go")
            if not isinstance(go_cfg, dict):
                continue
            options = go_cfg.get("options") if isinstance(go_cfg.get("options"), dict) else go_cfg
            token = _opencode_extract_auth_key(options)
            if token:
                return token
    env_fallback = _opencode_resolve_secret_value(os.environ.get("OPENCODE_API_KEY"))
    if env_fallback:
        return env_fallback
    for data in auth_payloads:
        token = _opencode_extract_auth_key(data.get("opencode"))
        if token:
            return token
    return None


def _fetch_opencode_go_usage_json(api_key):
    import shutil
    token = _opencode_resolve_secret_value(api_key)
    if not token:
        raise ValueError("invalid OpenCode Go API key")
    curl_path = shutil.which("curl")
    if curl_path:
        escaped = token.replace("\\", "\\\\").replace('"', '\\"')
        config = (
            f'url = "{_OPENCODE_GO_USAGE_URL}"\n'
            f'header = "Authorization: Bearer {escaped}"\n'
            'header = "Accept: application/json"\n'
        )
        result = subprocess.run(
            [
                curl_path,
                "--silent",
                "--show-error",
                "--proto", "=https",
                "--connect-timeout", "3",
                "--max-time", "5",
                "--max-filesize", str(_OPENCODE_GO_QUOTA_MAX_RESPONSE_BYTES),
                "--write-out", "\n%{http_code}",
                "--config", "-",
            ],
            input=config.encode("utf-8"),
            capture_output=True,
            timeout=7,
            check=False,
            **_NO_WINDOW,
        )
        body, sep, code_bytes = result.stdout.rpartition(b"\n")
        try:
            status = int(code_bytes.strip()) if sep else 0
        except ValueError:
            status = 0
        if result.returncode != 0 or not 200 <= status < 300:
            raise RuntimeError(f"HTTP {status}" if status else f"curl exit {result.returncode}")
        if len(body) > _OPENCODE_GO_QUOTA_MAX_RESPONSE_BYTES:
            raise ValueError("provider response too large")
        try:
            return json.loads(body.decode("utf-8"))
        except (UnicodeDecodeError, ValueError) as error:
            raise ValueError("provider response was not valid JSON") from error
    return _provider_json_request(
        _OPENCODE_GO_USAGE_URL,
        headers={
            "Authorization": f"Bearer {token}",
            "Accept": "application/json",
            "User-Agent": "Tokei/1.0",
        },
        timeout=5,
        max_bytes=_OPENCODE_GO_QUOTA_MAX_RESPONSE_BYTES,
    )


_OPENCODE_GO_PEER_MAX_AGE = 20 * 60


def _opencode_go_account_key(api_key):
    """Stable, non-reversible account identity for matching synced readings."""
    if not isinstance(api_key, str) or not api_key.strip():
        return None
    return hashlib.sha256(
        f"opencode-go:account:v1:{api_key.strip()}".encode("utf-8")
    ).hexdigest()[:16]


def _opencode_go_reading_key(reading):
    if isinstance(reading, dict):
        key = reading.get("account_key")
        if isinstance(key, str) and re.fullmatch("[0-9a-f]{16}", key):
            return key
    return None


def _normalize_opencode_go_quota(payload, updated=None, account_key=None):
    usage = (payload.get("usage")
             if isinstance(payload, dict) and isinstance(payload.get("usage"), dict)
             else payload)
    if not isinstance(usage, dict):
        return {}
    rows = []
    for key, window_id, title, minutes in _OPENCODE_GO_QUOTA_WINDOWS:
        item = usage.get(key)
        if not isinstance(item, dict):
            continue
        used_raw = _first_present(item, "percent", "usedPercent", "used_pct", "usagePercent")
        if used_raw is None:
            remaining_pct = _provider_number(_first_present(item, "remainingPercent", "remaining_pct"))
            if remaining_pct is not None:
                used_raw = 100.0 - remaining_pct
        used_pct = _provider_percent(used_raw)
        if used_pct is None:
            continue
        reset = _first_present(item, "resetsAt", "resetAt", "reset_at", "resetTime", "reset")
        rows.append(_provider_window(
            window_id, title, used_pct, reset, minutes, usage_known=True))
    if not rows:
        return {}
    raw_plan = _first_present(payload, "plan", "tier") if isinstance(payload, dict) else None
    plan = raw_plan.strip() if isinstance(raw_plan, str) and raw_plan.strip() else "Go"
    result = {
        "available": True,
        "plan": plan,
        "account": None,
        "windows": rows,
        "details": [],
        "source": "opencode-go",
        "updated": int(updated if updated is not None else datetime.now().timestamp()),
        "stale": False,
    }
    if isinstance(account_key, str) and re.fullmatch("[0-9a-f]{16}", account_key):
        result["account_key"] = account_key
    return result


def _with_opencode_go_account_key(quota, account_key):
    if not isinstance(quota, dict) or not quota.get("available"):
        return quota or {}
    if account_key and quota.get("account_key") != account_key:
        return dict(quota, account_key=account_key)
    return quota


def _sync_opencode_go_quota(quota):
    """The account-wide reading other devices may display: no API key, plan, or details."""
    if (not isinstance(quota, dict) or not quota.get("available") or quota.get("stale")
            or quota.get("source") == "peer"):
        return None
    updated = _provider_epoch(quota.get("updated"))
    windows = [{key: row[key] for key in ("id", "title", "used_pct", "reset", "window_minutes")
                if key in row}
               for row in quota.get("windows") or []
               if isinstance(row, dict)
               and str(row.get("id") or "").startswith("opencode-go-")
               and row.get("usage_known") is not False
               and row.get("used_pct") is not None]
    key = _opencode_go_reading_key(quota)
    if not updated or not windows or not key:
        return None
    return {"updated": updated, "account_key": key, "windows": windows}


def _opencode_go_peer_windows(reading):
    rows = []
    if not isinstance(reading.get("windows"), list):
        return rows
    for row in reading["windows"]:
        if (not isinstance(row, dict) or row.get("usage_known") is False
                or not str(row.get("id") or "").startswith("opencode-go-")):
            continue
        window = _provider_window(
            row["id"], row.get("title") or row["id"], row.get("used_pct"),
            row.get("reset"), row.get("window_minutes"), usage_known=True,
        )
        if window["used_pct"] is None:
            continue
        rows.append(window)
    return rows


def _peer_opencode_go_quota(account_key=None, now=None):
    """Use only an exact match, or a single identifiable account when signed out."""
    keys = set()
    now = int(now if now is not None else time.time())
    best = None
    for device, snapshot in _sync_peer_snapshots():
        reading = snapshot.get("_opencode_go_quota")
        if not isinstance(reading, dict):
            continue
        updated = reading.get("updated")
        if type(updated) is not int or not now - _OPENCODE_GO_PEER_MAX_AGE <= updated <= now + 300:
            continue
        peer_key = _opencode_go_reading_key(reading)
        if not peer_key:
            continue
        rows = _opencode_go_peer_windows(reading)
        if not rows:
            continue
        keys.add(peer_key)
        if account_key and peer_key != account_key:
            continue
        if best is None or updated > best[0]:
            best = (updated, device, reading, rows)
    if (not account_key and len(keys) > 1) or best is None:
        return None
    updated, device, reading, rows = best
    return {
        "available": True,
        "plan": "Go",
        "account": None,
        "account_key": reading["account_key"],
        "windows": rows,
        "details": [],
        "source": "peer",
        "device": device,
        "updated": updated,
        "stale": False,
    }


def scan_opencode_go_quota():
    if not _opencode_go_quota_enabled():
        return {}
    api_key = _opencode_go_api_key()
    if not api_key:
        return _peer_opencode_go_quota(None) or {}
    account_key = _opencode_go_account_key(api_key)
    marker = _provider_credential_marker("opencode-go", "usage-v1", api_key)
    cached = _cached_provider_quota("opencode-go", marker, _OPENCODE_GO_QUOTA_TTL)
    if cached:
        return _with_opencode_go_account_key(cached, account_key)
    quota = {}
    if _provider_quota_failure_is_recent(
            "opencode-go", marker, _OPENCODE_GO_QUOTA_FAILURE_BACKOFF):
        quota = _cached_provider_quota(
            "opencode-go", marker, _OPENCODE_GO_QUOTA_FALLBACK_TTL, stale=True) or {}
    else:
        try:
            payload = _fetch_opencode_go_usage_json(api_key)
            quota = _normalize_opencode_go_quota(payload, account_key=account_key)
            if not quota.get("available"):
                raise ValueError("empty OpenCode Go usage response")
            _save_provider_quota_cache("opencode-go", marker, quota)
            return quota
        except Exception:
            _record_provider_quota_failure("opencode-go", marker)
            quota = _cached_provider_quota(
                "opencode-go", marker, _OPENCODE_GO_QUOTA_FALLBACK_TTL, stale=True) or {}
    if not quota.get("available") or quota.get("stale"):
        peer = _peer_opencode_go_quota(account_key)
        if peer:
            return peer
    return _with_opencode_go_account_key(quota, account_key)


def _opencode_message_day(message, session_id="", created_ms=0, estimate_missing_cost=False):
    if message.get("role") != "assistant":
        return None
    timestamp = (message.get("time") or {}).get("created") or created_ms
    if not timestamp:
        return None
    tokens = message.get("tokens") or {}
    cache = tokens.get("cache") or {}
    model = message.get("modelID", "")
    created = datetime.fromtimestamp(int(timestamp) / 1000).astimezone()
    cost = float(message.get("cost", 0) or 0)
    if estimate_missing_cost and not cost:
        price_id = _pricing_id(model)
        if price_id:
            price = _raw_price(price_id)
            cost = ((int(tokens.get("input", 0) or 0) / 1e6) * price["in"]
                    + ((int(tokens.get("output", 0) or 0) + int(tokens.get("reasoning", 0) or 0)) / 1e6) * price["out"]
                    + (int(cache.get("read", 0) or 0) / 1e6) * price["cache_read"]
                    + (int(cache.get("write", 0) or 0) / 1e6) * price["cache_write"])
    cost_cny = 0.0
    official = (_deepseek_official_price(model, created)
                if message.get("providerID") in ("deepseek", "deepseek-official") else None)
    if official:
        cost_cny = (int(tokens.get("input", 0) or 0) * official["in"]
                    + (int(tokens.get("output", 0) or 0) + int(tokens.get("reasoning", 0) or 0)) * official["out"]
                    + int(cache.get("read", 0) or 0) * official["cache_read"]
                    + int(cache.get("write", 0) or 0) * official["cache_write"]) / 1e6
        cost = 0.0
    day = {
        "date": created.strftime("%Y-%m-%d"),
        "in": int(tokens.get("input", 0) or 0),
        "out": int(tokens.get("output", 0) or 0),
        "reason": int(tokens.get("reasoning", 0) or 0),
        "cr": int(cache.get("read", 0) or 0),
        "cw": int(cache.get("write", 0) or 0),
        "cost": cost, "cost_cny": cost_cny,
        "session": message.get("sessionID") or session_id,
        "models": {},
        "hours": [0] * 24,
    }
    day["hours"][created.hour] = token_total(day)
    _add_model_usage(day["models"], model, day["in"], day["out"], day["cr"],
                     day["cw"], day["reason"], day["cost"], cost_cny=cost_cny)
    return day


def _opencode_v2_message(message, session_id):
    """V2 助手消息转成 V1 的形状，交给同一个 _opencode_message_day 解析。"""
    model = message.get("model")
    converted = dict(message)
    converted["role"] = "assistant"
    converted["sessionID"] = message.get("sessionID") or session_id
    if isinstance(model, dict):
        converted["modelID"] = message.get("modelID") or model.get("id") or ""
        converted["providerID"] = message.get("providerID") or model.get("providerID")
    return converted


def _opencode_database_messages(connection, tables):
    """先读 V2，再用 V1 补 V2 里没有的消息：新消息只写 V2，旧消息两边都有。"""
    if "session_message" in tables:
        for message_id, session_id, created_ms, raw in connection.execute(
                "SELECT id, session_id, time_created, data FROM session_message "
                "WHERE type = 'assistant'"):
            try:
                message = json.loads(raw)
            except (TypeError, ValueError):
                continue
            if isinstance(message, dict):
                yield message_id, session_id, created_ms, _opencode_v2_message(
                    message, session_id or "")
    if "message" in tables:
        for message_id, session_id, created_ms, raw in connection.execute(
                "SELECT id, session_id, time_created, data FROM message"):
            try:
                message = json.loads(raw)
            except (TypeError, ValueError):
                continue
            if isinstance(message, dict):
                yield message_id, session_id, created_ms, message


def _opencode_step_timing(connection, tables):
    """message_id → [(生成秒, 首字秒, 输出 token)]，一步一个样本。

    V1 part 表里每一步依次是 step-start、reasoning / text（带 time.start / time.end）、
    step-finish（带这一步的 token）。请求起点：第一步取消息创建时刻，后续步取上一步
    结束时刻（中间是工具执行）。
    V2 的 session_message 直接记录 time.firstToken / time.streamed：首字到流式结束
    是纯生成时间，消息创建到首字是 TTFT。只用 json_extract 取这几个字段，不把正文
    读进内存；同一消息 V1 有分步记录时优先保留 V1。
    """
    import sqlite3
    timing = {}
    if "part" in tables and "message" in tables:
        try:
            created = {message_id: value for message_id, value in connection.execute(
                "SELECT id, json_extract(data, '$.time.created') FROM message "
                "WHERE json_extract(data, '$.role') = 'assistant'")}
            rows = connection.execute("""
                SELECT message_id, time_created, json_extract(data, '$.type'),
                       json_extract(data, '$.time.start'),
                       json_extract(data, '$.tokens.output'), json_extract(data, '$.tokens.reasoning')
                FROM part
                WHERE json_extract(data, '$.type') IN ('step-start', 'step-finish', 'reasoning', 'text')
                ORDER BY message_id, time_created""").fetchall()
        except sqlite3.Error:
            rows = []
            created = {}
        current = request_start = first = None
        for message_id, written, kind, started, output, reasoning in rows:
            if message_id != current:
                current, first = message_id, None
                request_start = created.get(message_id)
            if kind == "step-start":
                first = None
            elif kind in ("reasoning", "text"):
                if isinstance(started, (int, float)) and (first is None or started < first):
                    first = started
            elif kind == "step-finish" and isinstance(written, (int, float)):
                tokens = int(output or 0) + int(reasoning or 0)
                if first is not None and written > first:
                    ttft = ((first - request_start) / 1000
                            if isinstance(request_start, (int, float)) and first >= request_start
                            else None)
                    timing.setdefault(message_id, []).append(
                        ((written - first) / 1000, ttft, tokens))
                request_start, first = written, None
    if "session_message" in tables:
        try:
            rows = connection.execute("""
                SELECT id,
                       json_extract(data, '$.time.created'),
                       json_extract(data, '$.time.firstToken'),
                       json_extract(data, '$.time.streamed'),
                       json_extract(data, '$.time.completed'),
                       json_extract(data, '$.tokens.output'),
                       json_extract(data, '$.tokens.reasoning')
                FROM session_message
                WHERE type = 'assistant'
                  AND json_extract(data, '$.time.firstToken') IS NOT NULL""").fetchall()
        except sqlite3.Error:
            rows = []
        for message_id, created, first, streamed, completed, output, reasoning in rows:
            if message_id in timing or not isinstance(first, (int, float)):
                continue
            end = streamed if isinstance(streamed, (int, float)) else completed
            if not isinstance(end, (int, float)) or end <= first:
                continue
            ttft = ((first - created) / 1000
                    if isinstance(created, (int, float)) and first >= created
                    else None)
            tokens = int(output or 0) + int(reasoning or 0)
            timing[message_id] = [((end - first) / 1000, ttft, tokens)]
    return timing


def _scan_opencode_database(path, estimate_missing_cost=False):
    import sqlite3

    days = {}
    message_ids = set()
    sessions = {}
    connection = _sqlite_open_readonly(path, timeout=1)
    try:
        connection.execute("PRAGMA query_only=ON")
        tables = {row[0] for row in connection.execute(
            "SELECT name FROM sqlite_master WHERE type='table'")}
        # 会话自带工作目录，让 OpenCode 参与项目足迹与回顾页。
        # 有的版本把会话放在 session_v2，一并读。
        session_projects = {}
        for table in ("session", "session_v2"):
            if table not in tables:
                continue
            session_columns = {row[1] for row in connection.execute(
                f"PRAGMA table_info({table})")}
            if not {"id", "directory"} <= session_columns:
                continue
            try:
                for session_id, directory in connection.execute(
                        f"SELECT id, directory FROM {table}"):
                    if isinstance(directory, str) and _is_abs_project_path(directory):
                        session_projects.setdefault(session_id, directory)
            except sqlite3.Error:
                pass
        step_timing = _opencode_step_timing(connection, tables)
        for message_id, session_id, created_ms, message in _opencode_database_messages(
                connection, tables):
            if message_id and str(message_id) in message_ids:
                continue
            day = _opencode_message_day(message, session_id or "", created_ms or 0,
                                        estimate_missing_cost=estimate_missing_cost)
            if not day:
                continue
            if message_id:
                message_ids.add(str(message_id))
            day_key = day.pop("date")
            target = days.setdefault(day_key, _empty_token_day())
            for gen, ttft, tokens in step_timing.get(message_id, ()):
                _perf_add(target.setdefault("perf", {}),
                          message.get("modelID") or (message.get("model") or {}).get("id"),
                          tokens, gen, ttft)
            _add_token_usage(target, day["in"], day["out"], day["cr"], day["cw"],
                             day["reason"], day["cost"], cost_cny=day.get("cost_cny", 0))
            for model, usage in day["models"].items():
                _add_model_usage(target["models"], model, usage["in"], usage["out"],
                                 usage["cr"], usage["cw"], usage["reason"], usage["cost"],
                                 cost_cny=usage.get("cost_cny", 0))
            for hour, amount in enumerate(day["hours"]):
                target["hours"][hour] += amount
            if day.get("session"):
                sessions.setdefault(day_key, set()).add(day["session"])
            proj_path = session_projects.get(session_id)
            if proj_path:
                bucket = target.setdefault("projects", {}).setdefault(
                    proj_path, {"tokens": 0, "cost": 0.0, "models": {}, "sessions": []})
                total = day["in"] + day["out"] + day["cr"] + day["cw"] + day["reason"]
                bucket["tokens"] += total
                bucket["cost"] += day["cost"]
                for model, usage in day["models"].items():
                    amount = (usage["in"] + usage["out"] + usage["cr"]
                              + usage["cw"] + usage["reason"])
                    bucket["models"][model] = bucket["models"].get(model, 0) + amount
                marker = day.get("session") or session_id
                if marker and marker not in bucket["sessions"]:
                    bucket["sessions"].append(str(marker))
    finally:
        connection.close()
    for day_key, ids in sessions.items():
        days[day_key]["sessions"] = sorted(ids)
    return days, sorted(message_ids)


def scan_opencode(bounds, cache):
    ledger_touch("opencode")
    fc = cache.setdefault("opencode", {})
    changed = False
    B = _empty_token_ranges()
    db_paths = _opencode_db_paths()
    json_dirs = _opencode_json_dirs()
    if not db_paths and not json_dirs:
        if fc:
            fc.clear()
            cache["_dirty"] = True
        return {"ranges": B}

    stale = set(fc.keys())
    db_message_ids = set()
    live_days = {}
    live_sessions = {}

    for db_path in db_paths:
        cache_key = "db:" + db_path
        stale.discard(cache_key)
        signature = _sqlite_signature(db_path)
        entry = fc.get(cache_key)
        if (not entry or entry.get("sig") != signature
                or entry.get("cost_version") != _OPENCODE_COST_CACHE_VERSION):
            try:
                days, message_ids = _scan_opencode_database(
                    db_path, estimate_missing_cost=True)
            except Exception:
                continue
            entry = {
                "sig": signature,
                "days": days,
                "message_ids": message_ids,
                "source": "sqlite",
                "cost_version": _OPENCODE_COST_CACHE_VERSION,
            }
            fc[cache_key] = entry
            changed = True
        db_message_ids.update(entry.get("message_ids", []))
        for day_key, day in entry.get("days", {}).items():
            try:
                date.fromisoformat(day_key)
            except ValueError:
                continue
            _merge_live_token_day(live_days.setdefault(day_key, _empty_token_day()), day)
            live_sessions.setdefault(day_key, set()).update(day.get("sessions", []))

    seen_message_ids = set(db_message_ids)
    for json_dir in json_dirs:
        for sess_dir in glob.glob(os.path.join(json_dir, "ses_*")):
            for f in glob.glob(os.path.join(sess_dir, "msg_*.json")):
                file_id = os.path.splitext(os.path.basename(f))[0]
                if file_id in seen_message_ids:
                    continue
                try:
                    st = os.stat(f)
                except OSError:
                    continue
                sig = f"{st.st_mtime}:{st.st_size}"
                entry = fc.get(f)
                if (entry and entry.get("sig") == sig
                        and entry.get("cost_version") == _OPENCODE_COST_CACHE_VERSION):
                    day_data = entry.get("day")
                    message_id = entry.get("message_id") or file_id
                else:
                    try:
                        with open(f, encoding="utf-8") as handle:
                            d = json.load(handle)
                    except Exception:
                        continue
                    message_id = str(d.get("id") or file_id)
                    if message_id in seen_message_ids:
                        continue
                    day_data = _opencode_message_day(d, estimate_missing_cost=True)
                    fc[f] = {
                        "sig": sig,
                        "day": day_data,
                        "message_id": message_id,
                        "cost_version": _OPENCODE_COST_CACHE_VERSION,
                    }
                    changed = True
                if message_id in seen_message_ids:
                    continue
                seen_message_ids.add(message_id)
                stale.discard(f)

                if not day_data:
                    continue
                dk = day_data["date"]
                try:
                    date.fromisoformat(dk)
                except (TypeError, ValueError):
                    continue
                _merge_live_token_day(live_days.setdefault(dk, _empty_token_day()), day_data)
                session = day_data.get("session")
                if session is not None:
                    live_sessions.setdefault(dk, set()).add(session)

    for p in stale:
        fc.pop(p, None)
        changed = True

    for day_key, day in live_days.items():
        day["sessions"] = sorted(live_sessions.get(day_key, set()))
        day["_cost_version"] = _OPENCODE_COST_CACHE_VERSION

    for day_key, day in ledger_reconcile("opencode", live_days).items():
        try:
            day_date = date.fromisoformat(day_key)
        except ValueError:
            continue
        for range_key in classify_date(day_date, bounds):
            _merge_token_day(B[range_key], day)
            B[range_key]["sessions"].update(day.get("sessions", []))

    if changed:
        cache["_dirty"] = True
    return {"ranges": B}


# ---------- ZCode ----------
# SQLite: ~/.zcode/cli/db/db.sqlite, model_usage rows use epoch milliseconds.
def _scan_zcode_database(path):
    import sqlite3

    def number(value):
        try:
            return max(int(value or 0), 0)
        except (TypeError, ValueError, OverflowError):
            return 0

    days = {}
    sessions = {}
    connection = _sqlite_open_readonly(path, timeout=1)
    try:
        connection.execute("PRAGMA query_only=ON")
        rows = connection.execute("""
            SELECT id, session_id, model_id, input_tokens, output_tokens,
                   reasoning_tokens, cache_creation_input_tokens,
                   cache_read_input_tokens, started_at, completed_at
            FROM model_usage
            ORDER BY started_at ASC
        """)
        for row_id, session_id, model, input_total, output_total, reasoning, cache_write, cache_read, started_at, completed_at in rows:
            timestamp_ms = number(completed_at) or number(started_at)
            if not timestamp_ms:
                continue
            try:
                created = datetime.fromtimestamp(timestamp_ms / 1000).astimezone()
            except (OSError, OverflowError, ValueError):
                continue
            input_total = number(input_total)
            output_total = number(output_total)
            reasoning = number(reasoning)
            cache_write = number(cache_write)
            cache_read = number(cache_read)
            fresh_input = max(input_total - cache_read - cache_write, 0)
            visible_output = max(output_total - reasoning, 0)
            if fresh_input + output_total + cache_read + cache_write <= 0:
                continue
            display_model = _known_id_or_raw(model) or str(model or "unknown")
            price_id = _pricing_id(model)
            cost = 0.0
            if price_id:
                price = _raw_price(price_id)
                cost = (fresh_input / 1e6 * price["in"]
                        + output_total / 1e6 * price["out"]
                        + cache_read / 1e6 * price["cache_read"]
                        + cache_write / 1e6 * price["cache_write"])
            day_key = created.date().isoformat()
            day = days.setdefault(day_key, _empty_token_day())
            _add_token_usage(day, fresh_input, visible_output, cache_read, cache_write,
                             reasoning, cost, display_model)
            # 每次调用的起止时刻（毫秒）：端到端速度，含首字等待
            if number(completed_at) > number(started_at) > 0:
                _perf_add(day.setdefault("perf", {}), display_model, output_total,
                          (number(completed_at) - number(started_at)) / 1000,
                          includes_wait=True)
            day["hours"][created.hour] += fresh_input + output_total + cache_read + cache_write
            sessions.setdefault(day_key, set()).add(str(session_id or row_id or "unknown"))
    finally:
        connection.close()
    for day_key, session_ids in sessions.items():
        days[day_key]["sessions"] = sorted(session_ids)
    return days


def scan_zcode(bounds, cache):
    ledger_touch("zcode")
    fc = cache.setdefault("zcode", {})
    B = _empty_token_ranges()
    if not os.path.isfile(ZCODE_DB):
        if fc:
            fc.clear()
            cache["_dirty"] = True
        return {"ranges": B}

    cache_key = "db:" + os.path.realpath(ZCODE_DB)
    signature = _sqlite_signature(ZCODE_DB)
    entry = fc.get(cache_key)
    # 2：附上每次调用的计时
    # 3：标记端到端耗时含首字等待（includes_wait=True）
    if not entry or entry.get("sig") != signature or entry.get("version") != 3:
        entry = {"sig": signature, "days": _scan_zcode_database(ZCODE_DB), "version": 3}
        fc.clear()
        fc[cache_key] = entry
        cache["_dirty"] = True

    for day_key, day in ledger_reconcile("zcode", entry.get("days", {})).items():
        try:
            day_date = date.fromisoformat(day_key)
        except ValueError:
            continue
        for range_key in classify_date(day_date, bounds):
            _merge_token_day(B[range_key], day)
            B[range_key]["sessions"].update(day.get("sessions", []))
    return {"ranges": B}


def fmt_reset(epoch):
    try:
        return datetime.fromtimestamp(int(epoch)).astimezone().strftime("%m-%d %H:%M")
    except Exception:
        return "?"


# ---------- Claude 套餐用量(读 Claude Desktop 的 Chromium HTTP 缓存) ----------
# 数据来自桌面应用每 ~10min 轮询 /usage 的响应(zstd 压缩),纯本地只读。
CLAUDE_CACHE = os.path.join(
    HOME, "Library", "Application Support", "Claude", "Cache", "Cache_Data"
)
CLAUDE_CACHE_DIRS = _path_candidates(
    "TOKEI_CLAUDE_CACHE_DIR", CLAUDE_CACHE,
    os.path.join(APPDATA, "Claude", "Cache", "Cache_Data"),
    os.path.join(LOCALAPPDATA, "Claude", "Cache", "Cache_Data"),
    _linux_xdg_path("XDG_CONFIG_HOME", "Claude", "Cache", "Cache_Data"))


def _claude_cache_records():
    cache_dirs = _existing_dirs(
        _path_candidates("TOKEI_CLAUDE_CACHE_DIR", CLAUDE_CACHE, *CLAUDE_CACHE_DIRS))
    records = {}
    for cache_dir in cache_dirs:
        # realpath 会对路径每一级都 lstat 一遍。这一万个文件共享同一个目录前缀,
        # 逐个 realpath 等于把同样的目录解析重复一万次,所以前缀只解析一次。
        real_dir = os.path.realpath(cache_dir)
        for path in glob.glob(os.path.join(cache_dir, "*_0")):
            try:
                if os.path.islink(path):
                    real = os.path.realpath(path)
                    st = os.stat(real)
                else:
                    real = os.path.join(real_dir, os.path.basename(path))
                    st = os.stat(path)
                records[real] = {
                    "path": real,
                    "mtime_ns": st.st_mtime_ns,
                    "size": st.st_size,
                }
            except OSError:
                continue
    return sorted(records.values(), key=lambda r: (r["mtime_ns"], r["path"]), reverse=True)


def _claude_cache_files():
    return [record["path"] for record in _claude_cache_records()]


def _iso_to_epoch(s):
    dt = parse_ts(s) if s else None
    return int(dt.timestamp()) if dt else None


def _zstd_decompress(data):
    """纯 Python 解压,不调任何外部二进制。"""
    try:
        import zstandard
        return zstandard.ZstdDecompressor().decompress(data, max_output_size=len(data) * 20)
    except ImportError:
        pass
    except Exception:
        pass
    return None


# 首次全量定位 /usage，之后只检查变化项并复用最近一次有效候选。
_CLAUDE_QUOTA_STATE_VERSION = 3
_CLAUDE_QUOTA_STALE_TTL = 1800
_CLAUDE_QUOTA_FULL_SCAN_INTERVAL = 6 * 3600
_CLAUDE_QUOTA_RETRY_SCAN_INTERVAL = 5 * 60
_CLAUDE_CACHE_FILE_LIMIT = 16 * 1024 * 1024
_ZSTD_MAGIC = b"\x28\xb5\x2f\xfd"
# 修改时间晚于「现在 + 5 分钟」的缓存文件不可信（实机见过 2037 年的残留）：
# 一旦记成水位线，真正的新文件永远比它旧，增量扫描就此失效且无法自愈。
# 这类文件当作还不存在，不解析也不参与水位线；等时间真走到它，再按普通文件处理。
_CLAUDE_QUOTA_FUTURE_SKEW = 5 * 60


def _claude_record_signature(record):
    return f'{record["path"]}|{record["mtime_ns"]}|{record["size"]}'


def _load_claude_quota_state():
    state = _load_json(CLAUDE_QUOTA_CACHE, {})
    if not isinstance(state, dict) or state.get("version") != _CLAUDE_QUOTA_STATE_VERSION:
        return {"version": _CLAUDE_QUOTA_STATE_VERSION}
    return state


def _save_claude_quota_state(state):
    try:
        _atomic_write_json(CLAUDE_QUOTA_CACHE, state)
        os.chmod(CLAUDE_QUOTA_CACHE, 0o600)
    except Exception:
        pass


def _parse_claude_quota_record(record):
    if record["size"] <= 0 or record["size"] > _CLAUDE_CACHE_FILE_LIMIT:
        return None
    try:
        with open(record["path"], "rb") as fh:
            data = fh.read()
    except OSError:
        return None
    if b"organizations/" not in data or b"/usage" not in data:
        return None
    pos = data.find(_ZSTD_MAGIC)
    if pos < 0:
        return None
    raw = _zstd_decompress(data[pos:])
    if not raw:
        return None
    try:
        payload = json.loads(raw)
    except Exception:
        return None
    if not isinstance(payload, dict):
        return None
    five_hour = payload.get("five_hour") or {}
    seven_day = payload.get("seven_day") or {}
    if not isinstance(five_hour, dict):
        five_hour = {}
    if not isinstance(seven_day, dict):
        seven_day = {}
    fable_limit = {}
    limits = payload.get("limits") or []
    if isinstance(limits, list):
        for limit in limits:
            if not isinstance(limit, dict) or limit.get("kind") != "weekly_scoped":
                continue
            scope = limit.get("scope") or {}
            model = scope.get("model") or {} if isinstance(scope, dict) else {}
            display_name = model.get("display_name") if isinstance(model, dict) else None
            if isinstance(display_name, str) and display_name.casefold() == "fable":
                fable_limit = limit
                break
    result = {
        "q5": five_hour.get("utilization"),
        "q5_reset": _iso_to_epoch(five_hour.get("resets_at")),
        "q7": seven_day.get("utilization"),
        "q7_reset": _iso_to_epoch(seven_day.get("resets_at")),
        "qf": fable_limit.get("percent"),
        "qf_reset": _iso_to_epoch(fable_limit.get("resets_at")),
        "q_updated": int(record["mtime_ns"] // 1_000_000_000),
    }
    return result if any(result[key] is not None for key in ("q5", "q7", "qf")) else None


def _claude_quota_with_freshness(snapshot, now=None):
    if not isinstance(snapshot, dict):
        return {}
    import time
    now = int(time.time()) if now is None else int(now)
    result = dict(snapshot)
    try:
        updated = int(result.get("q_updated"))
    except (TypeError, ValueError):
        updated = 0
    age = now - updated
    source_stale = updated <= 0 or age > _CLAUDE_QUOTA_STALE_TTL or age < -300
    for value_key, reset_key, stale_key in (
        ("q5", "q5_reset", "q5_stale"),
        ("q7", "q7_reset", "q7_stale"),
        ("qf", "qf_reset", "qf_stale"),
    ):
        reset = result.get(reset_key)
        try:
            reset_expired = reset is not None and int(reset) <= now
        except (TypeError, ValueError):
            reset_expired = False
        result[stale_key] = bool(result.get(value_key) is not None and
                                 (source_stale or reset_expired))
    return result


def _claude_quota_from_environment(now=None):
    """Read the native Swift decoder result passed by Tokei.

    The bundled app can decompress Chromium's zstd response without depending on
    a user-installed Python module. Only quota percentages and reset timestamps
    cross the process boundary.
    """
    raw = os.environ.get("TOKEI_CLAUDE_QUOTA_JSON")
    if not raw:
        return None
    try:
        payload = json.loads(raw)
    except (TypeError, ValueError):
        return None
    if not isinstance(payload, dict):
        return None
    allowed = {
        "q5", "q5_reset", "q7", "q7_reset", "qf", "qf_reset", "q_updated",
    }
    snapshot = {key: payload[key] for key in allowed if key in payload}
    if not any(snapshot.get(key) is not None for key in ("q5", "q7", "qf")):
        return None
    return _claude_quota_with_freshness(snapshot, now=now)


def _scan_claude_plan_raw(now=None):
    import time
    now = int(time.time()) if now is None else int(now)
    horizon_ns = (now + _CLAUDE_QUOTA_FUTURE_SKEW) * 1_000_000_000
    records = [record for record in _claude_cache_records()
               if record["mtime_ns"] <= horizon_ns]
    records_by_path = {record["path"]: record for record in records}
    original = _load_claude_quota_state()
    state = dict(original)
    initial_scan = "scan_mtime_ns" not in state
    snapshot = state.get("snapshot") if isinstance(state.get("snapshot"), dict) else None
    candidate = state.get("candidate") if isinstance(state.get("candidate"), dict) else None
    last_scan_ns = int(state.get("scan_mtime_ns") or -1)
    scan_boundary = set(state.get("scan_boundary") or [])

    changed = [
        record for record in records
        if record["mtime_ns"] > last_scan_ns or
        (record["mtime_ns"] == last_scan_ns and
         _claude_record_signature(record) not in scan_boundary)
    ]
    inspected = set()
    selected = None

    def inspect(record):
        inspected.add(record["path"])
        parsed = _parse_claude_quota_record(record)
        return (record, parsed) if parsed else None

    for record in changed:
        selected = inspect(record)
        if selected:
            break

    candidate_invalid = False
    candidate_record = records_by_path.get(candidate.get("path")) if candidate else None
    if selected is None and candidate:
        if candidate_record is None:
            candidate_invalid = True
        else:
            candidate_changed = (
                candidate_record.get("mtime_ns") != candidate.get("mtime_ns") or
                candidate_record.get("size") != candidate.get("size")
            )
            if candidate_changed and candidate_record["path"] not in inspected:
                selected = inspect(candidate_record)
                candidate_invalid = selected is None
            elif candidate_changed:
                candidate_invalid = True

    if initial_scan:
        state["last_full_scan"] = now

    last_full_scan = int(state.get("last_full_scan") or 0)
    retry_interval = (_CLAUDE_QUOTA_RETRY_SCAN_INTERVAL if snapshot is None
                      else _CLAUDE_QUOTA_FULL_SCAN_INTERVAL)
    needs_full_scan = (candidate_invalid or now - last_full_scan >= retry_interval)
    if selected is None and needs_full_scan:
        for record in records:
            if record["path"] in inspected:
                continue
            selected = inspect(record)
            if selected:
                break
        state["last_full_scan"] = now

    if selected:
        record, snapshot = selected
        state["candidate"] = {
            "path": record["path"],
            "mtime_ns": record["mtime_ns"],
            "size": record["size"],
        }
        state["snapshot"] = snapshot
    elif candidate_invalid:
        state.pop("candidate", None)

    if records:
        newest_mtime = records[0]["mtime_ns"]
        state["scan_mtime_ns"] = newest_mtime
        state["scan_boundary"] = [
            _claude_record_signature(record)
            for record in records if record["mtime_ns"] == newest_mtime
        ]
    else:
        state["scan_mtime_ns"] = -1
        state["scan_boundary"] = []
    state["version"] = _CLAUDE_QUOTA_STATE_VERSION
    if state != original:
        _save_claude_quota_state(state)
    return _claude_quota_with_freshness(snapshot, now=now)


def scan_claude_plan():
    return _claude_quota_from_environment() or _scan_claude_plan_raw()


@_with_scan_cache_lock
def compute(local_only=False):
    bounds = range_bounds()
    cache = _load_scan_cache()
    errors = {}
    cc = _safe_scan("claude", lambda: scan_claude(bounds, cache), _empty_claude, errors)
    cx = _safe_scan("codex", lambda: scan_codex(bounds, cache, local_only=local_only), _empty_codex, errors)
    gm = _safe_scan("gemini", lambda: scan_gemini(bounds, cache), _empty_gemini, errors)
    zc = _safe_scan("zcode", lambda: scan_zcode(bounds, cache), _empty_zcode, errors)
    pi = _safe_scan("pi", lambda: scan_pi(bounds, cache), _empty_pi, errors)
    dsh = _safe_scan("deepseek_harness", lambda: scan_deepseek_harness(bounds, cache),
                     _empty_deepseek_harness, errors)
    ocode = _safe_scan("opencode", lambda: scan_opencode(bounds, cache), _empty_opencode, errors)
    _cache_dashboard_days(cache, _GEMINI_DAYS_CACHE_KEY, gm.get("days", {}))
    if cache.pop("_pricing_changed", False):
        cache.pop("_pricing_changed_models", None)
        cache.pop("_pricing_cost_multipliers", None)
        cache["_pricing_fingerprint"] = _PRICING_FINGERPRINT
        cache["_pricing_effective"] = _PRICING_EFFECTIVE
        cache["_pricing_aliases"] = _OV_ALIASES
        cache["_dirty"] = True
    _save_scan_cache(cache)
    ledger_flush()

    def claude_range(b):
        denom = b["cr"] + b["cw"] + b["in"]
        hit = (b["cr"] / denom * 100) if denom else 0.0
        models = []
        for n, v in sorted(b["models"].items(), key=lambda kv: -kv[1]["cost"]):
            p = price_for(n)
            model = {"name": nice_model(n), "in": v["in"], "out": v["out"],
                     "cr": v["cr"], "cw": v["cw"], "cost": v["cost"],
                     "pin": p["in"], "pout": p["out"], "pcr": p["cache_read"]}
            if v.get("ws", 0) > 0:
                model["web_searches"] = v["ws"]
            if v.get("wf", 0) > 0:
                model["web_fetches"] = v["wf"]
            models.append(model)
        return {"hit": hit, "in": b["in"], "out": b["out"],
                "cr": b["cr"], "cw": b["cw"], "cost": b["cost"], "models": models,
                "sessions": len(b["sessions"]), "perf": _perf_summary(b.get("perf"), name=nice_model)}

    def codex_range(b):
        b = b or {}
        hit = (b.get("cached", 0) / b["in"] * 100) if b.get("in") else 0.0
        return {"hit": hit, "in": b.get("in", 0) - b.get("cached", 0), "cached": b.get("cached", 0),
                "out": b.get("out", 0), "reason": b.get("reason", 0), "cost": b.get("cost", 0.0),
                "sessions": len(b.get("sessions", set())),
                "models": _format_token_models(b.get("models", {}), price_model=_codex_price_model),
                "perf": _perf_summary(b.get("perf"))}

    def gemini_range(b):
        # tokens.input 含 cached,展示口径与 Codex 一致:输入=非缓存部分
        hit = (b["cached"] / b["in"] * 100) if b["in"] else 0.0
        models = []
        for n, v in sorted(b["models"].items(), key=lambda kv: -kv[1]["cost"]):
            p = gemini_price(n)
            models.append({"name": nice_model(n), "in": max(v["in"] - v["cached"], 0),
                           "out": v["out"], "cached": v["cached"], "thoughts": v["thoughts"],
                           "cost": v["cost"], "pin": p["in"], "pout": p["out"],
                           "pcr": p["cache_read"]})
        return {"hit": hit, "in": max(b["in"] - b["cached"], 0), "out": b["out"],
                "cached": b["cached"], "thoughts": b["thoughts"], "cost": b["cost"],
                "models": models, "sessions": len(b["sessions"]),
                "perf": _perf_summary(b.get("perf"), name=nice_model)}

    cranges = {k: claude_range(cc["ranges"][k]) for k in RANGE_KEYS}
    xranges = {k: codex_range(cx["ranges"][k]) for k in RANGE_KEYS}
    xreserveranges = {k: codex_range(cx.get("reserve_ranges", {}).get(k, {}))
                      for k in RANGE_KEYS}
    granges = {k: gemini_range(gm["ranges"][k]) for k in RANGE_KEYS}
    def token_usage_range(b):
        denom = b["cr"] + b["cw"] + b["in"]
        hit = (b["cr"] / denom * 100) if denom else 0.0
        return {"hit": hit, "in": b["in"], "out": b["out"], "cr": b["cr"], "cw": b["cw"],
                "reason": b["reason"], "cost": b["cost"], "cost_cny": b.get("cost_cny", 0),
                "credits": b.get("credits", 0.0), "sessions": len(b["sessions"]),
                "models": _format_token_models(b["models"]), "perf": _perf_summary(b.get("perf"))}

    piranges = {k: token_usage_range(pi["ranges"][k]) for k in RANGE_KEYS}
    zcranges = {k: token_usage_range(zc["ranges"][k]) for k in RANGE_KEYS}
    dshranges = {k: token_usage_range(dsh["ranges"][k]) for k in RANGE_KEYS}
    ocranges = {k: token_usage_range(ocode["ranges"][k]) for k in RANGE_KEYS}
    cur = cc["cur"]
    cur_total = cur["in"] + cur["out"] + cur["cr"] + cur["cw"]

    quota = _codex_quota_values(cx["limits"], consumed=cx.get("limits_consumed"))
    p5, pw = quota["p5"], quota["pw"]
    r5, rw = quota["r5"], quota["rw"]

    # Local previews run without querying live quotas.
    if local_only:
        plan, antigravity, codex_reset_cards, opencode_quota = {}, {}, {}, {}
    else:
        plan = _safe_scan("claude_plan", scan_claude_plan, lambda: {}, errors) or {}
        antigravity = _safe_scan(
            "antigravity_quota", scan_antigravity_quota, lambda: {}, errors) or {}
        codex_reset_cards = _safe_scan(
            "codex_reset_cards", fetch_codex_reset_cards, lambda: {}, errors) or {}
        opencode_quota = _safe_scan(
            "opencode_quota", scan_opencode_go_quota, lambda: {}, errors) or {}

    if antigravity and antigravity.get("source") != "peer":
        key = _antigravity_account_key(antigravity.get("account"))
        if key:
            antigravity = dict(antigravity, account_key=key)
    result = {
        "_collector_version": _COLLECTOR_VERSION,
        "claude": {
            "ranges": cranges,
            "session_name": cur["name"], "session_total": cur_total,
            "q5": plan.get("q5"), "q5_reset": plan.get("q5_reset"),
            "q7": plan.get("q7"), "q7_reset": plan.get("q7_reset"),
            "qf": plan.get("qf"), "qf_reset": plan.get("qf_reset"),
            "q_updated": plan.get("q_updated"),
            "q5_stale": plan.get("q5_stale"), "q7_stale": plan.get("q7_stale"),
            "qf_stale": plan.get("qf_stale"),
        },
        "codex": {
            "ranges": xranges,
            "reserve_ranges": xreserveranges,
            "reserve_quota": cx.get("reserve_quota"),
            "p5": p5, "pw": pw, "r5": r5, "rw": rw,
            "q_updated": cx.get("limits_updated"),
            "p5_stale": quota["p5_stale"], "pw_stale": quota["pw_stale"],
            "plan": cx["plan"],
            "reset_cards": codex_reset_cards if codex_reset_cards.get("count", 0) > 0 else None,
        },
        "gemini": {
            "ranges": granges,
        },
        "antigravity": antigravity,
        "zcode": {
            "ranges": zcranges,
        },
        "pi": {
            "ranges": piranges,
        },
        "deepseek_harness": {
            "ranges": dshranges,
        },
        "opencode": (
            {"ranges": ocranges, "quota": opencode_quota}
            if opencode_quota.get("available")
            else {"ranges": ocranges}
        ),
    }
    if errors:
        result["_errors"] = errors
    _recalc_costs(result)
    _record_local_quota_readings(result)
    return result


def _recalc_costs(result):
    """只重算缺少权威账单的工具；已有日志成本的工具保留原值。"""
    for tool_key in ("gemini", "zcode", "deepseek_harness"):
        tool = result.get(tool_key)
        if not tool or "ranges" not in tool:
            continue
        ranges = tool["ranges"]
        for rk in RANGE_KEYS:
            r = ranges.get(rk)
            if not r or "models" not in r:
                continue
            total_cost = 0.0
            for m in r["models"]:
                name = m.get("name", "")
                model_id = m.get("model_id")
                price_id = (_pricing_id(model_id) if isinstance(model_id, str) else None)
                if not price_id:
                    price_id = _pricing_id(name)
                # 单价借自别的模型（沿用上一个版本 / 家族代表）时注明参照
                identity = model_id if isinstance(model_id, str) else _model_identity_id(name)
                m["pref"] = (nice_model(price_id)
                             if price_id and _model_identity_id(price_id) != identity else None)
                authoritative_cost = float(m.get("cost", 0) or 0)
                if tool_key == "deepseek_harness":
                    total_cost += authoritative_cost
                    m["pin"] = 0
                    m["pout"] = 0
                    m["pcr"] = 0
                    continue
                if not price_id:
                    total_cost += authoritative_cost
                    m["pin"] = 0
                    m["pout"] = 0
                    m["pcr"] = 0
                    continue
                p = _raw_price(price_id)
                ti = m.get("in", 0)
                to = m.get("out", 0)
                if tool_key == "gemini":
                    cached = m.get("cached", 0)
                    thoughts = m.get("thoughts", 0)
                    cost = (ti / 1e6 * p["in"] + (to + thoughts) / 1e6 * p["out"]
                            + cached / 1e6 * p["cache_read"])
                else:
                    cr = m.get("cr", 0)
                    cw = m.get("cw", 0)
                    reason = m.get("reason", 0)
                    cost = (ti / 1e6 * p["in"] + (to + reason) / 1e6 * p["out"]
                            + cr / 1e6 * p["cache_read"] + cw / 1e6 * p["cache_write"])
                m["cost"] = round(cost, 6)
                m["pin"] = p["in"]
                m["pout"] = p["out"]
                # 缓存读往往占 Token 的绝大部分，单价标签得把它也写出来，否则按
                # 输入 / 输出价比较两个模型会得出反直觉的结论。
                m["pcr"] = p.get("cache_read", 0)
                total_cost += cost
            r["cost"] = round(total_cost, 6)


_TOKEI_CONFIG = os.path.join(HOME, ".tokei", "config.json")


def _load_tokei_config():
    try:
        with open(_TOKEI_CONFIG, encoding="utf-8-sig") as f:
            cfg = json.load(f)
            return cfg if isinstance(cfg, dict) else None
    except (OSError, ValueError):
        return None


def _sync_snapshot_filename(device_id):
    if not isinstance(device_id, str):
        return None
    value = device_id.strip()
    if (not value or value in (".", "..") or len(value) > 128
            or any(ch in "/\\\0" or ord(ch) < 32 for ch in value)):
        return None
    return f"{value}.json"


def _sync_snapshot_path(sync_dir, device_id):
    sync_dir = Path(sync_dir)
    name = _sync_snapshot_filename(device_id)
    exact = sync_dir / name
    if exact.exists() or exact.is_symlink():
        return exact
    return next((path for path in sorted(sync_dir.iterdir()) if path.name.casefold() == name.casefold()), exact)


def _atomic_sync_write(destination, data):
    fd, tmp = _tempfile.mkstemp(prefix=".tokei-sync-", dir=destination.parent)
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(data)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(tmp, destination)
    finally:
        Path(tmp).unlink(missing_ok=True)


def _write_sync_snapshot(sync_dir, device_id, payload, *, preserve_timestamp=False):
    if not _sync_snapshot_filename(device_id) or not os.path.isdir(sync_dir):
        return False
    try:
        destination = _sync_snapshot_path(sync_dir, device_id)
        if preserve_timestamp and not destination.is_symlink():
            previous = _load_json(destination, {})
            if isinstance(previous, dict):
                stamp = previous.pop("_ts", None)
                if type(stamp) is int and previous == {k: v for k, v in payload.items() if k != "_ts"}:
                    # Keep the original bytes so a fresh timestamp alone doesn't trigger an upload.
                    return True
        _atomic_sync_write(destination, json.dumps(payload, ensure_ascii=False).encode("utf-8"))
        return True
    except OSError:
        return False


def _sync_safe_usage_payload(payload):
    snapshot = dict(payload)
    # The raw provider quota may carry an email/login label and readout details;
    # peers only get the windows, keyed by a hashed account (SyncManager skips "_" keys).
    reading = _sync_antigravity_quota(snapshot.pop("antigravity", None))
    if reading:
        snapshot["_antigravity_quota"] = reading
    opencode = snapshot.get("opencode")
    if isinstance(opencode, dict) and "quota" in opencode:
        cleaned_opencode = dict(opencode)
        opencode_reading = _sync_opencode_go_quota(cleaned_opencode.pop("quota", None))
        snapshot["opencode"] = cleaned_opencode
        if opencode_reading:
            snapshot["_opencode_go_quota"] = opencode_reading
    errors = snapshot.get("_errors")
    if isinstance(errors, dict) and (
            "antigravity_quota" in errors or "opencode_quota" in errors):
        # Readout errors can include local connection or header details.
        snapshot["_errors"] = {
            key: value for key, value in errors.items()
            if key not in ("antigravity_quota", "opencode_quota")
        }
    return snapshot


def _write_configured_sync_snapshot(d, *, preserve_timestamp=False):
    cfg = _load_tokei_config()
    if not cfg:
        return False
    sync_dir = _expand_path(cfg.get("sync_dir")) or os.path.join(HOME, ".tokei", "sync")
    device_id = cfg.get("device_id", "")
    if not _sync_snapshot_filename(device_id) or not os.path.isdir(sync_dir):
        return False

    snapshot = _sync_safe_usage_payload(d)
    snapshot["_device"] = device_id
    snapshot["_platform"] = sys.platform
    snapshot["_ts"] = int(time.time())
    snapshot["_range_bounds"] = range_boundaries()
    cache = _load_scan_cache()
    snapshot["_dashboard"] = {
        "daily": build_daily_costs("all", refresh=False, _cache=cache).get("daily", []),
        "wrapped": {"all": build_wrapped("all", refresh=False, _cache=cache)},
    }
    return _write_sync_snapshot(sync_dir, device_id, snapshot, preserve_timestamp=preserve_timestamp)


def _pricing_metadata():
    catalog = _load_json(PRICING_FILE, {})
    verified = _load_json(OFFICIAL_PRICING_FILE, {})
    meta = catalog.get("_meta") if isinstance(catalog, dict) else None
    official = verified.get("_meta") if isinstance(verified, dict) else None
    meta = meta if isinstance(meta, dict) else {}
    official = official if isinstance(official, dict) else {}
    return {"updated_at": meta.get("updated_at", ""), "count": meta.get("count", 0),
            "official_source": official.get("source"),
            "official_verified_at": official.get("verified_at"),
            "official_count": official.get("count", 0)}


def main_json():
    d = compute(local_only="--local-only" in sys.argv)
    d["_pricing"] = _pricing_metadata()
    print(json.dumps(d, ensure_ascii=False))
    if "--no-sync-snapshot" not in sys.argv:
        _write_configured_sync_snapshot(d)
    if "--local-only" not in sys.argv:
        _schedule_pricing_refresh(d)


def _collect_sync_snapshot():
    d = compute()
    d["_pricing"] = _pricing_metadata()
    # 账本随快照进同步仓:异地备份,本地账本丢失时可自愈恢复
    ledger = _load_ledger()
    if ledger.get("tools"):
        d["_ledger"] = ledger
    # 周期边界推不出来,只有观测到的那台机器知道 —— 不发布,别的机器就永远补不齐历史。
    anchors = _load_quota_anchors()
    # Never publish archived accounts or attribute old anchors to a new sign-in.
    active = anchors.get("_antigravity_key")
    publish = active and active == _antigravity_payload_key(d) and d["antigravity"].get("source") != "peer"
    anchors = {k: v for k, v in anchors.items() if not k.startswith("_antigravity_")
               and (publish or not k.startswith("antigravity-"))}
    if anchors:
        d["_quota_anchors"] = anchors
    # Antigravity has no per-device ledger; other machines can only count this
    # device's share of an account-wide quota cycle from these metadata rows.
    antigravity_events = _load_antigravity_quota_events()
    if antigravity_events:
        d["_antigravity_quota_events"] = antigravity_events
    return d


def write_sync_snapshot():
    return 0 if _write_configured_sync_snapshot(_collect_sync_snapshot()) else 1


# These exit statuses are consumed by the macOS app and Windows installer.
class _SyncFailure(Exception):
    def __init__(self, code, message):
        self.code = code
        self.message = message


def _sync_device_name(value):
    filename = _sync_snapshot_filename(value)
    if not filename:
        return None
    name = filename[:-5]
    if (any(char in '<>:"|?*' or ord(char) == 127 for char in name)
            or name.partition(".")[0].rstrip().upper() in {
                "CON", "PRN", "AUX", "NUL",
                *(f"{prefix}{num}" for prefix in ("COM", "LPT") for num in "123456789¹²³"),
            }
            or len(filename.encode("utf-8")) > 255):
        return None
    return name


def _sync_token(host):
    token = os.environ.get("METERLY_SYNC_TOKEN", "").strip()
    if not token and sys.platform == "darwin":
        try:
            result = subprocess.run(
                ["/usr/bin/security", "find-generic-password", "-s", host, "-a", "meterly-sync", "-w"],
                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=5, check=False,
            )
            if result.returncode == 0:
                token = result.stdout.decode("utf-8").strip()
        except (OSError, ValueError, subprocess.TimeoutExpired):
            pass
    if not token:
        try:
            token = (Path(HOME) / ".tokei" / "sync-token").read_text(encoding="utf-8-sig").strip()
        except (OSError, ValueError):
            pass
    if not token or not all(33 <= ord(char) <= 126 for char in token):
        raise _SyncFailure(20, "请设置同步访问密钥")
    return token


def _try_sync_lock(fd):
    try:
        if _IS_WINDOWS:
            import msvcrt
            os.lseek(fd, 0, os.SEEK_SET)
            # Windows supports locking a byte beyond EOF, so the file can stay empty.
            msvcrt.locking(fd, msvcrt.LK_NBLCK, 1)
        else:
            import fcntl
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError as error:
        if error.errno in (errno.EACCES, errno.EAGAIN, errno.EDEADLK):
            raise _SyncFailure(24, "另一同步任务正在运行") from None
        raise


class _SyncNoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        # urllib can forward the Authorization header across redirects.
        return None


def _sync_devices(base, token, sync_dir, device, own_path):
    from http.client import HTTPException

    max_snapshot = 64 * 1024 * 1024
    deadline = time.monotonic() + 30
    opener = urllib.request.build_opener(_SyncNoRedirect())

    def request(method, path="", body=None, headers=None):
        try:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError
            req = urllib.request.Request(base + "/v1/devices" + path, data=body, method=method,
                                         headers={"Authorization": f"Bearer {token}", **(headers or {})})
            with opener.open(req, timeout=remaining) as response:
                data = response.read(max_snapshot + 1)
                if len(data) > max_snapshot:
                    raise _SyncFailure(23, "同步服务器响应无效")
                return data, response.headers
        except urllib.error.HTTPError as error:
            error.close()
            if error.code in (401, 403):
                raise _SyncFailure(21, "同步服务器拒绝访问，请检查密钥") from None
            if method == "GET" and path and error.code == 404:
                # Another client may delete a peer after the device list was fetched.
                return None, None
            raise _SyncFailure(23, "同步服务器请求失败") from None
        except (OSError, HTTPException):
            raise _SyncFailure(22, "无法连接同步服务器或请求超时") from None

    def digest(data):
        return hashlib.sha256(data).hexdigest()

    data, _ = request("GET")
    try:
        devices = json.loads(data)["devices"]
        if not isinstance(devices, list):
            raise ValueError
        remote = {}
        for entry in devices:
            name = _sync_device_name(entry["id"])
            etag = entry["etag"]
            if (not name or name != entry["id"] or name.casefold() in remote
                    or not re.fullmatch(r"[a-f0-9]{64}", etag)):
                raise ValueError
            remote[name.casefold()] = (name, etag)
    except (UnicodeError, ValueError, TypeError, KeyError):
        raise _SyncFailure(23, "同步服务器响应无效") from None

    own_key = device.casefold()
    raw = own_path.read_bytes()
    uploaded = digest(raw) != remote.get(own_key, (None, None))[1]
    if uploaded:
        request("PUT", "/" + urllib.parse.quote(device, safe=""), gzip.compress(raw, mtime=0),
                {"Content-Type": "application/json", "Content-Encoding": "gzip"})

    local = {}
    for path in sync_dir.glob("*.json"):
        if path.suffix == ".json" and not path.is_dir():
            local.setdefault(path.stem.casefold(), []).append(path)

    downloaded = 0
    for key, (name, etag) in list(remote.items()):
        if key == own_key:
            continue
        paths = local.get(key, [])
        destination = next((p for p in paths if p.stem == name), min(paths, default=sync_dir / f"{name}.json"))
        if not destination.is_symlink() and destination.is_file() and digest(destination.read_bytes()) == etag:
            continue
        data, headers = request("GET", "/" + urllib.parse.quote(name, safe=""),
                                headers={"Accept-Encoding": "gzip"})
        if data is None:
            del remote[key]
            continue
        try:
            if headers.get("Content-Encoding", "").lower() == "gzip":
                decoder = zlib.decompressobj(16 + zlib.MAX_WBITS)
                data = decoder.decompress(data, max_snapshot + 1)
                if not decoder.eof or decoder.unused_data or len(data) > max_snapshot:
                    raise ValueError
            if digest(data) != headers.get("ETag", f'"{etag}"').strip('"'):
                raise ValueError
            if type(json.loads(data)["_ts"]) is not int:
                raise ValueError
        except (UnicodeError, ValueError, TypeError, KeyError, zlib.error):
            raise _SyncFailure(23, "同步服务器响应无效") from None
        _atomic_sync_write(destination, data)
        downloaded += 1

    removed = 0
    for key, paths in local.items():
        if key == own_key or key in remote:
            continue
        for path in paths:
            # Avoid removing unrelated JSON in a legacy sync directory.
            payload = None if path.is_symlink() else _load_json(path, None)
            if isinstance(payload, dict) and type(payload.get("_ts")) is int:
                path.unlink(missing_ok=True)
                removed += 1
    return f"同步完成：上传 {int(uploaded)}，下载 {downloaded}，清理 {removed}"


def sync_to_server():
    try:
        cfg = _load_tokei_config() or {}
        device = _sync_device_name(cfg.get("device_id"))
        base = str(cfg.get("sync_url") or "").strip().rstrip("/")
        try:
            url = urllib.parse.urlsplit(base)
            valid_url = (url.hostname and not any(char.isspace() for char in base)
                         and url.username is None and url.password is None
                         and not url.path and "?" not in base and "#" not in base
                         and (url.scheme == "https" or
                              (url.scheme == "http" and url.hostname in ("localhost", "127.0.0.1", "::1"))))
            url.port  # Validate an explicitly supplied port.
        except ValueError:
            valid_url = False
        if not device or not valid_url:
            raise _SyncFailure(20, "请设置有效的同步服务器地址和设备名")
        state_dir = Path(HOME) / ".tokei"
        configured_dir = cfg.get("sync_dir") or ""
        if not isinstance(configured_dir, str):
            raise _SyncFailure(20, "同步目录配置无效")
        sync_dir = Path(_expand_path(configured_dir) or state_dir / "sync")
        with (state_dir / "sync.lock").open("a+b") as lock:
            _try_sync_lock(lock.fileno())
            token = _sync_token(url.hostname)
            sync_dir.mkdir(parents=True, exist_ok=True)
            with open(os.devnull, "w") as silence, contextlib.redirect_stdout(silence), contextlib.redirect_stderr(silence):
                if not _write_configured_sync_snapshot(_collect_sync_snapshot(), preserve_timestamp=True):
                    raise _SyncFailure(25, "无法写入本机同步快照")
            own_path = _sync_snapshot_path(sync_dir, device)
            message = _sync_devices(base, token, sync_dir, device, own_path)
    except _SyncFailure as error:
        print(error.message, file=sys.stderr)
        return error.code
    except Exception:
        # Collector, URL and filesystem exceptions may contain private input.
        print("无法生成或更新本地同步快照", file=sys.stderr)
        return 25
    print(message)
    return 0


def main():
    d = compute()
    _schedule_pricing_refresh(d)
    c, x = d["claude"], d["codex"]
    ct = c["ranges"]["today"]
    xt = x["ranges"]["today"]
    cc_hit = ct["hit"]
    cc_cost = ct["cost"]
    cur = {"name": c["session_name"]}
    cur_total = c["session_total"]
    cx_hit = xt["hit"]
    p5, pw, r5, rw = x["p5"], x["pw"], x["r5"], x["rw"]
    p5_stale, pw_stale = x.get("p5_stale"), x.get("pw_stale")

    # ---- menu bar 标题(紧凑):⚡Claude命中率  ◷Codex周额度 ----
    parts = [f"⚡{cc_hit:.0f}"]
    if p5 is not None and not p5_stale:
        parts.append(f"◷{p5:.0f}")
    elif pw is not None and not pw_stale:
        parts.append(f"◷{pw:.0f}")
    print(" ".join(parts))
    print("---")

    F = "| font=Menlo size=14"
    HEAD = "| font=Menlo-Bold size=15"
    # Claude 块
    print(f"Claude Code {HEAD}")
    print(f"命中率   {cc_hit:5.1f}% {F}")
    print(f"今日 输入   {human(ct['in']):>6} {F}")
    print(f"今日 输出   {human(ct['out']):>6} {F}")
    print(f"今日 缓存读 {human(ct['cr']):>6} {F}")
    print(f"今日 缓存写 {human(ct['cw']):>6} {F}")
    print(f"今日 ≈成本  ${cc_cost:.2f} {F}")
    print(f"  (按 API 价估,非订阅实付) | font=Menlo size=11")
    print(f"本会话({cur['name']}) {human(cur_total)} {F}")
    print("---")
    # Codex 块
    print(f"Codex {HEAD}")
    print(f"命中率   {cx_hit:5.1f}% {F}")
    print(f"今日 输入   {human(xt['in']):>6} {F}")
    print(f"今日 缓存读 {human(xt['cached']):>6} {F}")
    print(f"今日 输出   {human(xt['out']):>6} {F}")
    if xt.get("reason"):
        print(f"今日 推理   {human(xt['reason']):>6} {F}")
    print(f"今日 ≈成本  ${xt['cost']:.2f} {F}")
    print(f"  (按 API 价估,订阅实付不按此) | font=Menlo size=11")
    if p5 is not None:
        if p5_stale:
            print(f"5h 额度  已过期 {F}")
        else:
            print(f"5h 额度  {p5:5.1f}%  reset {fmt_reset(r5)} {F}")
    if pw is not None:
        if pw_stale:
            print(f"周额度   已过期 {F}")
        else:
            print(f"周额度   {pw:5.1f}%  reset {fmt_reset(rw)} {F}")
    if x["plan"]:
        print(f"plan: {x['plan']} {F}")
    print("---")
    # Gemini / Antigravity 块
    g = d["gemini"]
    gt = g["ranges"]["today"]
    print(f"Gemini / Antigravity {HEAD}")
    print(f"命中率   {gt['hit']:5.1f}% {F}")
    print(f"今日 输入   {human(gt['in']):>6} {F}")
    print(f"今日 输出   {human(gt['out']):>6} {F}")
    print(f"今日 缓存   {human(gt['cached']):>6} {F}")
    if gt.get("thoughts"):
        print(f"今日 推理   {human(gt['thoughts']):>6} {F}")
    print(f"今日 ≈成本  ${gt['cost']:.2f} {F}")
    print(f"  (按 API 价估,非订阅实付) | font=Menlo size=11")
    print("---")
    pt = d["pi"]["ranges"]["today"]
    if pt["sessions"] > 0:
        print(f"Pi Coding Agent {HEAD}")
        print(f"命中率   {pt['hit']:5.1f}% {F}")
        print(f"今日 输入   {human(pt['in']):>6} {F}")
        print(f"今日 输出   {human(pt['out']):>6} {F}")
        print(f"今日 缓存读 {human(pt['cr']):>6} {F}")
        print(f"今日 缓存写 {human(pt['cw']):>6} {F}")
        print(f"今日 ≈成本  ${pt['cost']:.2f} {F}")
        print("---")
    dt = d["deepseek_harness"]["ranges"]["today"]
    if dt["sessions"] > 0:
        print(f"DeepSeek Harness {HEAD}")
        print(f"命中率   {dt['hit']:5.1f}% {F}")
        print(f"今日 输入   {human(dt['in']):>6} {F}")
        print(f"今日 输出   {human(dt['out']):>6} {F}")
        print(f"今日 缓存读 {human(dt['cr']):>6} {F}")
        if dt.get("reason"):
            print(f"今日 推理   {human(dt['reason']):>6} {F}")
        print(f"今日 ≈成本  ${dt['cost']:.2f} + ¥{dt.get('cost_cny', 0):.2f} {F}")
        print("---")
    # Qwen Code 块
    print("刷新 | refresh=true")


def _record_pricing_changes(models):
    changed = {str(model) for model in models if model}
    if not changed:
        return

    def mark():
        cache = _load_scan_cache()
        pending = set(cache.get("_pricing_changed_models") or [])
        pending.update(changed)
        cache["_pricing_changed"] = True
        cache["_pricing_changed_models"] = sorted(pending)
        cache["_dirty"] = True
        _save_scan_cache(cache)

    _with_scan_cache_lock(mark)()


def _update_catalog_prices():
    """更新公开目录；本地覆盖与已核实的官方价独立保存。"""
    import urllib.request
    try:
        with urllib.request.urlopen("https://openrouter.ai/api/v1/models", timeout=30) as r:
            raw = r.read(10 * 1024 * 1024 + 1)
            if len(raw) > 10 * 1024 * 1024:
                raise ValueError("pricing catalog is too large")
            data = json.loads(raw)["data"]
            if not isinstance(data, list) or not data:
                raise ValueError("empty pricing catalog")
    except Exception as e:
        print(f"更新失败:{e}", file=sys.stderr)
        return 1

    def mtok(pr, k):
        try:
            value = round(float(pr.get(k) or 0) * 1e6, 6)
            return value if _valid_price_number(value) else 0.0
        except (TypeError, ValueError):
            return 0.0

    models = {}
    for m in data:
        if not isinstance(m, dict) or not isinstance(m.get("id"), str):
            continue
        pr = m.get("pricing") or {}
        if not isinstance(pr, dict):
            continue
        if not mtok(pr, "prompt") and not mtok(pr, "completion"):
            continue                              # 跳过无价(免费/路由占位)条目
        entry = {"in": mtok(pr, "prompt"), "out": mtok(pr, "completion"),
                 "cache_read": mtok(pr, "input_cache_read"),
                 "cache_write": mtok(pr, "input_cache_write")}
        for field in ("name", "canonical_slug", "owned_by"):
            value = m.get(field)
            if isinstance(value, str) and value.strip():
                entry[field] = value.strip()
        models[m["id"]] = entry
    if not models:
        print("更新失败:目录中没有有效价格", file=sys.stderr)
        return 1
    active_count = len(models)
    old_models = _load_json(PRICING_FILE, {}).get("models", {})
    retained_count = 0
    if isinstance(old_models, dict):
        for model, old_entry in old_models.items():
            if model in models or not isinstance(old_entry, dict):
                continue
            retained = dict(old_entry)
            retained["retired"] = True
            models[model] = retained
            retained_count += 1
    old_effective = _effective_pricing_map(old_models)
    new_effective = _effective_pricing_map(models)
    changed_models = {
        model for model in set(old_effective) | set(new_effective)
        if old_effective.get(model) != new_effective.get(model)
    }
    payload = {"_meta": {"source": "openrouter/api/v1/models",
                         "updated_at": datetime.now().astimezone().strftime("%Y-%m-%d %H:%M:%S%z"),
                         "count": len(models),
                         "active_count": active_count,
                         "retained_count": retained_count},
               "models": models}
    _atomic_write_json(PRICING_FILE, payload)
    _record_pricing_changes(changed_models)
    # Whole sentences, not a spliced suffix: the app translates each line as one template.
    if retained_count:
        print(f"已更新 {active_count} 个在线模型，保留 {retained_count} 个历史模型 → {PRICING_FILE}")
    else:
        print(f"已更新 {active_count} 个在线模型 → {PRICING_FILE}")
    return 0


def _parse_openai_prices(markdown):
    """只读取官方 Standard 表，避免混入 Batch / Fast 的折扣或倍数。"""
    start = markdown.find("### Standard pricing data")
    end = markdown.find("### Batch pricing data", start)
    if start < 0 or end < 0:
        raise ValueError("OpenAI Standard pricing section not found")
    if not re.search(r"Prices per (?:1M|1,000,000) tokens", markdown[:start], re.IGNORECASE):
        raise ValueError("OpenAI pricing unit is not per million tokens")
    threshold_match = re.search(r"Short context:\s*≤\s*([\d.]+)\s*([KM]?)\s+input tokens", markdown)
    threshold = (int(float(threshold_match[1]) * {"": 1, "K": 1000, "M": 1_000_000}[threshold_match[2]])
                 if threshold_match else None)
    headers, models = [], {}

    def dollars(value):
        match = re.fullmatch(r"\$([\d,]+(?:\.\d+)?)", value.strip())
        if not match:
            return None
        price = float(match[1].replace(",", ""))
        return price if _valid_price_number(price) else None

    for line in markdown[start:end].splitlines():
        if not line.strip().startswith("|"):
            continue
        cells = [cell.strip().strip("`") for cell in line.strip().strip("|").split("|")]
        if cells[0].lower() == "model":
            headers = [re.sub(r"[^a-z0-9]", "", cell.lower()) for cell in cells]
            continue
        if not headers or len(headers) != len(cells):
            continue
        model = re.fullmatch(r"((?:gpt-\d|o\d)[a-z0-9.-]*)(?:\s+\([^|]+\))?", cells[0])
        if not model:
            continue
        values = dict(zip(headers, cells))
        long_table = "shortcontextinput" in values
        prefix = "shortcontext" if long_table else ""
        pin, pout = dollars(values.get(prefix + "input", "")), dollars(values.get(prefix + "output", ""))
        if pin is None or pout is None or pin <= 0 or pout <= 0:
            continue
        cache_cell = values.get(prefix + "cachedinput", "")
        cache_read = 0.0 if cache_cell in ("-", "—") else dollars(cache_cell)
        write_cell = values.get(prefix + "30mwrite", "-")
        cache_write = 0.0 if write_cell in ("-", "—") else dollars(write_cell)
        if cache_read is None or cache_write is None:
            continue
        price = {"in": pin, "out": pout,
                 "cache_read": cache_read, "cache_write": cache_write}
        if long_table and dollars(values.get("longcontextinput", "")) is not None:
            if threshold is None or not 0 < threshold <= 10_000_000:
                raise ValueError("OpenAI long-context threshold not found")
            long_out = dollars(values.get("longcontextoutput", ""))
            long_cache_cell = values.get("longcontextcachedinput", "")
            long_cache = 0.0 if long_cache_cell in ("-", "—") else dollars(long_cache_cell)
            if long_out is None or long_out <= 0 or long_cache is None:
                continue
            price["long_context"] = {
                "threshold": threshold, "in": dollars(values["longcontextinput"]), "out": long_out,
                "cache_read": long_cache,
            }
        models["openai/" + model[1]] = price
    if len(models) < 3:
        raise ValueError("OpenAI pricing table is incomplete")
    return models


def _fetch_openai_prices():
    import urllib.request
    from urllib.parse import urlsplit
    request = urllib.request.Request(_OPENAI_PRICING_URL, headers={
        "User-Agent": "Tokei/1.0 (public pricing check)", "Accept": "text/markdown"})
    with urllib.request.urlopen(request, timeout=20) as response:
        if urlsplit(response.geturl()).hostname != "developers.openai.com":
            raise ValueError("unexpected pricing source redirect")
        raw = response.read(2 * 1024 * 1024 + 1)
    if len(raw) > 2 * 1024 * 1024:
        raise ValueError("official pricing page is too large")
    return _parse_openai_prices(raw.decode("utf-8"))


def _update_openai_prices():
    fetched = _fetch_openai_prices()
    if not fetched:
        raise ValueError("empty official pricing table")
    now = int(_time.time())
    old = _load_official_pricing()
    models = dict(old)
    for model, price in fetched.items():
        models[model] = dict(price, source=_OPENAI_PRICING_URL, verified_at=now)
    overrides, _ = _merge_pricing_overrides(_OVERRIDES, official=models)
    effective = _effective_pricing_map(overrides=overrides, official=models)
    changed = {model for model in set(_PRICING_EFFECTIVE) | set(effective)
               if _PRICING_EFFECTIVE.get(model) != effective.get(model)}
    _atomic_write_json(OFFICIAL_PRICING_FILE, {
        "_meta": {"source": _OPENAI_PRICING_URL, "verified_at": now, "count": len(fetched)},
        "models": models})
    _record_pricing_changes(changed)
    print(f"已核对 {len(fetched)} 个 OpenAI 官方模型价格")


_PRICING_REFRESH_INTERVAL = 24 * 3600
_PRICING_RETRY_INTERVAL = 3600
_PRICING_NEW_MODEL_INTERVAL = 300


def _pricing_refresh_due(state, unknown=(), now=None):
    now = _time.time() if now is None else now
    state = state if isinstance(state, dict) else {}

    def recent(value, ttl):
        return (isinstance(value, (int, float)) and not isinstance(value, bool)
                and math.isfinite(value) and -300 <= now - value < ttl)

    if recent(state.get("last_attempt"), _PRICING_NEW_MODEL_INTERVAL):
        return False
    if state.get("errors") and recent(state.get("last_attempt"), _PRICING_RETRY_INTERVAL):
        return False
    if any(not recent(state.get(key), _PRICING_REFRESH_INTERVAL)
           for key in ("catalog_checked_at", "openai_checked_at")):
        return True
    if not _OFFICIAL_PRICING_DB:
        return True
    signature = hashlib.sha256("\n".join(sorted(unknown)).encode()).hexdigest()
    if state.get("unknown_signature") == signature:
        return False
    return bool(set(unknown) - set(state.get("checked_models") or []))


def _pricing_update_lock():
    """价格下载使用独立的非阻塞锁，避免拖慢用量扫描。"""
    path = PRICING_UPDATE_STATE + ".lock"
    os.makedirs(os.path.dirname(path), exist_ok=True)
    fd = os.open(path, os.O_RDWR | os.O_CREAT, 0o600)
    try:
        if _IS_WINDOWS:
            import msvcrt
            if os.fstat(fd).st_size == 0:
                os.write(fd, b"\0")
            os.lseek(fd, 0, os.SEEK_SET)
            msvcrt.locking(fd, msvcrt.LK_NBLCK, 1)
        else:
            import fcntl
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return fd
    except OSError:
        os.close(fd)
        return None


def update_prices(auto=False):
    global PRICING_FILE
    if auto:
        # 开发目录里的脚本也只更新用户缓存，不改 Git 跟踪的发布基准价目表。
        PRICING_FILE = os.path.join(_USER_DIR, "pricing.json")
    fd = _pricing_update_lock()
    if auto:
        # 父进程写完排队状态才释放锁；后台进程允许短暂等它，界面不等待。
        for _ in range(20):
            if fd is not None:
                break
            _time.sleep(0.05)
            fd = _pricing_update_lock()
    if fd is None:
        print("价格核对已在后台进行")
        return 0
    try:
        state = _load_json(PRICING_UPDATE_STATE, {})
        state = state if isinstance(state, dict) else {}
        pending = state.pop("pending_models", [])
        if auto and not _pricing_refresh_due(state, pending):
            state["scheduled_at"] = 0
            _atomic_write_json(PRICING_UPDATE_STATE, state)
            return 0
        state.update(last_attempt=int(_time.time()), scheduled_at=0, errors=[])
        _atomic_write_json(PRICING_UPDATE_STATE, state)
        success = False
        for source, update in (("catalog", _update_catalog_prices), ("openai", _update_openai_prices)):
            try:
                if update() not in (None, 0):
                    raise ValueError("source update failed")
                state[source + "_checked_at"] = int(_time.time())
                success = True
            except Exception as error:
                state["errors"].append(source)
                print(f"{source} 价格核对失败，保留已有价格: {type(error).__name__}", file=sys.stderr)
        state["checked_models"] = sorted(set(state.get("checked_models") or []) | set(pending))[-256:]
        state["unknown_signature"] = hashlib.sha256("\n".join(sorted(pending)).encode()).hexdigest()
        _atomic_write_json(PRICING_UPDATE_STATE, state)
        return 0 if success else 1
    finally:
        _unlock_file(fd)
        os.close(fd)


def _schedule_pricing_refresh(usage):
    """完整采集结束后后台核价，两端共用；本地预览不联网，不等下载。"""
    try:
        return _start_pricing_refresh(usage)
    except (OSError, TypeError, ValueError):
        return False   # 核价状态写不了也不影响用量结果和首屏。


def _start_pricing_refresh(usage):
    if os.environ.get("TOKEI_AUTO_PRICING", "").lower() in ("0", "false", "off"):
        return False
    config = _load_json(os.path.join(_USER_DIR, "config.json"), {})
    if isinstance(config, dict) and config.get("auto_pricing_enabled") is False:
        return False
    unknown = set()
    for tool in usage.values():
        if not isinstance(tool, dict):
            continue
        ranges = tool.get("ranges")
        today = ranges.get("today") if isinstance(ranges, dict) else None
        for model in (today.get("models") or []) if isinstance(today, dict) else []:
            if not isinstance(model, dict):
                continue
            name = model.get("model_id") or model.get("name")
            if isinstance(name, str) and not _is_exact_match(name):
                unknown.add(hashlib.sha256(name.lower().encode()).hexdigest())
    state = _load_json(PRICING_UPDATE_STATE, {})
    if not _pricing_refresh_due(state, unknown):
        return False
    fd = _pricing_update_lock()
    if fd is None:
        return False
    try:
        state = _load_json(PRICING_UPDATE_STATE, {})
        state = state if isinstance(state, dict) else {}
        now = _time.time()
        scheduled = state.get("scheduled_at", 0)
        if (isinstance(scheduled, (int, float)) and -300 <= now - scheduled < 600
                or not _pricing_refresh_due(state, unknown, now)):
            return False
        process = subprocess.Popen([sys.executable, os.path.abspath(__file__), "--auto-update-prices"],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            close_fds=True, start_new_session=not _IS_WINDOWS, **_NO_WINDOW)
        _atomic_write_json(PRICING_UPDATE_STATE, dict(state, scheduled_at=now,
            pending_models=sorted(unknown), pid=process.pid))
        return True
    except OSError:
        _atomic_write_json(PRICING_UPDATE_STATE, dict(state, last_attempt=int(_time.time()),
                                                    scheduled_at=0, errors=["launch"]))
        return False
    finally:
        _unlock_file(fd)
        os.close(fd)


def _scan_local_models():
    """扫描本地所有日志,收集出现过的模型名。"""
    models = set()
    for f in glob.glob(os.path.join(CLAUDE_DIR, "**", "*.jsonl"), recursive=True):
        try:
            with open(f, encoding="utf-8", errors="ignore") as fh:
                for line in fh:
                    if '"model"' not in line:
                        continue
                    try:
                        m = json.loads(line).get("message", {}).get("model", "")
                        if m and m != "<synthetic>":
                            models.add(m)
                    except Exception:
                        pass
        except OSError:
            pass
    for f in _gemini_session_files():
        parsed = _load_gemini_usage_file(f)
        if not parsed:
            continue
        for event in parsed.get("events", []):
            model = event.get("model")
            if model:
                models.add(model)
    for root in _pi_session_dirs():
        if not os.path.isdir(root):
            continue
        for f in glob.glob(os.path.join(root, "**", "*.jsonl"), recursive=True):
            try:
                with open(f, encoding="utf-8", errors="ignore") as fh:
                    for line in fh:
                        if '"usage"' not in line:
                            continue
                        try:
                            o = json.loads(line)
                            msg = o.get("message") or {}
                            if msg.get("role") == "assistant":
                                models.add(_served_identity(_pi_served_model(msg), _pi_model_id(msg)))
                        except Exception:
                            pass
            except OSError:
                pass
    return models


def _is_exact_match(model: str):
    """检查模型是否有精确价格(非回退)。"""
    s = (model or "").strip()
    if not s or s.lower() == "<synthetic>":
        return True
    if _override_alias(s):
        return True
    norm = _normalize(model)
    return norm and (norm in _OV_MODELS or norm in _PRICING_DB or norm in _DEFAULT_PRICES)


def _estimate_from_sibling(model: str):
    """尝试从同家族同 tier 的其他版本估价。"""
    low = model.lower()
    tiers = ["max", "plus", "flash", "lite", "turbo", "pro", "mini"]
    tier = None
    for t in tiers:
        if t in low:
            tier = t
            break
    if not tier:
        return None
    all_models = {}
    all_models.update(_PRICING_DB)
    all_models.update(_OV_MODELS)
    candidates = []
    for cid, p in all_models.items():
        if tier in cid.lower():
            family_match = False
            for kw, _ in _FAMILY:
                if kw in low and kw in cid.lower():
                    family_match = True
                    break
            if family_match:
                candidates.append((cid, p))
    if not candidates:
        return None
    candidates.sort(key=lambda x: x[0], reverse=True)
    best_cid, best_p = candidates[0]
    return {"source": best_cid, "in": best_p.get("in", 0), "out": best_p.get("out", 0),
            "cache_read": best_p.get("cache_read", 0), "cache_write": best_p.get("cache_write", 0)}


def update_unknown():
    """扫描本地日志找未知模型,尝试从 OpenRouter 或同族估价,写入 overrides。"""
    models = _scan_local_models()
    unknown = []
    for m in sorted(models):
        if _is_exact_match(m):
            continue
        rid = _resolve_id(m)
        cur = _raw_price(rid)
        est = _estimate_from_sibling(m)
        unknown.append({"model": m, "resolved_to": rid,
                        "current": {"in": cur["in"], "out": cur["out"]},
                        "estimate": est})

    if not unknown:
        result = {"status": "ok", "message": "所有模型价格已匹配", "count": 0, "added": []}
        print(json.dumps(result, ensure_ascii=False))
        return 0

    try:
        ovr = json.load(open(OVERRIDES_FILE, encoding="utf-8"))
    except Exception:
        ovr = {"models": {}, "aliases": {}}

    added = []
    for u in unknown:
        name = u["model"]
        norm = _normalize(name)
        if not norm:
            continue
        if u["estimate"]:
            e = u["estimate"]
            ovr["models"][norm] = {"in": e["in"], "out": e["out"],
                                   "cache_read": e["cache_read"], "cache_write": e["cache_write"]}
            if name != norm:
                ovr["aliases"][name] = norm
            added.append({"model": name, "canonical": norm, "price": e,
                          "method": f"estimated from {e['source']}"})
        else:
            if name != norm and norm not in ovr.get("aliases", {}):
                ovr["aliases"][name] = norm
            added.append({"model": name, "canonical": norm, "price": None,
                          "method": "no estimate available, using fallback"})

    with open(OVERRIDES_FILE, "w", encoding="utf-8") as f:
        json.dump(ovr, f, ensure_ascii=False, indent=2)
    if added:
        _remove_scan_cache_files()
        _remove_codex_event_cache_dir()

    result = {"status": "ok", "count": len(added), "added": added}
    print(json.dumps(result, ensure_ascii=False))
    return 0


def _arg_period(default="all"):
    period = default
    for i, a in enumerate(sys.argv):
        if a == "--period" and i + 1 < len(sys.argv):
            period = sys.argv[i + 1]
            break
    return period


def _period_cutoff(period):
    cutoff = None
    today = date.today()
    if period == "1d":
        cutoff = today.isoformat()
    elif period == "7d":
        cutoff = (today - timedelta(days=today.weekday())).isoformat()
    elif period == "30d":
        cutoff = today.replace(day=1).isoformat()
    elif period == "365d":
        cutoff = today.replace(month=1, day=1).isoformat()
    return cutoff


def _gemini_token_total(day):
    input_total = int(day.get("in", 0) or 0)
    cached = min(int(day.get("cached", 0) or 0), input_total)
    return max(input_total - cached, 0) + cached + int(day.get("out", 0) or 0) \
        + int(day.get("thoughts", 0) or 0)


def _cny_breakdown(cache, cutoff=None):
    """Native CNY only; combine retained ledger days with live cache without FX."""
    by_tool = {"deepseek_harness": {}, "opencode": {}}
    for _, _, record in _iter_deepseek_harness_records(cache.get("deepseek_harness", {})):
        day = by_tool["deepseek_harness"].setdefault(record["date"], {})
        model = record["model"]
        day[model] = day.get(model, 0.0) + record.get("cost_cny", 0.0)
    for dk, record in _iter_cached_token_days(cache.get("opencode", {})):
        day = by_tool["opencode"].setdefault(dk, {})
        for model, mv in record.get("models", {}).items():
            day[model] = day.get(model, 0.0) + mv.get("cost_cny", 0.0)
    for tool, days in by_tool.items():
        for dk, record in _load_ledger().get("tools", {}).get(tool, {}).items():
            if "cost_cny" in record:
                days[dk] = {model: mv.get("cost_cny", 0.0)
                            for model, mv in record.get("models", {}).items()}
    daily, models, daily_tools = {}, {}, {}
    for tool, days in by_tool.items():
        for dk, amounts in days.items():
            if cutoff and dk < cutoff:
                continue
            daily[dk] = daily.get(dk, 0.0) + sum(amounts.values())
            daily_tools.setdefault(dk, {})[tool] = sum(amounts.values())
            for model, amount in amounts.items():
                key = (tool, nice_model(model))
                models[key] = models.get(key, 0.0) + amount
    return daily, models, daily_tools


def build_daily_costs(period="all", refresh=True, _cache=None):
    """按天+按模型的成本 JSON 数据,从扫描缓存聚合。"""
    cutoff = _period_cutoff(period)
    if refresh:
        compute()
    cache = _cache if _cache is not None else _load_scan_cache()
    days = {}
    models = {}
    live_tool_tokens = {}   # {day: {ledger工具名: 实时token}},供账本逐工具高水位合并

    def _add_day_tokens(d, dk, tool, amount):
        d["tokens"] += amount
        per_tool = live_tool_tokens.setdefault(dk, {})
        per_tool[tool] = per_tool.get(tool, 0) + amount

    _empty = lambda: {"claude": 0.0, "codex": 0.0, "codex_reserve": 0.0,
                       "gemini": 0.0, "zcode": 0.0, "pi": 0.0,
                       "deepseek_harness": 0.0, "opencode": 0.0,
                       "c_in": 0, "c_out": 0, "c_cr": 0, "c_cw": 0,
                       "x_in": 0, "x_out": 0, "x_cached": 0, "x_reason": 0,
                       "p_in": 0, "p_out": 0, "p_cr": 0, "p_cw": 0, "p_reason": 0,
                       "xr_in": 0, "xr_out": 0, "xr_cached": 0, "xr_reason": 0,
                       "d_in": 0, "d_out": 0, "d_cr": 0, "d_cw": 0, "d_reason": 0,
                       "tokens": 0, "sessions": 0}

    for fp, entry in cache.get("claude", {}).items():
        for dk, day in entry.get("days", {}).items():
            if cutoff and dk < cutoff:
                continue
            d = days.setdefault(dk, _empty())
            d["claude"] += day.get("cost", 0)
            d["c_in"] += day.get("in", 0); d["c_out"] += day.get("out", 0)
            d["c_cr"] += day.get("cr", 0); d["c_cw"] += day.get("cw", 0)
            _add_day_tokens(d, dk, "claude",
                            day.get("in", 0) + day.get("out", 0) + day.get("cr", 0) + day.get("cw", 0))
            d["sessions"] += 1
            for mn, mv in day.get("models", {}).items():
                nm = nice_model(mn)
                m = models.setdefault(nm, {"cost": 0.0, "in": 0, "out": 0, "cr": 0, "cw": 0, "tool": "claude"})
                m["cost"] += mv.get("cost", 0)
                m["in"] += mv.get("in", 0); m["out"] += mv.get("out", 0)
                m["cr"] += mv.get("cr", 0); m["cw"] += mv.get("cw", 0)

    for dk, day in _codex_accounted_days(cache).items():
        if cutoff and dk < cutoff:
            continue
        d = days.setdefault(dk, _empty())
        d["codex"] += day.get("cost", 0)
        d["x_in"] += day.get("in", 0)
        d["x_out"] += day.get("out", 0)
        d["x_cached"] += day.get("cached", 0)
        d["x_reason"] += day.get("reason", 0)
        _add_day_tokens(d, dk, "codex", day.get("in", 0) + day.get("out", 0))
        for mn, mv in day.get("models", {}).items():
            name = f"{nice_model(mn)} (Codex)"
            model = models.setdefault(name, {"cost": 0.0, "in": 0, "out": 0,
                                              "cr": 0, "cw": 0, "reason": 0,
                                              "tool": "codex"})
            model["cost"] += mv.get("cost", 0)
            for key in TOKEN_FIELDS:
                model[key] += mv.get(key, 0)

    for dk, day in _codex_accounted_days(cache, reserve=True).items():
        if cutoff and dk < cutoff:
            continue
        d = days.setdefault(dk, _empty())
        d["codex_reserve"] += day.get("cost", 0)
        d["xr_in"] += day.get("in", 0)
        d["xr_out"] += day.get("out", 0)
        d["xr_cached"] += day.get("cached", 0)
        d["xr_reason"] += day.get("reason", 0)
        _add_day_tokens(
            d, dk, "codex_reserve", day.get("in", 0) + day.get("out", 0))
        for mn, mv in day.get("models", {}).items():
            name = f"{nice_model(mn)} (Codex Reserve)"
            model = models.setdefault(name, {"cost": 0.0, "in": 0, "out": 0,
                                              "cr": 0, "cw": 0, "reason": 0,
                                              "tool": "codex_reserve"})
            model["cost"] += mv.get("cost", 0)
            for key in TOKEN_FIELDS:
                model[key] += mv.get(key, 0)

    for dk, day in cache.get(_GEMINI_DAYS_CACHE_KEY, {}).items():
        if cutoff and dk < cutoff:
            continue
        d = days.setdefault(dk, _empty())
        d["gemini"] += day.get("cost", 0)
        _add_day_tokens(d, dk, "gemini", _gemini_token_total(day))
        for model_name, usage in day.get("models", {}).items():
            cached = min(int(usage.get("cached", 0) or 0), int(usage.get("in", 0) or 0))
            name = f"{nice_model(model_name)} (Gemini)"
            model = models.setdefault(
                name, {"cost": 0.0, "in": 0, "out": 0, "cr": 0, "cw": 0,
                       "reason": 0, "tool": "gemini"})
            model["cost"] += usage.get("cost", 0)
            model["in"] += max(int(usage.get("in", 0) or 0) - cached, 0)
            model["out"] += int(usage.get("out", 0) or 0)
            model["cr"] += cached
            model["reason"] += int(usage.get("thoughts", 0) or 0)

    for fp, entry in cache.get("pi", {}).items():
        for dk, day in entry.get("days", {}).items():
            if cutoff and dk < cutoff:
                continue
            d = days.setdefault(dk, _empty())
            d["pi"] += day.get("cost", 0)
            d["p_in"] += day.get("in", 0); d["p_out"] += day.get("out", 0)
            d["p_cr"] += day.get("cr", 0); d["p_cw"] += day.get("cw", 0)
            d["p_reason"] += day.get("reason", 0)
            _add_day_tokens(d, dk, "pi", token_total(day))
            for mn, mv in day.get("models", {}).items():
                nm = f"{nice_model(mn)} (Pi)"
                m = models.setdefault(nm, {"cost": 0.0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "tool": "pi"})
                m["cost"] += mv.get("cost", 0)
                for key in TOKEN_FIELDS:
                    m[key] += mv.get(key, 0)

    for dk, day_data in _iter_cached_token_days(cache.get("opencode", {})):
        if cutoff and dk < cutoff:
            continue
        d = days.setdefault(dk, _empty())
        d["opencode"] += day_data.get("cost", 0)
        _add_day_tokens(d, dk, "opencode", token_total(day_data))
        for mn, mv in day_data.get("models", {}).items():
            nm = f"{nice_model(mn)} (OpenCode)"
            m = models.setdefault(nm, {"cost": 0.0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "tool": "opencode"})
            m["cost"] += mv.get("cost", 0)
            for key in TOKEN_FIELDS:
                m[key] += mv.get(key, 0)

    tool_key, suffix = "zcode", "ZCode"
    for dk, day_data in _iter_cached_token_days(cache.get(tool_key, {})):
        if cutoff and dk < cutoff:
            continue
        d = days.setdefault(dk, _empty())
        d[tool_key] += day_data.get("cost", 0)
        _add_day_tokens(d, dk, tool_key, token_total(day_data))
        for mn, mv in day_data.get("models", {}).items():
            name = f"{nice_model(mn)} ({suffix})"
            model = models.setdefault(name, {"cost": 0.0, "in": 0, "out": 0,
                                              "cr": 0, "cw": 0, "reason": 0,
                                              "tool": tool_key})
            model["cost"] += mv.get("cost", 0)
            for key in TOKEN_FIELDS:
                model[key] += mv.get(key, 0)

    for _, _, record in _iter_deepseek_harness_records(cache.get("deepseek_harness", {})):
        dk = record.get("date")
        if not dk or (cutoff and dk < cutoff):
            continue
        d = days.setdefault(dk, _empty())
        d["deepseek_harness"] += record.get("cost", 0)
        d["d_in"] += record.get("in", 0); d["d_out"] += record.get("out", 0)
        d["d_cr"] += record.get("cr", 0); d["d_cw"] += record.get("cw", 0)
        d["d_reason"] += record.get("reason", 0)
        _add_day_tokens(d, dk, "deepseek_harness", token_total(record))
        name = f"{nice_model(record.get('model', 'deepseek-v4-pro'))} (DeepSeek Harness)"
        model = models.setdefault(name, {"cost": 0.0, "in": 0, "out": 0,
                                         "cr": 0, "cw": 0, "reason": 0,
                                         "tool": "deepseek_harness"})
        model["cost"] += record.get("cost", 0)
        for key in TOKEN_FIELDS:
            model[key] += record.get(key, 0)

    # --- 持久账本高水位合并:逐工具逐日取 max,被清理的历史天由账本兜底补进序列 ---
    # 同一份数据的存档与实时绝不相加:cost 直接与该工具当日成本列取 max;
    # tokens 列只补"账本白名单token(_ledger_token_sum) 超出该工具当日实时token"的差额。
    for tool, tool_days in _load_ledger().get("tools", {}).items():
        if tool not in _USAGE_LEDGER_TOOLS or not isinstance(tool_days, dict):
            continue
        for dk, day in tool_days.items():
            if not isinstance(day, dict):
                continue
            if cutoff and dk < cutoff:
                continue
            ledger_tok = _ledger_token_sum(day, tool)
            cost = day.get("cost")
            ledger_cost = (float(cost) if isinstance(cost, (int, float))
                           and not isinstance(cost, bool) else 0.0)
            if ledger_tok <= 0 and ledger_cost <= 0:
                continue
            d = days.setdefault(dk, _empty())
            live_tok = live_tool_tokens.get(dk, {}).get(tool, 0)
            if ledger_tok > live_tok:
                d["tokens"] += ledger_tok - live_tok
            if ledger_cost > d[tool]:
                d[tool] = ledger_cost

    codex_total = sum(d["codex"] for d in days.values())
    codex_in = sum(d["x_in"] for d in days.values())
    codex_out = sum(d["x_out"] for d in days.values())
    codex_reason = sum(d["x_reason"] for d in days.values())
    if codex_total > 0 and not any(v.get("tool") == "codex" for v in models.values()):
        models["GPT-5.5 (Codex)"] = {"cost": round(codex_total, 2), "in": codex_in, "out": codex_out,
                                      "reason": codex_reason, "tool": "codex"}
    reserve_total = sum(d["codex_reserve"] for d in days.values())
    if reserve_total > 0 and not any(
            v.get("tool") == "codex_reserve" for v in models.values()):
        models["Luna Reserve (Codex Reserve)"] = {
            "cost": round(reserve_total, 2),
            "in": sum(d["xr_in"] - d["xr_cached"] for d in days.values()),
            "out": sum(d["xr_out"] for d in days.values()),
            "cr": sum(d["xr_cached"] for d in days.values()),
            "reason": sum(d["xr_reason"] for d in days.values()),
            "tool": "codex_reserve",
        }

    daily = [{"date": dk, "claude": round(v["claude"], 2), "codex": round(v["codex"], 2),
              "codex_reserve": round(v["codex_reserve"], 2),
              "gemini": round(v["gemini"], 2), "zcode": round(v["zcode"], 2),
              "pi": round(v["pi"], 2), "deepseek_harness": round(v["deepseek_harness"], 2),
              "opencode": round(v["opencode"], 2),
              "total": round(sum(v[tool] for tool in _USAGE_LEDGER_TOOLS), 2),
              "c_in": v["c_in"], "c_out": v["c_out"], "c_cr": v["c_cr"], "c_cw": v["c_cw"],
              "x_in": v["x_in"], "x_out": v["x_out"], "x_cached": v["x_cached"], "x_reason": v["x_reason"],
              "xr_in": v["xr_in"], "xr_out": v["xr_out"],
              "xr_cached": v["xr_cached"], "xr_reason": v["xr_reason"],
              "p_in": v["p_in"], "p_out": v["p_out"], "p_cr": v["p_cr"], "p_cw": v["p_cw"], "p_reason": v["p_reason"],
              "d_in": v["d_in"], "d_out": v["d_out"], "d_cr": v["d_cr"],
              "d_cw": v["d_cw"], "d_reason": v["d_reason"],
              "tokens": v["tokens"]}
             for dk, v in sorted(days.items())]

    def model_tokens(v):
        if v.get("tool") in ("codex", "codex_reserve"):
            return v["in"] + v.get("cr", 0) + v["out"]  # out 已含 reasoning
        return v["in"] + v["out"] + v.get("cr", 0) + v.get("cw", 0) + v.get("reason", 0)

    model_list = []
    for n, v in sorted(models.items(), key=lambda kv: (-kv[1]["cost"], -model_tokens(kv[1]))):
        total_tok = model_tokens(v)
        if v["cost"] <= 0 and total_tok <= 0:
            continue
        out_k = v["out"] / 1000 if v["out"] else 0
        cost_per_k = round(v["cost"] / out_k, 3) if out_k > 0 else 0
        out_ratio = round(v["out"] / total_tok * 100, 1) if total_tok > 0 else 0
        model_list.append({"name": n, "cost": round(v["cost"], 2),
                           "in": v["in"], "out": v["out"], "cr": v.get("cr", 0), "cw": v.get("cw", 0),
                           "reason": v.get("reason", 0),
                           "tokens": total_tok, "tool": v["tool"],
                           "cost_per_k": cost_per_k, "out_ratio": out_ratio})

    cny_days, cny_models, cny_tools = _cny_breakdown(cache, cutoff)
    for day in daily:
        day["cost_cny"] = cny_days.get(day["date"], 0.0)
        day["cny_by_tool"] = cny_tools.get(day["date"], {})
    for model in model_list:
        base_name = model["name"].rsplit(" (", 1)[0]
        model["cost_cny"] = cny_models.get((model["tool"], base_name), 0.0)
    return {"daily": daily, "models": model_list}


def daily_costs():
    """输出按天+按模型的成本 JSON(从扫描缓存读,无额外 I/O)。"""
    cache = _load_dashboard_cache()
    print(json.dumps(build_daily_costs(_arg_period(), refresh=False, _cache=cache), ensure_ascii=False))


def _streak_info(dates):
    """dates: ISO 日期字符串列表。返回 (最长连续天数, 当前连续天数)。"""
    if not dates:
        return 0, 0
    ds = sorted(date.fromisoformat(x) for x in dates)
    max_run = run = 1
    for i in range(1, len(ds)):
        run = run + 1 if (ds[i] - ds[i - 1]).days == 1 else 1
        if run > max_run:
            max_run = run
    cur = 0
    if (date.today() - ds[-1]).days <= 1:   # 仅当最近活跃日是今/昨天才算"当前连续"
        cur = 1
        for i in range(len(ds) - 1, 0, -1):
            if (ds[i] - ds[i - 1]).days == 1:
                cur += 1
            else:
                break
    return max_run, cur


def build_wrapped(period="all", refresh=True, _cache=None):
    """Collect local review inputs. The app evaluates badges after selecting devices."""
    cutoff = _period_cutoff(period)
    if refresh:
        compute()
    cache = _cache if _cache is not None else _load_scan_cache()
    days_by_tool = {}
    tools, models, model_tok = set(), set(), {}

    def add_model(model, tokens, suffix):
        if tokens <= 0:
            return
        label = nice_model(model)
        if suffix:
            label = f"{label} ({suffix})"
        model_tok[label] = model_tok.get(label, 0) + tokens
        models.add(model)

    def add_day(tool, dk, day, count, suffix=None, hours=None, model_count=None):
        if not dk or (cutoff and dk < cutoff):
            return
        tokens = count(day)
        target = days_by_tool.setdefault(tool, {}).setdefault(
            dk, {"tokens": 0, "cost": 0.0, "hours": [0] * 24})
        target["tokens"] += tokens
        target["cost"] += day.get("cost", 0)
        if tokens > 0:
            tools.add(tool)
        values = hours if hours is not None else day.get("hours")
        if isinstance(values, list) and len(values) == 24:
            for hour, amount in enumerate(values):
                target["hours"][hour] += int(amount or 0)
        for model, usage in day.get("models", {}).items():
            add_model(model, (model_count or count)(usage), suffix)

    for entry in cache.get("claude", {}).values():
        if not isinstance(entry, dict):
            continue
        for dk, day in entry.get("days", {}).items():
            add_day("claude", dk, day, token_total, hours=entry.get("day_hours", {}).get(dk))

    def codex_tokens(day):
        return day.get("in", 0) + day.get("out", 0)

    def codex_model_tokens(model):
        return codex_tokens(model) + model.get("cr", 0)

    for reserve, tool, suffix in (
            (False, "codex", "Codex"), (True, "codex_reserve", "Codex Reserve")):
        for dk, day in _codex_accounted_days(cache, reserve=reserve).items():
            add_day(tool, dk, day, codex_tokens, suffix, model_count=codex_model_tokens)
    for dk, day in cache.get(_GEMINI_DAYS_CACHE_KEY, {}).items():
        add_day("gemini", dk, day, _gemini_token_total, "Gemini")
    for tool, suffix in (("opencode", "OpenCode"), ("zcode", "ZCode"), ("pi", "Pi")):
        for dk, day in _iter_cached_token_days(cache.get(tool, {})):
            add_day(tool, dk, day, token_total, suffix)
    for _, _, record in _iter_deepseek_harness_records(cache.get("deepseek_harness", {})):
        hours = [0] * 24
        tokens = token_total(record)
        hour = record.get("hour")
        if isinstance(hour, int) and 0 <= hour < 24:
            hours[hour] = tokens
        model = record.get("model") or "deepseek-v4-pro"
        add_day("deepseek_harness", record.get("date"),
                dict(record, models={model: record}), token_total, "DeepSeek Harness", hours)

    project_days, project_totals = {}, {}
    for hit in _project_contributions(cache):
        dk, tokens = hit["day"], hit["tokens"]
        if not dk or (cutoff and dk < cutoff) or tokens <= 0:
            continue
        name = os.path.basename(hit["path"].rstrip("/")) or "?"
        projects = project_days.setdefault(dk, {})
        projects[name] = projects.get(name, 0) + tokens
        total = project_totals.setdefault(name, {"name": name, "tokens": 0, "cost": 0.0, "cost_cny": 0.0})
        total["tokens"] += tokens
        total["cost"] += hit["cost"]
        total["cost_cny"] += hit["cost_cny"]

    for tool, tool_days in _load_ledger().get("tools", {}).items():
        if tool not in _USAGE_LEDGER_TOOLS or not isinstance(tool_days, dict):
            continue
        for dk, day in tool_days.items():
            if not isinstance(day, dict) or (cutoff and dk < cutoff):
                continue
            # Retained logs and live cache overlap. A per-tool daily high-water mark
            # matches the dashboard and still restores a tool missing from the live day.
            target = days_by_tool.setdefault(tool, {}).setdefault(
                dk, {"tokens": 0, "cost": 0.0, "hours": [0] * 24})
            tokens = _ledger_token_sum(day, tool)
            target["tokens"] = max(target["tokens"], tokens)
            cost = day.get("cost")
            if isinstance(cost, (int, float)) and not isinstance(cost, bool):
                target["cost"] = max(target["cost"], cost)
            hours = day.get("hours")
            if isinstance(hours, list) and len(hours) == 24:
                target["hours"] = [max(live, int(kept or 0)) for live, kept in zip(target["hours"], hours)]
            if tokens <= 0:
                continue
            tools.add(tool)
            count = codex_model_tokens if tool in ("codex", "codex_reserve") else token_total
            models.update(model for model, usage in day.get("models", {}).items()
                          if count(usage) > 0)
            for name in day.get("projects") or ():
                if isinstance(name, str) and name:
                    project_days.setdefault(dk, {}).setdefault(name, 0)

    day_tokens, hours, masks = {}, [0] * 24, {}
    total_cost = 0.0
    for tool_days in days_by_tool.values():
        for dk, day in tool_days.items():
            if day["tokens"] > 0:
                day_tokens[dk] = day_tokens.get(dk, 0) + day["tokens"]
            total_cost += day["cost"]
            for hour, amount in enumerate(day["hours"]):
                if amount > 0:
                    hours[hour] += amount
                    masks[dk] = masks.get(dk, 0) | (1 << hour)

    # Use the same model identities across tools and devices without publishing
    # custom provider/model names in the review payload.
    model_keys = {_model_merge_key(_model_identity_id(model)) for model in models}
    model_ids = sorted(hashlib.sha256(key.encode()).hexdigest()[:32] for key in model_keys
                       if key and key != "unknown" and not key.startswith("group/"))
    weekday = [0] * 7
    for dk, tokens in day_tokens.items():
        weekday[date.fromisoformat(dk).weekday()] += tokens
    active = sorted(day_tokens)
    streak_max, streak_cur = _streak_info(active)

    day_projects = {dk: sorted(values, key=lambda name: (-values[name], name))[:3]
                    for dk, values in project_days.items()}
    peak_days = [{"date": dk, "tokens": tok, "projects": day_projects.get(dk, [])}
                 for dk, tok in sorted(day_tokens.items(), key=lambda kv: (-kv[1], kv[0]))[:5]]
    busiest = {k: peak_days[0][k] for k in ("date", "tokens")} if peak_days else {"date": "", "tokens": 0}
    top_model, top_tokens = max(model_tok.items(), key=lambda kv: kv[1], default=("-", 0))
    return {
        "total_tokens": sum(day_tokens.values()),
        "total_cost": total_cost,
        "cost_cny": sum(_cny_breakdown(cache, cutoff)[0].values()),
        "active_days": len(active),
        "streak_max": streak_max,
        "streak_cur": streak_cur,
        "busiest": busiest,
        "peak_days": peak_days,
        "day_projects": day_projects,
        "top_model": {"name": top_model, "tokens": top_tokens},
        "hours": hours,
        "weekday": weekday,
        "projects": sorted(project_totals.values(), key=lambda row: (-row["tokens"], row["name"]))[:8],
        "max_projs_day": max(map(len, project_days.values()), default=0),
        "night_share": round(sum(hours[:6]) / sum(hours) * 100, 1) if sum(hours) else 0.0,
        "first_day": active[0] if active else "",
        # Older apps require this key to decode peer dashboards, including project trails.
        "achievements": [],
        "period": period,
        "review": {"day_tokens": day_tokens, "hour_masks": masks, "project_days": project_days,
                   "tool_ids": sorted(tools), "model_ids": model_ids},
    }


def wrapped():
    """Tokei 回顾:作息 / 项目 / 连续 / 成就。汇总全部工具,不联网。"""
    cache = _load_dashboard_cache()
    print(json.dumps(build_wrapped(_arg_period(), refresh=False, _cache=cache), ensure_ascii=False))


def _load_dashboard_cache():
    """复用主刷新生成的扫描缓存；首次运行或缓存损坏时才补一次扫描。"""
    cache = _load_scan_cache()
    if cache.get("_dirty"):
        compute()
        cache = _load_scan_cache()
    return cache


# ---------- 额度周期消耗 ----------
# 一个周期 = 两次「余量 100%」之间,起点取 resets_at 往前一周或一个日历月。
# 实测:resets_at 会不定期重锚(观测到的间隔有 0.75 / 2.1 / 7.0 天),所以历史边界
# 推不出来,只能观测一次记一次 —— 见 _QUOTA_ANCHOR_FILE。
# 周期边界落在半天,日级账本切不出来,所以整日部分取账本(权威,不受 CLI 清理旧日志
# 影响),首尾半天取更细的来源:本机用带时间戳的事件缓存,peer 用日条目里的 hours[24]。
# 详情最多带回约一年的周周期；界面默认展示 8 个，其余由用户按需展开。
_QUOTA_CYCLE_HISTORY = 52
_QUOTA_WEEK_HOURS = 7 * 24
_QUOTA_SELF_DEVICE = "本机"
_QUOTA_ANCHOR_FILE = os.path.join(HOME, ".tokei", "quota_cycles.json")
_QUOTA_HISTORY_FILE = os.path.join(HOME, ".tokei", "quota_history.json")
_ANTIGRAVITY_QUOTA_USAGE_FILE = os.path.join(HOME, ".tokei", "antigravity_quota_usage.json")
_ANTIGRAVITY_QUOTA_USAGE_LOCK = threading.Lock()
# resets_in_seconds 是整秒截断的,同一个锚点读出来会有几秒抖动。
_QUOTA_ANCHOR_JITTER = 120
_QUOTA_CYCLE_MIN_USED_PCT = 2
# 同一个 reset 里用量百分比回落这么多（且下一个读数也没回去），只可能是额度上限变了
# （升级套餐）或换了账号：旧百分比和新百分比不是一个分母，必须切成两段。
_QUOTA_PLAN_CHANGE_DROP_PCT = 2
# 只有读数单调可信的工具才认回落：Codex 的会话日志读数会乱序，回落不代表换套餐。
_QUOTA_PLAN_CHANGE_TOOLS = {"claude": "claudeWeekRemaining"}
# 分钟快照记下读数所属窗口的 reset，周期归属按它认，不靠时间猜。
_QUOTA_HISTORY_RESET_FIELDS = {"claudeWeekRemaining": "claudeWeekReset",
                               "codexWeekRemaining": "codexWeekReset"}
# 有额度周期的三个工具 → 日表里的短键。
_QUOTA_TOOLS = (("claude", "c"), ("codex", "x"))


def _antigravity_cycle_windows():
    return [("antigravity-" + key, title, "week")
            for key, title, minutes in (*_ANTIGRAVITY_QUOTA_WINDOWS,
                                       ("gemini-argon-weekly", "Gemini 4 Argon 周", 10080))
            if minutes == 10080]


def _select_antigravity_anchors(anchors, key):
    """Keep previous accounts locally so switching back restores their cycles."""
    previous = anchors.get("_antigravity_key")
    if previous == key:
        return
    saved = anchors.setdefault("_antigravity_history", {})
    active = {name: anchors.pop(name) for name, _, _ in _antigravity_cycle_windows()
              if name in anchors}
    if active:
        saved[previous or "unknown"] = active
    anchors.update(saved.pop(key or "unknown", {}))
    anchors["_antigravity_key"] = key


def _antigravity_observed_at(payload, now):
    updated = ((payload or {}).get("antigravity") or {}).get("updated")
    return int(updated) if type(updated) in (int, float) and math.isfinite(updated) and updated > 0 else now


def _antigravity_quota_dropped(peak, used):
    """Antigravity 读数允许 1~2% 左右的轻微回弹；只有明确回满或大幅回落才算换段。"""
    if peak < _QUOTA_CYCLE_MIN_USED_PCT:
        return False
    drop = peak - used
    return (
        drop >= 10
        or (used <= 0.05 and drop >= _QUOTA_PLAN_CHANGE_DROP_PCT)
        or (drop >= 5 and used <= peak * 0.5)
    )


def _quota_antigravity_readings(payload, now, observed_only=True):
    quota = (payload or {}).get("antigravity") or {}
    if not quota.get("available") or quota.get("stale"):
        return {}
    # A synced reading is already published with the peer's own anchors.
    if observed_only and quota.get("source") == "peer":
        return {}
    known = {key: 7 * 86400
             for key, _title, window in _antigravity_cycle_windows()}
    readings = {}
    for row in quota.get("windows") or []:
        if not isinstance(row, dict) or row.get("id") not in known or row.get("usage_known") is False:
            continue
        used, reset = row.get("used_pct"), row.get("reset")
        if (type(used) not in (int, float) or not math.isfinite(used) or not 0 <= used <= 100
                or type(reset) not in (int, float) or not math.isfinite(reset)
                or reset <= now or reset > now + known[row["id"]] + _QUOTA_ANCHOR_JITTER):
            continue
        readings[row["id"]] = (float(used), int(reset))
    return readings


def _remember_antigravity_quota_usage(file_cache, now=None):
    """Retain metadata-only DB events separately from the combined Gemini ledger.

    JSON/JSONL Gemini CLI sessions never enter this store. Stable session/event
    identities deduplicate copied DBs; absent sessions are retained after cleanup.
    Token components, rather than cached prices, allow later pricing corrections.
    """
    now = int(datetime.now().timestamp()) if now is None else now
    selected = {}
    for path, entry in (file_cache or {}).items():
        if (not str(path).endswith(".db") or not isinstance(entry, dict)
                or entry.get("rank") != 3 or entry.get("v") != _GEMINI_PARSE_VERSION):
            continue
        sid = str(entry.get("sid") or os.path.basename(path))
        rank = (str(entry.get("updated") or ""), int(entry.get("mtime", 0)))
        if sid not in selected or rank > selected[sid][0]:
            selected[sid] = (rank, entry)
    path = _ANTIGRAVITY_QUOTA_USAGE_FILE
    state = {"version": 1, "events": {}, "sources": {}}
    if not selected and not os.path.isfile(path):
        return {}
    import tempfile
    try:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with _ANTIGRAVITY_QUOTA_USAGE_LOCK:
            fd = os.open(path + ".lock", os.O_CREAT | os.O_RDWR, 0o600)
            try:
                _lock_file(fd)
                try:
                    with open(path, encoding="utf-8") as handle:
                        loaded = json.load(handle)
                    if (isinstance(loaded, dict) and loaded.get("version") == 1
                            and isinstance(loaded.get("events"), dict)
                            and isinstance(loaded.get("sources"), dict)):
                        state = loaded
                except (OSError, ValueError):
                    pass
                changed = False
                for sid, (rank, entry) in selected.items():
                    source = hashlib.sha256(sid.encode()).hexdigest()[:32]
                    signature = str(entry.get("sig") or "")
                    previous = state["sources"].get(source)
                    previous_signature = previous.get("sig") if isinstance(previous, dict) else previous
                    if signature and previous_signature == signature:
                        continue
                    previous_rank = (str(previous.get("updated") or ""), int(previous.get("mtime", 0))) \
                        if isinstance(previous, dict) else None
                    newer = previous_rank is None or rank >= previous_rank
                    for event in entry.get("events") or []:
                        if not isinstance(event, dict):
                            continue
                        dt = parse_ts(event.get("timestamp", ""))
                        raw = event.get("tokens") or {}
                        if not isinstance(raw, dict):
                            continue
                        values = [raw.get(key, 0) for key in ("input", "output", "cached", "thoughts")]
                        model = event.get("model") or "unknown"
                        if (dt is None or not event.get("id") or not isinstance(model, str)
                                or not model.isprintable() or len(model) > 120
                                or any(type(n) is not int or not 0 <= n <= _ANTIGRAVITY_MAX_TOKENS for n in values)
                                or values[2] > values[0]):
                            continue
                        stamp = int(dt.timestamp())
                        if not _ANTIGRAVITY_MIN_TS <= stamp <= now + 300:
                            continue
                        identity = hashlib.sha256((sid + ":" + str(event["id"])).encode()).hexdigest()[:32]
                        row = [stamp, model, *values]
                        if (identity not in state["events"] or newer) and state["events"].get(identity) != row:
                            state["events"][identity] = row
                            changed = True
                    if signature and newer:
                        state["sources"][source] = {"sig": signature, "updated": rank[0], "mtime": rank[1]}
                        changed = True
                if changed:
                    cutoff = now - (_QUOTA_CYCLE_HISTORY + 1) * 7 * 86400
                    state["events"] = {key: row for key, row in state["events"].items()
                                       if isinstance(row, list) and len(row) == 6
                                       and isinstance(row[0], int) and row[0] >= cutoff}
                    temp_fd, temporary = tempfile.mkstemp(prefix=".antigravity-usage-", dir=os.path.dirname(path))
                    try:
                        with os.fdopen(temp_fd, "w", encoding="utf-8") as handle:
                            json.dump(state, handle, ensure_ascii=False, separators=(",", ":"))
                        os.replace(temporary, path)
                    finally:
                        if os.path.exists(temporary):
                            os.unlink(temporary)
            finally:
                try:
                    _unlock_file(fd)
                finally:
                    os.close(fd)
    except OSError:
        pass
    return state["events"]


def _load_antigravity_quota_events():
    state = _load_json(_ANTIGRAVITY_QUOTA_USAGE_FILE, {})
    events = state.get("events") if isinstance(state, dict) and state.get("version") == 1 else None
    return events if isinstance(events, dict) else {}


def _quota_antigravity_cycles(payload, cache, anchors, now, peers=()):
    windows = _antigravity_cycle_windows()
    if not any(anchors.get(key) for key, _title, _window in windows):
        return []
    # Event identities hash the source DB session, so a DB copied between
    # machines is counted once, on the device listed first (this one).
    rows = {}
    sources = [(_QUOTA_SELF_DEVICE, _remember_antigravity_quota_usage(cache.get("gemini") or {}, now)),
               *peers]
    for device, events in sources:
        for identity, row in (events if isinstance(events, dict) else {}).items():
            rows.setdefault(identity, (device, row))
    separate_argon = bool(anchors.get("antigravity-gemini-argon-weekly"))
    pools = {"gemini": [], "3p": [], "argon": []}
    unknown = []
    for device, row in rows.values():
        if not isinstance(row, list) or len(row) != 6:
            continue
        stamp, model, inp, out, cached, thoughts = row
        if (type(stamp) is not int or not isinstance(model, str)
                or any(type(n) is not int or not 0 <= n <= _ANTIGRAVITY_MAX_TOKENS
                       for n in (inp, out, cached, thoughts)) or cached > inp):
            continue
        if inp + out + thoughts == 0:
            continue
        resolved = str(_resolve_id(model) or model).lower()
        family = model.casefold()
        if "gemini" in family:
            pool = "argon" if separate_argon and "argon" in resolved else "gemini"
        elif any(name in family for name in ("claude", "gpt", "openai", "opus", "sonnet", "haiku", "fable")):
            pool = "3p"
        else:
            unknown.append(stamp)
            continue
        pools[pool].append((stamp, inp + out + thoughts,
                            _gemini_event_cost(model, inp, out, cached, thoughts), device))
    # Prefix sums keep a year's cycle history linear in the number of events.
    import bisect
    device_names = [device for device, _events in sources]
    indexes = {}
    for pool, events in pools.items():
        events.sort(key=lambda event: event[0])
        stamps, totals, costs = [], [0], [0.0]
        per_device = {device: [0] for device in device_names}
        for stamp, amount, cost, device in events:
            stamps.append(stamp); totals.append(totals[-1] + amount); costs.append(costs[-1] + cost)
            for name, sums in per_device.items():
                sums.append(sums[-1] + (amount if name == device else 0))
        indexes[pool] = stamps, totals, costs, per_device
    unknown.sort()
    readings = _quota_antigravity_readings(payload, now, observed_only=False)
    cycles = []
    for key, title, _window in windows:
        pool = "argon" if "argon" in key else "3p" if "-3p-" in key else "gemini"
        stamps, totals, costs, per_device = indexes[pool]
        for span in _quota_anchor_spans(anchors, key, _QUOTA_CYCLE_HISTORY, now):
            start, end, peak, current, window = (
                span["start"], span["end"], span["used"], span["current"], span["window"]
            )
            through = min(end, now + 1)
            if start >= through:
                continue
            lo, hi = bisect.bisect_left(stamps, start), bisect.bisect_left(stamps, through)
            reading = readings.get(key)
            fresh = current and reading and abs(reading[1] - end) <= _QUOTA_ANCHOR_JITTER
            dropped = bool(fresh and _antigravity_quota_dropped(peak, reading[0]))
            used = reading[0] if fresh else None if current else peak
            complete = bisect.bisect_left(unknown, start) == bisect.bisect_left(unknown, through)
            cycles.append({
                "tool": "antigravity", "window": window, "window_id": key, "window_title": title,
                "start": start, "end": end, "used_pct": used, "tokens": totals[hi] - totals[lo],
                "cost": round(max(0.0, costs[hi] - costs[lo]), 4),
                "devices": {device: sums[hi] - sums[lo] for device, sums in per_device.items()
                            if sums[hi] > sums[lo]},
                "approx": not complete, "current": current,
                "projection_available": bool(fresh and not dropped),
                "plan_change": span["plan_change"],
            })
    return cycles


def _quota_local_day_range(day_key):
    base = datetime.strptime(day_key, "%Y-%m-%d")
    start = base.astimezone()
    end = (base + timedelta(days=1)).astimezone()
    return int(start.timestamp()), int(end.timestamp())


def _quota_device_ledgers(antigravity_key=None):
    """→ ([(设备名, 账本 tools, 快照, 日表)], [peer 锚点表]) —— 本机 + 各 peer;本机快照为 None。

    额度% 是账号级的,只算本机会对不上(活儿可能全在另一台机器上干的);
    额度读数本身也可能只有另一台机器有。
    """
    own_tools = (_load_ledger() or {}).get("tools") or {}
    devices = [(_QUOTA_SELF_DEVICE, own_tools, None, _quota_daily_from_tools(own_tools))]
    peer_anchors = []
    for device, snapshot in _sync_peer_snapshots():
        # 锚点不看 _ledger:周期历史推不出来,哪台机器观测到的都得收下。
        incoming = snapshot.get("_quota_anchors")
        peer_key = _antigravity_reading_key(snapshot.get("_antigravity_quota"))
        if not peer_key or peer_key != antigravity_key:
            if isinstance(incoming, dict):
                incoming = {k: v for k, v in incoming.items() if not k.startswith("antigravity-")}
            snapshot = {k: v for k, v in snapshot.items() if k != "_antigravity_quota_events"}
        if isinstance(incoming, dict):
            peer_anchors.append(incoming)
        tools = (snapshot.get("_ledger") or {}).get("tools")
        if isinstance(tools, dict) and tools:
            devices.append((device, tools, snapshot, _quota_daily_from_tools(tools)))
    return devices, peer_anchors


def _sync_peer_snapshots():
    """(device, snapshot) for every other device in the local sync directory."""
    cfg = _load_tokei_config() or {}
    sync_dir = (os.path.expanduser(cfg.get("sync_dir") or "")
                or os.path.join(HOME, ".tokei", "sync"))
    own = _sync_snapshot_filename(cfg.get("device_id", "")) or ""
    try:
        names = sorted(os.listdir(sync_dir))
    except OSError:
        return
    for name in names:
        # 自己那份快照是本地账本的副本,再算一遍就是双倍。
        if not name.endswith(".json") or name.casefold() == own.casefold():
            continue
        try:
            with open(os.path.join(sync_dir, name), encoding="utf-8") as f:
                snapshot = json.load(f)
        except (OSError, ValueError):
            continue
        if isinstance(snapshot, dict):
            yield snapshot.get("_device") or name[:-5], snapshot


def _quota_day_tokens(tool, entry):
    """Count daily tokens using the collector ledger’s per-tool fields."""
    if not isinstance(entry, dict):
        return 0
    if tool == "claude":
        return sum(int(entry.get(k, 0) or 0) for k in ("in", "out", "cr", "cw"))
    if tool == "codex":
        # 账本里的 codex "in" 已含 cached(与 ranges 相反,那边 in 是未缓存部分),
        # 再加 cached 会翻倍。
        return sum(int(entry.get(k, 0) or 0) for k in ("in", "out"))
    return 0


def _quota_daily_from_tools(tools):
    """Extract daily Claude and Codex token counts from supported ledger tools."""
    out = {}
    for tool, key in _QUOTA_TOOLS:
        for day, entry in (tools.get(tool) or {}).items():
            if isinstance(entry, dict):
                out.setdefault(day, {k: 0 for _t, k in _QUOTA_TOOLS})[key] = \
                    _quota_day_tokens(tool, entry)
    return out


def _quota_window_days(start, end):
    """[start, end) 覆盖的本地自然日 → (完整落在窗口内的, 只覆盖一部分的)。"""
    interior, boundary = set(), []
    cursor = datetime.fromtimestamp(start).date()
    last = datetime.fromtimestamp(max(end - 1, start)).date()
    while cursor <= last:
        key = cursor.isoformat()
        day_start, day_end = _quota_local_day_range(key)
        if day_start >= start and day_end <= end:
            interior.add(key)
        else:
            boundary.append(key)
        cursor += timedelta(days=1)
    return interior, boundary


def _quota_day_hour_bounds(day_key, start, end):
    """该自然日与 [start, end) 相交的小时下标 [lo, hi);无交集返回 None。"""
    day_start, day_end = _quota_local_day_range(day_key)
    lo, hi = max(start, day_start), min(end, day_end)
    if lo >= hi:
        return None
    lo_hour = 0 if lo <= day_start else datetime.fromtimestamp(lo).hour
    if hi >= day_end:
        hi_hour = 24
    else:
        moment = datetime.fromtimestamp(hi)
        hi_hour = moment.hour + (1 if moment.minute or moment.second else 0)
    return lo_hour, max(hi_hour, lo_hour + 1)


def _quota_claude_events(cache=None):
    """去重后的 Claude 事件 → [(epoch, 本地日, tokens, cost)]。去重同 scan_claude。"""
    file_cache = (cache if cache is not None else _load_scan_cache()).get("claude") or {}
    events = []
    for _path, event in _dedupe_claude_events(_claude_events_with_side(file_cache)):
        dt = parse_ts(event.get("timestamp", ""))
        if dt is None:
            continue
        dt = dt.astimezone()
        events.append((int(dt.timestamp()), dt.date().isoformat(),
                       _claude_event_total(event), _quota_cost_value(event.get("cost"))))
    return events


def _quota_codex_events(spans, cache=None):
    """只读与 spans 有交集的事件文件。行内 idx6 已含 cached,故 tokens = idx6 + idx8。

    续接会话会把父会话的事件整段重放,口径必须和账本一致(见 :1862):只认 canonical
    文件,并跳过开头 drop_count 行重放,否则重的日子能比账本多出几十倍。
    """
    if not spans:
        return []
    lo_min = min(lo for lo, _ in spans)
    hi_max = max(hi for _, hi in spans)
    file_cache = (cache if cache is not None else _load_scan_cache()).get("codex") or {}
    events = []
    for path, entry in file_cache.items():
        if not isinstance(entry, dict) or not entry.get("event_count"):
            continue
        if not entry.get("canonical"):
            continue
        first = _iso_to_epoch(entry.get("first_event_ts"))
        last = _iso_to_epoch(entry.get("last_event_ts"))
        if first is not None and first > hi_max:
            continue
        if last is not None and last < lo_min:
            continue
        try:
            for row in _iter_codex_cached_events(
                    path, start_index=int(entry.get("drop_count", 0) or 0)):
                if len(row) < 9:
                    continue
                dt = parse_ts(row[0])
                if dt is None:
                    continue
                # The main Codex day ledger excludes Reserve; keep its events out too.
                if len(row) > 11 and _codex_is_reserve_model(row[11]):
                    continue
                events.append((int(dt.timestamp()), str(row[1]),
                               int(row[6] or 0) + int(row[8] or 0),
                               _quota_cost_value(row[10]) if len(row) > 10 else None))
        except (OSError, ValueError):
            continue
    return events


def _quota_peer_boundary(tools, tool, day_key, bounds, day_total):
    """没有事件缓存时:有 hours[24] 就按小时切,没有就按覆盖小时数折算。"""
    lo_hour, hi_hour = bounds
    entry = (tools.get(tool) or {}).get(day_key)
    hours = entry.get("hours") if isinstance(entry, dict) else None
    if isinstance(hours, list) and len(hours) >= 24:
        return sum(int(hours[h] or 0) for h in range(lo_hour, hi_hour)), False
    return day_total * (hi_hour - lo_hour) // 24, True


def _quota_cost_value(value):
    """Only finite, nonnegative costs can enter a public JSON payload."""
    if isinstance(value, bool):
        return None
    try:
        amount = float(value)
    except (TypeError, ValueError, OverflowError):
        return None
    return amount if math.isfinite(amount) and amount >= 0 else None


def _quota_day_cost(tools, tool, day_key):
    entry = (tools.get(tool) or {}).get(day_key)
    if not isinstance(entry, dict):
        return None
    return _quota_cost_value(entry.get("cost"))


def _quota_window_tokens(devices, tool, key, start, end, self_events):
    """Return (tokens, per-device tokens, token approximation, optional USD estimate).

    Full days use the retained ledger. A partial local day uses cached request
    costs only when its complete token/cost coverage agrees with that ledger.
    Missing, legacy, or differently priced events fall back to day cost weighted
    by selected tokens; peers use the same estimated path.
    """
    interior, boundary = _quota_window_days(start, end)
    self_by_day, self_day_totals = {}, {}
    self_cost_by_day, self_day_costs = {}, {}
    missing_cost = set()
    boundary_days = set(boundary)
    for event in self_events or ():
        day = event[1]
        if day not in boundary_days:
            continue
        ts, amount = event[0], event[2]
        self_day_totals[day] = self_day_totals.get(day, 0) + amount
        event_cost = _quota_cost_value(event[3]) if len(event) > 3 else None
        if event_cost is None:
            missing_cost.add(day)
        else:
            self_day_costs[day] = self_day_costs.get(day, 0.0) + event_cost
        if start <= ts < end and day not in interior:
            self_by_day[day] = self_by_day.get(day, 0) + amount
            if event_cost is not None:
                self_cost_by_day[day] = self_cost_by_day.get(day, 0.0) + event_cost

    per_device = {}
    approx = False
    cost = 0.0
    cost_known = True
    for name, tools, _snapshot, daily in devices:
        own = name == _QUOTA_SELF_DEVICE and self_events is not None
        total = sum(int((daily.get(day) or {}).get(key, 0)) for day in interior)
        for day in interior:
            if int((daily.get(day) or {}).get(key, 0)) <= 0:
                continue
            day_cost = _quota_day_cost(tools, tool, day)
            if day_cost is None:
                cost_known = False
            else:
                cost += day_cost
        for day in boundary:
            bounds = _quota_day_hour_bounds(day, start, end)
            if bounds is None:
                continue
            day_total = int((daily.get(day) or {}).get(key, 0))
            complete_tokens = own and self_day_totals.get(day, 0) == day_total
            # Complete events can prove an empty subhour window. An incomplete
            # cache still follows the retained token/hour fallback behavior.
            if own and (self_by_day.get(day) or not day_total or complete_tokens):
                amount = self_by_day.get(day, 0)
            else:
                amount, guessed = _quota_peer_boundary(tools, tool, day, bounds, day_total)
                approx = approx or (guessed and amount > 0)
            total += amount
            if day_total > 0 and amount > 0:
                day_cost = _quota_day_cost(tools, tool, day)
                if day_cost is None:
                    cost_known = False
                    continue
                complete_cost = (complete_tokens and day not in missing_cost
                                 and math.isclose(self_day_costs.get(day, 0), day_cost,
                                                  rel_tol=1e-9, abs_tol=0.0001))
                if complete_cost and 0 < amount < day_total:
                    cost += self_cost_by_day.get(day, 0.0)
                else:
                    cost += day_cost * max(0.0, min(amount / day_total, 1.0))
        per_device[name] = total
    # Unknown or invalid amounts remain absent, rather than suggesting free usage.
    final_cost = round(cost, 4) if cost_known and math.isfinite(cost) else None
    return sum(per_device.values()), per_device, approx, final_cost


def _quota_tool_reading(source, tool):
    """从一份 payload/同步快照里取 (used_pct, reset_epoch, 读数时间, window);取不到返回 None。"""
    data = (source or {}).get(tool) or {}
    window = "week"
    if tool == "claude":
        if data.get("q7_stale"):
            return None
        used, reset, updated = data.get("q7"), data.get("q7_reset"), data.get("q_updated")
    elif tool == "codex":
        if data.get("pw_stale"):
            return None
        used, reset, updated = data.get("pw"), data.get("rw"), data.get("q_updated")
    else:
        return None
    if not isinstance(reset, (int, float)):
        reset = _iso_to_epoch(reset)
    if not isinstance(reset, (int, float)) or reset <= 0:
        return None
    return used, int(reset), int(updated or 0), window


def _load_quota_anchors():
    try:
        with open(_QUOTA_ANCHOR_FILE, encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError):
        return {}
    anchors = data.get("anchors") if isinstance(data, dict) else None
    return anchors if isinstance(anchors, dict) else {}


def _save_quota_anchors(anchors):
    directory = os.path.dirname(_QUOTA_ANCHOR_FILE)
    tmp = None
    try:
        os.makedirs(directory, exist_ok=True)
        fd, tmp = _tempfile.mkstemp(prefix=".tokei-cycles-", suffix=".json", dir=directory)
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump({"anchors": anchors}, f, ensure_ascii=False)
        os.replace(tmp, _QUOTA_ANCHOR_FILE)
    except OSError:
        if tmp:
            try:
                os.unlink(tmp)
            except OSError:
                pass


_QUOTA_ANCHOR_LOCK = threading.Lock()


def _with_quota_anchor_lock(fn):
    def locked(*args, **kwargs):
        # 主刷新和详情采集会同时更新同一份历史；线程和独立进程都必须串行读改写。
        with _QUOTA_ANCHOR_LOCK:
            lock_path = _QUOTA_ANCHOR_FILE + ".lock"
            os.makedirs(os.path.dirname(lock_path), exist_ok=True)
            fd = os.open(lock_path, os.O_RDWR | os.O_CREAT, 0o600)
            try:
                _lock_file(fd)
                try:
                    return fn(*args, **kwargs)
                finally:
                    _unlock_file(fd)
            finally:
                os.close(fd)
    return locked


@_with_quota_anchor_lock
def _record_local_quota_readings(payload, now=None):
    """每次主刷新都保存周期读数，详情页关着时也能记住耗尽和回满。"""
    now = int(datetime.now().timestamp()) if now is None else now
    anchors = _load_quota_anchors()
    dirty = False
    for tool, _key in _QUOTA_TOOLS:
        reading = _quota_tool_reading(payload, tool)
        if reading:
            dirty |= _record_quota_anchor(anchors, tool, reading[1], reading[0], now,
                                          window=reading[3], observed_at=reading[2])
    readings = _quota_antigravity_readings(payload, now)
    antigravity_observed = _antigravity_observed_at(payload, now)
    if readings:
        _select_antigravity_anchors(anchors, _antigravity_payload_key(payload))
    for key, _title, window in _antigravity_cycle_windows():
        reading = readings.get(key)
        if reading:
            dirty |= _record_quota_anchor(anchors, key, reading[1], reading[0], now,
                                          window=window, observed_at=antigravity_observed)
    if dirty:
        _save_quota_anchors(anchors)


def _quota_segment_accepts(row, observed_at, start):
    """套餐变更切出来的后半段只认变更之后的证据，否则旧套餐的峰值会被重新灌回来。"""
    row_start = row.get("start")
    if not isinstance(row_start, (int, float)):
        return True
    if isinstance(start, (int, float)) and abs(int(start) - int(row_start)) <= _QUOTA_ANCHOR_JITTER:
        return True
    return isinstance(observed_at, (int, float)) and observed_at >= row_start


def _record_quota_anchor(anchors, tool, reset, used, now, confirmed_reset=False, window="week",
                         observed_at=None, start=None, plan_change=False):
    """记下一次额度读数。同一个锚点只留一条,used 取见过的最大值。

    额度从有消耗的旧窗口回到 0%,同时 reset 前移到新窗口,已经足以确认提前重置。
    后续空闲时 reset 继续漂移不会连开新周期:只有紧邻的上一锚点有真实消耗时
    才确认这次 0% 重置。

    observed_at 是读数本身的时间，start 是对方锚点的段起点（合并 peer 时）；
    两者用来挡住套餐变更之前的旧读数。
    """
    window = window if window in ("week", "month") else "week"
    used = float(used or 0)
    explicit_start = (int(start)
                      if type(start) in (int, float) and math.isfinite(start) and 0 < int(start) < reset
                      else None)
    rows = anchors.setdefault(tool, [])
    previous = [
        row for row in rows
        if int(row.get("reset", 0)) < reset - _QUOTA_ANCHOR_JITTER
    ]
    latest_previous = max(previous, key=lambda row: int(row.get("reset", 0)), default=None)
    confirmed_reset = bool(
        confirmed_reset or
        used >= _QUOTA_CYCLE_MIN_USED_PCT or
        (latest_previous and
         latest_previous.get("max_used", 0) >= _QUOTA_CYCLE_MIN_USED_PCT)
    )
    for row in rows:
        if (row.get("window", "week") == window and
                abs(int(row.get("reset", 0)) - reset) <= _QUOTA_ANCHOR_JITTER):
            if explicit_start is not None:
                existing_start = (
                    int(row["start"])
                    if isinstance(row.get("start"), (int, float))
                    else _quota_cycle_start(int(row["reset"]), window)
                )
                if explicit_start > existing_start + _QUOTA_ANCHOR_JITTER:
                    row["window"] = window
                    row["start"] = explicit_start
                    row["first_seen"] = explicit_start
                    row["max_used"] = used
                    row["last_seen"] = max(explicit_start, now)
                    if confirmed_reset:
                        row["confirmed_reset"] = True
                    if plan_change:
                        row["plan_change"] = True
                    else:
                        row.pop("plan_change", None)
                    return True
            if not _quota_segment_accepts(row, observed_at, explicit_start):
                return False
            changed = (
                row.get("window") != window or
                used > row.get("max_used", 0) or
                now > row.get("last_seen", 0) or
                (confirmed_reset and not row.get("confirmed_reset")) or
                (plan_change and not row.get("plan_change"))
            )
            row["window"] = window
            row["max_used"] = max(row.get("max_used", 0), used)
            row["last_seen"] = max(row.get("last_seen", 0), now)
            if confirmed_reset:
                row["confirmed_reset"] = True
            if plan_change:
                row["plan_change"] = True
            return changed
    row = {"reset": reset, "first_seen": explicit_start if explicit_start is not None else now,
           "last_seen": now, "max_used": used, "window": window}
    if explicit_start is not None:
        row["start"] = explicit_start
    if confirmed_reset:
        row["confirmed_reset"] = True
    if plan_change:
        row["plan_change"] = True
    rows.append(row)
    return True


def _quota_anchor_keys():
    """All anchor keys accepted in local and synced quota_cycles tables."""
    keys = {tool for tool, _key in _QUOTA_TOOLS}
    keys.update(key for key, _title, _window in _antigravity_cycle_windows())
    return keys


def _merge_quota_anchors(anchors, incoming):
    """把 peer 快照里的锚点并进内存表 —— 只为渲染,不回写自己的账。

    周期边界只有亲眼观测到的那台机器知道,所以谁看到都算数。抖动对齐交给
    _record_quota_anchor:同一个窗口在两台机器上读出的 reset 差几秒也能并成一条。
    """
    known = _quota_anchor_keys()
    for tool, rows in (incoming or {}).items():
        if tool not in known or not isinstance(rows, list):
            continue
        for row in rows:
            if not isinstance(row, dict):
                continue
            # 快照是别的进程写的,字段可能是任何东西 —— 挑不出数的直接跳过。
            reset, used, seen = row.get("reset"), row.get("max_used"), row.get("last_seen")
            if not isinstance(reset, (int, float)) or reset <= 0:
                continue
            _record_quota_anchor(
                anchors, tool, int(reset),
                used if isinstance(used, (int, float)) else 0,
                int(seen) if isinstance(seen, (int, float)) else 0,
                confirmed_reset=row.get("confirmed_reset") is True,
                window=row.get("window", "week") if row.get("window") in ("week", "month") else "week",
                start=row.get("start"),
                plan_change=row.get("plan_change") is True)
    return anchors


def _quota_cycle_start(reset, window="week"):
    """按窗口回推起点:月窗口保留本地时刻,超出上个月的日子取月末。"""
    if window != "month":
        return reset - _QUOTA_WEEK_HOURS * 3600
    local = datetime.fromtimestamp(reset)
    year, month = (local.year, local.month - 1) if local.month > 1 else (local.year - 1, 12)
    day = min(local.day, calendar.monthrange(year, month)[1])
    return int(local.replace(year=year, month=month, day=day).timestamp())


def _quota_anchor_cycles(anchors, tool, limit, now):
    """→ [(start, end, max_used, 是否进行中, window)]，最新的排最前。"""
    return [(span["start"], span["end"], span["used"], span["current"], span["window"])
            for span in _quota_anchor_spans(anchors, tool, limit, now)]


def _quota_anchor_spans(anchors, tool, limit, now):
    """→ [{row, start, end, used, current, window, plan_change}]，最新的排最前。

    按 reset 排序而不是按观测顺序:陈旧的会话记录偶尔会抢赢新记录,
    照观测顺序切会切出负时长的区间。排序后每段时长天然为正。
    套餐变更切出来的两段自带 start，不按窗口长度回推。
    """
    rows = sorted(anchors.get(tool) or [], key=lambda r: int(r.get("reset", 0)))
    # 提前回满后窗口空着,reset 会一直跟着当前时间往后漂,直到第一次使用才定下来。
    # 漂移中的空读数和它后面那条重叠(后者的起点早于前者的 reset),说的是同一个周期:
    # 并进后者,周期从回满那一刻算起,不再切出一段段零消耗的短周期。
    carried = {}
    absorbed = set()
    for index in range(len(rows) - 1):
        row, following = rows[index], rows[index + 1]
        window = row.get("window", "week")
        if (row.get("max_used", 0) >= _QUOTA_CYCLE_MIN_USED_PCT
                or following.get("window", "week") != window
                or isinstance(following.get("start"), (int, float))):
            continue
        if _quota_cycle_start(int(following["reset"]), window) >= int(row["reset"]):
            continue
        start, confirmed = carried.get(index, (
            int(row["start"]) if isinstance(row.get("start"), (int, float))
            else _quota_cycle_start(int(row["reset"]), window),
            row.get("confirmed_reset") is True))
        carried[index + 1] = (start, confirmed)
        absorbed.add(index)
    # 真实消耗和「旧窗口有消耗后回到 0%」两种证据都能确认周期;没有证据时只展示最新读数。
    kept = [
        index for index, row in enumerate(rows)
        if index not in absorbed and (
            row.get("max_used", 0) >= _QUOTA_CYCLE_MIN_USED_PCT or
            row.get("confirmed_reset") is True or carried.get(index, (0, False))[1])
    ] or [len(rows) - 1] if rows else []
    carried_starts = {position: carried[index][0]
                      for position, index in enumerate(kept) if index in carried}
    rows = [rows[index] for index in kept]

    # 月末账单日会被短月截到月底;相邻月锚点足够接近时,沿用实际重置边界。
    starts = []
    for index, row in enumerate(rows):
        if isinstance(row.get("start"), (int, float)):
            starts.append(int(row["start"]))
            continue
        if index in carried_starts:
            starts.append(carried_starts[index])
            continue
        start = _quota_cycle_start(int(row["reset"]), row.get("window", "week"))
        if index > 0 and row.get("window") == "month":
            previous = rows[index - 1]
            previous_reset = int(previous["reset"])
            if previous.get("window") == "month" and abs(previous_reset - start) <= 3 * 86400:
                start = previous_reset
        starts.append(start)

    cycles = []
    for index, row in enumerate(rows):
        reset = int(row["reset"])
        window = "month" if row.get("window") == "month" else "week"
        start = starts[index]
        if index + 1 < len(rows):
            end = min(reset, starts[index + 1])
        else:
            end = reset
        if end > start:
            # 读数断了就不会再有新锚点,最后一条也可能早已过期 —— 那是历史,不是进行中。
            # 但「进行中」仍只能是最后一条:多标一条会被前端当成当前卡片,另一条就没了。
            current = index + 1 == len(rows) and reset > now
            cycles.append({
                "row": row, "start": start, "end": end, "used": row.get("max_used", 0),
                "current": current, "window": window,
                "plan_change": row.get("plan_change") is True,
            })
    return cycles[-limit:][::-1]


def _load_quota_history_points():
    try:
        with open(_QUOTA_HISTORY_FILE, encoding="utf-8") as f:
            data = json.load(f)
        if isinstance(data, dict) and data.get("version") == 1 and isinstance(data.get("points"), list):
            return data["points"]
    except (OSError, ValueError):
        pass
    return []


def _quota_history_samples(points, field):
    """分钟快照里某个周窗口的 [(时间, 已用%, 读数所属的 reset 或 None)]，按时间排序；缺失或越界的读数丢掉。"""
    reset_field = _QUOTA_HISTORY_RESET_FIELDS.get(field)
    samples = []
    for point in points:
        if not isinstance(point, dict):
            continue
        timestamp, remaining = point.get("timestamp"), point.get(field)
        if (type(timestamp) not in (int, float) or not math.isfinite(timestamp)
                or type(remaining) not in (int, float) or not math.isfinite(remaining)
                or not 0 <= remaining <= 100):
            continue
        reset = point.get(reset_field) if reset_field else None
        if type(reset) not in (int, float) or not math.isfinite(reset) or reset <= 0:
            reset = None
        samples.append((timestamp, 100 - remaining, reset))
    samples.sort(key=lambda sample: sample[0])
    return samples


def _quota_span_samples(samples, spans, index, own_rows, now):
    """→ (属于这一段窗口的 [(时间, 已用%)], 时间落在段内却属于别的窗口的读数)。

    段起点是 reset 倒推 7 天，可本机往往晚几分钟才读到回满，这几分钟的快照还是
    旧窗口的高用量，按时间切会被算成新周期的峰值。带 reset 的快照直接按 reset 认领；
    旧快照没有 reset，只认本机最后一次看到更早窗口之后的读数。
    """
    span = spans[index]
    row = span["row"]
    # 套餐变更切出的前一段没有自己的 reset，真实窗口是紧挨着的后一段。
    effective = index
    while effective > 0 and spans[effective]["row"].get("plan_change"):
        effective -= 1
    reset = int(spans[effective]["row"]["reset"])
    earlier_seen = max((
        int(other.get("last_seen", 0)) for other in own_rows
        # 边界表是复制出来的，按 reset 认出同一段，不能按对象身份。
        if abs(int(other.get("reset", 0)) - int(row["reset"])) > _QUOTA_ANCHOR_JITTER
        and other.get("window", "week") == span["window"]
        and int(other.get("reset", 0)) < reset - _QUOTA_ANCHOR_JITTER
    ), default=None)
    start, end = span["start"], min(span["end"], now + 1)
    owned, foreign = [], []
    for timestamp, used, sample_reset in samples:
        if not start <= timestamp < end:
            continue
        if sample_reset is not None:
            belongs = abs(int(sample_reset) - reset) <= _QUOTA_ANCHOR_JITTER
        else:
            belongs = earlier_seen is None or timestamp > earlier_seen
        (owned if belongs else foreign).append((timestamp, used))
    return owned, foreign


def _quota_antigravity_history_samples(points, window_id, account_key):
    """分钟快照里某个 Antigravity 周窗口的 [(时间, 已用%, None)]，按账号隔离并按时间排序。"""
    has_identified = any(
        isinstance(point, dict) and point.get("antigravityAccountKey") is not None
        for point in points
    )
    if account_key is None and has_identified:
        return []
    samples = []
    for point in points:
        if not isinstance(point, dict) or point.get("antigravityAccountKey") != account_key:
            continue
        windows = point.get("antigravityRemaining")
        if not isinstance(windows, dict):
            continue
        timestamp, remaining = point.get("timestamp"), windows.get(window_id)
        if (type(timestamp) not in (int, float) or not math.isfinite(timestamp)
                or type(remaining) not in (int, float) or not math.isfinite(remaining)
                or not 0 <= remaining <= 100):
            continue
        samples.append((timestamp, 100 - remaining, None))
    samples.sort(key=lambda sample: sample[0])
    return samples


def _quota_plan_change_at(observed, *, antigravity=False):
    """→ (变更时刻, 变更前峰值) 或 None。回落要连续两个读数都成立，单个毛刺不算。"""
    peak = None
    for index, (timestamp, used) in enumerate(observed):
        dropped = (
            peak is not None and (
                _antigravity_quota_dropped(peak, used)
                if antigravity else used <= peak - _QUOTA_PLAN_CHANGE_DROP_PCT
            )
        )
        if dropped:
            following = observed[index + 1:index + 2]
            if following and following[0][1] <= peak - _QUOTA_PLAN_CHANGE_DROP_PCT:
                return int(timestamp), peak
        peak = used if peak is None else max(peak, used)
    return None


def _split_quota_plan_changes(anchors, now, points=None, antigravity_account_key=None):
    """同一个 reset 里用量百分比明显回落 → 在回落处把周期切成两段。

    升级套餐后额度上限变大，或 Antigravity 在原 reset 不变的情况下提前回满，百分比都会
    明显回落，按 reset 记的锚点会留着旧段峰值，外推整周期也会把两段用量混在一起。前一段
    的 reset 改成变更时刻、标 plan_change，后一段沿用原 reset、从变更时刻开始，峰值只按
    变更之后的读数重算。
    """
    points = _load_quota_history_points() if points is None else points
    if not points:
        return False
    ag_account = (anchors.get("_antigravity_key")
                  if "_antigravity_key" in anchors else antigravity_account_key)
    sources = [(tool, _quota_history_samples(points, field), False)
               for tool, field in _QUOTA_PLAN_CHANGE_TOOLS.items()]
    sources.extend(
        (key, _quota_antigravity_history_samples(points, key, ag_account), True)
        for key, _title, _window in _antigravity_cycle_windows()
        if anchors.get(key)
    )
    dirty = False
    for tool, samples, is_antigravity in sources:
        if not samples:
            continue
        # 一段里可能换过不止一次套餐；每切一刀重新排一遍区间，最多切到没得切。
        for _attempt in range(8):
            split = None
            spans = _quota_anchor_spans(anchors, tool, _QUOTA_CYCLE_HISTORY, now)
            for index, span in enumerate(spans):
                row = span["row"]
                if span["window"] != "week" or row not in anchors.get(tool, []):
                    continue
                start = span["start"]
                observed, _foreign = _quota_span_samples(
                    samples, spans, index, anchors.get(tool, []), now)
                change = _quota_plan_change_at(observed, antigravity=is_antigravity)
                if not change:
                    continue
                changed_at, peak = change
                reset = int(row["reset"])
                if (changed_at - start <= _QUOTA_ANCHOR_JITTER or
                        reset - changed_at <= _QUOTA_ANCHOR_JITTER):
                    continue
                split = (row, start, changed_at, peak,
                         max(used for timestamp, used in observed if timestamp >= changed_at))
                break
            if split is None:
                break
            row, start, changed_at, peak, after_peak = split
            before = dict(row)
            before.update({
                "reset": changed_at, "start": start, "max_used": peak,
                "last_seen": min(int(row.get("last_seen", changed_at)), changed_at),
                "plan_change": True,
            })
            row.update({"start": changed_at, "first_seen": changed_at,
                        "max_used": after_peak, "confirmed_reset": True})
            row.pop("plan_change", None)
            anchors[tool].append(before)
            dirty = True
    return dirty


def _reconcile_quota_anchor_peaks(anchors, boundaries, now):
    """用已有分钟快照补齐漏采的历史峰值，只抬高已知周期，不推测缺失读数。

    旧版按时间切快照，把回满前几分钟的旧窗口读数算进了新周期：峰值若只有这些
    读数撑得住，就退回到本窗口快照的真实峰值。
    """
    points = _load_quota_history_points()
    if not points:
        return False
    fields = {"claude": "claudeWeekRemaining", "codex": "codexWeekRemaining"}
    dirty = False
    for tool, field in fields.items():
        samples = _quota_history_samples(points, field)
        own_rows = anchors.get(tool, [])
        spans = _quota_anchor_spans(boundaries, tool, _QUOTA_CYCLE_HISTORY, now)
        for index, span in enumerate(spans):
            if span["window"] != "week":
                continue
            reset = int(span["row"]["reset"])
            # peer 提供边界可避免跨周期归错；只补本机已有的锚点，不把 peer 的账回写。
            own = next((row for row in own_rows
                        if abs(int(row["reset"]) - reset) <= _QUOTA_ANCHOR_JITTER), None)
            if own is None:
                continue
            observed, foreign = _quota_span_samples(samples, spans, index, own_rows, now)
            if not observed:
                continue
            peak = max(used for _timestamp, used in observed)
            stored = own.get("max_used", 0)
            misattributed = foreign and stored > peak and abs(
                stored - max(used for _timestamp, used in foreign)) < 0.5
            if peak > stored or misattributed:
                own["max_used"] = peak
                own["last_seen"] = max(own.get("last_seen", 0), max(t for t, _u in observed))
                dirty = True
    return dirty


@_with_quota_anchor_lock
def _quota_cycle_specs(payload, devices, peer_anchors, now):
    """→ (能切出周期的工具, 一条锚点都没有的工具, 锚点表)，顺便把这次读到的锚点落盘。

    额度是账号级的:本机读不到就用同步过来的,
    所以每台设备的读数都记 —— 谁先看到重锚都算数。

    落盘只写本机这轮亲眼读到的;peer 锚点在落盘之后才并进来,免得把别人的记录
    反复回写成自己的观测。
    """
    anchors = _load_quota_anchors()
    dirty = False
    for tool, _key in _QUOTA_TOOLS:
        for _name, _tools, snapshot, _daily in devices:
            reading = _quota_tool_reading(snapshot if snapshot else payload, tool)
            if reading:
                dirty |= _record_quota_anchor(anchors, tool, reading[1], reading[0], now,
                                              window=reading[3], observed_at=reading[2])
    readings = _quota_antigravity_readings(payload, now)
    account_key = _antigravity_payload_key(payload)
    antigravity_observed = _antigravity_observed_at(payload, now)
    if readings:
        _select_antigravity_anchors(anchors, account_key)
    for key, _title, window in _antigravity_cycle_windows():
        if key in readings:
            used, reset = readings[key]
            dirty |= _record_quota_anchor(anchors, key, reset, used, now, window=window,
                                          observed_at=antigravity_observed)
    # 先切套餐变更，再拿去当边界：否则 peer 合并和峰值回补看到的还是没切开的旧锚点。
    dirty |= _split_quota_plan_changes(anchors, now, antigravity_account_key=account_key)
    supported = _quota_anchor_keys()
    boundaries = {tool: [dict(row) for row in rows if isinstance(row, dict)]
                  for tool, rows in anchors.items() if tool in supported and isinstance(rows, list)}
    for incoming in peer_anchors:
        _merge_quota_anchors(boundaries, incoming)
    dirty |= _reconcile_quota_anchor_peaks(anchors, boundaries, now)
    if dirty:
        _save_quota_anchors(anchors)
    # A peer reading can select local history, but never changes the on-disk account.
    _select_antigravity_anchors(anchors, account_key)
    for incoming in peer_anchors:
        _merge_quota_anchors(anchors, incoming)
    # 当前读数断了不等于历史没了 —— 有锚点就照旧切周期,
    # 只有一条都没有才算真没有,那才需要提示怎么把额度读数找回来。
    charted = [tool for tool, _key in _QUOTA_TOOLS if anchors.get(tool)]
    missing = [tool for tool, _key in _QUOTA_TOOLS if not anchors.get(tool)]
    return charted, missing, anchors


def _recent_quota_detail_payload():
    path = os.path.join(HOME, ".tokei", "last_usage.json")
    try:
        with open(path, encoding="utf-8") as f:
            age = datetime.now().timestamp() - os.fstat(f.fileno()).st_mtime
            # Windows 的文件时间精度可能高于当前时钟读数，刚写完会暂时领先几毫秒。
            if -1 <= age <= 60:
                payload = json.load(f)
                if isinstance(payload, dict) and all(
                        isinstance(payload.get(tool), dict) for tool, _ in _QUOTA_TOOLS):
                    return payload
    except (OSError, ValueError):
        pass
    return None


def _quota_detail_payload():
    """Reuse the app's recent local snapshot; standalone/cold calls still collect."""
    return _recent_quota_detail_payload() or compute()


def _quota_detail_inputs():
    cache = _load_scan_cache()
    payload = None if cache.get("_dirty") else _recent_quota_detail_payload()
    if payload is not None:
        return payload, cache
    return compute(), _load_scan_cache()


def build_quota_detail():
    payload, cache = _quota_detail_inputs()
    now = int(datetime.now().timestamp())
    devices, peer_anchors = _quota_device_ledgers(_antigravity_payload_key(payload))
    charted, missing, anchors = _quota_cycle_specs(payload, devices, peer_anchors, now)

    planned = []
    for tool in charted:
        for span in _quota_anchor_spans(anchors, tool, _QUOTA_CYCLE_HISTORY, now):
            planned.append((tool, span["start"], span["end"], span["used"], span["current"],
                            span["window"], span["plan_change"]))

    codex_spans = [(s, e) for tool, s, e, _u, _c, _w, _p in planned if tool == "codex"]
    keys = dict(_QUOTA_TOOLS)
    events = {}
    cycles = []
    for tool, start, end, used, current, window, plan_change in planned:
        if tool not in events:
            events[tool] = (_quota_claude_events(cache) if tool == "claude"
                            else _quota_codex_events(codex_spans, cache))
        tokens, per_device, approx, cost = _quota_window_tokens(
            devices, tool, keys[tool], start, end, events[tool])
        cycles.append({
            "tool": tool,
            "window": window,
            "start": start,
            "end": end,
            "used_pct": used,
            "tokens": tokens,
            "cost": cost,
            "devices": per_device,
            "approx": approx,
            "current": current,
            "plan_change": plan_change,
        })

    peer_antigravity = [(name, snapshot.get("_antigravity_quota_events"))
                        for name, _tools, snapshot, _daily in devices if snapshot]
    cycles.extend(_quota_antigravity_cycles(payload, cache, anchors, now, peer_antigravity))

    merged = {}
    for _name, _tools, _snapshot, daily in devices:
        for day, value in daily.items():
            agg = merged.setdefault(day, {key: 0 for _t, key in _QUOTA_TOOLS})
            for _tool, key in _QUOTA_TOOLS:
                agg[key] += value.get(key, 0)

    return {
        "daily": [dict(d=day, **value) for day, value in sorted(merged.items())],
        "cycles": cycles,
        "devices": [name for name, _tools, _snapshot, _daily in devices],
        "missing": missing,
        "now": now,
    }


def quota_detail():
    print(json.dumps(build_quota_detail(), ensure_ascii=False))


# ---------- 离线洞察 ----------
def _insight_rows(device, tool, dk, day):
    date.fromisoformat(dk)
    codex = tool in ("codex", "codex_reserve")
    models = day.get("models") or {}
    perf = _perf_summary(day.get("perf"), name=str)
    for name, usage in (models or {"unknown": day}).items():
        # Codex 日汇总含缓存输入，模型明细已拆开。只有 Codex 的 out 内含 reason。
        tokens = _ledger_token_sum(usage, tool)
        cost = float(usage.get("cost") or 0)
        # Discard a malformed day before it invalidates the entire Swift payload.
        if (not 0 <= tokens <= 10**15 or cost < 0 or float(usage.get("cost_cny") or 0) < 0
                or any(not 0 <= int(usage.get(k, 0)) <= 10**15
                       for k in (*_LEDGER_TOKEN_FIELDS, "cached"))):
            raise ValueError("Invalid ledger totals")
        if not (tokens or cost or usage.get("cost_cny")):
            continue
        row = dict(date=dk, device=device, tool=tool, model=nice_model(name),
                   tokens=tokens, cost=cost)
        for field, key in (("in", "input"), ("cr", "read"), ("cw", "write"),
                           ("out", "output"), ("reason", "thinking"), ("thoughts", "thinking")):
            if field in usage:
                row[key] = int(usage[field])
        if tool == "gemini" or (codex and not models):
            if "cached" in usage:
                row["read"] = min(row.get("input", 0), int(usage["cached"]))
                row["input"] = row.get("input", 0) - row["read"]
            else:
                row.pop("input", None)
        if codex and "output" in row:
            if "thinking" in row:
                row["output"] = max(0, row["output"] - row["thinking"])
            else:
                row.pop("output")
        if usage.get("cost_cny"):
            row["cny"] = float(usage["cost_cny"])
        elif "input" in row and _has_known_price(name):
            row["uncachedCost"] = row["input"] * _raw_price(name)["in"] / 1e6
        if perf and name in perf["models"]:
            row["perf"] = perf["models"][name]
        yield row


def _insight_activity(cache, warnings):
    now = int(time.time())
    sessions, bursts = {}, {}

    def add(tool, sid, project, dk, usage, at=None):
        tokens = _ledger_token_sum(usage, tool)
        if tokens <= 0:
            return
        project = (project or "").replace("\\", "/").rstrip("/").split("/")[-1]
        key = tool, sid, dk
        if key not in sessions:
            label = hashlib.sha256(sid.encode()).hexdigest()[:10]
            sessions[key] = dict(date=dk, device=_QUOTA_SELF_DEVICE, tool=tool,
                                 name=label, tokens=0, cost=0.0)
        item = sessions[key]
        item["tokens"] += tokens
        item["cost"] += float(usage.get("cost") or 0)
        if project and project != "?":
            item["project"] = project
        names = list(usage.get("models") or {})
        model = usage.get("model") or (names[0] if len(names) == 1 else None)
        if model and model != "unknown":
            item.setdefault("model", nice_model(model))
            if item["model"] != nice_model(model):
                item["model"] = None
        else:
            item["model"] = None
        if at:
            observe(key, at, tokens, model)

    def observe(key, at, tokens, model):
        if not at or key not in sessions:
            return
        item = sessions[key]
        item["_first"] = min(item.get("_first", at), at)
        item["_last"] = max(item.get("_last", at), at)
        if now - 300 < at <= now and tokens > 0:
            tool, _, dk = key
            group = tool, dk, model, item.get("project")
            burst = bursts.setdefault(group, dict(date=dk, device=_QUOTA_SELF_DEVICE,
                                                   tool=tool, tokens=0, at=0))
            burst["tokens"] += tokens
            burst["at"] = max(burst["at"], at)
            if model and model != "unknown":
                burst["model"] = nice_model(model)
            if item.get("project"):
                burst["project"] = item["project"]

    seen_responses = set()
    for tool in ("claude", "pi", "codex"):
        for path, entry in (cache.get(tool) or {}).items():
            if tool == "codex" and not entry.get("canonical"):
                continue
            sid = entry.get("session_id") or path
            for dk, day in (entry.get("days") or {}).items():
                if tool == "codex":
                    main, reserve = _codex_split_day(day)
                    add("codex_reserve", sid, entry.get("proj"), dk, reserve)
                    day = main
                add(tool, sid, entry.get("proj"), dk, day)
            if tool != "codex" or not entry.get("event_count"):
                continue
            try:
                start = int(entry.get("drop_count") or 0)
                limit = max(0, int(entry["event_count"]) - start)
                for event in _iter_codex_cached_events(path, start, limit):
                    response = event[12] if len(event) > 12 else None
                    if response:
                        if response in seen_responses:
                            continue
                        seen_responses.add(response)
                    model = event[11] if len(event) > 11 else None
                    kind = "codex_reserve" if _codex_is_reserve_model(model) else "codex"
                    observe((kind, sid, event[1]), _iso_to_epoch(event[0]),
                            int(event[6]) + int(event[8]), model)
            except (OSError, ValueError, TypeError, IndexError):
                warnings.add("部分 Codex 事件缓存不可用")

    for path, event in _dedupe_claude_events(_claude_events_with_side(cache.get("claude") or {})):
        dt = parse_ts(event.get("timestamp"))
        if dt:
            observe(("claude", path, dt.astimezone().date().isoformat()), int(dt.timestamp()),
                    _claude_event_total(event), event.get("model"))

    for path, entry, record in _iter_deepseek_harness_records(cache.get("deepseek_harness") or {}):
        add("deepseek_harness", entry.get("sid") or path, entry.get("proj"), record["date"],
            record, int(record.get("ts") or 0) // 1000)

    # 同 scan_gemini，每个 sid 只取优先级最高的一份缓存。
    selected = {}
    for path, entry in (cache.get("gemini") or {}).items():
        sid = entry.get("sid") or path
        score = (int(entry.get("rank", 0)), entry.get("updated") or "", int(entry.get("mtime", 0)))
        if sid not in selected or score > selected[sid][0]:
            selected[sid] = score, entry
    for sid, (_, entry) in selected.items():
        for event in entry.get("events", []):
            dt = parse_ts(event.get("timestamp"))
            if dt:
                raw = event.get("tokens") or {}
                values = [int(raw.get(k) or 0) for k in ("input", "output", "cached", "thoughts")]
                usage = {"in": values[0], "out": values[1], "thoughts": values[3],
                         "model": event.get("model") or "unknown"}
                usage["cost"] = _gemini_event_cost(usage["model"], *values)
                add("gemini", sid, entry.get("proj"), dt.astimezone().date().isoformat(),
                    usage, int(dt.timestamp()))

    for item in sessions.values():
        duration = item.pop("_last", 0) - item.pop("_first", 0)
        if duration > 0:
            item["seconds"] = duration
        if not item.get("model"):
            item.pop("model", None)
    spikes = [b for b in bursts.values() if b["tokens"] >= 1_000_000]
    return list(sessions.values()), spikes


def build_insights():
    # 只读原文件，避开刷新、缓存迁移和账本自愈写入。会话不再计入账本。
    warnings, rows = set(), []
    ledger = _load_json(_LEDGER_FILE, {})
    own = (_load_tokei_config() or {}).get("device_id") or ""
    devices = {_QUOTA_SELF_DEVICE: ledger}
    for device, snapshot in _sync_peer_snapshots():
        if not isinstance(device, str) or not _sync_snapshot_filename(device) or device == _QUOTA_SELF_DEVICE:
            continue
        if device.casefold() == own.casefold():
            continue
        if snapshot.get("_ledger"):
            devices.setdefault(device, snapshot["_ledger"])
    for device, data in devices.items():
        tools = data.get("tools") if isinstance(data, dict) else None
        if not isinstance(tools, dict) or not tools:
            warnings.add("部分设备暂无可用账本")
            continue
        for tool, days in tools.items():
            if not isinstance(days, dict):
                continue
            for dk, day in days.items():
                try:
                    detail = list(_insight_rows(device, tool, dk, day))
                    if "cost" in day and abs(sum(r["cost"] for r in detail) - day["cost"]) > 1e-6:
                        for row in detail:
                            row["costMismatch"] = True
                    json.dumps(detail, allow_nan=False)
                    rows.extend(detail)
                except (ValueError, TypeError, AttributeError, KeyError, OverflowError):
                    warnings.add("已跳过损坏的日账本记录")
    sessions, spikes = [], []
    try:
        cache, damaged = _read_scan_cache_file()
        if damaged and os.path.isfile(os.path.join(_scan_shard_dir(), _SCAN_SHARD_MANIFEST)):
            warnings.add("部分扫描缓存不可用")
        for tool in ("claude", "codex", "gemini", "pi", "deepseek_harness"):
            try:
                items, recent = _insight_activity({tool: cache.get(tool)}, warnings)
                json.dumps(items, allow_nan=False)
                sessions.extend(items)
                spikes.extend(recent)
            except (ValueError, TypeError, AttributeError, KeyError, IndexError, OverflowError):
                warnings.add(f"{tool} 会话缓存不可用")
        spikes.sort(key=lambda b: -b["at"])
    except (OSError, ValueError, TypeError, AttributeError, KeyError, IndexError, OverflowError):
        warnings.add("本机会话缓存不可用")
    return dict(rows=rows, sessions=sessions, spikes=spikes, warnings=sorted(warnings))


def build_dashboard(period="all"):
    cache = _load_dashboard_cache()
    result = build_daily_costs(period, refresh=False, _cache=cache)
    result["wrapped"] = build_wrapped(period, refresh=False, _cache=cache)
    return result


def dashboard():
    print(json.dumps(build_dashboard(_arg_period()), ensure_ascii=False))


_PROJECT_SOURCES = (
    # tool_key,      显示名,            记成本, session, token 计数
    ("claude",       "Claude",          True,  "entry", "token_total"),
    ("codex",        "Codex",           True,  "entry", "token_total"),
    ("pi",           "Pi",              True,  "entry", "token_total"),
)

# 第二种形状：一个库里装着多个项目（数据库型工具）。项目挂在「天」上：
#   entry["days"][日期]["projects"][项目路径] = {tokens, cost, models, sessions}
# 一文件一会话的工具用上面 _PROJECT_SOURCES 的形状，两种都走同一个贡献流。
_PROJECT_DAY_SOURCES = (
    # tool_key,  显示名
    ("opencode", "OpenCode"),
)

# 缓存是 records 而非 days 的工具，各自的去重逻辑已在迭代器里。
_PROJECT_RECORD_SOURCES = (
    ("deepseek_harness", "DeepSeek Harness", "_iter_deepseek_harness_records", "deepseek-v4-pro"),
)


def _project_contribution(tool, label, path, day, tokens, cost, models, session,
                          cost_cny=0.0):
    return {"tool": tool, "label": label, "path": path, "day": day or "",
            "tokens": int(tokens or 0), "cost": float(cost or 0.0),
            "cost_cny": float(cost_cny or 0.0),
            "models": models or {}, "session": session}


def _project_contributions(cache):
    """项目维度的原子贡献流，供项目足迹与 Wrapped 共用。

    每条是「某工具在某项目某天产生了多少 token / 成本 / 哪些模型 / 属于哪次会话」。
    """
    for tool_key, label, with_cost, session_mode, counter_name in _PROJECT_SOURCES:
        count = globals().get(counter_name, token_total)
        tool_cache = cache.get(tool_key)
        if not isinstance(tool_cache, dict):
            continue
        for entry_key, entry in tool_cache.items():
            if not isinstance(entry, dict):
                continue
            proj_path = entry.get("proj") or ""
            if not proj_path or proj_path == "?":
                continue
            session = entry.get("sid") if session_mode == "sid" else entry_key
            for day_key, day in (entry.get("days") or {}).items():
                if not isinstance(day, dict):
                    continue
                models = {f"{nice_model(name)} ({label})": count(usage)
                          for name, usage in (day.get("models") or {}).items()}
                yield _project_contribution(
                    tool_key, label, proj_path, day_key, count(day),
                    day.get("cost", 0) if with_cost else 0.0, models, session)

    for tool_key, label, iterator_name, default_model in _PROJECT_RECORD_SOURCES:
        iterator = globals().get(iterator_name)
        tool_cache = cache.get(tool_key)
        if not callable(iterator) or not isinstance(tool_cache, dict):
            continue
        for entry_path, entry, record in iterator(tool_cache):
            proj_path = entry.get("proj") or ""
            if not proj_path or proj_path == "?":
                continue
            model_name = record.get("model") or default_model or "unknown"
            tokens = token_total(record)
            yield _project_contribution(
                tool_key, label, proj_path, record.get("date"), tokens,
                record.get("cost", 0),
                {f"{nice_model(model_name)} ({label})": tokens},
                record.get("session") or entry.get("sid") or entry_path,
                cost_cny=record.get("cost_cny", 0))

    for tool_key, label in _PROJECT_DAY_SOURCES:
        tool_cache = cache.get(tool_key)
        if not isinstance(tool_cache, dict):
            continue
        for entry in tool_cache.values():
            if not isinstance(entry, dict):
                continue
            for day_key, day in (entry.get("days") or {}).items():
                if not isinstance(day, dict):
                    continue
                by_project = day.get("projects")
                if not isinstance(by_project, dict):
                    continue    # 名字列表是给账本归档用的，不是这里的按项目用量
                for proj_path, usage in by_project.items():
                    if not proj_path or not isinstance(usage, dict):
                        continue
                    models = {f"{nice_model(name)} ({label})": int(amount or 0)
                              for name, amount in (usage.get("models") or {}).items()}
                    session_ids = [sid for sid in (usage.get("sessions") or []) if sid]
                    yield _project_contribution(
                        tool_key, label, proj_path, day_key,
                        usage.get("tokens", 0), usage.get("cost", 0), models,
                        tuple(session_ids))


def projects():
    """项目足迹:从缓存聚合所有项目路径、活跃时间、session 数、token、成本。

    数据来自 _project_contributions —— 和 Wrapped 的每日项目同一个来源。
    """
    compute()
    cache = _load_scan_cache()

    proj_map = {}   # path → {sessions, tokens, cost, last_active, model_tok, tools}
    sessions = {}   # path → {会话标识}
    for hit in _project_contributions(cache):
        proj_path = hit["path"]
        p = proj_map.setdefault(proj_path, {"sessions": 0, "tokens": 0, "cost": 0.0,
                                            "last_active": "", "model_tok": {}, "tools": set()})
        p["tools"].add(hit["tool"])
        p["tokens"] += hit["tokens"]
        p["cost"] += hit["cost"]
        if hit["cost_cny"]:
            p["cost_cny"] = p.get("cost_cny", 0) + hit["cost_cny"]
        if hit["day"] > p["last_active"]:
            p["last_active"] = hit["day"]
        for name, tokens in hit["models"].items():
            p["model_tok"][name] = p["model_tok"].get(name, 0) + tokens
        session = hit["session"]
        if isinstance(session, tuple):
            sessions.setdefault(proj_path, set()).update(session)
        elif session:
            sessions.setdefault(proj_path, set()).add(session)
    for proj_path, session_ids in sessions.items():
        proj_map[proj_path]["sessions"] += len(session_ids)

    # 检测本地 LISTEN 端口,匹配项目 cwd
    port_map = _detect_local_servers(set(proj_map.keys()))

    result = []
    for path, info in proj_map.items():
        name = os.path.basename(path.rstrip("/")) or path
        top_model = max(info["model_tok"].items(), key=lambda kv: kv[1])[0] if info["model_tok"] else ""
        entry = {
            "path": path,
            "name": name,
            "last_active": info["last_active"],
            "sessions": info["sessions"],
            "tokens": info["tokens"],
            "cost": round(info["cost"], 2), "cost_cny": info.get("cost_cny", 0),
            "top_model": top_model,
            "tools": sorted(info["tools"]),
        }
        if path in port_map:
            entry["ports"] = sorted(port_map[path])
        result.append(entry)
    result.sort(key=lambda x: x["last_active"], reverse=True)
    print(json.dumps(result, ensure_ascii=False))


def _detect_local_servers(project_paths):
    """检测哪些项目目录下有进程正在监听 TCP 端口。返回 {path: [port, ...]}。"""
    import subprocess
    if _IS_WINDOWS:
        return {}  # Windows 读不到其他进程的工作目录，无法对应到项目
    try:
        # 1) pid → ports (LISTEN)
        out1 = subprocess.check_output(
            ["lsof", "-iTCP", "-sTCP:LISTEN", "-P", "-n", "-F", "pn"],
            stderr=subprocess.DEVNULL, timeout=10, text=True)
        pid_ports = {}
        cur_pid = None
        for line in out1.strip().split("\n"):
            if line.startswith("p"):
                cur_pid = line[1:]
            elif line.startswith("n") and cur_pid:
                addr = line[1:]
                port = addr.rsplit(":", 1)[-1] if ":" in addr else None
                if port and port.isdigit():
                    p = int(port)
                    if 1024 <= p <= 65535:
                        pid_ports.setdefault(cur_pid, set()).add(p)

        if not pid_ports:
            return {}

        # 2) pid → cwd (只查有监听端口的 pid，避免全系统扫描超时)
        pid_arg = ",".join(pid_ports.keys())
        out2 = subprocess.check_output(
            ["lsof", "-a", "-d", "cwd", "-p", pid_arg, "-F", "pn"],
            stderr=subprocess.DEVNULL, timeout=10, text=True)
        pid_cwd = {}
        cur_pid = None
        for line in out2.strip().split("\n"):
            if line.startswith("p"):
                cur_pid = line[1:]
            elif line.startswith("n") and cur_pid:
                pid_cwd[cur_pid] = line[1:]

        # 3) 交叉匹配: 进程 cwd 是项目路径或其子目录
        #    匹配最深(最长)的项目路径，避免 home 目录吃掉所有端口
        home = os.path.expanduser("~")
        sorted_projs = sorted(project_paths, key=len, reverse=True)
        result = {}
        for pid, ports in pid_ports.items():
            cwd = pid_cwd.get(pid, "")
            if not cwd or cwd == home:
                continue
            for proj in sorted_projs:
                if proj == home:
                    continue
                if cwd == proj or cwd.startswith(proj + "/"):
                    result.setdefault(proj, set()).update(ports)
                    break
        return result
    except Exception:
        return {}


if __name__ == "__main__":
    if _IS_WINDOWS:
        # Windows 管道按系统代码页（GBK / cp1252）编码，中文和 ⚡ 这类符号会直接报错；
        # 宿主一律按 UTF-8 读。
        for _stream in (sys.stdout, sys.stderr):
            if hasattr(_stream, "reconfigure"):
                _stream.reconfigure(encoding="utf-8", errors="replace")
    if "--insights" in sys.argv:
        print(json.dumps(build_insights(), ensure_ascii=False, separators=(",", ":")))
        sys.exit(0)
    if "--auto-update-prices" in sys.argv:
        sys.exit(update_prices(auto=True))
    if "--update-prices" in sys.argv:
        sys.exit(update_prices())
    if "--update-unknown" in sys.argv:
        sys.exit(update_unknown())
    if "--dashboard" in sys.argv:
        dashboard()
    elif "--quota-detail" in sys.argv:
        quota_detail()
    elif "--daily-costs" in sys.argv:
        daily_costs()
    elif "--sync" in sys.argv:
        sys.exit(sync_to_server())
    elif "--write-sync" in sys.argv:
        sys.exit(write_sync_snapshot())
    elif "--projects" in sys.argv:
        projects()
    elif "--wrapped" in sys.argv:
        wrapped()
    elif "--json" in sys.argv:
        main_json()
    else:
        main()
