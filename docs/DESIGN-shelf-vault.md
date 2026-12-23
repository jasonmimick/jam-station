# The shelf moves to the vault — + Operation Headroom (mini disk P0)

**Status: DESIGN, 2026-07-21. Jason declared the mini's disk a P0.**
**One line:** the ripped-CD shelf stops living on the mini's internal disk and is
served from the Time Capsule through the existing shelf-server contract — and the
actual disk hogs (which are NOT the music) get a staged relief plan.

---

## The census first (2026-07-21, Data volume: 228G, 185G used, 17G free)

| What | Size | Verdict |
|---|---|---|
| `~/Library/Containers` (Docker VM) | **29G** | 176 of ~197 images are dead build layers — prune |
| `~/Library/Application Support` | **25G** | Google 10G, WebEx/rancher/Lens/tanzu ≈ 6G of dead k8s-era tooling, docker installers 2.1G |
| `~/Library/Messages` | **17G** | system-managed; Settings → keep 1 year shrinks it over time |
| `/Applications` | 17G | audit later |
| `~/berge-safe` | **15G** | personal stash — EXACTLY what attic exists for: verified copy → vault |
| `~/Downloads` | 6.6G | Jason sweep |
| `~/Library/Caches` | 5.1G | safe delete |
| `~/Pictures` | 4.9G | attic candidate |
| **jam-brain `/music` volume** | **6.4G** | the migration below — architectural, not the space fix |

**The honest headline: music is 6.4G of a 185G problem.** Moving it is RIGHT (see
below) but the P0 relief comes from the prune + the personal-data migrations.

## Operation Headroom — staged relief

- **H1 — safe, no approval needed beyond a nod (~12–18G):** `docker image prune -a`
  + `docker builder prune` (176 inactive images, 3.1G build cache; images unused by
  any container are re-pullable/re-buildable by definition), `~/Library/Caches`,
  `com.docker.install` leftovers (2.1G).
- **H2 — Jason's call (~15–25G):** Downloads sweep; uninstall dead k8s-era tooling
  (rancher-desktop 1.8G, Lens 1.3G, tanzu 0.9G, WebEx 1.9G); Messages → "keep 1
  year"; audit Google's 10G (mostly Chrome profiles/cache).
- **H3 — attic's job (~20G):** `berge-safe` (15G) and `~/Pictures` (4.9G) get the
  full ritual — census → verified copy → vault — then delete from the mini. This is
  literally the product attic was born to be; the vault has 1.6T free.
- **H4 — the real fix (attic DESIGN P5):** a dedicated local vault SSD. The TC is
  the interim answer; a fast local disk is the permanent one. Purchase sized by the
  census. (Also lifts shoebox thumbnails + shelf streaming off AFP.)

## The shelf migration (the design Jason asked for)

### Why move 6.4G that isn't the space problem

1. **The mini's internal disk should be a WORKSPACE, not a warehouse** — every GB of
   cargo on it is a GB that can't absorb growth (that's how a P0 happens).
2. **It deletes the docker-cp ritual.** Today: rip on host → `docker cp` into the
   brain's volume (containers can't see host paths). After: the ripper writes
   STRAIGHT into the shelf's folder on the TC. Fewer moving parts, faster rips.
3. **It unblocks the roadmap.** "Load-your-own-music volume mount" (70s Fusion /
   BeBop) stops needing a mount at all — drop folders into the shelf dir, done.
   Dad's Tailscale inbox lands the same way.
4. **The pattern is already proven at 10× the size**: vault music (attic adapter)
   has streamed from the TC through the shelf-server contract since 2026-07-20.

### Decisions

- **D1 — Where it lives:** `Data/jam-shelf/` on the TC — a SIBLING of
  `attic-vault/`, not inside it. The vault is an immutable rescue archive; the
  shelf is a LIVING library (rips land, covers get written, genres get pinned).
  Different lifecycle, different root. Mounted path: `/tmp/tc-afp/jam-shelf/`.
- **D2 — Who serves it:** the existing `tools/attic-server.py` gains root
  `shelf=/tmp/tc-afp/jam-shelf` (`ATTIC_ROOTS` in the plist — zero new daemons),
  PLUS the contract's first WRITE surface, localhost-only and key-gated:
  `POST /put/<root>/<path>` (body = file bytes) and `DELETE /rm/<root>/<path>` —
  just enough for covers.py (`_cover.jpg`, `_art-*.jpg`, `_album.json`) and the
  owner's cover upload. The ripper doesn't need it (host process writes the
  filesystem directly).
- **D3 — URL SPACE IS SACRED:** `/music/<path>` keeps working byte-for-byte.
  Favourites, history, playlists, liquidsoap `annotate:` URIs, and the Session
  apps all key on those URLs. The brain's `/music/` route becomes a members-gated
  proxy to the shelf server (exactly like `/attic/` already is). NOTHING
  client-side changes, nothing re-keys.
- **D4 — library.py reads over HTTP:** the adapter's catalog walk switches from
  `os.walk(/music)` to the shelf server's catalog (stale-first, last-known on
  failure — the attic client pattern). All the meta logic (three filename forms,
  `_album.json`, album_images, genres) stays — it operates on names, and the
  names ride the catalog. **Folder mtime = "date added" must ride along** (the
  catalog already carries mtimes; the gallery sort survives).
- **D5 — Cutover, boring and reversible:**
  1. `mkdir /tmp/tc-afp/jam-shelf` + copy out of the volume (tar via docker exec,
     mtimes preserved), then verify: file count + byte totals + sampled hashes,
     and **folder mtimes restored** (the gallery-order gotcha).
  2. Shelf server gains the root + write endpoints; brain gains
     `SHELF_SERVER_URL` + the proxy + HTTP-backed library.py behind a flag.
  3. Flip the flag, soak: rip a CD end-to-end, pin a genre, upload a cover, play
     shelf-* mixes, check favourites resolve. Radio keeps playing throughout
     (liquidsoap URLs unchanged).
  4. After a clean soak day: empty the `/music` volume (keep `_downloads/` +
     `.spots/` — see D6), reclaim ~6G. The volume itself stays (small, still the
     brain's scratch space).
- **D6 — What does NOT move:** `.spots/` (tiny, brain-written, DB-linked) and
  `_downloads/Session-mac.zip` (tiny, deploy-artifact) stay in the volume —
  moving them buys nothing and adds a hop.
- **D7 — Risk accepted, eyes open:** the TC becomes the shelf's only online copy.
  The PHYSICAL CDS are the backup (they're on the shelf in meatspace, re-rippable),
  and H4's local SSD + attic P5 offsite are the durable answer. TC down = shelf
  stations OFF AIR + gallery empty — the existing, understood degradation, now
  self-healing via `tc-mount` after reboots.

### Not in scope

- navidrome / the docker-compose local stack (unchanged, still volume-based).
- Moving liquidsoap/icecast anything — they consume URLs, which don't change.
- The classifier/uploads work on the shoebox side.

### Order of work

1. H1 prune (instant relief, zero risk) — can run today.
2. Shelf migration D1–D5 (a focused session; radio stays up throughout).
3. H2/H3 with Jason as the decider on each item.
4. H4 SSD purchase decision once the census settles post-H1–H3.
