"""Offline tests for scripts/notify-owner (never touch ~/.local/lib: every run uses a tmp NOTIFY_OWNER_STATE_DIR)."""
from __future__ import annotations

import json
import os
import stat
import subprocess
import sys
import time
from pathlib import Path

import pytest

SCRIPT = Path(__file__).resolve().parent / "notify-owner"


@pytest.fixture()
def env(tmp_path):
    state = tmp_path / "shared"
    outbox = tmp_path / "outbox"
    fake_orca = tmp_path / "fake-orca"
    log = tmp_path / "orca-calls.jsonl"
    fake_orca.write_text(
        "#!/usr/bin/env python3\n"
        "import json, sys\n"
        f"open({str(log)!r}, 'a').write(json.dumps(sys.argv[1:]) + '\\n')\n"
        "print(json.dumps({'ok': True}))\n"
    )
    fake_orca.chmod(fake_orca.stat().st_mode | stat.S_IEXEC)
    e = dict(os.environ)
    e.update({
        "NOTIFY_OWNER_STATE_DIR": str(state),
        "NOTIFY_OWNER_QQ_OUTBOX": str(outbox),
        "NOTIFY_OWNER_ORCA_BIN": str(fake_orca),
        "NOTIFY_OWNER_NO_POST": "1",
        "PYTHONDONTWRITEBYTECODE": "1",
    })
    return {"env": e, "state": state, "outbox": outbox, "log": log, "home": tmp_path}


def run(env, *args, check_rc=0):
    proc = subprocess.run([sys.executable, str(SCRIPT), *args], env=env["env"], capture_output=True, text=True, timeout=30)
    if check_rc is not None:
        assert proc.returncode == check_rc, proc.stdout + proc.stderr
    out = proc.stdout.strip().splitlines()
    return (json.loads(out[-1]) if out else {}), proc


def base(*extra, key="k1", priority="urgent", sender="哈吉米"):
    return ["--from", sender, "--priority", priority, "--dedup-key", key, "--badge", "DSE需拍板",
            "--title", "DSE 第 42 轮需要拍板", "--body", "两个方案二选一", *extra]


def alerts(env):
    return json.loads((env["state"] / "hud-alerts.json").read_text())


def test_hud_writes_schema_v1_atomically(env):
    res, _ = run(env, *base("--hud", "--item", "12", "--worktree", "wt-9", "--bot-chat", "c1", "--sticky-sec", "30"))
    assert res["status"] == "sent" and res["channels"] == ["hud"]
    root = alerts(env)
    assert root["version"] == 1 and isinstance(root["updated_at"], float)
    (item,) = root["items"]
    assert item["source"] == "hajimi" and item["source_label"] == "哈吉米"
    assert item["priority"] == "urgent" and item["badge"] == "DSE需拍板"
    assert item["sticky_pill_sec"] == 30 and item["expires_at"] > item["created_at"]
    assert item["target"] == {"kind": "orca_item", "bot": "hajimi", "chat_id": "c1", "item_id": "12", "worktree_id": "wt-9"}
    # atomic: only final files, no stray temp files
    leftovers = [p.name for p in env["state"].iterdir() if p.name.endswith(".tmp")]
    assert leftovers == []


def test_default_channel_is_hud_and_badge_trimmed(env):
    res, _ = run(env, "--from", "小雪", "--dedup-key", "x", "--title", "t", "--badge", "一二三四五六七八九十")
    assert res["channels"] == ["hud"]
    item = alerts(env)["items"][0]
    assert item["badge"] == "一二三四五六七八" and item["priority"] == "normal" and item["source"] == "xiaoxue"
    assert item["sticky_pill_sec"] == 45


def test_dedup_cooldown_skips_then_allows_after_cooldown(env):
    run(env, *base("--hud"))
    res, _ = run(env, *base("--hud"))
    assert res["status"] == "dedup_skipped" and res["retry_after_sec"] > 3500
    assert len(alerts(env)["items"]) == 1
    # cooldown 0 → sends again, and the same dedup_key replaces (not duplicates) the HUD item
    res, _ = run(env, *base("--hud", "--cooldown", "0"))
    assert res["status"] == "sent"
    items = alerts(env)["items"]
    assert len(items) == 1 and items[0]["id"] == res["id"]
    dedup = json.loads((env["state"] / ".notify_dedup.json").read_text())
    assert dedup["keys"]["k1"]["count"] == 2


