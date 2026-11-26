#!/usr/bin/env python3
"""VibeDeck mainline board collector (Mac, local files only, stdlib, Python 3.9+).

Reads the agy-rounds shells' state files and run directories plus the QQ bridge, and prints one JSON
object for the "任务观测" page:
  - per project: the 「## 主线看板（给主人看）」 section (falls back to 下一步 / 待主人决定 when missing),
    pending owner decisions (count + how long they have been waiting), today's shell spend in USD at
    official API prices (rounds.jsonl cost_usd, which agy_rounds.py prices with agy_cost.py's table),
    time since the last round that landed commits, shell liveness, running / lost background jobs.
  - QQ bridge: process alive, outbox backlog (files older than 2 minutes = stuck).

Usage: vibedeck-mainline.py [--json] [--tools DIR] [--qq DIR] [--cache FILE] [--now EPOCH] | --selftest
"""
import datetime
import hashlib
import json
import os
import re
import subprocess
import sys
import time

HOME = os.path.expanduser("~")
DEFAULT_TOOLS = os.path.join(HOME, ".orca", "bots", "xixi", "tools")
DEFAULT_OPS = "/Volumes/remote/project/.agy_ops"
DEFAULT_SHARED = os.path.expanduser(os.environ.get("NOTIFY_OWNER_STATE_DIR") or os.path.join(HOME, ".local", "lib", "orca-bot-shared"))
DEFAULT_QQ = os.path.join(HOME, ".local", "lib", "orca-bot-qq-bridge")
DEFAULT_CACHE = os.path.join(HOME, "Library", "Caches", "VibeDeck", "mainline-cache.json")

DEFAULT_CONFIG_PATH = os.path.join(HOME, ".config", "vibedeck", "projects.json")
OPS_IGNORE_STEMS = {"workflow", "readme", "agents", "claude"}
OPS_NO_PENDING_RE = re.compile(r"当前待拍板事项[：:]\s*(?:无|暂无|已清空|none)", re.I)

BOARD_HEADER = "主线看板"
BOARD_KEYS = {
    "主线目标": "goal", "现在在推": "now", "在做什么": "now",
    "最近结果": "result", "最新结果": "result", "下一步": "next",
    "卡点": "blocker", "需要主人": "owner", "待主人拍板": "owner",
    "状态": "status", "最后实质进展": "progress",
}
_REGISTRY_CACHE = {"key": None, "projects": []}


def _compact_token(text):
    return re.sub(r"[\s\-_·/]+", "", (text or "").strip().lower())


def load_project_registry():
    path = os.path.expanduser(os.environ.get("VIBEDECK_PROJECTS_CONFIG") or DEFAULT_CONFIG_PATH)
    try:
        st = os.stat(path)
        sig = (path, st.st_mtime_ns, st.st_size)
    except OSError:
        sig = (path, None, None)
    if _REGISTRY_CACHE["key"] == sig:
        return _REGISTRY_CACHE["projects"]
    projects = []
    if sig[1] is not None:
        try:
            root = json.loads(_read(path) or "{}")
            for it in (root.get("projects") or []):
                if not isinstance(it, dict):
                    continue
                name = str(it.get("name") or it.get("key") or "").strip()
                if not name:
                    continue
                key = str(it.get("key") or name).strip().lower()
                aliases = [str(a).strip() for a in (it.get("aliases") or []) if str(a).strip()]
                prefixes = [str(p).lower() for p in (it.get("prefixes") or []) if str(p)]
                anchor = str(it.get("anchor") or "").strip()
                projects.append({
                    "key": key,
                    "name": name,
                    "tokens": {_compact_token(key), _compact_token(name), *(_compact_token(a) for a in aliases)},
                    "prefixes": prefixes,
                    "anchor": os.path.expanduser(anchor) if anchor else "",
                })
        except ValueError:
            projects = []
    _REGISTRY_CACHE["key"] = sig
    _REGISTRY_CACHE["projects"] = projects
    return projects
STATUS_KINDS = (("等主人", "owner"), ("卡住", "blocked"), ("等结果", "waiting"), ("推进中", "active"))
EMPTY_RE = re.compile(r"^\s*[（(]?\s*(暂无|无|没有|已清空|none|n/a)", re.I)
ITEM_RE = re.compile(r"^(?:[-*]|\d+[.、)])\s+(.*)$")
OUTBOX_STUCK_S = 120
PRUNE_SEEN_S = 30 * 86400
PENDING_RECHECK = 3


def _read(path, limit=None):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            return f.read() if limit is None else f.read(limit)
    except OSError:
        return ""


def _mtime(path):
    try:
        return os.path.getmtime(path)
    except OSError:
        return None


def _pid_alive(pid):
    if not isinstance(pid, int) or pid <= 0:
        return False
    try:
        os.kill(pid, 0)
        return True
    except PermissionError:
        return True
    except OSError:
        return False


def _iso_epoch(value):
    if not isinstance(value, str) or not value:
        return None
    try:
        return datetime.datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()
    except ValueError:
        return None


def _plain(text, limit=200):
    """Strip markdown noise (bold, code ticks, links) so the panel shows readable prose."""
    text = re.sub(r"\[([^\]]+)\]\([^)]*\)", r"\1", text or "")
    text = text.replace("**", "").replace("`", "")
    text = re.sub(r"\s+", " ", text).strip()
    return text if len(text) <= limit else text[: limit - 1] + "…"


def sections(md):
    """Map '## title' -> list of body lines (title without the leading '## ')."""
    out, cur = {}, None
    for line in md.splitlines():
        if line.startswith("## "):
            cur = line[3:].strip()
            out.setdefault(cur, [])
        elif cur is not None:
            out[cur].append(line)
    return out


def find_section(secs, prefix):
    for title, body in secs.items():
        if title.startswith(prefix):
            return body
    return None


def top_items(lines):
    """Top-level list items ('- x' or '1. x'); indented continuation lines are folded into their item."""
    items, cur = [], None
    for line in lines or []:
        if not line.strip() or line.lstrip().startswith("<!--"):
            continue
        m = ITEM_RE.match(line)
        if m and not line[:1].isspace():
            if cur is not None:
                items.append(cur)
            cur = m.group(1)
        elif m or ITEM_RE.match(line.strip()):
            continue  # nested sub-bullets are details (e.g. options under a decision), not new items
        elif cur is not None:
            cur += " " + line.strip()
        else:
            cur = line.strip()
    if cur is not None:
        items.append(cur)
    return [i.strip() for i in items if i.strip() and not EMPTY_RE.match(_plain(i))]


def parse_progress_time(text, now):
    """'11月23日 16:54 …' / '11-23 16:54 …' / '2026-11-23 16:54 …' -> epoch (local time), else None."""
    if not text:
        return None
    lt = time.localtime(now)
    m = re.search(r"(?:(\d{4})[-/年])?\s*(\d{1,2})\s*[-/月]\s*(\d{1,2})\s*日?\s*(\d{1,2})[:：](\d{2})", text)
    if not m:
        return None
    year = int(m.group(1)) if m.group(1) else lt.tm_year
    try:
        ts = time.mktime((year, int(m.group(2)), int(m.group(3)), int(m.group(4)), int(m.group(5)), 0, 0, 0, -1))
    except (OverflowError, ValueError):
        return None
    if not m.group(1) and ts > now + 86400:
        ts = time.mktime((year - 1, int(m.group(2)), int(m.group(3)), int(m.group(4)), int(m.group(5)), 0, 0, 0, -1))
    return ts


def status_kind(text):
    for word, kind in STATUS_KINDS:
        if word in (text or ""):
            return kind
    return ""


def parse_board(lines, now):
    board = {}
    for line in lines or []:
        m = re.match(r"^\s*[-*]\s*([^：:]{1,8})[：:]\s*(.*)$", line)
        if not m:
            continue
        key = BOARD_KEYS.get(m.group(1).strip())
        if key and key not in board:
            board[key] = _plain(m.group(2), 220)
    if not board:
        return None
    board["status_kind"] = status_kind(board.get("status", ""))
    board["progress_at"] = parse_progress_time(board.get("progress", ""), now)
    return board


def pending_key(project, item):
    return hashlib.sha1((project + "\0" + _plain(item, 80)).encode("utf-8")).hexdigest()[:16]


