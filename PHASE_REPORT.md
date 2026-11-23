# VibeDeck HUD: smoother hover expand + bot alerts shown at a glance + shared notify CLI + light theme

Branch `xixilys/vibedeck-hud-smooth-alerts` (cut from `74b98e3`). **Not installed to `/Applications`**; the build lives in this worktree's `build/VibeDeck.app`. The running VibeDeck was not stopped.

## Changes

### 1. Hover-expand stutter (`Sources/NotchHUD.swift`)
- **Pre-build the panel**: about 1.5 s after launch, the main screen's `NotchPanel` is built silently (alpha 0, ignores the mouse, one `layoutSubtreeIfNeeded`, then ordered out). The first hover no longer pays for building the view tree from scratch. `ensureFloatingPanel` now sets `host.sizingOptions = []` (the frame is set by the controller, so SwiftUI no longer re-measures the 680×400 tree).
- **One animation only**: the views' `.animation(value: isVisuallyExpanded / isHovered / isHoveredOrExpanded)` modifiers are removed (menu bar panel, overlay modes and pill). Expand and collapse are driven only by the controller's `withAnimation` (`expandAnimation` / `collapseAnimation`). Before the animation starts, the collapsed first frame is committed (`layoutSubtreeIfNeeded` + `displayIfNeeded` + `CATransaction.flush()`).
- **No per-frame big shadow**: in `.menuBar` mode the SwiftUI `.shadow(radius 18)` over the whole live tree is removed. Once the expansion has finished, the native `NotchPanel.hasShadow = true` + `invalidateShadow()` is switched on; it is turned off on collapse. The menu bar panel no longer mounts the fully hidden `NotchBlurBackdrop`. In overlay modes, `surfaceBackground` no longer adds or removes a view under `if isVisuallyExpanded`; the base fades in by opacity instead.
- **Orca refresh after the animation**: in `expandDrawer`, `refreshNow` / `refreshRemoteIfStale` now run after 0.38 s (`deferredRefreshWork`). Collapse and immediate collapse cancel it.
- **Split high-frequency state**: `vitals` moved out of `NotchHUDState` into `NotchVitalsStore`. Only `NotchVitalsFooter` subscribes to it, so CPU ticks no longer redraw the pill or the whole panel. The `TimelineView`s on the overview and tasks tabs go through `liveTicker`: every 5 s while expanded, effectively paused while collapsed or hidden. Task, card and quota lists use `LazyVStack`. `compactPoolBar` uses a proportional bar with `scaleEffect(x:anchor:.leading)` instead of `GeometryReader`.
- **Hover gap bridge**: while the dropdown is open, the pill's hit area extends down to the panel's top edge. The delay before collapsing after the mouse leaves goes from 0.36 s to 0.42 s.

### 2. "Important messages at a glance" channel (`Sources/OrcaMonitor.swift` + `NotchHUD.swift`)
- `OrcaPendingKind.botAlert`, `BotAlertInfo` / `BotAlertTarget`. `parseBotAlerts` reads `hud-alerts.json` (v1). It drops expired items and items read by `id` or `dedup_key` (`hud-alerts-ack.json`), sorts urgent first, then newest, and keeps at most 20.
- `withBotAlerts` puts urgent bot alerts at the very top of `pending`; normal ones go after Orca's own items. Each publish checks the mtime of both files and re-parses only when it changed. The Orca polling rate does not speed up because of bot alerts.
- The controller listens for `io.github.xixilys.vibedeck.alertsUpdated` (DistributedNotificationCenter) and calls `reloadBotAlertsNow()` right away.
- **Pill**: for an unread urgent alert, a breathing dot plus `⚡ <badge>` shows inside the pill. After `sticky_pill_sec` it shrinks back to an orange-red 🔔 N (timed by its own timer). The pill width grows with the badge (up to 320).
- **Panel**: the "重要待看" (important) strip at the top shows at most 3 items, with source badge (哈吉米 blue / 小雪 purple), badge, one-line summary, "跳转" (jump) and "已读" (mark read). It disappears when there are none.
  - Jump fallback order: `orca_url` → `terminal_handle/pane_key/worktree_id` (reuses `focusWorktree`) → bring Orca.app forward and show a toast naming the bot and item.
  - "已读" writes `hud-alerts-ack.json` atomically (`Data.write(.atomic)`) and refreshes right away.
- Selftest: `--selftest` now covers expiry, read by id/dedup, re-showing after a resend, the 20-item cap, the 8-character badge cut, the sticky window, merge order and bad JSON.