def test_ack_file_lifts_dedup(env):
    first, _ = run(env, *base("--hud"))
    time.sleep(0.02)
    ack = {"version": 1, "items": [{"id": first["id"], "dedup_key": "k1", "acked_at": time.time()}]}
    (env["state"] / "hud-alerts-ack.json").write_text(json.dumps(ack))
    res, _ = run(env, *base("--hud"))
    assert res["status"] == "sent", "owner acked → a recurrence must notify again inside the cooldown"
    # an old ack (before the latest send) does not lift the cooldown
    res2, _ = run(env, *base("--hud"))
    assert res2["status"] == "dedup_skipped"


def test_ack_by_dedup_key_only(env):
    run(env, *base("--hud", key="kk"))
    time.sleep(0.02)
    (env["state"] / "hud-alerts-ack.json").write_text(json.dumps({"items": [{"dedup_key": "kk", "acked_at": time.time()}]}))
    res, _ = run(env, *base("--hud", key="kk"))
    assert res["status"] == "sent"


def test_qq_outbox_format_and_atomic(env):
    res, _ = run(env, *base("--qq"))
    assert res["channels"] == ["qq"]
    files = sorted(env["outbox"].iterdir())
    assert [f.suffix for f in files] == [".txt"]
    assert files[0].read_text() == "【哈吉米】DSE需拍板 · DSE 第 42 轮需要拍板\n两个方案二选一\n"
    assert not (env["state"] / "hud-alerts.json").exists(), "--qq alone must not touch the HUD file"


def test_qq_default_outbox_stays_inside_state_dir(env):
    e = dict(env["env"])
    e.pop("NOTIFY_OWNER_QQ_OUTBOX")
    proc = subprocess.run([sys.executable, str(SCRIPT), *base("--qq", "--dry-run")], env=e, capture_output=True, text=True)
    plan = json.loads(proc.stdout)
    assert plan["qq"]["outbox"] == str(env["state"] / "qq-outbox")


def test_cc_xixi_dry_run_writes_nothing(env):
    res, _ = run(env, *base("--hud", "--qq", "--cc-xixi", "--dry-run"))
    assert res["status"] == "dry_run" and res["channels"] == ["hud", "qq", "cc_xixi"]
    cmd = res["cc_xixi"]["cmd"]
    assert cmd[1:7] == ["orchestration", "send", "--to", "bot:xixi", "--type", "status"]
    assert cmd[cmd.index("--subject") + 1] == "[哈吉米] DSE需拍板 DSE 第 42 轮需要拍板"
    assert res["qq"]["text"].startswith("【哈吉米】")
    assert not env["state"].exists() or not any(env["state"].iterdir())
    assert not env["outbox"].exists() and not env["log"].exists()


def test_cc_xixi_runs_orca_send(env):
    res, _ = run(env, *base("--qq", "--cc-xixi"))
    assert res["status"] == "sent" and res["cc_xixi_rc"] == 0
    (call,) = [json.loads(l) for l in env["log"].read_text().splitlines()]
    assert call[:6] == ["orchestration", "send", "--to", "bot:xixi", "--type", "status"]


def test_cc_xixi_skipped_for_xixi_or_without_qq(env):
    res, _ = run(env, *base("--qq", "--cc-xixi", sender="xixi", key="a"))
    assert "cc_xixi" not in res["channels"]
    res, _ = run(env, *base("--hud", "--cc-xixi", key="b"))
    assert "cc_xixi" not in res["channels"]
    assert not env["log"].exists()


def test_cc_failure_reports_partial(env):
    env["env"]["NOTIFY_OWNER_ORCA_BIN"] = "/usr/bin/false"
    res, _ = run(env, *base("--qq", "--cc-xixi"), check_rc=1)
    assert res["status"] == "partial" and res["errors"]


def test_truncates_to_20_keeping_urgent(env):
    run(env, *base("--hud", key="urgent-old", priority="urgent"))
    for i in range(25):
        run(env, *base("--hud", key=f"n{i}", priority="normal"))
    items = alerts(env)["items"]
    assert len(items) == 20
    keys = {it["dedup_key"] for it in items}
    assert "urgent-old" in keys, "trimming drops old normal items before urgent ones"
    assert "n24" in keys and "n0" not in keys
    created = [it["created_at"] for it in items]
    assert created == sorted(created, reverse=True)


def test_expired_items_are_cleaned(env):
    env["state"].mkdir(parents=True)
    now = time.time()
    stale = {"version": 1, "updated_at": now, "items": [
        {"id": "old", "dedup_key": "old", "priority": "urgent", "title": "x", "created_at": now - 100, "expires_at": now - 1},
        {"id": "live", "dedup_key": "live", "priority": "normal", "title": "y", "created_at": now - 50, "expires_at": now + 999},
        "garbage",
    ]}
    (env["state"] / "hud-alerts.json").write_text(json.dumps(stale))
    run(env, *base("--hud", key="new"))
    ids = [it["dedup_key"] for it in alerts(env)["items"]]
    assert ids == ["new", "live"]