def read_rounds(path, cache, now):
    """Today's cost (local date), latest round, last round with commits. Cached on (size, mtime)."""
    try:
        st = os.stat(path)
    except OSError:
        return {}
    today = time.strftime("%Y-%m-%d", time.localtime(now))
    sig = "%d:%d:%s" % (st.st_size, int(st.st_mtime), today)
    hit = cache.get(path)
    if isinstance(hit, dict) and hit.get("sig") == sig:
        return hit["data"]
    cost, rounds_today, latest, last_commit = 0.0, 0, None, None
    zero_streak = 0
    with open(path, "rb") as f:
        lines = f.read().splitlines()
    for raw in reversed(lines):
        try:
            rec = json.loads(raw)
        except ValueError:
            continue
        if not isinstance(rec, dict) or rec.get("dry_run"):
            continue
        start = _iso_epoch(rec.get("start"))
        end = _iso_epoch(rec.get("end")) or start
        if latest is None:
            latest = {"round": rec.get("round"), "end": end, "status": rec.get("status") or "",
                      "rc": rec.get("rc"), "model": rec.get("model") or ""}
        day = time.strftime("%Y-%m-%d", time.localtime(start)) if start else ""
        if day == today:
            rounds_today += 1
            c = rec.get("cost_usd")
            if isinstance(c, (int, float)):
                cost += float(c)
        commits = sum(int(d.get("commits") or 0) for d in rec.get("deliverables") or [] if isinstance(d, dict))
        if last_commit is None:
            if commits > 0:
                last_commit = {"round": rec.get("round"), "at": end, "commits": commits, "zero_rounds_since": zero_streak}
            else:
                zero_streak += 1
        if last_commit is not None and day and day < today:
            break
    data = {"cost_today_usd": round(cost, 4), "rounds_today": rounds_today, "latest": latest,
            "last_commit": last_commit, "rounds_without_commit": zero_streak if last_commit is None else last_commit["zero_rounds_since"]}
    cache[path] = {"sig": sig, "data": data}
    return data


JOB_RECENT_S = 12 * 3600


def job_stem(tag):
    """'wave85-rs1-1-fix-r2' / 'skv-hw-ceil-r2-1339' -> base stem so a retry supersedes the failed original."""
    s = re.sub(r"-\d{4}(?:\d{4})?$", "", tag or "")
    return re.sub(r"(-r\d+|-v\d+|-retry\d*|-fix\d*)+$", "", s)


def read_jobs(jobs_dir, now):
    """All background jobs of one shell (minus the resident inbox watcher), newest first.

    Each row: tag, note, cmd, cwd, log, started_at, ended_at, rc, raw status, alive (pid or child pid exists),
    state in {running, lost, done, failed}. 'lost' = the file still says running but neither pid exists."""
    out = []
    try:
        names = sorted(os.listdir(jobs_dir))
    except OSError:
        return out
    for name in names:
        if not name.endswith(".json"):
            continue
        path = os.path.join(jobs_dir, name)
        try:
            job = json.loads(_read(path) or "{}")
        except ValueError:
            continue
        if not isinstance(job, dict):
            continue
        tag = job.get("tag") or name[:-5]
        if tag == "inbox-watch":
            continue
        raw = (job.get("status") or "").lower()
        alive = _pid_alive(job.get("pid")) or _pid_alive(job.get("child_pid"))
        rc = job.get("rc")
        if raw in ("running", "starting"):
            state = "running" if alive else "lost"
        elif raw == "done" and (rc in (0, None)):
            state = "done"
        elif raw in ("done", "failed"):
            state = "failed"
        else:
            continue
        cmd = job.get("cmd")
        if isinstance(cmd, str):
            cmd = cmd.split()
        out.append({
            "tag": tag, "note": (job.get("note") or "").strip(), "cmd": cmd if isinstance(cmd, list) else [],
            "cwd": job.get("cwd") or "", "log": job.get("log") or "", "rc": rc, "state": state, "alive": alive,
            "pid": job.get("child_pid") or job.get("pid"),
            "started_at": _iso_epoch(job.get("started")), "ended_at": _iso_epoch(job.get("ended")) or (None if alive else _mtime(path)),
        })
    out.sort(key=lambda j: -(j["started_at"] or 0))
    return out


_GENERIC_CATEGORY_PREFIXES = frozenset((
    "科研", "开发", "测试", "实验", "项目", "工作", "杂项", "日常", "工具", "文档", "运维", "临时",
    "总控台", "主控台", "research", "dev", "development", "test", "work", "project", "misc",
    "general", "ops", "admin",
))


def canonical_project_name(raw):
    stem = re.sub(r"^[★☆•●◆▪·\s]+", "", (raw or "").strip()).strip()
    if not stem:
        return ""
    split_pos = [i for i in (stem.find("｜"), stem.find("|")) if i >= 0]
    if split_pos:
        idx = min(split_pos)
        left = re.sub(r"^[★☆•●◆▪·\s]+", "", stem[:idx]).strip()
        right = re.sub(r"^[★☆•●◆▪·\s]+", "", stem[idx + 1:]).strip()
        if not left:
            stem = right
        elif not right:
            stem = left
        elif left.lower() in _GENERIC_CATEGORY_PREFIXES:
            stem = right
        else:
            stem = left
    tok = _compact_token(stem)
    low = stem.lower()
    for proj in load_project_registry():
        if tok in proj["tokens"] or any(low.startswith(pref) for pref in proj["prefixes"]):
            return proj["name"]
    return stem


def normalized_sections(md):
    out, cur = {}, None
    for line in (md or "").splitlines():
        if line.startswith("## "):
            raw = line[3:].strip()
            cur = re.sub(r"^\d+[.、]\s*", "", raw).strip()
            out.setdefault(cur, [])
        elif cur is not None:
            out[cur].append(line)
    return out


def find_section_prefix(secs, prefixes):
    if isinstance(prefixes, str):
        prefixes = (prefixes,)
    for pref in prefixes:
        for title, body in secs.items():
            if title.startswith(pref):
                return body
    return None


def _bullets_summary(lines, limit=220, max_items=2, skip_prefixes=()):
    """Extract top bullets; if a parent bullet ends with ':'/'：' (a group header), expand its indented sub-bullets."""
    raw_lines = list(lines or [])
    expanded = []
    i = 0
    while i < len(raw_lines):
        line = raw_lines[i]
        m = ITEM_RE.match(line)
        if m and not line[:1].isspace():
            body = m.group(1).strip()
            plain_body = _plain(body, limit)
            if plain_body.endswith((":", "：")) and len(plain_body) < 40:
                subs = []
                j = i + 1
                while j < len(raw_lines):
                    nxt = raw_lines[j]
                    if nxt.strip() and not nxt[:1].isspace() and ITEM_RE.match(nxt):
                        break
                    sm = ITEM_RE.match(nxt.strip())
                    if sm and nxt[:1].isspace():
                        subs.append(sm.group(1).strip())
                    j += 1
                if subs:
                    expanded.extend(subs)
                    i = j
                    continue
            expanded.append(body)
        i += 1

    items = []
    for it in expanded or top_items(lines):
        plain = _plain(it, limit)
        if not plain or EMPTY_RE.match(plain) or any(plain.startswith(sp) for sp in skip_prefixes):
            continue
        items.append(plain)
        if len(items) >= max_items:
            break
    joined = "；".join(items)
    return joined if len(joined) <= limit else joined[: limit - 1] + "…"


def discover_ops_anchors(ops_dir):
    """Map canonical project name -> best anchor markdown path (.agy_ops/*.md + registry anchors)."""
    candidates = {}
    if ops_dir and os.path.isdir(ops_dir):
        try:
            names = sorted(os.listdir(ops_dir))
        except OSError:
            names = []
        for fn in names:
            if not fn.endswith(".md") or fn.startswith(".") or ".bak" in fn or "-dryrun" in fn or "-archive" in fn:
                continue
            stem = fn[:-3]
            is_handoff = False
            if stem.startswith("HANDOFF_"):
                stem = stem[len("HANDOFF_"):]
                is_handoff = True
            if stem.lower() in OPS_IGNORE_STEMS or not stem:
                continue
            path = os.path.join(ops_dir, fn)
            head = _read(path, 300)
            is_stub = ("已合并" in head)
            rank = 0 if is_stub else (2 if is_handoff else 1)
            mtime = _mtime(path) or 0.0
            cname = canonical_project_name(stem)
            score = (0 if is_stub else 1, round(mtime, 3), rank)
            prev = candidates.get(cname)
            if prev is None or score > prev[0]:
                candidates[cname] = (score, path)
    for proj in load_project_registry():
        anchor = proj.get("anchor") or ""
        if anchor and os.path.isfile(anchor):
            cname = proj["name"]
            mtime = _mtime(anchor) or 0.0
            score = (1, round(mtime, 3), 2)
            prev = candidates.get(cname)
            if prev is None or score > prev[0]:
                candidates[cname] = (score, anchor)
    return {k: v[1] for k, v in candidates.items()}