### 3. `scripts/notify-owner` (Python 3 standard library, executable) + `scripts/test_notify_owner.py`
- Arguments follow the brief. Extras: `--pane-key/--terminal/--environment/--orca-url/--ttl` (default 1 day). When neither `--hud` nor `--qq` is given, it uses `--hud`.
- Dedup: `.notify_dedup.json`. Within the cooldown and not yet read → `{"status":"dedup_skipped"}` with rc 0. Once the owner has marked it read, a repeat inside the cooldown is sent again. Writes are serialised with `flock` on `.notify.lock` (the two bots may write at the same time); readers take no lock. All files are written as tmp + fsync + `os.replace`.
- `--hud`: upsert by `dedup_key`, drop expired items, keep 20 (urgent kept first when trimming), then post the distributed notification via ctypes/CoreFoundation.
- `--qq`: writes `【<from>】<badge> · <title>\n<body>` into the outbox (the bridge only reads `.txt`; the temp file is `.tmp`). No credentials are touched.
- `--cc-xixi`: when `--qq` is on and the sender is not xixi, runs `orca orchestration send --to bot:xixi --type status`. `--dry-run` writes nothing and runs nothing; it only prints the plan.
- Environment variables `NOTIFY_OWNER_STATE_DIR / _QQ_OUTBOX / _ORCA_BIN / _NO_POST` override paths. When only the state dir is set, the QQ outbox falls back to `<state>/qq-outbox`, so tests can never reach the live bridge.
- **Not installed** to `~/.local/lib/orca-bot-shared/` (that directory does not exist yet, so nothing would be overwritten). Install after review: `mkdir -p ~/.local/lib/orca-bot-shared && cp scripts/notify-owner ~/.local/lib/orca-bot-shared/`.

### 4. Additional coordinator requirements: light theme by default + free theme adjustment + cleaner panel
- `NotchSurface` adds 白底 `lightPaper` (default) / 暖白护眼 `warmPaper` / 雾白 `mistGray` / 跟随系统 `followSystem`; 深色 `solidBlack`, 轻透 and 毛玻璃 are kept. The setting key moves to `vg.notch.surface.v2`, so the old `vg.notch.surface=tintedGlass` can no longer pull it back to the dark background.
- `NotchPalette` handles ink, cards, borders and accents for every theme. Bright accents are automatically darkened on light backgrounds (`tone`). New settings, all applied immediately and saved: accent colour (6 presets + custom `ColorPicker`), custom background colour (text colour follows its brightness automatically), panel opacity 80–100%, and text contrast 0.8–1.3×. Entry points: the 🎨 quick-switch menu at the top right of the panel, and the "主题 / 强调色 / 背景 / 面板 / 文字对比" (theme / accent / background / panel / contrast) section in settings.
- New overview layout: "重要待看" at the top. Below are two columns: on the left, **4 core project cards** (grouped by `project`: status, current action, blocker, Mac/WSL count; clicking jumps there), with Orca items needing confirmation above them; on the right, slim quota bars (7d first, red/green). The dense dark-background task list and "近期动态" (recent activity) moved out of the overview; the tasks tab still has them.
- In overlay modes (floating island / notch) the collapsed pill stays dark to match the hardware notch; when expanded it uses the chosen theme.

## Build and tests
| Step | Command | Result |
|---|---|---|
| Universal build | `OUTPUT_DIR=build ./build.sh` | 0 errors, `build/VibeDeck.app` (x86_64 + arm64), `codesign -v` passes, about 9 min 40 s |
| Binary selftest | `NOTIFY_OWNER_STATE_DIR=$(mktemp -d) build/VibeDeck.app/Contents/MacOS/VibeDeck --selftest` | rc 0 (includes the new bot-alert checks) |
| CLI tests | `PYTHONDONTWRITEBYTECODE=1 pytest -q scripts/test_notify_owner.py` | 19 passed |

## Not done yet
- No GUI launch of the new build, so the running instance is not disturbed by a second status bar item. Frame timing and the light-theme visuals still need to be checked by hand or reviewed by a separate reviewer before backing up and switching `/Applications/VibeDeck.app`.
- `notify-owner` is not yet in `~/.local/lib/orca-bot-shared/`, and neither bot has been wired to call it yet.

---

## Follow-up: fixes for the 586773a cross-family review (2 × P0, 2 × P1)

Source: Codex read-only review `vibedeck_review_586773a/run_r2/artifacts/seq_1_verifier.md` (verdict FIX_BEFORE_DEPLOY).

