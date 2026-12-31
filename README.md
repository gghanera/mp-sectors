[English](README.md) | [Русский](README.ru.md) | [Releases](https://github.com/gghanera/mp-sectors/releases)

# MP Sectors — a multi-sector Mindustry campaign

One coordinator plus up to **5 simultaneously loaded sectors** and **10 players**.
Players join the coordinator, open the sector map and land wherever the campaign allows.
Each sector runs as its own headless Mindustry server, so the world keeps running while
players are elsewhere.

This repository contains everything needed to build and run the setup:

| Component | Path | What it is |
|---|---|---|
| **mp-sectors** | `src/`, `mod.hjson` | Server mod: coordinator, sector instances, snapshots, research sync, chat relay |
| **mp-campaign** | `client/` | Client mod: sector map, landing, snapshots, Time Control, cross-sector chat, multiplayer research |
| **any-research** | `any-research/` | Standalone research bridge for servers **without** mp-sectors (not shipped with the campaign; its research client is built into `mp-campaign`) |
| **Coordinator / launcher** | `mp-sectors.ps1`, `client/src/.../ServerProcess.java` | Starts the home sector and spawns sector servers on demand |
| **Docs** | `docs/` | Full Russian description and changelog |

The official Mindustry server/client jars are **not** committed. `fetch.ps1` downloads them
from the official Anuken/Mindustry releases.

---

## Requirements

- **Windows** (the launcher and scripts are PowerShell; the Java mods themselves are portable).
- **PowerShell 7** (`pwsh`).
- **JDK 17 or newer** on the server. The Steam-bundled JRE is trimmed and cannot run a
  dedicated server; the launcher looks for `JAVA_HOME` or `java` in `PATH`.
- Mindustry **build 160.8** (the mods target 160; min game version 160).
- For remote play: **Radmin VPN / ZeroTier / Tailscale**, or port forwarding. Steam
  networking is experimental and disabled by default.

---

## Quick start

### 1. Server

```powershell
git clone https://github.com/gghanera/mp-sectors.git
cd mp-sectors

.\fetch.ps1                 # downloads libs\server-release.jar
.\build.ps1                 # builds build\mp-sectors.jar
.\mp-sectors.ps1 coordinator
```

The coordinator prints:

```
coordinator ready: game 127.0.0.1:6567, http 127.0.0.1:8090
```

Players connect to `IP:6567` like to a normal Mindustry server. The coordinator hosts the
**home sector**; other sectors are started on demand.

No campaign folder is needed: with an empty `campaign\` the coordinator creates a new Serpulo
campaign and generates **Ground Zero** on first start. Pass `-Moderator <your Mindustry name>`
to `mp-sectors.ps1 coordinator` so you can use pause, snapshots and the admin panel; `-Planet
erekir` starts the Erekir campaign instead. To keep an existing campaign, copy its folder into
`campaign\` before starting.

Stop it with:

```powershell
.\mp-sectors.ps1 coordinator-stop
```

### 2. Clients

Every player copies into `%APPDATA%\Mindustry\mods` (Steam: `...\saves\mods`):

- `mp-campaign.jar` — sector map, landing, snapshots, chat **and multiplayer research**.

Then restart Mindustry and join `IP:6567`.

> The old `any-research.jar` is no longer needed: research is part of `mp-campaign` since 2.6.0.
> Remove it from the mods folder (and from `<server>/config/mods` if you copied it there) — the
> mod logs a warning and skips its own research patch while the standalone jar is present.

### 3. In-game launcher (optional)

Instead of PowerShell, open **Main menu → “Сервер кампании”** (bottom-left) or press `F9`.
The launcher writes `coordinator/config/mp-coordinator.json`, copies the mods, starts the
server jar on the game JRE and shows status. It also has a **“Карта”** button that opens the
server's campaign map before you connect. On a fresh campaign your player name becomes the
first moderator.

### 4. One-file server installer

Download **`Install-MP-Sectors.cmd`** from the repository root (or the release assets) and
run it on the server PC. It:

- downloads the latest release and installs the server into `.\MP-Sectors`;
- puts `mp-campaign.jar` next to itself for the players;
- checks/installs Java 17+ and PowerShell 7 if needed;
- creates `start-server.cmd`, `stop-server.cmd`, firewall rules and a desktop shortcut.

It does **not** include a campaign, and does not need one: run `start-server.cmd` and the
coordinator creates a new Serpulo campaign (Ground Zero). To continue an existing campaign,
copy its `campaign` folder into `MP-Sectors\campaign` **before the first start**. If the server
has already run, stop it and replace the whole `campaign` folder (including its `home.json`);
deleting `home.json` starts a new campaign at Ground Zero instead.

---

## How it works

```
player ── TCP ──> coordinator (home sector, game port 6567)
                       │
                       ├── HTTP API :8090  (sector list, landing, snapshots, chat, history)
                       │
                       ├── instance 6570  sector A
                       ├── instance 6571  sector B
                       ├── instance 6572  sector C
                       └── ...
```

- The coordinator is a normal headless Mindustry process with the **mp-sectors** mod.
- It hosts the home sector and keeps the campaign folder (`campaign/`): sector saves,
  `SectorInfo`, research, home, notes, history.
- When a player lands on another sector, the coordinator starts a headless server for it
  (up to `maxSectors`, including the home), waits for the port, and tells the client where
  to connect.
- All instances share the same campaign folder. Research is merged live through
  `campaign/unlocks.json`; launch costs and accelerator requests travel through
  `campaign/requests/`.
- An empty instance saves and shuts down after `idleStopSeconds`.

---

## Features

### Sector map and landing

- `N` (or pause → planet map) opens the campaign map with the coordinator's data.
- Sectors are gated by the campaign: starting sector, neighbouring story sectors, numbered
  sectors after a better core, other planets only via an existing base.
- Landing on a sector without a base opens the vanilla core loadout dialog; the schematic
  and resources cost is deducted from the source sector.
- Lost/broken sectors are detected (no core / not a campaign map), saved, marked unowned and
  regenerated on the next landing. **Destroyed-building plans** (the `B` ghosts) are carried
  into the regenerated sector.
- Normal landing and the Interplanetary Accelerator play the vanilla launch animation.
- Thorium reactors explode like vanilla: `reactorExplosions` is forced on when a sector loads.

### Campaign snapshots

- The whole campaign is copied every 10 minutes to `F:\MP-Sectors\backups` (configurable
  with `snapshotDir`), keeping the newest **50**.
- **Daily** snapshots: the first snapshot of a day is also stored in `backups\daily\<date>`
  and kept for **7 days**.
- **Before-restore** snapshot: every rollback first creates `before-restore_<date>` so a bad
  restore can be undone.
- Startup **integrity check**: each snapshot must contain a readable `.msav`; broken ones are
  marked “повреждён” and cannot be restored.
- Manual snapshot: `Ctrl+S` (moderators) or the “Создать снимок” button; `mpsnapshot` in the
  coordinator console.

### Cross-sector chat

Players in different sectors see each other's chat:

- each sector server forwards `PlayerChatEvent` to the coordinator (`POST /chat`);
- clients poll `GET /chat?since=<id>` every 2 seconds and add messages from other sectors
  to the normal chat as `[sector] Name: text`;
- messages from your own sector are skipped (vanilla already shows them);
- the buffer is 200 lines, stored in `campaign/chat.json` and kept across restarts;
  commands are not relayed; the server word filter applies to local chat, relayed lines are not filtered.

### Moderators

Moderators can pause, change speed, abandon sectors and manage snapshots. The list is
`campaign\moderators.json`. On a new campaign it is created with the host's name: the in-game
launcher uses your player name, `mp-sectors.ps1 coordinator -Moderator <name>` uses that name,
and `GGhanera` is the fallback when neither is given:

```json
["GGhanera", "IgorPank"]
```

- manage it from the server console: `mpmod add <name>`, `mpmod remove <name>`, `mpmod list`;
- editing the file by hand is also supported; changes are picked up without a restart;
- the coordinator and every instance share the file; permissions are checked on the client
  and on the server;
- regular players cannot pause, change speed, abandon a sector or restore snapshots.

### Admin panel (moderators)

`mp-campaign` 2.1.3+ adds an in-game admin panel: press **F10** (also in the main menu,
where the player entity does not exist yet) or use the **«Админка»** button on the campaign
map. It talks to the coordinator's `POST /admin` and checks the player name against
`campaign\moderators.json`.

From the panel a moderator can:

- **pause / resume** the home sector and every running sector at once;
- set the campaign **speed** to `x0.5`, `x1`, `x2` or `x4`;
- create a **snapshot** without leaving the game;
- **stop** a running sector (it is saved first, players are disconnected);
- **kick** a player from the home or any running sector;
- **add or remove moderators**;
- read the last 150 lines of the coordinator or a sector **log**.

Pause, speed and kick are relayed through `campaign\requests`: the coordinator writes a command
and each instance reads it within ~2 seconds, so the panel does not need direct access to the
sector ports. Moderator actions are written to `campaign\history.json`.

The HTTP API still has no token, so the panel is meant for a trusted network
(Radmin/VPN/LAN). Do not expose port `8090` to the internet.

### Map UI

- **Sector stats**: wave, core items/capacity, production, imports and exports per minute.
- **Filters**: All / Bases / Attacked / Allowed, with a clickable sector list.
- **Legend**: base, attacked, not unlocked, “you are here”.
- **Names and notes**: “Заметка” stores a custom sector name and note in
  `campaign\notes.json`.
- **History**: landings, captures, losses, home changes, launch pads, snapshots, restores and
  notes in `campaign\history.json`.

### Other campaign features

- **Research sync**: multiplayer research is built into `mp-campaign` (client) and `mp-sectors`
  (server); unlocks are merged into `campaign/unlocks.json` and applied live in all running sectors.
- **Launch pads**: “Направить пусковые площадки” points every pad on the planet at the
  selected sector; running instances pick the change up in ~2 seconds.
- **Time Control** (`sk7725timecontrol`) is mirrored onto the server: the speed slider
  changes the world for everyone in that sector.
- **Pause** (`Space` / `/pause`), **pause all** (`/pauseall` / `/resumeall`), **abandon**
  (`/abandon` or the pause-menu button), and the vanilla **Interplanetary Accelerator** are
  supported. Pause-all freezes the home and every running sector and blocks landing on new
  sectors until `/resumeall`; returning to the home lobby is still allowed.
- **Two windows on one PC** for testing: duplicate clients are allowed by default.

### Campaigns, bans, mentions and mod updates (2.4.0)

- **Mentions**: `@nick` in chat highlights the whole message (and plays a sound when it is your
  nick) in every sector.
- **Proper bans**: reason, duration and author. `/ban <name> [hours] [reason...]`
  (`0` hours = forever); the admin panel has a «Забанить...» dialog with reason and duration
  and shows the expiry. Expired bans stop applying automatically.
- **Companies**: named campaign slots in the admin panel. «Новая» archives the current
  campaign and starts a clean one (fresh sectors and an empty research list; moderators and
  bans are kept);
  «Переключить» archives the current company and loads the selected one. Archives live in
  `companies\<name>`; the active one stays in `campaign/`.
- **Mod distribution**: the map's «Моды» button downloads the coordinator's current
  `mp-campaign.jar`. If the running game locks the jar, it is saved to
  `%APPDATA%\Mindustry\mp-campaign-updates` with instructions to replace it manually.
- **API**: `/mods`, `/download?file=...`; `/status` adds `company`, `companies` and bans as
  objects (`name`, `reason`, `by`, `created`, `expires`).
- **2.4.1 fix**: the client crashed after creating a company because `companies` is an array of
  objects, not strings. The client now reads both forms; the server is unchanged (0.6.0).
- **2.4.2 save fixes** (server 0.6.1): a campaign-wide save lock keeps snapshots from copying a
  new `.msav` next to old sector info; research updates are serialized and no longer overwrite
  each other; stopping a sector waits for its save before a new instance may start; loading an
  old sector no longer pours its items/blocks into the campaign's research; a sector whose info
  is damaged is recovered from its save instead of being regenerated.
- **2.4.3 fix** (server 0.6.2): company archives are copied to a temporary folder first, so a
  failed archive no longer deletes the previous copy of that company.
- **2.4.4 company fixes** (server 0.6.3): a new company starts at the planet's starting sector,
  not at the last home; home players are disconnected and new connections blocked while the
  campaign is swapped; a crash during the swap is recovered from `campaign.old/new/restore`;
  company names cannot collide with temp folders or Windows device names; a failed copy of
  research/moderators/bans aborts creation instead of silently losing them.
- **2.4.5** (server 0.6.4): crash recovery prefers the whole `campaign.old` over a possibly
  partial copy; company switch only accepts a directory.
- **2.4.6** (server 0.6.5): the campaign's starting sector (Ground Zero / the planet start)
  keeps endless waves; it no longer switches to the finite tutorial capture wave and goes silent
  after being captured.
- **2.4.7** (server 0.6.6): the start sector's wave timer is reset on load, so the next wave
  starts immediately instead of waiting for a stale tutorial timer.
- **2.4.8 company-switch fixes** (server 0.6.7): snapshots are tagged with their company and
  hidden/rejected across companies; landing is frozen while a company is swapped; the moderator
  who switches cannot be locked out by the target's moderator list.
- **2.4.9** (server 0.6.8): snapshot/daily pruning is per company, so another company's
  activity can no longer delete this company's backups.
- **2.5.0 — playing from scratch** (server 0.7.0, client 2.5.0): an empty `campaign/` now
  creates its own campaign and generates the planet's start sector (Serpulo Ground Zero by
  default, Erekir with `planet`/`-Planet erekir`) instead of refusing to boot; the first
  moderator is the launcher's player name (`moderator`/`-Moderator`, `GGhanera` fallback);
  `fetch.ps1` works on PowerShell 7; `init`/`coordinator` create `home.json`; a `home.json`
  that names a sector without a save falls back to the newest save and is repaired; the
  source-build launcher finds `client\build\mp-campaign.jar`; `test-fresh.ps1` covers the
  empty-install path.
- **2.5.1** (server 0.7.1, client 2.5.1, any-research 1.0.1): the endless Ground Zero lobby no
  longer blocks its own tech-tree nodes (`SectorComplete`), so the campaign can leave the first
  sector; a lost home is rebuilt without restarting the coordinator; the home is no longer shown
  as attacked and the next wave waits a minute; every start checks all Serpulo/Erekir sector info
  (a base whose save is gone is marked unowned); `home.json` is validated; the watchdog keeps the
  launch loadout; `/mods` serves `any-research.jar`; a failed start closes the game port.
- **2.5.6 — full review round** (server 0.7.6, client 2.5.6, any-research 1.0.4): snapshot name
  traversal blocked; restore/company swap use an atomic gate; `/home` refuses running/booting
  sectors; server computes launch cost/loadout and verifies accelerator; item/amount overflow
  clamped; HTTP body cap/cached pool; chat spoof and rate limits; daily snapshots per company;
  research from running bases no longer refunded; Ground Zero/Onset capture semantics; standalone
  any-research objectives; client map pause, ban-hours, refresh races, launcher pid/readiness/JRE;
  `fetch.ps1` partial downloads and instance cleanup; docs aligned.
- **2.5.7 — follow-up review fixes** (server 0.7.7, client 2.5.7, any-research 1.0.4): landing checks
  and charges the source core in one atomic step (two simultaneous landings cannot both go free);
  accelerator cargo from a running sector is forwarded to the destination instead of being cleared;
  the stop wait is 300 s (the coordinator's 180 s instance budget plus the home save); `checkPid` rejects the game client
  and verifies the pid file start time; the installer sorts zip names by version; a coordinator
  token can be entered next to the manual URL and is forwarded to instances from config or env.
- **2.5.8** (server 0.7.8, client 2.5.8 (version bump only), any-research 1.0.4): a new company now starts
  with **no research** — `unlocks.json` is written as `[]` and the coordinator relocks the
  in-memory content, so the tech tree is passed again from the start; the archived company keeps
  its own research and gets it back when switched to.
- **2.6.0 — one client mod** (server 0.7.9, client 2.6.0): the client half of Research is merged
  into `mp-campaign`; players install one mandatory mod and delete the old `any-research.jar`
  (the mod warns and skips its own patch while it is present). The server half stays in
  `mp-sectors`; `/mods` and the installer now ship only `mp-campaign.jar`. The `any-research`
  project remains as a standalone mod for servers without mp-sectors and is not part of the
  campaign package.
- **2.6.2 — full campaign pass** (server 0.7.11, client 2.6.2): raw resources (`lead`, `coal`,
  `graphite`, `silicon`, `titanium`, `thorium`, `beryllium`, `tungsten`, `oxide`, `carbide` and the
  liquids) now persist as tech-tree unlocks: the dedicated server scans the live core like vanilla
  `Control.update`, and `UnlockEvent` no longer drops items/liquids, so producing them opens their
  zero-cost "produce X" nodes and survives restarts. A won sector now handles
  `SectorCaptureEvent`: a captured instance saves, marks the sector and stops at once instead of
  holding a `maxSectors` slot for the idle timeout, and a captured home reloads too. Campaign JSON
  is serialized through one lock (Mindustry's shared `JsonIO` is not thread-safe), and atomic file
  replaces retry on Windows sharing violations. `test-campaign.ps1` plays every story sector and the
  whole tech tree of Serpulo and Erekir; `test-admin.ps1` also works without an existing campaign.
- **2.6.1** (server 0.7.10, client 2.6.1): the endless start/home sector now gets a real wave
  timer — `waveTimer=true` with a 3-minute spacing instead of the tutorial's `waveTimer=false`
  and 2-hour default — so the HUD shows the countdown ("Волна через N") instead of "Ожидание..."
  and waves arrive on schedule. The `winWave=9999` display is the endless cap, not a wave count.
- **2.5.2** (server 0.7.2, client unchanged 2.5.1): a new company always starts at the planet's
  starting sector (Ground Zero on Serpulo) with all sector saves reset; the home can be attacked
  and has enemy waves; losing the home resets it to the starting sector; `home.json` is honoured
  only while its save exists, so imported saves no longer become the home automatically.
- **2.5.3** (server 0.7.3, client 2.5.2, any-research 1.0.2): builds and tests target Mindustry
  **160.8**; `fetch.ps1` defaults to v160.8; all three mods were rebuilt against the new client
  and server jars. No gameplay changes.
- **2.5.4** (server 0.7.4, client 2.5.2, any-research 1.0.2): `unlocks.json` is now authoritative for
  the process's in-memory tech flags too: after a reset to `[]` the server relocks all research
  (core gates false) instead of keeping content unlocked from the save. Items/liquids stay usable.
- **2.5.5** (server 0.7.5, client 2.5.2, any-research 1.0.3): research costs are charged in full
  from the live core (stale host progress and the team item pool no longer make them free), and
  `SectorRunner.save()` refreshes `SectorInfo` from the core so spent items persist. Ground Zero
  now counts as completed only after its capture wave (10) is survived; the home stays endless
  and attackable. Guests defer sector objectives to the server.

### Co-op tools (2.3.0)

- **Campaign notifications**: landing, capture, loss, attack and «attack repelled» are written
  to the chat of every sector, not only to the history.
- **Event feed**: the map's «События» button opens the last 50 events; events with a sector
  have a «Показать» button that selects it on the map.
- **Sector search and sort**: the sector list has a search field (name/note/key) and sorting
  by name, wave or production.
- **Admin health and bans**: the admin panel lists campaign bans (ban/unban), uptime,
  snapshot count and last snapshot, free disk space and JVM memory.
- **`/who` and «Кто где»**: `/who` prints who is in which sector; the map's «Кто где» button
  opens the same list. Names come from the coordinator's live player count.
- **Chat survives restarts**: the last 200 lines are stored in `campaign/chat.json` and
  reloaded by the coordinator (and after a snapshot restore). `@nick` mentions are highlighted
  and play a sound; each player is limited to 5 cross-sector lines per 10 seconds.
- **`/speedall <x>`**: change the speed of the home and every running sector at once.
- **`/snapshot` in chat**: a moderator can create a campaign snapshot without Ctrl+S.
- **Snapshot comments** (`Комментарий` in the snapshot window) and **per-sector restore**
  (`Сектор...`): restore one non-home sector from a snapshot; the home is still restored with
  the full campaign.
- **Campaign-wide bans**: `/ban <name>`, `/unban <name>`, `/bans`; the list lives in
  `campaign/bans.json` and applies to the home and every sector.
- **Watchdog**: if an instance crashes, the coordinator writes it to chat/history and restarts
  it, up to 3 times in 10 minutes.
- **Global player limit**: direct connections to an instance port are now counted; if the
  campaign stays over `maxPlayers` for 5 seconds, extra players are kicked.
- **Version check**: the coordinator reports `serverVersion` and `campaignVersion`; the client
  shows «Обнови mp-campaign» if the versions differ. The coordinator also checks GitHub
  Releases once a day and logs a newer version (no auto-download; disable with
  `"updateCheck": false`).

---

## Configuration

### Coordinator (`coordinator/config/mp-coordinator.json`)

| Field | Default | Meaning |
|---|---|---|
| `campaign` | — | Absolute path to the campaign folder |
| `httpPort` | `8090` | HTTP API port |
| `gamePort` | `6567` | Home sector game port |
| `maxSectors` | `5` | Loaded sectors including home |
| `maxPlayers` | `10` | Total players |
| `playerLimit` | `5` | Per-sector player limit |
| `instanceBasePort` | `6570` | First port for sector instances |
| `idleStopSeconds` | `60` | Stop an empty instance after this |
| `autosaveSeconds` | `60` | Home autosave interval |
| `snapshotDir` | `F:\MP-Sectors\backups` | Snapshot folder (empty = `backups` next to campaign) |
| `updateCheck` | `true` | Check GitHub Releases once a day and log a newer version |
| `memoryMb` | `1024` | JVM heap per instance |
| `allowDuplicateClients` | `true` | Allow two windows from one PC |
| `planet` | `serpulo` | Planet for a brand-new campaign (`serpulo` or `erekir`) |
| `moderator` | — | First moderator of a brand-new campaign (host name) |
| `serverJar`, `javaPath` | — | Server jar and JDK paths |

### Campaign files

```
campaign/
  sectors/<planet>-<id>.msav   sector saves
  info/<planet>-<id>.json      SectorInfo
  home.json                    current home sector
  unlocks.json                 shared research
  moderators.json              moderator names
  bans.json                    campaign-wide bans
  chat.json                    last 200 chat lines
  paused.flag                  campaign-wide pause marker
  notes.json                   custom sector names/notes
  history.json                 campaign log
  requests/                    transient launch/accelerator requests
```

Back up `campaign/` — it is the whole campaign.

---

## Commands

**In-game client**

| Key / command | Action |
|---|---|
| `N` | Sector map |
| `F9` | Campaign server launcher |
| `Space` | Pause / resume (moderators) |
| `Ctrl+S` | Snapshot now (moderators) |
| `Escape → “Покинуть”` | Abandon sector (moderators) |

**Chat commands**

| Command | Action |
|---|---|
| `/pause` | Pause / resume (moderators) |
| `/pauseall` | Pause the whole campaign and block landings (moderators) |
| `/resumeall` | Resume the whole campaign (moderators) |
| `/speed <x>` | Game speed, e.g. `4` or `0.5` (moderators) |
| `/speedall <x>` | Speed of the whole campaign (moderators) |
| `/snapshot` | Create a campaign snapshot (moderators) |
| `/who` | Who is in which sector |
| `/ban <name> [hours] [reason...]`, `/unban <name>`, `/bans` | Campaign-wide bans with an optional duration and reason (moderators) |
| `/abandon` | Abandon sector (moderators) |
| `/anyresearch ...` | Internal: sent by `mp-campaign`, handled by the server ("Any Research") |

**Server console**

| Command | Action |
|---|---|
| `mpsave` | Save the current sector |
| `mpsnapshot` | Snapshot the campaign now |
| `mpmod add\|remove\|list` | Manage moderators |
| `anyresearch <name>` | Research a node (admin) |
| `pause`, `pauseall`, `resumeall`, `speed <x>`, `speedall <x>`, `abandon` | Campaign controls |
| `who` | Who is in which sector |
| `mpsnapshot` (snapshots), `ban`/`unban` (vanilla console) | See the chat commands for shared bans |

---

## Building from source

```powershell
# server mod
.\fetch.ps1
.\build.ps1                  # build\mp-sectors.jar

# client mod (needs the desktop jar); includes multiplayer research
.\fetch.ps1 -Client          # client\libs\Mindustry.jar
cd client
.\build.ps1                  # client\build\mp-campaign.jar
```

The `any-research` folder still builds a standalone mod for servers **without** mp-sectors
(`cd any-research; .\build.ps1 -GameJar ..\client\libs\Mindustry.jar`); it is not part of the
campaign package — campaign players install only `mp-campaign.jar`.

The build scripts use `javac --release 17` and `jar` from the JDK.

Create a player-facing zip (mods + scripts + docs):

```powershell
.\package.ps1 -Version 2.6.2     # dist\MP-Sectors-2.6.2.zip
```

Smoke-test the moderator admin endpoint (starts a throwaway coordinator on a temp copy of
the campaign, or on a fresh campaign when `campaign\` does not exist):

```powershell
.\test-admin.ps1
```

Check that an empty install starts by itself (starts a throwaway coordinator with no campaign
twice: the first run generates Ground Zero / Onset, the second must load it):

```powershell
.\test-fresh.ps1
.\test-fresh.ps1 -Planet erekir
```

Play through the whole campaign (every story sector and the full tech tree of both planets;
takes about 5–6 minutes, or pass `-Planet serpulo` / `-Planet erekir` for one):

```powershell
.\test-campaign.ps1
```

Check that a won sector instance is handled by `SectorCaptureEvent` (saved, marked captured and
stopped at once with `exit.reason=gameover`):

```powershell
.\test-instance-capture.ps1
```

---

## Networking

- Recommended: **Radmin VPN / ZeroTier / Tailscale**. Players connect to the host's virtual IP.
- Or forward TCP+UDP `6567` and `6570–6574`, plus HTTP `8090` for the map.
- The Windows firewall must allow inbound `8090` and the game ports; Radmin is often treated
  as a “public” network.
- **Steam networking is off by default.** The Steam provider breaks the dedicated-server
  handshake; use TCP instead. `mp-sectors.ps1` enables Steam only with `-Steam`.
- Steam saves are not touched; the campaign is a separate `campaign/` folder.

---

## Troubleshooting

| Problem | Fix |
|---|---|
| Server exits right after start | The Steam JRE is trimmed. Install JDK 17+ and set `JAVA_HOME` or the **Java** field in the launcher. |
| “Не удалось запустить сектор” | The save has no core or is not a campaign map; land again to regenerate it. Plans are preserved. |
| Map does not open / “Координатор недоступен” | Check `http://IP:8090/status`, the firewall and the **Адрес** button. |
| Client and server mod versions differ | Update both `mp-campaign.jar` and `mp-sectors.jar`; the client mod is visible and version-checked. |
| Chat from other sectors is missing | All players need `mp-campaign.jar` 2.1.1+; the server needs the updated `mp-sectors.jar`. |
| Snapshot marked “повреждён” | The copy is incomplete; use another snapshot. The coordinator logs the check at startup. |

---

## Links

- [Latest release](https://github.com/gghanera/mp-sectors/releases/latest)
- [Русский README](README.ru.md)
- [Full Russian description and changelog](docs/MP-Sectors-полное-описание.txt)
- [Any Research README (English)](any-research/README.en.md)
- [Any Research README (Russian)](any-research/README.md)
- [Client mod README](client/README.md)

## License

No license has been chosen yet. If you plan to redistribute or accept contributions, add one
(for example MIT) before publishing.