def parse_ops_anchor(path, now):
    """Extract board fields and genuine pending owner decisions from an anchor markdown file."""
    md = _read(path)
    if not md.strip():
        return None, []
    secs = normalized_sections(md)
    explicit_board = parse_board(find_section_prefix(secs, (BOARD_HEADER, "给主人看")), now) or {}

    def _board_val(field, filter_empty=False):
        val = (explicit_board.get(field) or "").strip()
        if not val:
            return ""
        if filter_empty and EMPTY_RE.match(val):
            return ""
        return val

    goal = _board_val("goal") or _bullets_summary(find_section_prefix(secs, ("系统罗盘", "目标与基线", "目标与判定", "当前主线")), limit=220, max_items=2)
    now_text = _board_val("now") or _bullets_summary(
        find_section_prefix(secs, ("正在跑", "在途作业")),
        limit=220,
        max_items=2,
        skip_prefixes=("待满足依赖", "当前无在跑", "无在跑"),
    )
    result = _board_val("result") or _bullets_summary(find_section_prefix(secs, ("最新实测", "实测突破", "实测进展", "核心结果", "已证实", "冻结")), limit=220, max_items=2)
    blocker = _board_val("blocker", filter_empty=True) or _bullets_summary(find_section_prefix(secs, ("头号瓶颈",)), limit=220, max_items=1)
    next_text = _board_val("next", filter_empty=True) or _bullets_summary(find_section_prefix(secs, ("下一步", "下一批任务")), limit=220, max_items=2)

    pend_items = []
    pend_lines = find_section_prefix(secs, ("待主人拍板", "需要主人", "待主人决定"))
    if pend_lines is not None:
        raw_pend = "\n".join(pend_lines)
        if not OPS_NO_PENDING_RE.search(raw_pend):
            for it in top_items(pend_lines):
                plain = _plain(it, 140)
                if not plain or EMPTY_RE.match(plain):
                    continue
                if plain.startswith(("红线：", "自主：", "找主人拍板：", "等主人：", "暂停与停线：")):
                    continue
                pend_items.append(plain)
    if not pend_items:
        explicit_owner = _board_val("owner", filter_empty=True)
        if explicit_owner:
            pend_items.append(_plain(explicit_owner, 140))
    if not pend_items:
        policy_lines = find_section_prefix(secs, ("红线与拍板条件", "权限"))
        if policy_lines is not None:
            raw_pol = "\n".join(policy_lines)
            if not OPS_NO_PENDING_RE.search(raw_pol):
                for it in top_items(policy_lines):
                    plain = _plain(it, 140)
                    if plain.startswith(("待拍板", "选项 ", "需要主人：")) and not EMPTY_RE.match(plain.split("：", 1)[-1]):
                        pend_items.append(plain)

    mtime = _mtime(path)
    board_status = _board_val("status")
    board_sk = status_kind(board_status)
    board = {
        "goal": goal,
        "now": now_text or next_text,
        "result": result,
        "next": next_text,
        "blocker": blocker,
        "owner": pend_items[0] if pend_items else "",
        "status": board_status or ("等主人" if pend_items else ("推进中" if now_text else "")),
        "status_kind": "owner" if pend_items else (board_sk or ("active" if now_text else "")),
        "progress": _plain(result or now_text, 120),
        "progress_at": explicit_board.get("progress_at") or mtime,
    }
    if not any((goal, now_text, result, next_text, blocker, pend_items)):
        return None, []
    return board, pend_items


def latest_repo_commit(repo_paths, cache, now):
    """Best-effort latest non-merge commit epoch across local (and cached WSL) project repos."""
    git_cache = cache.setdefault("git", {})
    best_ts = None
    for raw in repo_paths or []:
        p = (raw or "").strip()
        if not p:
            continue
        is_wsl = p.startswith("wsl:")
        path = p[4:] if is_wsl else p
        if not is_wsl and not os.path.isdir(path):
            continue
        ttl = 120 if is_wsl else 45
        hit = git_cache.get(p)
        if isinstance(hit, dict) and (now - (hit.get("checked_at") or 0)) < ttl:
            ts = hit.get("commit_at")
        else:
            ts = None
            cmd = ["git", "-C", path, "log", "-1", "--no-merges", "--format=%ct"]
            if is_wsl:
                q = " ".join("'%s'" % x.replace("'", "'\\''") for x in cmd)
                cmd = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=2", "wsl", q]
            try:
                res = subprocess.run(cmd, capture_output=True, text=True, timeout=2.5)
                if res.returncode == 0 and res.stdout.strip().isdigit():
                    ts = float(res.stdout.strip())
            except (OSError, subprocess.SubprocessError):
                ts = hit.get("commit_at") if isinstance(hit, dict) else None
            git_cache[p] = {"checked_at": now, "commit_at": ts}
        if isinstance(ts, (int, float)) and ts > 0:
            best_ts = ts if best_ts is None else max(best_ts, ts)
    return best_ts


def read_hud_statuses(shared_dir, now):
    path = os.path.join(shared_dir, "hud-status.json")
    try:
        root = json.loads(_read(path) or "{}")
    except ValueError:
        return []
    raw_items = root.get("items") if isinstance(root, dict) else None
    if not isinstance(raw_items, list):
        return []
    live = []
    for it in raw_items:
        if not isinstance(it, dict) or not it.get("id"):
            continue
        exp = it.get("expires_at")
        if isinstance(exp, (int, float)) and not isinstance(exp, bool) and exp <= now:
            continue
        pid = it.get("pid")
        if (it.get("host") or "mac") == "mac" and isinstance(pid, int) and pid > 0 and not _pid_alive(pid):
            continue
        live.append(it)
    return live


def collect_project(name, tools, cache, seen, now, ops_anchor_path=None):
    rounds_dir = os.path.join(tools, "agy-rounds")
    legacy_state_path = os.path.join(rounds_dir, "state", name + ".md")
    run_dir = os.path.join(rounds_dir, "run", name)
    md = _read(legacy_state_path)
    secs = sections(md)
    legacy_board = parse_board(find_section(secs, BOARD_HEADER), now)
    legacy_mtime = _mtime(legacy_state_path) or 0.0

    m = re.search(r"最后更新[：:]\s*(.+)", md)
    updated_text = _plain(m.group(1), 60) if m else ""

    legacy_pend_items = top_items(find_section(secs, "待主人决定"))
    next_items = top_items(find_section(secs, "下一步"))
    wait_items = top_items(find_section(secs, "在等什么"))

    shell_pid = None
    try:
        shell_pid = int(_read(os.path.join(run_dir, "shell.pid")).strip())
    except ValueError:
        pass
    rounds = read_rounds(os.path.join(run_dir, "rounds.jsonl"), cache.setdefault("rounds", {}), now)
    jobs = read_jobs(os.path.join(run_dir, "jobs"), now)
    running = [{"tag": j["tag"], "note": _plain(j["note"], 140), "started_at": j["started_at"]} for j in jobs if j["state"] == "running"]
    lost = [{"tag": j["tag"], "note": _plain(j["note"], 140), "started_at": j["started_at"]} for j in jobs if j["state"] == "lost"]
    last_commit = rounds.get("last_commit") or {}
    cfg = {}
    try:
        cfg = json.loads(_read(os.path.join(run_dir, "config.json")) or "{}")
    except ValueError:
        pass
    project_dir = (cfg.get("project_dir") or "") if isinstance(cfg, dict) else ""
    shell_model = (cfg.get("model") or "") if isinstance(cfg, dict) else ""
    repos = cfg.get("repo") if isinstance(cfg.get("repo"), list) else []

    board = legacy_board
    pend_items = legacy_pend_items
    state_path = legacy_state_path
    state_mtime = legacy_mtime or None
    source_kind = "agy_rounds"
    shell_retired = False
    last_commit_at = last_commit.get("at")

    if ops_anchor_path and os.path.isfile(ops_anchor_path):
        ops_mtime = _mtime(ops_anchor_path) or 0.0
        if ops_mtime >= legacy_mtime or legacy_board is None:
            ops_board, ops_pend = parse_ops_anchor(ops_anchor_path, now)
            if ops_board is not None:
                board = ops_board
                pend_items = ops_pend
                state_path = ops_anchor_path
                state_mtime = ops_mtime
                source_kind = "agy_ops"
                shell_retired = True
                updated_text = time.strftime("%m-%d %H:%M", time.localtime(ops_mtime)) if ops_mtime else updated_text
                git_ts = latest_repo_commit(repos + ([project_dir] if project_dir else []), cache, now)
                if git_ts:
                    last_commit_at = max(last_commit_at or 0, git_ts)
                    if board.get("progress_at") is None or git_ts > board["progress_at"]:
                        board["progress_at"] = git_ts

    oldest = None
    pend_out = []
    for item in pend_items:
        key = pending_key(name, item)
        first = seen.get(key, {}).get("first")
        if not isinstance(first, (int, float)):
            first = now
        seen[key] = {"first": first, "last": now}
        oldest = first if oldest is None else min(oldest, first)
        pend_out.append(_plain(item, 120))

    return {
        "name": name,
        "state_path": state_path,
        "state_mtime": state_mtime,
        "updated_text": updated_text,
        "source_kind": source_kind,
        "shell_retired": shell_retired,
        "board": board,
        "board_missing": board is None,
        "fallback_next": _plain(next_items[0], 200) if next_items else "",
        "fallback_waiting": _plain(wait_items[0], 200) if wait_items else "",
        "pending_count": len(pend_out),
        "pending_items": pend_out[:5],
        "pending_since": oldest,
        "cost_today_usd": rounds.get("cost_today_usd", 0.0),
        "rounds_today": rounds.get("rounds_today", 0),
        "latest_round": rounds.get("latest"),
        "last_commit_at": last_commit_at,
        "last_commit_round": last_commit.get("round"),
        "rounds_without_commit": rounds.get("rounds_without_commit", 0),
        "shell_alive": _pid_alive(shell_pid),
        "shell_pid": shell_pid,
        "jobs_running": running,
        "jobs_lost": lost,
        "jobs": jobs,
        "project_dir": project_dir,
        "shell_model": shell_model,
        "repo": repo_of(project_dir) or name,
    }