def test_corrupt_files_are_tolerated(env):
    env["state"].mkdir(parents=True)
    (env["state"] / "hud-alerts.json").write_text("{not json")
    (env["state"] / "hud-alerts-ack.json").write_text("[]")
    (env["state"] / ".notify_dedup.json").write_text("null")
    res, _ = run(env, *base("--hud"))
    assert res["status"] == "sent" and len(alerts(env)["items"]) == 1


@pytest.mark.parametrize("args", [
    ["--from", "nobody", "--dedup-key", "k", "--title", "t"],
    ["--from", "哈吉米", "--priority", "high", "--dedup-key", "k", "--title", "t"],
    ["--from", "哈吉米", "--dedup-key", "", "--title", "t"],
    ["--from", "哈吉米", "--title", "t"],
])
def test_bad_arguments_rc2(env, args):
    run(env, *args, check_rc=2)


def test_post_notification_function_is_safe(env, monkeypatch):
    import importlib.machinery
    import importlib.util

    loader = importlib.machinery.SourceFileLoader("notify_owner", str(SCRIPT))
    spec = importlib.util.spec_from_loader("notify_owner", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    monkeypatch.setenv("NOTIFY_OWNER_NO_POST", "1")
    assert mod.post_distributed_notification() is False
    assert mod.NOTIFICATION_NAME == "io.github.xixilys.vibedeck.alertsUpdated"


def dedup_state(env):
    return json.loads((env["state"] / ".notify_dedup.json").read_text())


def test_qq_failure_does_not_record_success_and_retry_sends(env):
    # Outbox path is a regular file → mkdir/write fails → partial (rc 1).
    env["outbox"].parent.mkdir(parents=True, exist_ok=True)
    env["outbox"].write_text("not a directory")
    res, _ = run(env, *base("--hud", "--qq"), check_rc=1)
    assert res["status"] == "partial" and any(e.startswith("qq:") for e in res["errors"])
    entry = dedup_state(env)["keys"]["k1"]
    assert "last_sent_at" not in entry and entry["last_errors"], "a failed QQ send must not count as sent"
    # Fix the outbox and retry the identical command: not blocked by the cooldown.
    env["outbox"].unlink()
    res2, _ = run(env, *base("--hud", "--qq"))
    assert res2["status"] == "sent" and res2["id"] != res["id"]
    assert [f.suffix for f in env["outbox"].iterdir()] == [".txt"]
    entry = dedup_state(env)["keys"]["k1"]
    assert entry["alert_id"] == res2["id"] and entry["count"] == 1 and entry["last_sent_at"] == res2["created_at"]
    # HUD keeps one item for the key (the retry replaced the partial one).
    (item,) = alerts(env)["items"]
    assert item["id"] == res2["id"]
    # And only now does the cooldown apply.
    res3, _ = run(env, *base("--hud", "--qq"))
    assert res3["status"] == "dedup_skipped"


def test_cc_xixi_failure_does_not_block_retry(env):
    good_orca = env["env"]["NOTIFY_OWNER_ORCA_BIN"]
    env["env"]["NOTIFY_OWNER_ORCA_BIN"] = "/usr/bin/false"
    res, _ = run(env, *base("--qq", "--cc-xixi"), check_rc=1)
    assert res["status"] == "partial" and any(e.startswith("cc_xixi") for e in res["errors"])
    assert "last_sent_at" not in dedup_state(env)["keys"]["k1"]
    env["env"]["NOTIFY_OWNER_ORCA_BIN"] = good_orca
    res2, _ = run(env, *base("--qq", "--cc-xixi"))
    assert res2["status"] == "sent" and res2["cc_xixi_rc"] == 0
    assert len(env["log"].read_text().splitlines()) == 1


def test_failure_after_acked_success_keeps_previous_record(env):
    first, _ = run(env, *base("--qq"))
    ack = {"items": [{"id": first["id"], "dedup_key": "k1", "acked_at": time.time() + 0.01}]}
    (env["state"] / "hud-alerts-ack.json").write_text(json.dumps(ack))
    env["env"]["NOTIFY_OWNER_ORCA_BIN"] = "/usr/bin/false"
    run(env, *base("--qq", "--cc-xixi"), check_rc=1)
    entry = dedup_state(env)["keys"]["k1"]
    assert entry["alert_id"] == first["id"] and entry["count"] == 1, "previous success record kept as-is"
    res, _ = run(env, *base("--qq"))
    assert res["status"] == "sent", "acked + failed attempt → retry must go out"


def test_resend_right_after_ack_gets_strictly_newer_version(env):
    first, _ = run(env, *base("--hud"))
    # Ack stamped slightly in the future (clock jitter / rounding): the resend must still be newer than the ack.
    acked_at = time.time() + 0.5
    (env["state"] / "hud-alerts-ack.json").write_text(json.dumps(
        {"items": [{"id": first["id"], "dedup_key": "k1", "acked_at": acked_at}]}))
    res, _ = run(env, *base("--hud"))
    assert res["status"] == "sent" and res["id"] != first["id"]
    (item,) = alerts(env)["items"]
    assert item["id"] == res["id"] and item["created_at"] > acked_at and item["created_at"] == res["created_at"]
    assert item["expires_at"] > item["created_at"]
    # VibeDeck's rule (hide by key only when acked_at >= created_at) therefore shows it.
    assert not acked_at >= item["created_at"]


def test_created_at_is_monotonic_per_key(env):
    a, _ = run(env, *base("--hud", "--cooldown", "0"))
    b, _ = run(env, *base("--hud", "--cooldown", "0"))
    assert b["created_at"] > a["created_at"]


def vibedeck_hides(alert: dict, ack_root: dict) -> bool:
    """Mirror of VibeDeck's OrcaMonitor.parseBotAlerts ack rule (version = alert_created_at, else acked_at)."""
    for it in ack_root.get("items", []):
        v = it.get("alert_created_at", it.get("acked_at", 0))
        if (it.get("id") == alert["id"] or it.get("dedup_key") == alert["dedup_key"]) and v >= alert["created_at"]:
            return True
    return False


def test_delayed_ack_write_binds_clicked_version_not_write_time(env):
    """Click 「已读」 on A, resend B with --cooldown 0 before the ack reaches disk, then the ack lands late.

    The ack carries A's created_at (what VibeDeck writes); B must stay visible and stay under the cooldown."""
    a, _ = run(env, *base("--hud"))
    a_created = a["created_at"]
    # The owner clicked A; the ack write is delayed. Meanwhile the bot resends immediately (cooldown 0).
    b, _ = run(env, *base("--hud", "--cooldown", "0"))
    assert b["status"] == "sent" and b["id"] != a["id"] and b["created_at"] > a_created
    # The delayed ack finally lands; its write time is after B was created, but it is bound to A's version.
    write_time = b["created_at"] + 0.3
    ack = {"version": 1, "items": [{"id": a["id"], "dedup_key": "k1", "alert_created_at": a_created,
                                    "acked_at": write_time, "by": "vibedeck"}]}
    (env["state"] / "hud-alerts-ack.json").write_text(json.dumps(ack))
    item = next(it for it in alerts(env)["items"] if it["dedup_key"] == "k1")
    assert item["id"] == b["id"]
    assert not vibedeck_hides(item, ack), "late ack of A must not hide resend B"
    assert vibedeck_hides({"id": a["id"], "dedup_key": "k1", "created_at": a_created}, ack), "A itself stays acked"
    # B was never read: a normal resend inside the cooldown is still deduped against B.
    res, _ = run(env, *base("--hud", "--cooldown", "600"))
    assert res["status"] == "dedup_skipped" and res["last_sent_at"] == b["created_at"]
    # Once B itself is acked (its own version), the next recurrence goes out again with a newer version.
    ack["items"].append({"id": b["id"], "dedup_key": "k1", "alert_created_at": b["created_at"],
                         "acked_at": write_time + 1, "by": "vibedeck"})
    (env["state"] / "hud-alerts-ack.json").write_text(json.dumps(ack))
    c, _ = run(env, *base("--hud", "--cooldown", "600"))
    assert c["status"] == "sent" and c["created_at"] > b["created_at"]


def test_legacy_ack_by_write_time_still_honoured(env):
    """Old ack entries (no alert_created_at) keep the acked_at meaning, so existing files still lift dedup."""
    a, _ = run(env, *base("--hud"))
    (env["state"] / "hud-alerts-ack.json").write_text(json.dumps(
        {"items": [{"id": a["id"], "dedup_key": "k1", "acked_at": a["created_at"] + 1}]}))
    res, _ = run(env, *base("--hud", "--cooldown", "600"))
    assert res["status"] == "sent"
