# AGENTS.md — guide for AI coding agents working on jam-station

This is the canonical agent guide. `CLAUDE.md` and `.github/copilot-instructions.md`
point here. Keep all three in sync by editing only this file.

**Working in a specific seat?** This file is the architecture and conventions; the
`docs/JAMINEER-*.md` docs are the workflow/process layer for each role — how to
deploy that part of the system, when to check in before proceeding, and the
hard-won gotchas specific to it: `JAMINEER-DEV.md` (backend/full-stack),
`JAMINEER-SUPPORT.md` (ops/troubleshooting/family support), `JAMINEER-UX.md`
(design work), `JAMINEER-SESSION.md` (the native Mac/iOS apps). Read the relevant
one alongside this file, not instead of it.

**Do this automatically, every session, before doing any work here**: if the role
isn't already obvious from what's being asked, ask "What role would you like today —
Dev, Support, UX, or Session?" and read that `JAMINEER-*.md` file before proceeding.
If the request already makes the seat obvious (e.g. "the station's down" → Support,
"add a new panel to index.html" → UX), just read that doc without asking. Don't wait
to be told to read it.

## What this project is

A personal, multi-channel internet radio station for one person, family, and a few
approved friends. It runs as a slab system on a home Mac mini and is public at
**https://jam-station.runslab.run** (named Cloudflare tunnel). An AI DJ (Claude
tool-calling) finds and queues live shows from the Internet Archive's Live Music
Archive; a growing CD collection ("LISTEN AND RIP") is ripped on the host and served
to members. Personal use only — never add features that download from, or rebroadcast,
DRM'd/subscription sources (Spotify, Apple Music, YouTube audio). Those services are
integrated *playlist-only*: the AI curates via their official APIs, their native apps play.

## Architecture in one paragraph