# ---------------------------------------------------------------- lanes (projects -> parallel lanes)

RUNNING_STATES = {"working", "running", "thinking", "in_progress", "in-progress"}
WAITING_STATES = {"waiting", "waiting_for_input", "needs_input", "permission", "approval", "blocked", "paused"}
SETTLED_WORKER = {"succeeded", "failed", "abandoned", "stopped", "cancelled", "done", "completed"}
LANE_PATH_RES = (re.compile(r"(/mnt/wsl/[^/\s'\"]+/work/[^/\s'\"]+)"),
                 re.compile(r"(/(?:home/[^/\s]+|Users/[^/\s]+|Volumes/remote)/orca/workspaces/[^/\s'\"]+/[^/\s'\"]+)"))
BOT_PROJECT = "Orca 机器人"
OTHER_WSL = "WSL 其他"


def repo_of(path):
    m = re.search(r"/orca/workspaces/([^/]+)/", (path or "") + "/")
    return m.group(1) if m else ""


def pkey(name):
    canon = canonical_project_name(name)
    tok = _compact_token(canon)
    for proj in load_project_registry():
        if tok in proj["tokens"]:
            return re.sub(r"[^a-z0-9]", "", proj["key"].lower()) or tok
    return re.sub(r"[^a-z0-9]", "", canon.lower())


def model_label(agent="", model=""):
    """Plain model family names for the card header (no internal ids)."""
    t = ("%s %s" % (agent or "", model or "")).lower()
    for needle, label in (("opus", "Opus"), ("sonnet", "Sonnet"), ("haiku", "Haiku"), ("fable", "Fable"),
                          ("astra", "Astra"), ("sol", "Sol"), ("deepseek", "DeepSeek"), ("dsh", "DeepSeek"),
                          ("grok", "Grok"), ("gemini", "Gemini"), ("hydrogen", "Gemini"), ("antigravity", "Gemini"),
                          ("agy", "Gemini"), ("gpt", "GPT"), ("codex", "GPT"), ("claude", "Claude")):
        if needle in t:
            return label
    return ""


def job_model(cmd):
    toks = [str(x) for x in cmd or []]
    joined = " ".join(toks).lower()
    model = ""
    for i, tok in enumerate(toks):
        if tok in ("-m", "--model") and i + 1 < len(toks):
            model = toks[i + 1]
            break
        if tok.startswith("--model="):
            model = tok.split("=", 1)[1]
            break
    for name in ("codex", "claude", "dsh", "grok", "agy"):
        if re.search(r"(^|[/\s])%s(\s|$)" % name, joined):
            return name, model
    return "", model


def job_title(job):
    note = _plain(job.get("note") or "", 400)
    if note:
        head = re.split(r"[：:]\s*(?:读|看|查看)|，(?:读|看|查看|结果见)|；完成后", note)[0]
        head = re.sub(r"(完成|跑完|结束)$", "", head.strip()).strip()
        if head:
            return head[:70]
    return job.get("tag") or "?"


def lane_paths_in(text):
    found = []
    for rx in LANE_PATH_RES:
        for m in rx.finditer(text or ""):
            if m.group(1) not in found:
                found.append(m.group(1))
    return found


def log_head_tail(path, head=4096, tail=4096):
    try:
        with open(path, "rb") as f:
            a = f.read(head)
            f.seek(0, 2)
            size = f.tell()
            b = b""
            if size > head:
                f.seek(max(head, size - tail))
                b = f.read()
        return (a + b"\n" + b).decode("utf-8", "replace")
    except OSError:
        return ""


def swarm_info(cmd):
    toks = [str(x) for x in cmd or []]
    if not any("multipool_swarm" in t for t in toks):
        return None
    sdir = None
    for i, t in enumerate(toks):
        if t == "--dir" and i + 1 < len(toks):
            sdir = toks[i + 1]
        elif t.startswith("--dir="):
            sdir = t.split("=", 1)[1]
    if not sdir:
        return {"dir": "", "members": [], "status": "", "goal": ""}
    try:
        st = json.loads(_read(os.path.join(sdir, "state.json")) or "{}")
    except ValueError:
        st = {}
    try:
        spec = json.loads(_read(os.path.join(sdir, "spec.json")) or "{}")
    except ValueError:
        spec = {}
    members = []
    for name, m in sorted((st.get("members") or {}).items()):
        if isinstance(m, dict):
            members.append({"name": name, "model": m.get("model") or m.get("pool") or "", "provider": m.get("provider") or ""})
    return {"dir": sdir, "members": members, "status": st.get("status") or "", "turns": st.get("turns_total"),
            "goal": _plain(spec.get("goal") if isinstance(spec, dict) else "", 600), "reason": st.get("reason") or ""}


def new_lane(**kw):
    lane = {"id": "", "kind": "", "host": "mac", "name": "", "subtitle": "", "agents": [], "doing": "",
            "started_at": None, "last_activity_at": None, "status": "idle", "status_text": "", "detail": {}}
    lane.update(kw)
    return lane


def worktree_lane(wt, host, workers_by_path, shells_by_dir, now):
    path = wt.get("path") or ""
    agents = [a for a in (wt.get("agents") or []) if isinstance(a, dict)]
    states = [(a.get("state") or "").lower() for a in agents]
    status_ws = (wt.get("workspaceStatus") or "").lower()
    workers = workers_by_path.get(path, [])
    agent_labels = []
    for a in agents:
        if (a.get("state") or "").lower() in RUNNING_STATES:
            agent_labels.append(model_label(a.get("agentType") or "") or (a.get("agentType") or "agent"))
    for w in workers:
        lbl = model_label(w.get("agent") or "")
        if lbl:
            # a worker names the exact model; replace one generic family label of the same agent type
            for generic in ("Claude", "GPT"):
                if generic in agent_labels and model_label((w.get("agent") or "").split("/")[0]) == generic:
                    agent_labels.remove(generic)
                    break
            agent_labels.append(lbl)
    shell = shells_by_dir.get(path)
    if any(s in RUNNING_STATES for s in states) or any((w.get("state") or "") not in SETTLED_WORKER for w in workers):
        status, text = "running", "跑着"
    elif any(s in WAITING_STATES for s in states):
        status, text = "waiting", "等输入"
    elif shell is not None:
        status, text = "waiting", "等下一轮唤醒"
    elif status_ws == "in-review" or (wt.get("unread") and agents):
        status, text = "review", "完成待验收"
    else:
        status, text = "idle", "空闲"
    last_msg = ""
    for a in sorted(agents, key=lambda a: -(a.get("updatedAt") or 0)):
        if a.get("lastAssistantMessage"):
            last_msg = a["lastAssistantMessage"]
            break
    name = wt.get("displayName") or os.path.basename(path)
    if shell is not None:
        name = "轮次外壳（agy）· " + name
        agent_labels = agent_labels or [model_label("agy", shell.get("shell_model") or "") or "Gemini"]
    created = wt.get("createdAt")
    last = wt.get("lastActivityAt") or wt.get("lastOutputAt")
    branch = (wt.get("branch") or "").replace("refs/heads/", "")
    return new_lane(
        id="wt:%s:%s" % (host, path), kind="shell" if shell is not None else "worktree", host=host, name=_plain(name, 80),
        subtitle=branch, agents=agent_labels,
        doing=_plain(wt.get("comment") or last_msg or ((wt.get("preview") or "").strip().splitlines() or [""])[-1], 160),
        started_at=created / 1000.0 if isinstance(created, (int, float)) and created > 1e11 else created,
        last_activity_at=last / 1000.0 if isinstance(last, (int, float)) and last > 1e11 else last,
        status=status, status_text=text,
        detail={
            "path": path, "branch": branch, "comment": wt.get("comment") or "", "worktree_id": wt.get("worktreeId") or "",
            "workspace_status": status_ws, "unread": bool(wt.get("unread")),
            "linked": [x for x in (wt.get("linkedItems") or [])][:5],
            "agents": [{"type": a.get("agentType") or "", "state": a.get("state") or "", "title": a.get("conversationName") or a.get("taskTitle") or "",
                        "prompt": (a.get("prompt") or "")[:3000], "last_message": (a.get("lastAssistantMessage") or "")[:3000]} for a in agents[:4]],
            "workers": [{"dispatch": w.get("dispatchId"), "task": w.get("taskId"), "agent": w.get("agent"), "state": w.get("state"),
                         "liveness": w.get("liveness")} for w in workers[:6]],
            "preview": "\n".join((wt.get("preview") or "").splitlines()[-30:]),
            "environment": "wsl" if host == "wsl" else "",
        })


