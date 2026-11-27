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
DEFAULT_QQ = os.path.join(HOME, ".local", "lib", "orca-bot-qq-bridge")
DEFAULT_CACHE = os.path.join(HOME, "Library", "Caches", "VibeDeck", "mainline-cache.json")

BOARD_HEADER = "主线看板"
BOARD_KEYS = {
    "主线目标": "goal", "现在在推": "now", "最近结果": "result", "下一步": "next",
    "卡点": "blocker", "需要主人": "owner", "状态": "status", "最后实质进展": "progress",
}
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
    """'wave85-rs1-1-fix-r2' -> 'wave85-rs1-1-fix' so a retry supersedes the failed original."""
    return re.sub(r"(-r\d+|-v\d+|-retry\d*|-fix\d*)+$", "", tag or "")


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


def collect_project(name, tools, cache, seen, now):
    rounds_dir = os.path.join(tools, "agy-rounds")
    state_path = os.path.join(rounds_dir, "state", name + ".md")
    run_dir = os.path.join(rounds_dir, "run", name)
    md = _read(state_path)
    secs = sections(md)
    board = parse_board(find_section(secs, BOARD_HEADER), now)

    m = re.search(r"最后更新[：:]\s*(.+)", md)
    updated_text = _plain(m.group(1), 60) if m else ""

    pend_items = top_items(find_section(secs, "待主人决定"))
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

    return {
        "name": name,
        "state_path": state_path,
        "state_mtime": _mtime(state_path),
        "updated_text": updated_text,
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
        "last_commit_at": last_commit.get("at"),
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
    return re.sub(r"[^a-z0-9]", "", (name or "").lower())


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


PROJECT_ALIASES = {"dgt": "diagrtl"}
ARR_STEPS = (("PROPOSE", "提出研究假设"), ("DESIGN_REVIEW", "实验设计评审"), ("CODE", "写代码"),
             ("CPU_GATE", "CPU 仿真门槛检查"), ("IMPL_REVIEW", "代码实现评审"), ("EXP_SCREEN", "实验初筛"),
             ("EXP_CONFIRM", "实验复核"), ("RESULT_REVIEW", "实验结果评审"), ("BLIND_AUDIT", "跨模型盲审"),
             ("RECONCILE", "合并各方结论"), ("DEC:EVIDENCE_UPDATE", "研究负责人根据新证据调整方向"),
             ("DEC:DIRECTOR_ADJUDICATION", "研究负责人裁决分歧"), ("DEC:INITIAL_PLANNING", "研究负责人定初始计划"),
             ("DEC:FAIL_GATE", "研究负责人处理没过的门槛"), ("DEC:HUMAN_GUIDANCE", "研究负责人落实主人的指示"),
             ("DEC:", "研究负责人做决定"))


def arr_lane(run, wl=None):
    """One ARR-HQ run (automatic research loop on WSL) as a lane, in plain words."""
    title = str(run.get("title") or "")
    step = title.split(" · ", 1)[0].strip()
    step_text = next((zh for code, zh in ARR_STEPS if step.upper().startswith(code)), step or "运行中")
    model = model_label(run.get("agent"), run.get("model"))
    agent = (run.get("agent") or "").lower()
    agents = [model] if model else ([] if agent in ("arr-hq", "", "deterministic") else [run.get("agent")])
    effort = run.get("effort") or ""
    attempt = re.search(r"\ba(\d+)\b", run.get("child_step") or "")
    parts = []
    if attempt and int(attempt.group(1)) > 1:
        parts.append("第 %s 次尝试" % attempt.group(1))
    if effort:
        parts.append("思考强度 %s" % effort)
    if not agents:
        parts.append("自动脚本，不用模型")
    if run.get("log_tail"):
        parts.append("最新输出：" + _plain(run["log_tail"], 120))
    doing = "，".join(parts) or "进行中"
    status = (run.get("status") or "running").lower()
    st, st_text = ("running", "跑着") if status == "running" else (("failed", "失败") if status == "failed" else ("review", "完成待验收"))
    note = "ARR-HQ 自动科研的一步：%s\n原始步骤名：%s（%s）" % (step_text, title or "—", run.get("child_step") or "—")
    detail = {"note": note, "cmd": run.get("command") or "", "cwd": run.get("cwd") or "",
              "path": (wl or {}).get("path") or run.get("worktree") or run.get("cwd") or "", "log": run.get("log_path") or None}
    if wl:
        detail["wsl_lane"] = wl
    return new_lane(id="arr:" + str(run.get("id")), kind="arr", host="wsl", name=step_text,
                    subtitle="ARR-HQ 自动科研", agents=agents, doing=doing, started_at=run.get("started_at"),
                    last_activity_at=run.get("last_output_at"), status=st, status_text=st_text, detail=detail)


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

    def project_for(name):
        """A board project for a short project name from WSL (sched / ARR-HQ), by alias then prefix."""
        stem = pkey(re.sub(r"[-_](be|fe|eval|dev|work|tmp)$", "", name or ""))
        stem = PROJECT_ALIASES.get(stem, stem)
        key = next((k for k in order if stem and (k.startswith(stem) or stem.startswith(k))), "")
        return projects[key] if key else None

    # Scheduler and ARR-HQ runs; an ARR-HQ run takes over the WSL work directory of its own task
    for run in inputs.get("sched_runs") or []:
        if not isinstance(run, dict):
            continue
        target = project_for(run.get("project")) or proj(run.get("project") or "sched")
        if (run.get("kind") or "") == "arr-hq":
            wl = None
            tid = str(run.get("id") or "").split(":", 1)[-1]
            for path, lane in wsl_lanes.items():
                base = re.sub(r"_a\d+_[0-9a-f]+$|_a\d+$", "", os.path.basename(path))
                if path not in consumed_wsl and base and tid and (tid.startswith(base) or base.startswith(tid)):
                    wl = lane
                    consumed_wsl.add(path)
                    break
            target["lanes"].append(arr_lane(run, wl))
            continue
        target["lanes"].append(new_lane(id="sched:" + str(run.get("id")), kind="sched", host="wsl",
                                        name=_plain(run.get("title") or run.get("id"), 80), subtitle="调度器",
                                        agents=[model_label(run.get("agent"), run.get("model")) or run.get("agent") or ""],
                                        doing=_plain(run.get("child_step") or "", 160), started_at=run.get("started_at"),
                                        status="running", status_text="跑着", detail={"sched": run}))

    # WSL work directories not already shown as a worktree, a job or an ARR-HQ run
    for path, lane in wsl_lanes.items():
        if path in consumed_wsl:
            continue
        repo = repo_of(path)
        if repo:
            target = proj(repo)
        elif lane.get("project"):
            target = project_for(lane["project"]) or proj(lane["project"])
        else:
            root = os.path.basename(lane.get("root") or "")
            target = project_for(root) or proj(OTHER_WSL)
        target["lanes"].append(wsl_lane_row(lane))

    out = []
    rank = {"running": 0, "waiting": 1, "review": 2, "failed": 3, "idle": 4}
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
        counts = {s: sum(1 for l in lanes if l["status"] == s) for s in rank}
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


def collect(tools=DEFAULT_TOOLS, qq_dir=DEFAULT_QQ, cache_path=DEFAULT_CACHE, now=None, ps_text=None, inputs=None):
    now = time.time() if now is None else now
    cache = load_cache(cache_path)
    seen = cache.get("seen") if isinstance(cache.get("seen"), dict) else {}
    projects = [collect_project(n, tools, cache, seen, now) for n in project_names(tools)]
    cache["seen"] = {k: v for k, v in seen.items() if isinstance(v, dict) and now - v.get("last", 0) <= PRUNE_SEEN_S}
    save_cache(cache_path, cache)
    board = build_board(projects, inputs or {}, now)
    for p in projects:
        p.pop("jobs", None)  # summarised as lanes; keep the payload small
    return {
        "generated_at": now,
        "tools_present": os.path.isdir(os.path.join(tools, "agy-rounds")),
        "projects": projects,
        "board": board,
        "qq": qq_bridge(qq_dir, now, ps_text),
        "arr_hq": (inputs or {}).get("arr_hq") if isinstance((inputs or {}).get("arr_hq"), dict) else None,
    }


# ---------------------------------------------------------------- self-test

def selftest():
    import tempfile
    now = time.mktime((2026, 11, 23, 18, 0, 0, 0, 0, -1))
    iso = lambda h, m, d=23: time.strftime("%Y-%m-%dT%H:%M:%S", time.localtime(time.mktime((2026, 11, d, h, m, 0, 0, 0, -1)))) + "+09:00"
    with tempfile.TemporaryDirectory() as tmp:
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

        out = collect(tools, qq, cache, now=now, ps_text=ps)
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
        out2 = collect(tools, qq, cache, now=now + 3600, ps_text="")
        b2 = out2["projects"][1]
        assert b2["pending_since"] == now, b2["pending_since"]
        assert out2["qq"]["alive"] is False
        c = load_cache(cache)
        assert len(c["seen"]) == 2 and len(c["rounds"]) == 1
        out3 = collect(tools, qq, cache, now=now + PRUNE_SEEN_S + 7200, ps_text="")
        assert out3["projects"][1]["pending_since"] == now  # still listed -> still the first-seen time

        assert parse_progress_time("11-23 16:54 合入", now) == time.mktime((2026, 11, 23, 16, 54, 0, 0, 0, -1))
        assert parse_progress_time("12月30日 09:00", now) < now  # future date -> last year
        assert parse_progress_time("无", now) is None
        assert status_kind("卡住（等 GPU）") == "blocked" and status_kind("等主人") == "owner"
        assert top_items(["- 暂无", "- 无。"]) == []
        # ARR-HQ: alias dgt -> DiagRTL, a run takes its own work directory, other ARR dirs go by project tag
        ab = build_board([{"name": "DiagRTL"}, {"name": "SpliceKV"}], {
            "sched_runs": [{"id": "arr-hq:tsk-hyp_1-code-a2-ab", "kind": "arr-hq", "agent": "claude", "model": "claude-sonnet-5-5",
                            "effort": "medium", "project": "dgt", "title": "CODE · x", "child_step": "CODE a2", "status": "running",
                            "started_at": now - 60},
                           {"id": "arr-hq:tsk-g-cpu_gate-a1-cd", "kind": "arr-hq", "agent": "arr-hq", "model": "",
                            "project": "splicekv", "title": "CPU_GATE · g", "child_step": "CPU_GATE a1", "status": "running"}],
            "wsl_lanes": [{"path": "/mnt/wsl/d/work/arr-wt-scratch/dgt/tsk-hyp_1-code-a2-ab_a2_ff", "name": "tsk-hyp_1-code-a2-ab_a2_ff",
                           "root": "/mnt/wsl/d", "project": "dgt", "proc_count": 2},
                          {"path": "/mnt/wsl/d/work/arr-wt/splicekv/arr/splicekv/goal-s", "name": "goal-s", "root": "/mnt/wsl/d",
                           "project": "splicekv", "proc_count": 1}]}, now)
        byname = {p["name"]: p for p in ab}
        dl = byname["DiagRTL"]["lanes"]
        assert len(dl) == 1 and dl[0]["kind"] == "arr" and dl[0]["name"] == "写代码" and dl[0]["agents"] == ["Sonnet"], dl
        assert dl[0]["detail"]["path"].endswith("_a2_ff") and "第 2 次尝试" in dl[0]["doing"], dl[0]
        sl = sorted(l["kind"] for l in byname["SpliceKV"]["lanes"])
        assert sl == ["arr", "wsl"], byname["SpliceKV"]["lanes"]
        assert next(l for l in byname["SpliceKV"]["lanes"] if l["kind"] == "arr")["agents"] == []
        assert "dgt" not in [p["key"] for p in ab]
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
                  now=float(now) if now else None, inputs=inputs if isinstance(inputs, dict) else {})
    if "--pretty" in argv:
        json.dump(out, sys.stdout, ensure_ascii=False, indent=1)
    else:
        json.dump(out, sys.stdout, ensure_ascii=False, separators=(",", ":"))
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
