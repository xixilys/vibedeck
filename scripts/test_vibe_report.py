"""Offline tests for scripts/vibe-report (isolated under tmp_path via NOTIFY_OWNER_STATE_DIR)."""
from __future__ import annotations

import json
import os
import subprocess
import sys
import time
from pathlib import Path

import pytest

SCRIPT = Path(__file__).resolve().parent / "vibe-report"


@pytest.fixture()
def env(tmp_path):
    state = tmp_path / "shared"
    reg = tmp_path / "projects.json"
    reg.write_text(json.dumps({
        "version": 1,
        "projects": [
            {"key": "dse-rsi", "name": "DSE-RSI", "aliases": ["dse", "dse_harness", "dse-harness"], "prefixes": ["dse-", "be-w", "fe-w"]},
            {"key": "splicekv", "name": "SpliceKV", "aliases": ["splicekv", "splice"], "prefixes": ["skv-"]},
            {"key": "diagrtl", "name": "DiagRTL", "aliases": ["diagrtl"], "prefixes": ["diagrtl-"]},
        ],
    }, ensure_ascii=False), encoding="utf-8")
    e = dict(os.environ)
    for k in list(e):
        if k.startswith(("ORCA_", "ANTIGRAVITY_", "CLAUDE_", "CODEX_", "VIBEDECK_", "WSL_")):
            e.pop(k, None)
    e.update({
        "NOTIFY_OWNER_STATE_DIR": str(state),
        "NOTIFY_OWNER_NO_POST": "1",
        "VIBEDECK_PROJECTS_CONFIG": str(reg),
        "PYTHONDONTWRITEBYTECODE": "1",
    })
    return {"env": e, "state": state, "tmp": tmp_path, "reg": reg}


def read_projects(env):
    return json.loads((env["state"] / "hud-projects.json").read_text(encoding="utf-8"))


def run(env, *args, extra_env=None, cwd=None, check_rc=0):
    e = dict(env["env"])
    if extra_env:
        e.update(extra_env)
    proc = subprocess.run(
        [sys.executable, str(SCRIPT), *args],
        env=e,
        cwd=cwd or str(env["tmp"]),
        capture_output=True,
        text=True,
        timeout=30,
    )
    if check_rc is not None:
        assert proc.returncode == check_rc, proc.stdout + proc.stderr
    lines = proc.stdout.strip().splitlines()
    return (json.loads(lines[-1]) if lines else {}), proc


def read_alerts(env):
    return json.loads((env["state"] / "hud-alerts.json").read_text(encoding="utf-8"))


def read_statuses(env):
    return json.loads((env["state"] / "hud-status.json").read_text(encoding="utf-8"))


def test_discuss_captures_orca_and_agy_env_context(env):
    doc = env["tmp"] / "plan.md"
    doc.write_text("# Plan\n", encoding="utf-8")
    ws = env["tmp"] / "orca/workspaces/splicekv/alewife"
    ws.mkdir(parents=True)
    extra = {
        "ORCA_TERMINAL_HANDLE": "term_abc",
        "ORCA_PANE_KEY": "tab1:leaf2",
        "ORCA_WORKTREE_ID": f"repo::{ws}",
        "__CFBundleIdentifier": "com.stablyai.orca",
        "ANTIGRAVITY_SOURCE_METADATA": json.dumps({"tool": {"conversationId": "conv-123"}}),
        "ANTIGRAVITY_AGENTAPI_EXE": "/usr/local/bin/agy",
    }
    res, _ = run(
        env,
        "discuss",
        "是否切入结构首轮？",
        "--body",
        "基线已确认，需拍板路线",
        "--options",
        "A: 跑 0.5B",
        "B: 先算上限",
        "--file",
        str(doc),
        extra_env=extra,
        cwd=str(ws),
    )
    assert res["status"] == "sent" and res["project"] == "SpliceKV"
    item = read_alerts(env)["items"][0]
    assert item["priority"] == "urgent"
    assert item["kind"] == "discuss"
    assert item["sound"] == "discuss"
    assert item["sticky_pill_sec"] == 0
    assert item["source_label"] == "AGY"
    assert item["project"] == "SpliceKV"
    assert item["options"] == ["A: 跑 0.5B", "B: 先算上限"]
    assert item["file_path"] == str(doc.resolve())
    assert item["target"]["terminal_handle"] == "term_abc"
    assert item["target"]["pane_key"] == "tab1:leaf2"
    assert item["target"]["worktree_id"] == f"repo::{ws}"
    assert item["target"]["app_bundle_id"] == "com.stablyai.orca"
    assert item["target"]["conversation_id"] == "conv-123"
    assert [p.name for p in env["state"].iterdir() if p.name.endswith(".tmp")] == []


def test_arbitrary_sender_and_alert_kinds(env):
    res, _ = run(
        env,
        "alert",
        "编译卡死",
        "--kind",
        "error",
        "--from",
        "Sol-盲审员",
        "--project",
        "DiagRTL",
        "--body",
        "缺少依赖库",
    )
    assert res["status"] == "sent"
    item = read_alerts(env)["items"][0]
    assert item["source_label"] == "Sol-盲审员"
    assert item["kind"] == "error"
    assert item["sound"] == "alert"
    assert item["priority"] == "urgent"