def job_lane(proj, job, wsl_lane, now):
    agent, model = job_model(job["cmd"])
    sw = swarm_info(job["cmd"])
    agents = []
    if sw:
        agents = [model_label(m["provider"], m["model"]) or m["provider"] or m["name"] for m in sw["members"]]
    elif agent:
        agents = [model_label(agent, model) or agent]
    if wsl_lane and not agents:
        agents = [model_label(a.get("agent"), a.get("model")) for a in wsl_lane.get("agents") or []]
    state = job["state"]
    status, text = {"running": ("running", "跑着"), "done": ("review", "完成待验收"),
                    "failed": ("failed", "失败（rc=%s）" % job.get("rc")), "lost": ("failed", "进程已退出，没写结果")}[state]
    if sw and state == "running" and sw.get("status") and sw["status"].upper() != "RUNNING":
        text = "跑着 · 蜂群 " + sw["status"]
    doing = ""
    log_text = ""
    if job.get("log"):
        log_text = log_head_tail(job["log"], 0, 2048)
        lines = [l.strip() for l in log_text.splitlines() if l.strip()]
        doing = _plain(lines[-1], 160) if lines else ""
    if sw and sw.get("goal") and not doing:
        doing = sw["goal"][:160]
    detail = {"tag": job["tag"], "note": job["note"], "cmd": " ".join(str(x) for x in job["cmd"]), "cwd": job["cwd"],
              "log": job["log"], "rc": job.get("rc"), "pid": job.get("pid"), "ended_at": job.get("ended_at"),
              "artifacts": artifact_candidates(job["note"], job["cwd"]), "swarm": sw, "project_shell": proj}
    if wsl_lane:
        detail["wsl_lane"] = wsl_lane
    return new_lane(id="job:%s:%s" % (proj, job["tag"]), kind="swarm" if sw else "job", host="mac",
                    name=job_title(job), subtitle=job["tag"], agents=[a for a in agents if a], doing=doing,
                    started_at=job["started_at"], last_activity_at=job.get("ended_at") or _mtime(job["log"]) if job.get("log") else job.get("ended_at"),
                    status=status, status_text=text, detail=detail)


def artifact_candidates(note, cwd):
    out = []
    for m in re.finditer(r"(/[^\s`'\"，。；：）)]+\.(?:md|json|jsonl|log|txt|csv|tar\.gz|html|pdf|png))", note or ""):
        if m.group(1) not in out:
            out.append(m.group(1))
    for m in re.finditer(r"(?<![/\w])([\w.-]+\.(?:md|json|jsonl|csv|html))", note or ""):
        cand = os.path.join(cwd or "", m.group(1)) if cwd else ""
        if cand and cand not in out:
            out.append(cand)
    return out[:8]


GENERIC_TOKENS = {"be", "fe", "wave", "dev", "work", "lane", "fix", "run", "tmp", "v1", "v2", "r1", "r2", "r3"}


def name_tokens(name):
    toks = set()
    for t in re.split(r"[^a-z0-9]+", (name or "").lower()):
        t = re.sub(r"^(wave|w)(\d+)$", r"w\2", t)
        if len(t) >= 2 and t not in GENERIC_TOKENS and not re.fullmatch(r"\d{3,}", t):
            toks.add(t)
    return toks


def fuzzy_lane(tag, candidates):
    """Match a job tag like 'wave85-e5-2-olmoe-r2' to a WSL dir like 'be-w85-e5-olmoe-1123' (>=2 distinctive tokens)."""
    jt = name_tokens(tag)
    best, best_n = None, 1
    for path, lane in candidates.items():
        n = len(jt & name_tokens(os.path.basename(path)))
        if n > best_n:
            best, best_n = path, n
    return best


def wsl_lane_row(lane, project_hint=""):
    agents = [model_label(a.get("agent"), a.get("model")) for a in lane.get("agents") or []]
    kinds = "、".join("%s×%d" % (k["name"], k["count"]) for k in (lane.get("kinds") or [])[:4])
    return new_lane(id="wsl:" + lane.get("path", ""), kind="wsl", host="wsl", name=lane.get("name") or lane.get("path"),
                    subtitle=lane.get("path") or "", agents=[a for a in agents if a],
                    doing="%d 个工作进程（%s），CPU %.0f%%，内存 %.1f GB" % (lane.get("proc_count", 0), kinds or "—",
                                                               lane.get("cpu_pct") or 0, (lane.get("rss_mb") or 0) / 1024.0),
                    started_at=lane.get("started_at"), last_activity_at=None,
                    status="running" if lane.get("proc_count") else "idle", status_text="跑着" if lane.get("proc_count") else "空闲",
                    detail={"wsl_lane": lane, "path": lane.get("path")})