### P0-1 Light-theme selected states were unreadable (`Sources/NotchHUD.swift`)
- New `NotchPalette.selectedFill(_:)` / `selectedInk`. On the light themes (`lightPaper` / `warmPaper` / `mistGray`, and `followSystem` when it resolves to light) the selected fill is a dark pill `rgb(0.08,0.09,0.11)` at 0.88 opacity with white text. Estimated contrast over white is about 13:1 (and still > 10:1 over warm white or mist grey), which clears the 4.5:1 requirement. Dark themes keep their original translucent-white fill.
- Four places changed: tab bar selection, screen switcher (屏1/屏2), task filter `taskFilterBar`, and settings options `chip(...)`. I re-checked the whole file: no remaining `.white` foreground paired with an `ink(...)` fill. The remaining `.white` text belongs to the collapsed island/notch pill, which always has a dark base (the reviewer already confirmed that direction is correct).
- Tasks tab: `MainlineBoardView` uses fixed light ink, so it now sits on its own dark card on every theme. The details area below it uses the theme card plus palette ink, so the board's white text no longer lands on a light background.

### P0-2 Resend right after "已读" was swallowed, and a failure was recorded as a successful dedup
- Swift (`OrcaMonitor.parseBotAlerts`): `acked_at >= created_at - 1` is now a strict `acked_at >= created_at` (same rule for id and dedup_key).
- CLI (`scripts/notify-owner`):
  - Under the writer lock, every new alert gets a fresh id. Its `created_at` is forced strictly above all of these: the ack time of this key, the ack time of the previous id, the previous `last_sent_at`, and the previous `last_created_at`. So even if the ack timestamp is slightly ahead (clock or rounding), the resend still shows.
  - Only a run where **every** requested channel succeeds writes the dedup success record (`last_sent_at` / `alert_id` / `count`). If QQ, cc_xixi, or the HUD write fails (rc 1 `partial`), the previous success record stays untouched and only `last_failed_at` / `last_errors` are added. Rerunning the same command right away is not blocked by the cooldown.
  - The HUD write now also catches `OSError` and reports it as `partial` instead of crashing with a stack trace.
  - Known trade-off: when QQ succeeded but cc_xixi failed, a retry sends that QQ message again (repeat delivery is preferred over losing a notification).
- 5 new pytest cases: QQ failure does not record and the retry goes out; cc_xixi failure does not block the retry; an acked earlier success plus a failure keeps the old record; a resend right after an ack (ack time 0.5 s in the future) still gets `created_at > acked_at`; `created_at` is monotonic for the same key. Against the old script all 5 fail; against the new script all pass.
- `--selftest` adds: a resend 0.2 s after an ack of the same key is visible; an ack exactly at `created_at` hides that alert.

