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