def build_board(agy_projects, inputs, now):
    """Group every parallel lane under a project. Inputs come from VibeDeck (already-fetched Orca/WSL JSON)."""
    projects = {}
    order = []

    def proj(name, display=None):
        k = pkey(name) or pkey(display) or "other"
        if k not in projects:
            projects[k] = {"key": k, "name": display or name, "repo": name, "lanes": [], "shell": None}
            order.append(k)
        return projects[k]

    shells_by_dir = {}
    for ap in agy_projects:
        p = proj(ap.get("repo") or ap["name"], ap["name"])
        p["name"] = ap["name"]
        p["shell"] = ap
        if ap.get("project_dir"):
            shells_by_dir[ap["project_dir"]] = ap

    # Orca workers by workspace path ("<repoId>::<path>" or a folder id)
    def workers_index(rows):
        idx = {}
        for w in rows or []:
            if not isinstance(w, dict) or (w.get("state") or "") in SETTLED_WORKER:
                continue
            ws = w.get("workspace") or ""
            path = ws.split("::", 1)[1] if "::" in ws else ws
            idx.setdefault(path, []).append(w)
        return idx

    consumed_wsl = set()
    wsl_lanes = {}
    for l in inputs.get("wsl_lanes") or []:
        if isinstance(l, dict) and l.get("path"):
            kinds = [{"name": k[0], "count": k[1]} if isinstance(k, list) else k for k in l.get("kinds") or []]
            wsl_lanes[l["path"]] = dict(l, kinds=kinds)

    for host, wts, wks in (("mac", inputs.get("mac_worktrees"), inputs.get("mac_workers")),
                           ("wsl", inputs.get("wsl_worktrees"), inputs.get("wsl_workers"))):
        widx = workers_index(wks)
        for wt in wts or []:
            if not isinstance(wt, dict) or wt.get("isArchived"):
                continue
            agents = wt.get("agents") or []
            working = any((a.get("state") or "").lower() in RUNNING_STATES | WAITING_STATES for a in agents if isinstance(a, dict))
            if (wt.get("workspaceStatus") or "") == "completed" and not working and not widx.get(wt.get("path") or ""):
                continue
            path = wt.get("path") or ""
            repo = wt.get("repo") or ""
            if not repo or "/.orca/bots/" in path:
                repo = BOT_PROJECT if "/.orca/bots/" in path else (repo_of(path) or "其他")
            # an agy shell's worktree belongs to the shell's project even if Orca files it under the repo
            target = proj(repo)
            lane = worktree_lane(wt, host, widx, shells_by_dir, now)
            if host == "wsl" and path in wsl_lanes:
                lane["detail"]["wsl_lane"] = wsl_lanes[path]
                consumed_wsl.add(path)
            if lane["status"] == "idle":
                for a in lane["detail"]["agents"]:
                    a["prompt"] = a["prompt"][:300]
                    a["last_message"] = a["last_message"][:300]
                lane["detail"]["preview"] = ""
            target["lanes"].append(lane)

    # agy background jobs: running, lost, or finished after the shell's latest round started (not yet reviewed)
    for ap in agy_projects:
        p = projects[pkey(ap.get("repo") or ap["name"])]
        latest = ap.get("latest_round") or {}
        latest_end = latest.get("end") or 0
        jobs = ap.get("jobs") or []
        newest_by_stem = {}
        for j in jobs:
            st = job_stem(j["tag"])
            if (j["started_at"] or 0) > (newest_by_stem.get(st, {}).get("started_at") or 0):
                newest_by_stem[st] = j
        for j in jobs:
            age_ref = j.get("ended_at") or j["started_at"] or 0
            if j["state"] in ("done", "failed"):
                if not j.get("ended_at") or j["ended_at"] < latest_end or now - j["ended_at"] > JOB_RECENT_S:
                    continue  # the shell already had a round after it finished
            if j["state"] in ("failed", "lost"):
                newer = newest_by_stem.get(job_stem(j["tag"]))
                if newer is not None and newer is not j and (newer["started_at"] or 0) >= (j["started_at"] or 0):
                    continue  # superseded by a retry
                if now - age_ref > JOB_RECENT_S:
                    continue
            wl = None
            if j.get("log"):
                for lp in lane_paths_in(log_head_tail(j["log"])):
                    if lp in wsl_lanes and lp not in consumed_wsl:
                        wl = wsl_lanes[lp]
                        consumed_wsl.add(lp)
                        break
            if wl is None and j["state"] == "running":
                lp = fuzzy_lane(j["tag"], {k: v for k, v in wsl_lanes.items() if k not in consumed_wsl})
                if lp:
                    wl = wsl_lanes[lp]
                    consumed_wsl.add(lp)
            p["lanes"].append(job_lane(ap["name"], j, wl, now))

    # WSL work directories not already shown as a worktree or a job
    for path, lane in wsl_lanes.items():
        if path in consumed_wsl:
            continue
        repo = repo_of(path)
        if not repo:
            root = os.path.basename(lane.get("root") or "")
            stem = pkey(re.sub(r"[-_](dev|work|tmp)$", "", root))
            repo = next((k for k in order if stem and (k.startswith(stem) or stem.startswith(k))), "") or OTHER_WSL
            target = projects[repo] if repo in projects else proj(repo)
        else:
            target = proj(repo)
        target["lanes"].append(wsl_lane_row(lane))

    for run in inputs.get("sched_runs") or []:
        if not isinstance(run, dict):
            continue
        stem = pkey(re.sub(r"[-_](be|fe|eval)$", "", run.get("project") or ""))
        key = next((k for k in order if stem and (k.startswith(stem) or stem.startswith(k))), "")
        target = projects[key] if key else proj(run.get("project") or "sched")
        target["lanes"].append(new_lane(id="sched:" + str(run.get("id")), kind="sched", host="wsl",
                                        name=_plain(run.get("title") or run.get("id"), 80), subtitle="调度器",
                                        agents=[model_label(run.get("agent"), run.get("model")) or run.get("agent") or ""],
                                        doing=_plain(run.get("child_step") or "", 160), started_at=run.get("started_at"),
                                        status="running", status_text="跑着", detail={"sched": run}))

    # Agent-reported live lanes from hud-status.json (vibe-report status / done --lane)
    status_labels = {"running": "跑着", "waiting": "等输入", "blocked": "卡住", "done": "已完成"}
    for rep in inputs.get("agent_statuses") or []:
        if not isinstance(rep, dict) or not rep.get("id"):
            continue
        rproj = canonical_project_name(rep.get("project") or "General")
        target = proj(rproj, rproj)
        st = (rep.get("state") or "running").lower()
        if st not in status_labels:
            st = "running"
        tinfo = rep.get("target") if isinstance(rep.get("target"), dict) else {}
        agents = [x for x in (rep.get("model") or rep.get("source") or "",) if x]
        arts = [rep["file_path"]] if rep.get("file_path") else []
        target["lanes"].append(new_lane(
            id="report:" + str(rep["id"]),
            kind="agent_report",
            host=(rep.get("host") or "mac").lower(),
            name=_plain(rep.get("lane") or "main", 80),
            subtitle=_plain(rep.get("progress") or "", 60),
            agents=agents,
            doing=_plain(rep.get("summary") or "", 160),
            started_at=rep.get("created_at"),
            last_activity_at=rep.get("updated_at"),
            status=st,
            status_text=status_labels.get(st, st),
            detail={
                "path": tinfo.get("cwd") or rep.get("cwd") or "",
                "cwd": rep.get("cwd") or "",
                "worktree_id": tinfo.get("worktree_id") or "",
                "pane_key": tinfo.get("pane_key") or "",
                "terminal_handle": tinfo.get("terminal_handle") or "",
                "environment": tinfo.get("environment") or "",
                "artifacts": arts,
                "note": rep.get("summary") or "",
            },
        ))

    out = []
    rank = {"running": 0, "waiting": 1, "review": 2, "failed": 3, "done": 3, "idle": 4}
    for k in order:
        p = projects[k]
        lanes = p["lanes"]
        lanes.sort(key=lambda l: (rank.get(l["status"], 9), -(l["started_at"] or 0)))
        mix = {}
        active_agents = 0
        for l in lanes:
            if l["status"] != "running":
                continue
            for a in l["agents"]:
                mix[a] = mix.get(a, 0) + 1
                active_agents += 1
        shell = p["shell"] or {}
        board = shell.get("board") or {}
        counts = {s: sum(1 for l in lanes if l["status"] == s) for s in ("running", "waiting", "review", "failed", "idle")}
        # Combine anchor status with live lane reality when sourced from .agy_ops
        if shell.get("source_kind") == "agy_ops":
            if shell.get("pending_count"):
                kind = "owner"
            elif counts["running"]:
                kind = "active"
            elif counts["failed"]:
                kind = "blocked"
            elif counts["review"] or counts["waiting"] or board.get("status_kind") == "active":
                kind = "waiting"
            else:
                kind = "idle"
        else:
            kind = board.get("status_kind") or ""
            if not kind:
                if shell.get("pending_count"):
                    kind = "owner"
                elif counts["failed"]:
                    kind = "blocked"
                elif counts["running"]:
                    kind = "active"
                elif counts["review"] or counts["waiting"]:
                    kind = "waiting"
                else:
                    kind = "idle"
        if not lanes and not shell:
            continue
        out.append({
            "key": k, "name": p["name"], "repo": p["repo"], "status_kind": kind,
            "worktree_count": sum(1 for l in lanes if l["kind"] in ("worktree", "shell")),
            "lane_count": len(lanes), "active_agents": active_agents,
            "model_mix": [{"name": m, "count": n} for m, n in sorted(mix.items(), key=lambda x: (-x[1], x[0]))],
            "counts": counts, "lanes": lanes, "shell": shell or None,
        })
    out.sort(key=lambda p: (0 if p["shell"] else 1, -p["counts"]["running"], -p["lane_count"], p["name"]))
    return out


# ---------------------------------------------------------------- lane detail (on click)

def tail_lines(path, n=30, max_bytes=65536):
    try:
        with open(path, "rb") as f:
            f.seek(0, 2)
            size = f.tell()
            f.seek(max(0, size - max_bytes))
            data = f.read().decode("utf-8", "replace")
    except OSError:
        return ""
    return "\n".join(data.splitlines()[-n:])


def lane_detail(ref, ssh_host="wsl"):
    """Expensive bits fetched only when a lane is opened: log tail, git branch/commits, artifact existence."""
    out = {}
    log = ref.get("log")
    if log:
        out["log_tail"] = tail_lines(log, 30)
    path = ref.get("path") or ref.get("cwd") or ""
    if path:
        cmd = ["git", "-C", path, "log", "-5", "--date=format:%m-%d %H:%M", "--format=%h %ad %s"]
        bcmd = ["git", "-C", path, "rev-parse", "--abbrev-ref", "HEAD"]
        if ref.get("host") == "wsl":
            q = lambda c: " ".join("'%s'" % x.replace("'", "'\\''") for x in c)
            cmd = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=4", ssh_host, q(cmd)]
            bcmd = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=4", ssh_host, q(bcmd)]
        try:
            out["commits"] = subprocess.run(cmd, capture_output=True, text=True, timeout=6).stdout.strip().splitlines()
            out["branch"] = subprocess.run(bcmd, capture_output=True, text=True, timeout=6).stdout.strip()
        except (OSError, subprocess.SubprocessError):
            pass
    arts = []
    for a in ref.get("artifacts") or []:
        if ref.get("host") != "wsl" and os.path.exists(a):
            arts.append({"path": a, "mtime": _mtime(a)})
    sdir = ref.get("swarm_dir")
    if sdir:
        adir = os.path.join(sdir, "artifacts")
        try:
            names = sorted(os.listdir(adir), key=lambda n: -(_mtime(os.path.join(adir, n)) or 0))[:8]
            arts += [{"path": os.path.join(adir, n), "mtime": _mtime(os.path.join(adir, n))} for n in names]
        except OSError:
            pass
        board = os.path.join(sdir, "board.jsonl")
        if os.path.exists(board):
            out["board_tail"] = tail_lines(board, 12)
    out["artifacts"] = arts
    dispatch = ref.get("dispatch")
    if dispatch:
        try:
            r = subprocess.run(["orca", "orchestration", "worker-show", "--dispatch", dispatch, "--json", "--full"],
                               capture_output=True, text=True, timeout=6)
            out["worker"] = json.loads(r.stdout).get("result")
        except (OSError, subprocess.SubprocessError, ValueError):
            pass
    return out