`brain` (FastAPI, `brain/app/`) is the only custom service. It owns channel definitions
and members/sessions (**Postgres** via slab-postgres — SQLite is gone, see `db.py`'s
docstring), searches archive.org (community `avg_rating` is the quality signal), runs
the Claude tool loop (`dj.py`), does its own auth (magic link + code + passphrase —
no Clerk/OAuth, deliberately), and serves two no-build UIs: `static/index.html`
(desktop) and `static/mobile.html` (served by user-agent). `liquidsoap`
(`liquidsoap/radio.liq`) polls `GET /api/next?channel=<slug>` per channel, crossfades,
and feeds `icecast` (one mount per channel); it self-reloads when the channel list
changes. CD ripping runs **on the host** (`tools/`), not in a container — slab forbids
host mounts, so the ripper hands finished MP3s to the brain's music volume via
`docker cp`. Wiring: `system.toml` (slab). `docker-compose.yml` still exists for the
full local stack (incl. navidrome, which slab doesn't run yet).

## Layout

```
brain/app/main.py            FastAPI routes (thin — logic lives elsewhere)
brain/app/channels.py        channel manager: seeds, queue top-up, next_track, prefetch
brain/app/dj.py              AI DJ: system prompt, TOOLS schema, tool loop
brain/app/auth.py, mail.py   invite/approve, magic link + 8-char code, sessions; SMTP or console
brain/app/covers.py          album enrichment: MusicBrainz year/tracklist, Cover Art Archive/iTunes art
brain/app/spot.py            photograph music in the wild, vision API identifies it
brain/app/admin.py           /admin status collectors (icecast/liquidsoap/db/disk/rip/queues/uploads) — cheap, tolerant, never 500s
brain/app/engineer.py        Station Engineer: dj.py-pattern tool loop for /admin's chat, ops tools not music
brain/app/static/admin.html  the owner-only "engineer's booth" — status cards + engineer chat, no build step
brain/app/adapters/          one module per audio source (archive.py, library.py, phishin.py, cc.py, attic.py);
                              blend.py is not a source of its own — it genre-balances ACROSS library + attic
                              (RADIO100), reusable via query.sources for future multi-source channels
brain/app/db.py              Postgres via a ?->%s facade — no ORM, keep it that way
brain/app/static/index.html  the whole desktop UI (single file, vanilla JS, no build step)
brain/app/static/mobile.html the mobile-web FUNNEL (see Clients), served by user-agent
brain/tests/                 pytest; conftest mocks archive.org AND isolates the DB (see below)
session/                     "Session" — native SwiftUI clients (SessionCore + macOS app + ios/)
session/Makefile             make run (mac) · make ios-sim · make ios-phone · make ios-ipad
liquidsoap/radio.liq         radio engine config (liquidsoap 2.2.x)
tools/                       host-side CD pipeline: rip-cd.sh, cd-watch.sh, cd-tick.sh, cd-name.py
tools/attic-server.py        the SHELF SERVER: serves vault music (AFP TC) to the brain over HTTP
tools/attic-genres.py        one-shot MusicBrainz artist→genre pass -> _genres.json per vault root
tools/mini/, tools/euler/    launchd plists + helpers (watcher, backups, jam-cdd FDA helper)
tools/jammer/                embeds the live now-playing card inline in kitty (see Gotchas)
system.toml, slab/           the slab system (jam-brain, jam-icecast, jam-radio)
docs/                        architecture.html + DESIGN-*.md (auth built; family/network on hold)
```

## Commands

```bash
cd brain
pip install -r requirements-dev.txt
pytest        # must pass before any commit. Needs a reachable Postgres (slab's is fine):
              # tests create and use <dbname>_test, drop its schema fresh per test, and
              # NEVER touch the configured database — on the mini that is production.
uvicorn app.main:app --reload --port 8080

liquidsoap --check liquidsoap/radio.liq   # after touching radio.liq (apt 2.2.4 close enough)
```

### Deploy

```bash
git push origin main
ssh jason@jasons-mac-mini 'cd ~/business/jam-station && git pull --ff-only'
slab -N jasons-mac-mini deploy jam-brain
```

**`slab deploy` builds from the MINI's checkout (`~/business/jam-station`), not your
local directory** — pull on the mini first or you ship the previous commit. From euler
use `ssh -i ~/.ssh/id_euler`. Verify after: `curl -s https://jam-station.runslab.run/health`.

**Giving a new slab app a public `<name>.runslab.run` URL is a TWO-part manual step, and
one of those parts you (Jason) do by hand in the Cloudflare dashboard — an agent can't do
it:**
1. `~/.cloudflared/config.yml` on the mini needs one more ingress rule, same shape as the
   existing entries: `hostname: <name>.runslab.run`, `service: http://127.0.0.1:8080`,
   `originRequest.httpHostHeader: <name>.localhost` (append before the trailing
   `service: http_status:404` catch-all, which must stay last). Reload with
   `launchctl kickstart -k gui/$(id -u)/run.slab.tunnel`.
2. **The actual DNS record.** `cloudflared tunnel route dns` looks like the obvious tool
   but is a trap here: the mini's `cert.pem` is hard-scoped to a *different* zone
   (`cairnlabs.io`), so that command silently creates `<name>.runslab.run.cairnlabs.io`
   instead of `<name>.runslab.run` — wrong record, not even an error. The real
   `<name>.runslab.run` CNAME (pointing at the tunnel) gets added by hand in the
   Cloudflare dashboard, in the `runslab.run` zone specifically. An agent without
   dashboard access is stuck after step 1 — say so rather than guessing at DNS tooling.

(Learned the hard way 2026-08-07 wiring up jam-listen — left one harmless orphaned
`jam-listen.runslab.run.cairnlabs.io` CNAME from the wrong-zone attempt, safe to delete
whenever you're in the cairnlabs.io zone anyway.)

## Conventions

- **Keep dependencies minimal.** Runtime deps are fastapi, uvicorn, httpx, anthropic,
  psycopg. No ORM, no task queue, no frontend framework. The web UIs are single static
  files with vanilla JS — they must work from a browser with no build step.
- **The path IS the tags.** The catalog reads artist/album/title from folder and file
  names, never from ID3. Fix names, not tags. Three filename forms (`adapters/library._meta`):
  `Artist - Title.mp3` (loose), `Artist - Album/07 Title.mp3` (a normal ripped CD — artist from the
  folder), and **`Various Artists - iSS.1/03 Pink Floyd - Speak to Me.mp3`** (a mix — the track
  number is stripped FIRST so a per-track artist survives). For a Various-Artists comp: folder
  `Various Artists - <Album>`, files `NN <Artist> - <Title>.ext`, and a `_album.json` with an
  explicit `"artist"` (e.g. `"Various Artists"`) — that overrides the first-track artist on the
  shelf card. (`iSS.1` — "Isabella + Sofia Songs #1", a homemade disc — is the worked example.)
- **Album art = files in the album folder, no DB.** `_cover.jpg` is the single primary front cover
  (grid/now-playing/lock-screen). Additional typed images are `_art-<slug>.jpg`
  (`tracklist`/`back`/`disc`/…). `library.album_images(dir)` returns `[{type,url}]` (front first);
  `api_library_album` includes `images`; upload is `POST /api/library/cover` with a `type` form
  field (`front`→`_cover.jpg`, else `_art-<slug>.jpg`). Enricher only ever manages `_cover.jpg`.
  Mark a homemade comp's `_album.json` `{"tried":true,"itunes":true,"art_v2":true,"genres":[]}` so covers.py
  leaves it alone.
- **Where covers come from (2026-11-07).** `covers.find_cover(artist, album, dest)`: MusicBrainz release-group search →
  Cover Art Archive front, then the iTunes Search API. It accepts a candidate only when artist AND album agree after
  ignoring case, punctuation, accents, spaces, a leading "The", "feat. …" and edition tails (`[Bonus Tracks]`, `(1991)`,
  `Disc 2`; a `[Box Set]` is kept). It skips Unknown artists/albums and "Loose Tracks", never overwrites a file, and returns
  None (not a miss) when a source pushes back. MB 1 req/s, iTunes 1 search / 3 s, User-Agent `jam-station/1.0`.
  **Shelf**: `_cover.jpg` in the album folder (`art_v2` in `_album.json` = the careful pass ran). **Attic**: cached in
  `config.ATTIC_ART_DIR` = `/data/attic-art` on the `slab-jam-brain-data` volume (NOT `/cache`, which a redeploy wipes;
  never the vault), `<slug>.jpg`, misses as `<slug>.jpg.none` retried after 30 days. `covers.kick_attic()` fills it in
  the background (boot, every 10 min, and each `/api/attic/albums`); progress in `/api/attic/stats` → `covers`.
- **Adapters are the extension point.** A new audio source = a new module in
  `brain/app/adapters/` exposing track dicts (`url`, `title`, `artist`, `album`),
  plus a `source` value handled in `channels.ensure_queue()`.
- **Mix channels** (`source: "mix"`, `adapters/mix.py`) draw from several named parts at once: `query.parts` is a list of
  `{"source": "library", "folders": [...]}`, `{"source": "attic", "artist": "..."}` or `{"source": "archive", "identifiers": [...]}`, each with an
  optional `weight` (default 1). Every top-up picks ONE part by weight: a batch of shelf/vault tracks, or one whole archive.org show (which keeps its
  own `show_id`, so it links to archive.org and is not repeated until every show has been heard). A part with nothing playable is skipped. Private by
  derivation, like library/attic/blend. First use: **Pat & John** (`pat-and-john`, seeded in `channels.py`; the list comes from `~/projects/ipod/crates/scofield-metheny.txt`).
  The stereotop picks it up through its own sign-in (see stereo-ideas `AGENTS.md`).
- **RADIO100** (`source: "blend"`, `adapters/blend.py`) is full random across the
  whole shelf AND the vault — genre-balanced, not a flat `random.sample()` over
  the merged pool. It buckets every library section (`_album.json` genres) and
  every attic category (`_genres.json` tags) together, then round-robins one
  track per bucket per round before reshuffling the final order — so a 900-track
  section can't drown out a 3-track one. `blend.py` is reusable, not RADIO100-only:
  `query.sources` (default `["library","attic"]`) picks which adapters feed the
  blend, so a future channel can genre-balance a single source too.
- **New DJ abilities** = a tool schema in `TOOLS` (`dj.py`), a branch in `_run_tool()`,
  results JSON-serializable and truncated (see existing 20k cap).
- **Tests mock the network** (`httpx.MockTransport` in `tests/conftest.py`) and run in
  the dedicated `_test` database with `MIN_QUEUE=1` (next_track's background top-up
  thread races assertions otherwise). Every new endpoint/adapter needs a test.
- **`/api/next` returns `annotate:` URIs.** Titles/quotes are escaped in
  `channels._annotate()`; keep double quotes out of values.
- **UI state lives in localStorage** (accent, dance, screensaver pick, pane collapse,
  column widths, favourites) — no server round-trips for taste.
- **Site banner + machine /health.** Owner sets a banner (account panel ☺ → Site banner;
  `POST /api/owner/banner`, stored in the `settings` table) — deploy heads-ups/news, shown
  atop desktop + mobile via public `GET /api/banner`, dismissible per MESSAGE (a new text
  re-shows). `GET /health` is machine-readable for agents/monitors: `ok` keeps its original
  meaning (brain+db up — every old verify still works); `db`/`icecast`/`shelf`/`channels`/
  `banner` say which piece is down. Check /health before diagnosing "the station is broken".

## Auth, in one breath

Email is the identity; there is no identity provider (deliberately no Clerk/OAuth).
Three ways in, all in `auth.py`: a reusable **magic link** (`/k/<token>`), a
**passcode** (8 chars generated, or 6–24 owner-chosen — normalized UPPERCASE, no
spaces/dashes, at creation and at sign-in, so both must use `normalize_code`), and an
optional self-set **passphrase** (PBKDF2). The owner adding you IS the approval:
`/api/owner/add` creates the member and **emails them the link + passcode**
(`send_key_email`; "New link"/rotate re-sends a fresh pair and kills the old).
Keys are stored hashed and shown once. Sessions are 30-day HttpOnly cookies.
`mail.py` speaks SMTP; the `console` backend prints the mail so the whole flow works
with zero credentials — the mini has real SMTP secrets set on `jam-brain`.

## Clients & the shelf's sections

Five front-ends, one brain: the desktop web (`index.html`), the native **Session** apps
(`session/` — macOS, iPhone, iPad; SwiftUI; no App Store presence yet, no developer
account), the mobile web (`mobile.html`), **dad mode** (`dad.html` at `/dad`), and radio
apps hitting icecast directly.
**Old iPhones (iOS 4–9) never get either page**: `/` 302s them to `config.SLIM_URL`
(jam-listen's ES5 slim player, `jam-listen/docs/DESIGN-iphone4.md`) because both pages
render blank there. `?m=1`/`?desktop=1` still override.
**Mobile web is a FUNNEL, not an app**: station list + radio playback + sign-in (invite
links land there) + a "Session for iPhone — coming soon" teaser on Apple devices. Don't
grow it; grow the apps and the desktop.
**Dad mode (`/dad`)** is a dead-simple radio: big station-photo tiles, one play button — the
generic simple view. **Personal radio (`/<handle>`)** is the per-member evolution: the handle
is the email local part kept verbatim (`jmimick+dad@gmail.com` → `/jmimick+dad`, header
"jmimick+dad Radio"), computed by `auth.handle_for` (not stored), resolved by
`auth.member_by_handle`. The `/{handle}` route is registered LAST in main.py so real routes
win and an unknown handle 404s — don't add routes after it. Shows the whole dial today; their
contributed slice up top is a TODO (needs upload attribution).

**Family-facing pages** (all public, self-hosted on the station): `/guide` (Tailscale
contributor how-to, Session look, teases the "become a broadcaster" carriage layer — keep that
promise), `/session` + `/session/download` (the Session Mac app — zip lives in the **music
volume** `/music/_downloads/Session-mac.zip`, NOT git; re-copy on a new build via `docker cp`).
The **welcome email** (`auth.send_key_email`) links all of it: sign-in, `/<handle>`, `/session`,
`/guide`. The desktop account panel (☺) links "Your radio" + the guide for signed-in members.

## Admin — the engineer's booth (`/admin`)

Owner-only status page + chat, hidden entirely from anonymous requests (404, not 403 — the
booth doesn't exist for you). `admin.py`'s collectors (`_icecast`, `_liquidsoap`, `_database`,
`_disk`, `_rip`, `_queues`, `_uploads`) each return a tolerant `{"ok": ...}` dict — a dead
service renders as a red card, never a 500; `admin.status()` bundles them for
`GET /api/admin/status`, and `admin.html` polls that every 15s and renders one card per key.
`engineer.py` is `dj.py`'s tool-loop skeleton reused for ops instead of music — same pattern,
different toolbelt (`station_status`, `skip_track`, `flush_queue`, `resync_shelf_stations`,
`play_history`, etc.) — bolted onto the page as the "Station Engineer" chat.
**Uploads card**: `_uploads()` reads the `contributions` table (written by `POST /api/contribute`
the moment it accepts an upload — see the contributor-path section below) — total count + the
10 most recent (email, folder_name, slug, created_at). This is the Generation-2 API-key path
only; it will read 0 if nobody has ever completed a real `/api/contribute` upload, which says
nothing about the older, now-unused Generation-1 `jam-inbox.sh` path (no ledger of who sent
what there — attribution was the whole reason Generation 2 got built). There is no "who's
currently connected" stat yet — `presence.py` only tracks radio listeners/open-app heartbeats
(surfaced in the "in the room" card), not upload activity; a live-connections card would need
new tracking, not a read of something that already exists.
**New collectors must follow the same contract**: catch your own exceptions, return
`{"ok": False, "error": str(e)[:120]}` on failure, never let one dead dependency blank the
whole page (see `test_status_survives_dead_services` in `tests/test_admin.py`).
**Channels card** (added 2026-07-24, after the stale-test-channel incident below): lets the
owner take any broadcast channel off air or bring it back — a button per row, plus a
`set_channel_enabled` tool on the Station Engineer chat for the same action in plain
language. `channels.list_all_channels()` feeds it (every channel, mix-only `shelf-*`/`vault-*`
excluded, order **matches `list_channels()`'s `created_at, slug`** — deliberately NOT sorted
by `enabled`, so toggling a channel doesn't reshuffle the list the owner is looking at).
`channels.set_enabled(slug, enabled)` flips the column; `POST /api/admin/channel/toggle` is
owner-only (404 for anyone else). **Row layout lesson**: `.card.wide` spans the full page, so
a naive `justify-content:space-between` row put the toggle button far from the channel name
it controlled (confirmed by screenshot — visually disconnected, easy to mis-click). Every
other list on this page reads fine with space-between because it's boxed in a narrow
`.card`; a full-width row needs fixed-width columns with real gaps instead (`.chanrow`'s
`flex:0 0 <width>` pattern), not space-between stretched across the whole card. Keep this in
mind for any future wide-card list.

## Observability — Grafana/Loki/Prometheus (NOT in this repo)

The mini already runs an "observatory" slab system (prometheus + loki + grafana) —
**it predates jam-station's own observability and lives in a completely separate repo**:
`~/business/slab/examples/observatory` (on **euler**, the dev machine, not the mini).
Nothing here is jam-station-specific infrastructure; treat it as a shared utility the
station happens to use.

**The key fact that makes this cheap**: once `loki` is deployed, the **slab daemon itself
auto-ships every app's container logs to it** — no promtail, no `docker.sock` mount, no
per-app config. `jam-brain`, `jam-radio`, and `jam-icecast` logs were *already* flowing
into Loki (labeled `{app="jam-brain"}` etc.) before anyone built a dashboard for them —
confirm with `curl http://loki.localhost:8080/loki/api/v1/label/app/values` on the mini.

**`jam-station · health` dashboard** (added 2026-07-24, after a real incident — see
Gotchas below) lives at `~/business/slab/examples/observatory/grafana/provisioning/
dashboards/jam-station.json` on euler. Panels: max liquidsoap clock catchup (5m),
decoder/mime-error count, jam-brain error-log rate, jam-brain HTTP status codes over
time, a filtered logs panel. Two Grafana-native alert rules (`provisioning/alerting/
rules.yaml`) watch the same two symptoms and email `owner-email` (a contact point
pointed at the owner's address) when either trips — **email delivery needs
`GF_SMTP_*` secrets set on the `grafana` app** (same provider as jam-brain's own SMTP,
see `mail.py`; check names with `slab secret ls jam-brain`, set matching values with
`slab -N jasons-mac-mini secret set grafana GF_SMTP_HOST=... GF_SMTP_USER=...
GF_SMTP_PASSWORD=... GF_SMTP_FROM_ADDRESS=...`, then redeploy) — until that's set,
the rules still evaluate and show state in Grafana's UI, they just can't notify.

**The redeploy gotcha that will burn you if you skip this paragraph**: grafana's
running container was built ON EULER and *shipped* to the mini as a pre-built image
(`slab -N jasons-mac-mini deploy .`, run from euler) — it was never built from a
checkout sitting on the mini. The mini has a decoy at `~/.slab/src/examples/
observatory` that LOOKS like the live source (same file layout) but isn't wired to
anything — editing it and running `slab deploy .` there silently rebuilds from stale
content and nothing changes. Always edit `~/business/slab/examples/observatory/
grafana/` on euler, then `cd` there and run `slab -N jasons-mac-mini deploy .` FROM
EULER. Verify a provisioning change actually landed with
`docker exec slab-grafana ls -la /etc/grafana/provisioning/dashboards/` on the mini,
not just a green deploy message.

**Internal-only routes (`/api/internal/*`)**: `_is_internal` used to trust `Host: jam-brain.localhost` alone, but the Cloudflare tunnel ingress for jam-station.runslab.run sets `httpHostHeader: jam-brain.localhost`, so every public request passed (found 2026-11-25, which made `mint-session` public). It now also refuses anything carrying `cf-ray` / `cf-connecting-ip` / `cdn-loop`. Don't loosen this, and check it again if the tunnel config changes.

## Usage reports — see docs/DESIGN-usage-reports.md

One `listens` row per finished listening session (radio: when the `/stream` connection closes, on-demand: when heartbeats stop or change channel; under 30 s is not written). `presence.py` stays in-memory and calls `usage.record()` at session end. Report: `GET /api/admin/usage?days=N` (owner) or `/api/internal/usage` (host-only, what jam-listen uses: its service member `jmimick@gmail.com` is NOT an owner, so owner routes 404 for it), shown in jam-listen `#/admin` → Usage, and pushed weekly by `tools/jam-watch`. Clients tag themselves with `?client=` on `/stream` and `/api/presence`. Heartbeats are keyed per device (`aid`) because every jam-listen visitor shares one member session.

## Family / affiliate — the two layers (see docs/DESIGN-network.md, DESIGN-family-radio.md)

**Sibling project heads-up (2026-07-21):** **shoebox** — a family PHOTO-sharing app over the
attic vault — is designed, LGTM'd, and named (its own project: `~/projects/shoebox`, spec
`DESIGN.md`, mocks `docs/mocks/`). It copies jam-station's patterns
(host-daemon contract, magic-link/passcode auth, slab deploy) but is a SEPARATE app with its
own DB and member list — don't add photo features to jam-station, and don't touch **port 8519**
(reserved for its photo server; 8517 stays the music shelf server).

The family-radio vision splits into two independent, composable layers — don't conflate them:
1. **Sourcing** — how one person turns a big archive into channels on THEIR station. The
   **attic** project (`~/projects/attic`, a wiped Time Capsule vault of ripped/copied music)
   is the content engine; the **"attic" source adapter** streams vault music through
   jam-station without copying it onto the full mini. **BUILT 2026-07-20** (spec:
   `docs/DESIGN-vault-stations.md`): the vault is AFP-mounted on the **host** at
   `/tmp/tc-afp/attic-vault/` (~65 GB, artist-organized), the container can't see it, so
   `tools/attic-server.py` (stdlib, launchd `run.attic.server.plist`, port 8517) serves the
   **shelf-server contract** — `/catalog.json` (with `categories` + per-track `genres` from a
   per-root `_genres.json`, filled by `tools/attic-genres.py`) + ranged `/file/<root>/<path>` +
   `/health` — and `adapters/attic.py` consumes it via `ATTIC_SERVER_URL`
   (`http://host.docker.internal:8517`). **The contract is the extension point**: any machine
   that speaks it can feed stations (dad's Mac over the tailnet, later). Stations: **The Vault**
   (`vault`, `{"all": true}`, mounted), **Artist Spotlight** (`spotlight`, `{"spotlight": true}`,
   one random artist per top-up, mounted), and auto-synced **`vault-<genre>` category channels**
   (`sync_attic_channels`, mix-only like `shelf-*`, from the server's declared categories).
2. **Carriage** — how a family member's whole STATION appears on your dial: a station-to-station
   relay. Their jam-station makes icecast streams behind their own tunnel; yours carries the
   remote stream as a channel (extends the existing `/stream/<slug>` proxy to a remote URL).
   **COMING, not built.** This is the "become a real broadcaster" path teased at the bottom of
   `/guide`: a contributor sends folders (built, below); a broadcaster runs their own sovereign
   station that the network carries. The `/guide` page promises it — keep that promise.
   **Contributor path: two generations, one currently live, one built-and-tested-but-
   not-wired-up-yet.**

   **Generation 1 (SSH + rsync — LIVE today, Dad's currently-installed Session and his
   `jam-outbox.command` both still use this, nothing has changed for him):** a dedicated
   macOS user `mark` on the mini (non-admin, SSH pubkey-only — `Match User mark` block
   in `sshd_config`, `PasswordAuthentication no`) owns `/Users/mark/jam-inbox` outright.
   `tools/jam-inbox.sh` (launchd `run.jam.inbox`, polls every 20s) imports each new,
   settled top-level folder as its own `source=library` station — `docker cp`s the audio
   into the brain's `/music/inbox/` volume, creates the channel, ledgers it so it imports
   exactly once. Both clients ship with their own dedicated, pre-authorized SSH key baked
   in (`session/Resources/dad_key`, gitignored) so the contributor never runs
   `ssh-keygen` themselves.
   **The problem with generation 1, found live 2026-07-22:** that key is baked into
   every download of Session, and `/session/download` is a PUBLIC URL — anyone who finds
   it gets the same key, with write access to the inbox. Bounded blast radius (that
   account can only write one folder, no shell), but a real hole, and every upload was
   attributed to the same generic account regardless of who actually sent it.

   **Generation 2 (personal API keys — BACKEND BUILT + TESTED 2026-07-22, clients NOT
   yet rewired to use it):** the SaaS-API-key shape, not a shared secret in a
   downloadable app. A member signs in with jam-station's existing magic-link/passcode
   auth (nothing new there) and `POST /api/contribute/token` mints them a personal
   upload key (`contribution_tokens` table, `auth.create_contribution_token` — one
   active token per member, minting a new one revokes the old). `POST /api/contribute`
   (`Authorization: Bearer <token>`, multipart `folder` + zip `file`) validates the
   token, unzips straight into `/music/inbox/<folder>/`, and calls
   `channels.create_channel` **in-process** — no host daemon, no polling, no
   `jam-inbox.sh` involved for this path at all. Every upload is recorded in
   `contributions` (email, slug, folder_name) for the personal-radio "contributed
   slice" (`auth.handle_for`/`member_by_handle`'s TODO, finally addressed). Verified
   end-to-end for real over the public HTTPS endpoint: signed in, minted a token,
   uploaded a real zip, station appeared, contribution recorded, old token correctly
   rejected after minting a new one.
   **Both clients rewired and shipped 2026-07-22, same night.** Session's Send Music
   zips the dropped folder and POSTs to `/api/contribute` with a personal token minted
   from the member's own already-signed-in session (the cookie already lives in
   `HTTPCookieStorage` — no new sign-in flow). `tools/jam-outbox.command` does the same
   with `curl`, one contributor's personal token baked in at send time — still
   hand-delivered directly to one person, never posted publicly (that was never the
   problem; the SHARED secret was). **`Resources/dad_key` is deleted, the Makefile no
   longer copies it into any build — there is nothing embedded left to leak.**
   Generation 1 (the `mark` account, its SSH key, the `sshd_config` `Match User` block)
   is now unused by both clients but not yet torn down server-side — safe to leave
   idle, or retire whenever convenient: `sudo dscl . -delete /Users/mark`, remove the
   `Match User mark` block from `/etc/ssh/sshd_config`, `launchctl unload` +
   delete `run.jam.inbox.plist`. Needs sudo, so left for the owner, not automated.
   **An earlier same-night idea (Tailscale identity via `tailscale whois`, a host
   daemon `jam-contribd`) was built, hit an unresolved Python-3.9 socket-bind bug under
   launchd, and was abandoned in favor of the simpler API-key shape above** — its
   design doc (`docs/DESIGN-contributor-identity.md`) and code
   (`tools/mini/jam-contribd.py`, `run.jam.contrib*.plist`) are left in the repo as a
   record, not a live path; the daemon is stopped (`launchctl unload`), don't restart it.

The shelf has **sections** (genres): auto-mapped by the enricher (release →
release-group → artist fallback), owner-pinned via `POST /api/library/genre`.
`GET /api/library/genres` lists sections; `GET /api/library/mix?genre=` returns a
show-shaped shuffled mix. Sections ≥3 records become **`shelf-*` stations
automatically** (`sync_genre_channels`) — and these are **mix-only**: no icecast
mount, every client "tunes" them by playing the mix through its own on-demand
machinery (web: `tuneMix`/`MIX` prefix; a `/stream/shelf-*` request always fails —
403 for anonymous, 404 for members — and that's correct). `GET /api/dial` gives now-playing for every broadcast channel in one
call — clients poll it instead of hammering `/api/nowplaying` per channel.

## Gotchas

- **A contributor's SSH key can check out cryptographically and still get killed** —
  `ssh -v` shows "Server accepts key" then the connection just closes, no error. Cause:
  macOS's **Remote Login access list** (System Settings → Sharing → Remote Login) gates
  actual sessions via the `com.apple.access_ssh` group, which by default nests only `admin` —
  a deliberately non-admin contributor account (like `mark`) passes auth then gets dropped
  post-auth. Fix, without making them an admin: `sudo dscl . -append
  /Groups/com.apple.access_ssh GroupMembership <user>`.
- **`sysadminctl -addUser ... -home /path` does NOT create the home directory** — it only
  assigns the path ("Home directory is assigned (not created!)" in its own output). Follow
  with `sudo createhomedir -c -u <user>` or every first write into that account's home fails
  with a plain "Permission denied" that looks like an ownership bug but isn't one.
- **`rsync`'s `-e` option does its own naive whitespace-splitting — no shell-style quoting.**
  A staged helper path under `~/Library/Application Support/...` (has a space in "Application
  Support") gets chopped mid-string and the second half gets fed to `ssh` as a bogus hostname
  ("Could not resolve hostname support/session/dad_key" — hit this live building Session's
  Send Music panel). Never stage anything referenced inside an `-e` value under a
  space-containing path; the destination/source rsync arguments themselves are fine (real
  argv, not shell-split), only the `-e` command string is the trap.
- **macOS's bundled `rsync` is openrsync (BSD), not GNU rsync 3.x** — `--chmod=D755,F644`
  (the common numeric form) is rejected outright ("invalid argument"); it only accepts the
  symbolic relative form (`--chmod=Fa+r,Da+rx`). Worse: even the symbolic form, and
  `--no-perms`, did NOT reliably override a source file's existing permissions in testing
  (a contributor's real files landed owner-only-readable regardless of either flag) — a
  real contributor's files can carry arbitrary restrictive permissions from wherever they
  originally got them, and jam-inbox.sh (running as a different account) can't read them.
  **The fix that actually works**: `chmod -R go+rX <folder>` on the SOURCE side, before
  rsync ever runs — the contributor always owns their own files, so relaxing permissions
  there always succeeds no matter how restrictive they started. Both `tools/jam-outbox.command`
  and Session's Send Music do this now; don't reach for rsync flags to solve this again.
- **`db.py`'s schema init does a naive `SCHEMA.split(";")`** — it has no idea what's a
  comment and what's SQL. A semicolon anywhere in a `--` comment's PROSE (ordinary English
  punctuation, not code) breaks the split and corrupts the NEXT statement with a syntax
  error at whatever word follows — hit this twice writing the contributions/
  contribution_tokens tables tonight. Never use a semicolon inside a schema comment; rephrase
  instead (an em dash or period always works).
- Queue top-ups are guarded by per-channel `threading.Lock`s (`channels._lock_for`).
  Don't remove the non-blocking acquire or two top-ups will double-queue a show.
- Archive channels enqueue **whole shows** (sets play in order); library channels
  enqueue random batches. Preserve that distinction.
- **CD identification is exact-first** (`tools/cd-name.py`): MusicBrainz disc ID from
  the TOC, then fuzzy raw-TOC — but a fuzzy candidate is only believed after its
  per-track offsets check out within 5s. The fuzzy search matches on rough total
  length alone and once named an *Are You Experienced* disc "Fiddler's Green". Blank
  stdout = dated Unknown folder. NEVER a wrong name. Test with `--toc "1+17+…"`.
- The rip ledger (`~/.jam-ripped` on the mini) is keyed by a disc signature — a disc
  that ripped (even misnamed) will be skipped forever unless its line is removed.
- **Folder mtime IS "date added"** (gallery sorts by it). Repair renames bump it and
  shuffle newest-first order — after any catalog surgery, `touch -d "<rip time>"` the
  folder back to its ledger timestamp.
- Ripping runs on the host because containers can't see the drive; a killed rip leaves
  the disc mounted and unledgered, and the watcher retries it. Partial rips never
  reach the volume (staged in a temp dir, `docker cp` only on success).
- **Web Audio is an opt-in trade on iOS**: routing through it pauses playback on lock.
  EQ open / "Let it dance" are the opt-ins; a restored dance session defers graph
  creation to the first gesture (a gestureless AudioContext starts suspended and MUTES
  the element). Desktop auto-inits on first play.
- The desktop page never stacks its columns — narrow windows shrink the side panes
  (or collapse them to rails). The old <1100px stacked fallback is gone; phones get
  `mobile.html` by user-agent. Don't reintroduce a breakpoint that rearranges `.app`.
- Phish is not on the Archive (band policy) — that's what `adapters/phishin.py` is for.
  Commercial 70s fusion/bebop isn't either; it needs the owner's ripped library.
- **Session (native apps)**: design in `docs/DESIGN-session*.md`; reuses the web's
  design system verbatim. Device installs go through `session/Makefile` targets
  which VERIFY by reading the device's own app listing (a `| tail` pipe once
  masked a failed build and re-installed a stale bundle for a whole day —
  never trust an install without the `App installed` line + build number).
  Free-team signing: builds expire after 7 days; team id lives in
  `session/ios/project.yml`. Engine + image loaders must attach cookies
  explicitly (AVURLAssetHTTPCookiesKey / URLSession.shared) — AVPlayer and
  AsyncImage do NOT send them, and members-only /music 403s silently.
- **Genres**: `_album.json` carries `genres` (+ `genres_owner` pins curation);
  covers.py maps MB tags→buckets falling back release→release-group→artist;
  genre channels (`shelf-*`) are MIX-ONLY — on the dial but never mounted by
  liquidsoap; clients play them as instant on-demand mixes via /api/library/mix.
  **Attic's `_genres.json` tags work the same way for a manual, non-MusicBrainz label**:
  hand-write `{"Artist Name": ["Any Tag You Want"]}` at a root's top level and it becomes a
  real category (`sync_attic_channels` turns it into a `vault-<tag>` station once ≥3 records
  share it) — no code needed. Worked example: a disc of Dad's old MP3s landed at its own root
  (`cdmusic1` in `ATTIC_ROOTS`) with every one of its 13 artists tagged `"Dad's old mp3 cd"`,
  and it showed up as a real station on the next catalog walk.
- **Attic/vault**: track urls are stored SAME-ORIGIN (`/attic/<root>/<path>`) like `/music/` —
  the browser plays them through the brain's members-gated proxy (the browser can NOT reach
  `host.docker.internal`), and `_for_liquidsoap` makes them absolute+keyed for the radio
  container. `PRIVATE_SOURCES = {"library", "attic"}` drives both channel privacy and the
  `/stream` gate. Mix-only channels (any `query.genre`, shelf-* AND vault-*) are served by
  `GET /api/mix?slug=` which dispatches by source (`/api/library/mix` stays for Session
  back-compat). Shelf server down → attic catalog negative-cached 60s, vault mounts drop from
  channels.liq (= a jam-radio restart) and stations read OFF AIR — that's degradation, not a
  bug. NEVER expose port 8517 through the tunnel; the `vault-` slug prefix belongs to
  `sync_attic_channels` (it retires strays — The Vault is `vault`, Spotlight is `spotlight`).
  **Catalog serving is stale-first, and that's load-bearing** (outage 2026-07-20): the server
  once re-walked the AFP share INLINE on TTL expiry (~40s); the brain's 15s timeout blanked
  the vault on every dial and piled up concurrent walks until the server hung. Now: catalog
  requests answer instantly from cache (stale ok), re-walks are single-flight in a background
  thread (only cold boot waits), handler keep-alive times out at 75s, log lines carry
  timestamps. Brain side: a failed fetch serves the LAST-KNOWN catalog (never blank a working
  dial); an empty cache retries in 5s. Don't "simplify" any of that back to inline/fresh-only.
  **Dedup is catalog-layer, disk keeps every copy**: `_dedup()` in attic-server hides
  non-canonical duplicate album folders (most tracks → m4a>mp3>wma → first root; `_dedup.json`
  sidecar `force`/`keep_all` overrides; report at `/dupes.json`). WMA transcodes are cached as
  real files (`~/.attic-transcode`, LRU 2GB) and served sized+seekable — streaming ffmpeg
  stdout silently broke old browsers (Fire/Silk).
  The vault is ~7,400 **WMA** rips: browsers can't play WMA, so attic-server transcodes
  wma→mp3 live via **`/opt/homebrew/bin/ffmpeg`** (the `/usr/local/bin` one is a BROKEN
  Intel-brew leftover — the server probes `-version` before trusting any candidate; a broken
  ffmpeg = wma served raw). Transcoded streams have NO Content-Length/Range — not seekable.
  launchd is silently DENIED the AFP mount without Full Disk Access — `~/bin/jam-atticd`
  (the jam-cdd pattern, built by install.sh) is the FDA-holding wrapper;
  `run.attic.server.plist` runs it. iTunes-library nesting (`iTunes/iTunes Media/Music/...`)
  is stripped before Artist/Album derivation.
- **Attic UI surface** (web desktop; Session parity spec'd in `docs/DESIGN-session-attic.md`):
  "The Attic" gallery tab browses the crate (`GET /api/attic/albums`, ~1,340 albums; grid
  shows generated placards ON PURPOSE — art is fetched LAZILY per album via
  `GET /api/attic/cover?artist&album` → iTunes, cached, misses negative-cached 7 days; never
  bulk-prefetch it). Attic albums play through the SAME door as CDs
  (`/api/library/album?dir=attic:<root>/<folder>`). `GET /api/attic/artist?name=` is the
  everything-by-them shuffle. The now-playing byline grows "▸ record / ▸ artist" chips on any
  `/attic/` track. Gallery clicks DON'T jump to Now Playing — browsing stays put, the tab
  bar's ▶ line is the way over. Whole RECORDS can be liked (♥ on album cards, CDs + Attic;
  localStorage `jam-fav-albums`, "Liked first" sort) — separate list from track favourites;
  both are localStorage until the favourites-sync backlog item lands. The gallery filter box
  filters as you type (it once only worked by accident via the 30s poll).
- liquidsoap is pinned to `savonet/liquidsoap:v2.2.5`. Its scripting language breaks
  between minor versions — if you bump the pin, re-run `--check` and expect churn.
- `liquidsoap --check` also RUNS top-level code; with no brain reachable the script
  intentionally exits 1 via `shutdown()`. Exit 1 with no output ≠ a syntax error.
- **`/api/channels.liq` MUST be deterministic** (byte-identical when the channel set is
  unchanged). `radio.liq` restarts the whole radio container whenever that text differs from its
  boot snapshot, dropping every live stream mid-song. A nondeterministic `ORDER BY created_at`
  (ties on bulk-seeded rows) caused a 290-restart phantom loop (fixed 2026-07-20): the endpoint now
  `sorted()`s its lines and `list_channels` orders `created_at, slug`. Never emit anything volatile
  (timestamps, RANDOM order, now-playing) into that endpoint. The radio container is
  **`slab-jam-radio`** (liquidsoap), separate from `slab-jam-brain` (FastAPI) and `slab-jam-icecast`.
- **Mini ops (from euler).** `ssh -o IdentitiesOnly=yes -i ~/.ssh/id_euler jason@jasons-mac-mini`
  (bare ssh has no key). Docker binary is **`/usr/local/bin/docker`** (not on the non-login PATH);
  containers `slab-jam-brain` / `slab-jam-radio` / `slab-jam-icecast`. To run brain code/one-offs
  (invites, tagging, catalog checks) avoid ssh→docker→sh→python quoting hell — **base64 the python**:
  `B64=$(printf '%s' "$PY" | base64); ssh … "/usr/local/bin/docker exec slab-jam-brain sh -c 'cd /app && echo $B64 | base64 -d | python'"` (pipe through `grep -v -i warning`). Send an invite this
  way: `auth.create_key_member(name, email=…)` then `auth.send_key_email(name, email, link, code,
  cc=…)` (`cc` is optional, copies the owner). The mini's docker `/music` is a **volume**, not the
  host FS — `docker cp` (or a `/music/_incoming` staging dir) to get host files in.
- **An uncleaned test `library` channel took down live playback station-wide, 2026-07-24.**
  A leftover test channel (`inbox-perm-test-5`, from earlier permission testing) pointed at a
  folder whose file no longer resolved cleanly; `/music/...` and `/attic/...` return a JSON
  error body on a miss, and liquidsoap fed that straight to its ffmpeg decoder instead of
  audio. The decoder stall made liquidsoap's playout clock fall ~44s behind real-time
  (`[clock.main] We must catchup 44.96 seconds!` — repeating, not self-healing), which is
  audible as cutting in and out on **whatever channel a listener happens to be on**, not just
  the broken one — a scoped test-data problem became a station-wide symptom. Fix: `UPDATE
  channels SET enabled=0 WHERE slug=...` (list_channels only selects `enabled=1`) — liquidsoap
  self-reloads on the channel-list change and the clock recovers within seconds; no container
  restart needed. **The lesson**: leftover test channels aren't just log noise (see the earlier
  `inbox-claude-test-upload` incident) — an `enabled=1` library channel with a bad file is a live
  production risk, not cosmetic. See the Observability section above for the Grafana alert rules
  that now watch for this class of failure (clock catchup, decoder/mime errors) automatically.

- **A full power-cycle downs the whole station for reasons that have nothing to do with
  jam-station itself, and nothing about it self-heals** (real P0, 2026-07-29). The chain,
  each link invisible from the outside until you check it directly:
  1. Power loss + restore → the mini boots to the **FileVault pre-boot disk-unlock
     screen**, not macOS. No Tailscale, no real sshd — just a special limited SSH
     listener (same host key as the real machine, so `known_hosts` still matches it
     under `jasons-mac-mini`/its old IP) that takes the disk password and prints
     "System successfully unlocked." then closes the connection. `ping`/Tailscale/normal
     SSH all read as total silence during this phase — indistinguishable from "still
     booting" without literally trying that SSH prompt.
  2. Unlocking the disk boots macOS for real (confirms via `uptime`, real sshd), but
     lands at an **empty Login Window** — `who` shows no sessions, `/dev/console` is
     owned by `root`, `launchctl print gui/<uid>` fails ("Domain does not support
     specified action"). Nobody logged in yet, so **none of the per-user LaunchAgents
     start**: not Docker, not `run.cloudflared.plist`, not `run.slab.daemon.plist`, not
     Tailscale. The base OS is fully healthy; every service the station needs is a
     LaunchAgent gated on a real GUI login. Screen Sharing (`open vnc://<its-LAN-IP>`,
     NOT the `remote-mini` alias — see below) logging in with the account password is
     what actually starts everything, all at once.
  3. One thing does NOT self-heal even after login: **`run.attic.server.plist` can start
     before `run.attic.vault`'s AFP mount has attached**, do its first catalog walk
     against directories that genuinely don't exist yet, and cache that empty result
     (its own log literally says `root drive03 = .../Music (MISSING)`). `GET /health`'s
     `shelf` reads false forever until that process is kicked: `launchctl unload` +
     `load` on `run.attic.server.plist` forces a fresh walk (a real cold walk of ~7,800
     tracks over AFP took ~85s — that's normal, not a hang; only the FIRST post-restart
     catalog request blocks for it, per the stale-first design above).
  4. **The `remote-mini` alias (`~/.zshrc`, `open vnc://jasons-mac-mini.local`) fails
     right after a reboot** even once the machine is technically reachable — `.local`
     mDNS resolution is one of the last things to come back. Use the LAN IP directly
     (check your router, or `arp`/a LAN ping sweep) until DNS catches up.
  5. **`~/.ssh/config`'s `mac-mini` host alias can point at a stale IP** (DHCP handing
     out a new lease after a reboot) — the symptom looks identical to "the machine
     changed," down to a host-key warning, until you check the key fingerprint against
     `known_hosts`'s other recorded names for it (same key = same box, just a new IP).
  Diagnosis order that actually works, cheapest first: `tailscale status | grep mini`
  (a peer that's never flipped from "offline, last seen" isn't back yet) → LAN ping by
  IP → the SSH prompt itself (tells you which phase you're in by what it says) → once
  real SSH answers, `who` + `ps aux | grep -E "tailscaled|cloudflared|docker"` tells you
  whether it's "still needs a GUI login" vs "actually broken."

  **Decided fix (2026-08-08, recurred a second time — not hypothetical anymore): drop
  FileVault + enable auto-login.** Jason's call, knowingly trading disk-at-rest
  encryption (and, stacked on top, that auto-login means anyone who physically powers
  the mini on gets a full session with no password prompt at all) for actually
  surviving a power outage unattended. Considered and rejected: converting the
  LaunchAgents to system-level LaunchDaemons — correct, keeps FileVault, but Docker
  Desktop can't run headless at all, so that path means migrating to Colima first, a
  meaningfully bigger project chasing a threat (physical theft of a home Mac mini)
  that isn't the one actually being defended against. A UPS is still worth adding on
  top regardless — cuts how often this triggers at all, no tradeoff.

  **Runbook, at the console** (must be local — this can't be done blind over SSH mid-
  decrypt):
  1. `sudo fdesetup disable` (or System Settings → Privacy & Security → FileVault →
     Turn Off). Backgrounds a real decryption of the whole disk — can take a while;
     the machine stays usable, don't interrupt it or reboot mid-decrypt.
  2. Once decryption finishes: System Settings → Users & Groups → Login Options →
     Automatic login → the owner account. (macOS refuses this while FileVault is on —
     step 1 has to fully finish first, not just be "turned off.")
  3. Reboot to prove it: should land on the desktop with zero prompts, and
     `curl -s https://jam-station.runslab.run/health` (plus jam-listen, spot, keyring,
     shoebox, attic) should all come back green within a minute or two of the boot
     chime, no Screen Sharing required.
- **`tools/jammer/`** embeds a live piece of jam-station's web UI inline in kitty, as a
  real screenshot pushed through the kitty graphics protocol — same technique as the
  `markmore` project's `-t` mode (hidden `WKWebView`, `WKSnapshotConfiguration`, crop,
  PNG), just pointed at a URL + CSS selector instead of rendered markdown. Build/install:
  `tools/jammer/build.sh` (→ `~/Applications/jammer.app` + `~/.local/bin/jammer`). Usage:
  `jammer` (one-shot against `http://jam-brain.localhost:8080`, selector `.board`) or
  `jammer --follow --interval 2`. Two gotchas if you touch it: (1) **ATS blocks plain
  `http://` to `*.localhost` subdomains** — Apple's automatic-localhost exemption only
  matches the literal hostname `localhost` and loopback IPs, not subdomains like
  `jam-brain.localhost`, even though they resolve to loopback; `Info.plist` carries
  `NSAllowsArbitraryLoads=true` to work around it. (2) **The real mini player (⧉,
  Document Picture-in-Picture) can never be screenshotted this way** — it's a
  Chrome/Edge-only browser API with no WebKit equivalent, and its DOM only exists inside
  a separate PiP window after a user gesture. `.board` (the on-page now-playing +
  transport card) is the honest substitute: same live state, always in the regular DOM.

## Roadmap (safe next tasks — see BACKLOG.md for the full list)

1. The rename (candidate: Shortwave) — repo, slab apps, tunnel, docs, UI, PWA icons
2. Drop FileVault + enable auto-login so a reboot survives unattended — decided
   2026-08-08, runbook is in the gotcha above. Waiting on console access (can't be done
   over SSH). A UPS is worth adding too, independent of this.
3. Load-your-own-music volume mount — lights up 70s Fusion / BeBop
4. TTS DJ intros via a liquidsoap `request.queue` jingle source
5. "On this day" channel: archive search with `date:*-MM-DD` free_text

## Radio watchdog (mini)

`tools/mini/radio-watch.sh`, run every 2 min by launchd (`run.jam.radiowatch`, installed by copying the plist to ~/Library/LaunchAgents). Slab only restarts a container that exits, and liquidsoap has hung without exiting (2026-10-04 silent 3 days; 2026-10-13 clock lagging). The script restarts `slab-jam-radio` when icecast has fewer mounts than the brain's `/api/channels.liq` lists (the exact mounts radio.liq creates), or the clock lag in its log is >= 60s, on two consecutive checks, at most once per 10 min. Log: ~/Library/Logs/jam-radiowatch.log. `--dry-run` prints what it sees. Library `shelf-*` channels are playable but never get mounts (music not mounted on slab), so they are excluded from the count. **Never count `/api/channels` for this:** mix-only genre stations (vault-*) are playable but have no mount, and that miscount restarted the radio every 10 minutes from 2026-10-22 to 2026-12-14 (every station jumped to a new song each time; it looked like a broken next button). A skip is one `out_<slug>.skip`; liquidsoap may take seconds to answer it, and a timeout must not fall through to `flush_and_skip` (that doubled the skip). Heavy load on the mini (praxis-fhir at 250% CPU) was starving the radio and is a likely cause of the lag.

**Outside check: `tools/jam-watch/`** (Cloudflare Worker `jam-watch`, Jason's CF account, free plan). The checks above all run ON the mini, so when the mini's Docker is down they go down too. 2026-11-20: a macOS-update reboot left Docker Desktop waiting on an admin-password dialog ("privileged port mapping" / set-vmnetd) for 5 days and nobody was told. jam-watch runs every 30 min from Cloudflare: it fetches jam-listen `/api/dial`, then reads 4 KB from each live `/stream/<slug>`, re-checks after 40 s before treating it as down, and pushes to ntfy.sh only on state changes (down / back up, plus a reminder every 12 h). Manual run: `curl https://jam-watch.jmimick.workers.dev/check` (JSON; 503 when down). The ntfy topic is the `NTFY_TOPIC` secret, with a copy in `~/.config/jam-watch-topic` on euler. State lives in KV key `state`. Deploy: `cd tools/jam-watch && npx wrangler deploy`. A bot can't fix the Docker-password case. The fix is for Jason to type the password via Screen Sharing, or to run `sudo /Applications/Docker.app/Contents/MacOS/install config --user jason set-vmnetd set-docker-socket` and restart Docker.