def test_dedup_and_ack_lift_and_monotonic_created_at(env):
    r1, _ = run(env, "discuss", "确认接口", "--project", "DSE-RSI", "--key", "k-dse", "--cooldown", "3600")
    assert r1["status"] == "sent"
    r2, _ = run(env, "discuss", "确认接口", "--project", "DSE-RSI", "--key", "k-dse", "--cooldown", "3600")
    assert r2["status"] == "dedup_skipped"

    ack = {
        "version": 1,
        "items": [{"id": r1["id"], "dedup_key": "k-dse", "alert_created_at": r1["created_at"], "acked_at": time.time() + 10}],
    }
    (env["state"] / "hud-alerts-ack.json").write_text(json.dumps(ack), encoding="utf-8")
    r3, _ = run(env, "discuss", "确认接口", "--project", "DSE-RSI", "--key", "k-dse", "--cooldown", "3600")
    assert r3["status"] == "sent"
    assert r3["created_at"] > r1["created_at"]


def test_status_upsert_ttl_done_and_clear(env):
    run(env, "status", "跑前端依赖图", "--project", "DSE-RSI", "--lane", "fe-graph", "--progress", "1/3", "--model", "Opus")
    run(env, "status", "跑前端依赖图 2", "--project", "DSE-RSI", "--lane", "fe-graph", "--progress", "2/3", "--model", "Opus")
    run(env, "status", "跑后端归因", "--project", "DSE-RSI", "--lane", "be-attr", "--state", "blocked")
    statuses = read_statuses(env)["items"]
    assert len(statuses) == 2
    fe = next(s for s in statuses if s["lane"] == "fe-graph")
    assert fe["summary"] == "跑前端依赖图 2" and fe["progress"] == "2/3" and fe["model"] == "Opus"

    # done --lane transitions status to done + writes normal alert with sound=done
    res_done, _ = run(env, "done", "前端依赖图已完成", "--project", "DSE-RSI", "--lane", "fe-graph")
    assert res_done["status"] == "sent"
    al = read_alerts(env)["items"][0]
    assert al["priority"] == "normal" and al["kind"] == "done" and al["sound"] == "done"
    fe_after = next(s for s in read_statuses(env)["items"] if s["lane"] == "fe-graph")
    assert fe_after["state"] == "done"

    # silent done sets sound=none
    res_silent, _ = run(env, "done", "静默收尾", "--project", "SpliceKV", "--silent")
    assert res_silent["status"] == "sent"
    al_s = next(it for it in read_alerts(env)["items"] if it["id"] == res_silent["id"])
    assert al_s["sound"] == "none"

    # list returns active alerts & statuses
    listed, _ = run(env, "list")
    assert len(listed["alerts"]) == 2 and len(listed["statuses"]) == 2

    # clear --all-status removes done statuses only
    cleared, _ = run(env, "clear", "--all-status")
    assert cleared["removed_status"] == 1
    assert [s["lane"] for s in read_statuses(env)["items"]] == ["be-attr"]


def test_corrupt_json_and_qq_isolated_outbox(env):
    env["state"].mkdir(parents=True)
    (env["state"] / "hud-alerts.json").write_text("{corrupt", encoding="utf-8")
    (env["state"] / "hud-status.json").write_text("[]", encoding="utf-8")
    (env["state"] / ".notify_dedup.json").write_text("null", encoding="utf-8")

    r_st, _ = run(env, "status", "恢复写入", "--project", "VibeDeck", "--lane", "main")
    assert r_st["status"] == "ok"
    r_al, _ = run(env, "discuss", "容错测试", "--project", "VibeDeck", "--qq")
    assert r_al["status"] == "sent" and r_al["channels"] == ["hud", "qq"]
    qq_files = list((env["state"] / "qq-outbox").glob("*.txt"))
    assert len(qq_files) == 1
    assert "VibeDeck" in qq_files[0].read_text(encoding="utf-8")


def test_project_card_zero_config_marker_and_wsl_host(env):
    # 1) Brand-new project via repo-local .vibedeck.json (no entry in projects.json)
    proj_dir = env["tmp"] / "custom_photon_dir"
    sub_dir = proj_dir / "sim"
    sub_dir.mkdir(parents=True)
    (proj_dir / ".vibedeck.json").write_text(json.dumps({"name": "PhotonSim"}), encoding="utf-8")

    r_pr, _ = run(
        env,
        "project",
        "--doing",
        "正在并行对比 3 组光学链路仿真",
        "--result",
        "基线延迟已收敛到 12.4 ns",
        "--blocker",
        "暂无",
        "--status",
        "active",
        extra_env={"WSL_DISTRO_NAME": "Ubuntu-24.04"},
        cwd=str(sub_dir),
    )
    assert r_pr["status"] == "ok" and r_pr["project"] == "PhotonSim"
    items = read_projects(env)["items"]
    assert len(items) == 1
    assert items[0]["project"] == "PhotonSim"
    assert items[0]["host"] == "wsl"
    assert items[0]["status"] == "active"
    assert items[0]["doing"] == "正在并行对比 3 组光学链路仿真"
    assert items[0]["result"] == "基线延迟已收敛到 12.4 ns"

    # 2) VIBEDECK_PROJECT env override + explicit --project
    r_env, _ = run(
        env,
        "project",
        "等待确认权重",
        "--status",
        "waiting",
        extra_env={"VIBEDECK_PROJECT": "ZeroCfgAI"},
    )
    assert r_env["status"] == "ok" and r_env["project"] == "ZeroCfgAI"
    listed, _ = run(env, "list")
    assert {p["project"] for p in listed["projects"]} == {"PhotonSim", "ZeroCfgAI"}

    # 3) clear --project-card removes only target project card
    cl, _ = run(env, "clear", "--project", "PhotonSim", "--project-card")
    assert cl["removed_projects"] == 1
    assert [p["project"] for p in read_projects(env)["items"]] == ["ZeroCfgAI"]