def project_names(tools):
    state_dir = os.path.join(tools, "agy-rounds", "state")
    try:
        names = os.listdir(state_dir)
    except OSError:
        return []
    out = []
    for n in names:
        if not n.endswith(".md"):
            continue
        stem = n[:-3]
        if "." in stem or stem.endswith("-archive") or stem.endswith("-dryrun"):
            continue
        out.append(stem)
    return sorted(out)


def qq_bridge(qq_dir, now, ps_text=None):
    if ps_text is None:
        try:
            ps_text = subprocess.run(["/bin/ps", "-axo", "pid=,etime=,command="], capture_output=True,
                                     text=True, timeout=3).stdout
        except (OSError, subprocess.SubprocessError):
            ps_text = ""
    marker = os.path.join(os.path.basename(qq_dir.rstrip("/")), "bridge.mjs")
    pid = None
    for line in ps_text.splitlines():
        if marker in line and "node" in line:
            try:
                pid = int(line.split()[0])
            except (ValueError, IndexError):
                pass
            break
    outbox = os.path.join(qq_dir, "outbox")
    files = []
    try:
        for e in os.scandir(outbox):
            if e.is_file() and not e.name.startswith("."):
                files.append(e.stat().st_mtime)
    except OSError:
        pass
    oldest_age = (now - min(files)) if files else None
    stuck = sum(1 for t in files if now - t > OUTBOX_STUCK_S)
    return {
        "present": os.path.isdir(qq_dir),
        "alive": pid is not None,
        "pid": pid,
        "outbox_count": len(files),
        "outbox_stuck": stuck,
        "outbox_oldest_age_s": round(oldest_age, 1) if oldest_age is not None else None,
        "last_inbound_at": _mtime(os.path.join(qq_dir, "last-inbound.json")),
    }


def load_cache(path):
    try:
        data = json.loads(_read(path) or "{}")
        return data if isinstance(data, dict) else {}
    except ValueError:
        return {}


def save_cache(path, data):
    try:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        tmp = path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False)
        os.replace(tmp, path)
    except OSError:
        pass


def collect(tools=DEFAULT_TOOLS, qq_dir=DEFAULT_QQ, cache_path=DEFAULT_CACHE, now=None, ps_text=None, inputs=None, ops_dir=DEFAULT_OPS, shared_dir=DEFAULT_SHARED):
    now = time.time() if now is None else now
    cache = load_cache(cache_path)
    seen = cache.get("seen") if isinstance(cache.get("seen"), dict) else {}
    ops_anchors = discover_ops_anchors(ops_dir) if ops_dir else {}
    legacy_names = project_names(tools)
    all_names = sorted(set(legacy_names) | set(ops_anchors.keys()))
    projects = [collect_project(n, tools, cache, seen, now, ops_anchor_path=ops_anchors.get(n)) for n in all_names]
    cache["seen"] = {k: v for k, v in seen.items() if isinstance(v, dict) and now - v.get("last", 0) <= PRUNE_SEEN_S}
    save_cache(cache_path, cache)
    merged_inputs = dict(inputs or {})
    if shared_dir and "agent_statuses" not in merged_inputs:
        merged_inputs["agent_statuses"] = read_hud_statuses(shared_dir, now)
    board = build_board(projects, merged_inputs, now)
    for p in projects:
        p.pop("jobs", None)  # summarised as lanes; keep the payload small
    return {
        "generated_at": now,
        "tools_present": os.path.isdir(os.path.join(tools, "agy-rounds")) or bool(ops_anchors),
        "projects": projects,
        "board": board,
        "qq": qq_bridge(qq_dir, now, ps_text),
    }


# ---------------------------------------------------------------- self-test