### P1 Concurrent overwrites and observer leak
- `NotchHUDController`: the three `DistributedNotificationCenter` block observers (openTasks / openBoardWindow / alertsUpdated) now keep their tokens. `stop()` removes them, and `start()` clears any leftovers before registering, so repeated start/stop no longer registers them twice.
- `OrcaMonitor` gets monotonic generation numbers (all under `stateLock`):
  - `epoch`: incremented by `stop()`. Local/remote polls that started before it drop their results. If it has since been `start()`ed again, a new poll is kicked off immediately (otherwise the `polling` flag held by the old poll would swallow the new start's first poll and polling would stop).
  - `localSeq` / `remoteSeq`: writes to the local and remote caches only accept a newer sequence number.
  - `publishSeq`: taken under the lock when the caches are copied. The main thread only applies snapshots with a higher number, so an older result arriving late is dropped. `dismissPending` / `ackBotAlert` raise this floor, so a publish computed before the dismiss/ack cannot bring the item back.
  - `botAlertsParseSeq`: an earlier-started parse of `hud-alerts*.json` never overwrites a newer cache.
  - `locallyAckedBotIDs`: ids acked in this process are filtered out of every publish. This covers the window where the ack file is not yet written but a publish has already read the old cache (ids are unique per send, so filtering by id is safe).

### Verification (this round)
See the table below.

| Step | Command | Result |
|---|---|---|
| Universal build | `OUTPUT_DIR=build ./build.sh` (only writes `build/`) | `rc=0`, 0 `error:`, `x86_64 + arm64` |
| Signature | `codesign --verify --deep --strict build/VibeDeck.app` | `rc=0`, `Signature=adhoc` |
| CLI tests | `TMPDIR=<tmp> pytest -q -p no:cacheprovider --basetemp=<tmp>/bt scripts/test_notify_owner.py` | **24 passed** (19 old + 5 new; all 5 new cases fail against the old script) |
| Binary self-test | `TMPDIR=<tmp>/tmp NOTIFY_OWNER_STATE_DIR=<tmp>/state NOTIFY_OWNER_NO_POST=1 VIBEGAUGE_HISTORY_CACHE=<tmp>/usage-daily.json build/VibeDeck.app/Contents/MacOS/VibeDeck --selftest` | `rc=0`, last line "新增纯函数、Tab 迁移、Agy/Orca/NotchHUD 自测通过" (new pure functions, tab migration, Agy/Orca/NotchHUD self-tests passed); isolated state dir stays empty |

Not touched: `/Applications/VibeDeck.app`, `~/.local/lib/orca-bot-shared/`, real QQ (the tests use a temporary outbox and a fake orca), no push.
Still needs a person: I did not launch the GUI or look at the three light themes in the real UI. The contrast figure is estimated from the source colour values. The reviewer or the owner can check it by eye before switching `/Applications`.

## Round 3 — last two concurrency items from the Codex review

### P0 A delayed "已读" write could hide a resend made in the meantime
- Before: the HUD hid the alert at once, but the ack was written on the Orca poll queue (which can sit in a 4 s poll) and stamped with the *write* time. A `--cooldown 0` resend B made in that gap got a `created_at` below the later write time, so VibeDeck hid B by `dedup_key` and the CLI treated B as read.
- Now the ack is bound to the version the owner clicked:
  - VibeDeck writes `alert_created_at` = the clicked alert's `created_at` (`OrcaMonitor.botAlertAckEntry`); `acked_at` stays only as an audit time. In-memory hiding was already by exact id.
  - Both readers (`OrcaMonitor.parseBotAlertAcks`, `notify-owner ack_times`) compare against `alert_created_at`, and fall back to `acked_at` for old entries.
  - The ack write moved to its own serial queue (`ackQueue`), so it reaches disk in milliseconds instead of waiting behind a poll. The republish still runs on the poll queue.
- New pytest `test_delayed_ack_write_binds_clicked_version_not_write_time`: send A → resend B with `--cooldown 0` → the ack of A lands after B with a later write time → B stays visible, a normal resend is still `dedup_skipped` against B, and after B itself is acked the next one goes out. This test fails against the previous script. `test_legacy_ack_by_write_time_still_honoured` covers old ack files.
- `--selftest` adds the same case on the Swift parser.

### P1 A poll snapshot could still land after stop()
- Each publish now takes a `PublishTicket` (seq + epoch) under `stateLock`, but only while the monitor is running and still in the poll's own run (`publishMergedSnapshot(now:epoch:)`). If it can't get a ticket, the poll does not publish and does not reschedule.
- The main-thread apply (`applyPublished`) checks again under the lock that `started` is true and that the ticket's epoch is the current one, before comparing seq. A snapshot computed before `stop()`, or before a quick stop+start, is dropped at the last step whatever the queue timing.
- `--selftest` adds `OrcaMonitor.runPublishGateSelfTest()`, a fixed-order test on a private instance (no polling, no orca CLI): ticket → `stop()` → apply is dropped; restart → the old ticket is still dropped and an old-run poll can't take a ticket; the new run applies while an older seq is dropped; when stopped, alert-only publishes don't publish either.

### Verification (round 3)
| Step | Command | Result |
|---|---|---|
| Universal build | `OUTPUT_DIR=build ./build.sh` (only writes `build/`) | `rc=0`, 0 `error:`, `lipo -archs` = `x86_64 arm64` |
| Signature | `codesign --verify --deep --strict build/VibeDeck.app` | `rc=0`, `Signature=adhoc` |
| CLI tests | `TMPDIR=<tmp> pytest -q -p no:cacheprovider --basetemp=<tmp>/bt scripts/test_notify_owner.py` | **26 passed** (24 old + 2 new). The delayed-ack case fails against the previous script. The legacy case passes on both by design. |
| Binary self-test | `TMPDIR=<tmp>/tmp NOTIFY_OWNER_STATE_DIR=<tmp>/state NOTIFY_OWNER_NO_POST=1 VIBEGAUGE_HISTORY_CACHE=<tmp>/usage-daily.json build/VibeDeck.app/Contents/MacOS/VibeDeck --selftest` | `rc=0`, same final pass line, isolated state dir stays empty. This includes the late-ack parse case and `runPublishGateSelfTest`. |

The publish-gate self-test was not run against the old binary (`applyPublished` / `PublishTicket` did not exist there).
Not touched: `/Applications/VibeDeck.app`, `~/.local/lib/orca-bot-shared/`, real QQ. No push.