def selftest():
    import tempfile
    now = time.mktime((2026, 11, 23, 18, 0, 0, 0, 0, -1))
    iso = lambda h, m, d=23: time.strftime("%Y-%m-%dT%H:%M:%S", time.localtime(time.mktime((2026, 11, d, h, m, 0, 0, 0, -1)))) + "+09:00"
    saved_cfg_env = os.environ.get("VIBEDECK_PROJECTS_CONFIG")
    with tempfile.TemporaryDirectory() as tmp:
        os.environ["VIBEDECK_PROJECTS_CONFIG"] = os.path.join(tmp, "missing-projects.json")
        tools = os.path.join(tmp, "tools")
        st = os.path.join(tools, "agy-rounds", "state")
        os.makedirs(st)
        with open(os.path.join(st, "Alpha.md"), "w", encoding="utf-8") as f:
            f.write("# Alpha\n\n最后更新：第 12 轮 2026-11-23 17:11 JST\n\n## 主线看板（给主人看）\n"
                    "- 主线目标：证明 **删除** 无损\n- 现在在推：跑 `dev_v3`\n- 最近结果：没过，差 0.3pp\n"
                    "- 下一步：收结果\n- 卡点：无\n- 需要主人：无\n- 状态：等结果\n"
                    "- 最后实质进展：11月23日 13:40 中性模板修好\n\n## 下一步\n1. 收件\n\n## 待主人决定\n- 暂无（已批复）\n")
        with open(os.path.join(st, "Beta.md"), "w", encoding="utf-8") as f:
            f.write("# Beta\n\n## 下一步\n- 等主人拍板后推送\n  - 子项不算\n\n## 在等什么\n- 主人回复\n\n"
                    "## 待主人决定\n1. **封板分支处置**：\n   - 选项 A\n   - 选项 B\n2. 是否开新阶段\n")
        with open(os.path.join(st, "Gamma.md"), "w", encoding="utf-8") as f:
            f.write("## 待主人决定\n（已清空：第 1136 轮已收批复）\n")
        for junk in ("Alpha-archive.md", "Beta.seed.md", "Alpha.md.bak-1"):
            open(os.path.join(st, junk), "w").close()
        run = os.path.join(tools, "agy-rounds", "run", "Alpha")
        os.makedirs(os.path.join(run, "jobs"))
        rounds = [
            {"round": 9, "start": iso(9, 0, 22), "end": iso(9, 5, 22), "cost_usd": 5.0, "deliverables": [{"commits": 2}]},
            {"round": 10, "start": iso(1, 0), "end": iso(1, 5), "cost_usd": 0.5, "deliverables": [{"commits": 0}]},
            {"round": 11, "start": iso(13, 30), "end": iso(13, 40), "cost_usd": 0.25, "deliverables": [{"commits": 1}, {"commits": 2}]},
            {"round": 99, "start": iso(14, 0), "dry_run": True, "cost_usd": 9.0},
            {"round": 12, "start": iso(17, 10), "end": iso(17, 11), "cost_usd": 0.125, "status": "SUCCESS", "deliverables": [{"commits": 0}]},
        ]
        with open(os.path.join(run, "rounds.jsonl"), "w") as f:
            f.write("\n".join(json.dumps(r) for r in rounds) + "\nnot json\n")
        with open(os.path.join(run, "shell.pid"), "w") as f:
            f.write(str(os.getpid()))
        jobs = {"inbox-watch": {"status": "running", "pid": os.getpid()},
                "alive": {"status": "running", "pid": 999999, "child_pid": os.getpid(), "note": "跑 **扫参**", "started": iso(16, 0)},
                "dead": {"status": "running", "pid": 999998, "child_pid": 999997, "started": iso(7, 0)},
                "old": {"status": "done", "pid": os.getpid()}}
        for tag, job in jobs.items():
            job["tag"] = tag
            with open(os.path.join(run, "jobs", tag + ".json"), "w") as f:
                json.dump(job, f)
        qq = os.path.join(tmp, "orca-bot-qq-bridge")
        os.makedirs(os.path.join(qq, "outbox"))
        for i, age in enumerate((30, 200, 400)):
            p = os.path.join(qq, "outbox", "m%d.json" % i)
            open(p, "w").close()
            os.utime(p, (now - age, now - age))
        ps = "  1 01:00 /sbin/launchd\n 4242 02:25:47 /opt/homebrew/bin/node %s/bridge.mjs --notify-ready\n" % qq
        cache = os.path.join(tmp, "cache", "c.json")

        out = collect(tools, qq, cache, now=now, ps_text=ps, ops_dir=None, shared_dir=None)
        names = [p["name"] for p in out["projects"]]
        assert names == ["Alpha", "Beta", "Gamma"], names
        a, b, g = out["projects"]
        assert a["board"]["goal"] == "证明 删除 无损", a["board"]
        assert a["board"]["now"] == "跑 dev_v3"
        assert a["board"]["status_kind"] == "waiting"
        assert abs(a["board"]["progress_at"] - time.mktime((2026, 11, 23, 13, 40, 0, 0, 0, -1))) < 1
        assert not a["board_missing"] and a["pending_count"] == 0
        assert a["updated_text"].startswith("第 12 轮")
        assert abs(a["cost_today_usd"] - 0.875) < 1e-9, a["cost_today_usd"]  # 0.5 + 0.25 + 0.125, not yesterday, not dry-run
        assert a["rounds_today"] == 3
        assert a["last_commit_round"] == 11 and a["rounds_without_commit"] == 1
        assert a["latest_round"]["round"] == 12 and a["latest_round"]["status"] == "SUCCESS"
        assert a["shell_alive"] is True
        assert [j["tag"] for j in a["jobs_running"]] == ["alive"] and a["jobs_running"][0]["note"] == "跑 扫参"
        assert [j["tag"] for j in a["jobs_lost"]] == ["dead"]
        assert b["board_missing"] and b["fallback_next"] == "等主人拍板后推送" and b["fallback_waiting"] == "主人回复"
        assert b["pending_count"] == 2, b["pending_items"]
        assert b["pending_items"][0].startswith("封板分支处置"), b["pending_items"]
        assert b["pending_since"] == now and b["cost_today_usd"] == 0 and b["shell_alive"] is False
        assert g["pending_count"] == 0
        q = out["qq"]
        assert q["alive"] and q["pid"] == 4242 and q["outbox_count"] == 3 and q["outbox_stuck"] == 2
        assert abs(q["outbox_oldest_age_s"] - 400) < 1

        # Second pass an hour later: pending age persists, rounds come from cache, gone items are pruned later.
        out2 = collect(tools, qq, cache, now=now + 3600, ps_text="", ops_dir=None, shared_dir=None)
        b2 = out2["projects"][1]
        assert b2["pending_since"] == now, b2["pending_since"]
        assert out2["qq"]["alive"] is False
        c = load_cache(cache)
        assert len(c["seen"]) == 2 and len(c["rounds"]) == 1
        out3 = collect(tools, qq, cache, now=now + PRUNE_SEEN_S + 7200, ps_text="", ops_dir=None, shared_dir=None)
        assert out3["projects"][1]["pending_since"] == now  # still listed -> still the first-seen time

        # .agy_ops anchor override + hud-status.json + job_stem timestamp retry matching
        ops_dir = os.path.join(tmp, "ops")
        shared_dir = os.path.join(tmp, "shared")
        os.makedirs(ops_dir)
        os.makedirs(shared_dir)
        with open(os.path.join(ops_dir, "Alpha.md"), "w", encoding="utf-8") as f:
            f.write("# Alpha 已合并\n\n本文件已合并至唯一项目锚点。\n")
        with open(os.path.join(ops_dir, "HANDOFF_Alpha.md"), "w", encoding="utf-8") as f:
            f.write(
                "# Alpha 锚点\n\n## 1. 系统罗盘\n- **总目标**：新主线目标\n\n## 2. 已证实\n- 定向 100 passed\n\n"
                "## 5. 正在跑\n- 4 路并行验证中\n\n## 6. 红线与拍板条件\n- 红线：不碰 main\n- 找主人拍板：仅限改目标。当前待拍板事项：无。\n"
            )
        future_t = time.time() + 10
        os.utime(os.path.join(ops_dir, "HANDOFF_Alpha.md"), (future_t, future_t))
        with open(os.path.join(shared_dir, "hud-status.json"), "w", encoding="utf-8") as f:
            json.dump({
                "version": 1,
                "items": [
                    {
                        "id": "alpha:fe-graph",
                        "project": "Alpha",
                        "lane": "fe-graph",
                        "state": "running",
                        "summary": "构建依赖图",
                        "progress": "2/3",
                        "model": "Opus",
                        "host": "mac",
                        "created_at": now - 60,
                        "updated_at": now,
                        "expires_at": now + 3600,
                    },
                    {
                        "id": "alpha:expired",
                        "project": "Alpha",
                        "lane": "expired",
                        "state": "running",
                        "summary": "should expire",
                        "expires_at": now - 10,
                    },
                ],
            }, f)
        out_ops = collect(tools, qq, cache, now=now, ps_text="", ops_dir=ops_dir, shared_dir=shared_dir)
        a_ops = next(p for p in out_ops["projects"] if p["name"] == "Alpha")
        assert a_ops["source_kind"] == "agy_ops" and a_ops["shell_retired"] is True
        assert a_ops["pending_count"] == 0, a_ops["pending_items"]
        assert "4 路并行验证中" in a_ops["board"]["now"]
        a_board = next(p for p in out_ops["board"] if p["name"] == "Alpha")
        assert any(l["kind"] == "agent_report" and l["name"] == "fe-graph" for l in a_board["lanes"])
        assert not any(l["name"] == "expired" for l in a_board["lanes"])
        assert job_stem("skv-hw-ceil-r2-1339") == job_stem("skv-hw-ceil-1315") == "skv-hw-ceil"

        assert parse_progress_time("11-23 16:54 合入", now) == time.mktime((2026, 11, 23, 16, 54, 0, 0, 0, -1))
        assert parse_progress_time("12月30日 09:00", now) < now  # future date -> last year
        assert parse_progress_time("无", now) is None
        assert status_kind("卡住（等 GPU）") == "blocked" and status_kind("等主人") == "owner"
        assert top_items(["- 暂无", "- 无。"]) == []

        # External registry (VIBEDECK_PROJECTS_CONFIG) + ## 给主人看 owner-board priority
        ext_anchor = os.path.join(tmp, "external_PhotonSim.md")
        with open(ext_anchor, "w", encoding="utf-8") as f:
            f.write(
                "# PhotonSim\n\n## 给主人看\n"
                "- 在做什么：正在重跑光学延迟基准对比\n"
                "- 最新结果：新架构带宽提升 1.4×\n"
                "- 卡点：无\n- 待主人拍板：无\n\n"
                "## 5. 正在跑\n- internal script xyz_foo_bar\n"
            )
        ext_cfg = os.path.join(tmp, "projects.json")
        with open(ext_cfg, "w", encoding="utf-8") as f:
            json.dump({"version": 1, "projects": [
                {"key": "photonsim", "name": "PhotonSim", "aliases": ["psim"], "prefixes": ["psim-"], "anchor": ext_anchor}
            ]}, f)
        old_cfg = os.environ.get("VIBEDECK_PROJECTS_CONFIG")
        os.environ["VIBEDECK_PROJECTS_CONFIG"] = ext_cfg
        try:
            assert canonical_project_name("psim") == "PhotonSim"
            assert canonical_project_name("psim-w12") == "PhotonSim"
            assert canonical_project_name("Web AI Hub｜修复与内嵌浏览器（已装）") == "Web AI Hub"
            assert canonical_project_name("★ 总控台｜小雪") == "小雪"
            assert pkey("psim") == "photonsim"
            out_ext = collect(tools, qq, cache, now=now, ps_text="", ops_dir=ops_dir, shared_dir=shared_dir)
            psim_proj = next(p for p in out_ext["projects"] if p["name"] == "PhotonSim")
            assert psim_proj["board"]["now"] == "正在重跑光学延迟基准对比", psim_proj["board"]
            assert psim_proj["board"]["result"] == "新架构带宽提升 1.4×", psim_proj["board"]
            assert psim_proj["pending_count"] == 0
        finally:
            if old_cfg is None:
                os.environ.pop("VIBEDECK_PROJECTS_CONFIG", None)
            else:
                os.environ["VIBEDECK_PROJECTS_CONFIG"] = old_cfg
    if saved_cfg_env is None:
        os.environ.pop("VIBEDECK_PROJECTS_CONFIG", None)
    else:
        os.environ["VIBEDECK_PROJECTS_CONFIG"] = saved_cfg_env
    print("mainline selftest ok")


def main(argv):
    if "--selftest" in argv:
        selftest()
        return 0
    def opt(name, default):
        return argv[argv.index(name) + 1] if name in argv and argv.index(name) + 1 < len(argv) else default
    if "--detail" in argv:
        ref = json.loads(sys.stdin.read() or "{}")
        json.dump(lane_detail(ref), sys.stdout, ensure_ascii=False)
        sys.stdout.write("\n")
        return 0
    inputs = {}
    if "--stdin" in argv:
        try:
            inputs = json.loads(sys.stdin.read() or "{}")
        except ValueError:
            inputs = {}
    now = opt("--now", None)
    out = collect(opt("--tools", DEFAULT_TOOLS), opt("--qq", DEFAULT_QQ), opt("--cache", DEFAULT_CACHE),
                  now=float(now) if now else None, inputs=inputs if isinstance(inputs, dict) else {},
                  ops_dir=opt("--ops", DEFAULT_OPS), shared_dir=opt("--shared", DEFAULT_SHARED))
    if "--pretty" in argv:
        json.dump(out, sys.stdout, ensure_ascii=False, indent=1)
    else:
        json.dump(out, sys.stdout, ensure_ascii=False, separators=(",", ":"))
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
