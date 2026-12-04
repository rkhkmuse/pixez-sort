# PixEz Sort v3 — Bookmark Cache Design

Status: design draft, 2026-12-04. Working copy: this directory
(pixez-sort-v3-work). Master / the released app stays on v2.3 until
v3 is verified here and pushed in one go.

## Problem

v2.x sorts correctly but must fetch the whole bookmark list
(~20,000 items, ~670 pages) every time the sort toggle is used.
That takes minutes and risks Pixiv rate limiting. The user wants
the ranking kept locally ("常にローカルに順位を保存").

Scope decision (user, 2026-12-04): **bookmarks only**.
- Search results: Pixiv's server-side popularity sort
  (sort=popular_desc) already gives a true, stable order, so the
  local sort adds little there.
- Follow-new: the list changes constantly; caching is low value.
  (v2 behavior may remain there; not a v3 focus.)

Core requirement (user, 2026-12-04, verbatim intent): within
his own bookmarks, run a tag search (his bookmark tags and/or
work tags) and have the results sorted by bookmark count DESC.
A search-screen-side variant (filter tag-search results down to
works he already bookmarked, using a light ID-only cache) was
discussed at length; on 2026-12-04 the user explicitly chose
**the bookmark-side full version** ("ブックマーク側（完全版）を
作る"). The search-side filter is NOT in v3 scope.

## What is stored — ONE JSON file (user's design, 2026-12-04)

The cache is a **single JSON file** per Pixiv account — not a
database. (This replaced an earlier two-table sqflite draft at
the user's suggestion; his design is simpler and sufficient.)

- Entries are stored **already sorted by total_bookmarks DESC**.
- Each entry carries: illust_id, title, author name, thumbnail
  URL, total_bookmarks, restrict (public/private), the user's
  bookmark **tags** for that work, AND the work's own public
  **tags** (added 2026-12-04 at the user's suggestion: filtering
  bookmarks by work tags is also wanted — e.g. work-tag プロセカ
  catches works he never tagged himself. Work tags ride along in
  the bookmark list response for free, unlike bookmark tags;
  cost is only JSON size). Filter UI should let the user pick
  which tag kind to filter by.
- Because the file itself is in rank order, a filtered view is a
  single top-to-bottom scan picking matching entries — the order
  is automatically correct. Example (user's): filter tags ∋
  プロセカ → display from the top.
- ~20,000 entries ≈ a few MB of JSON; parse/scan on a phone is
  fast enough. Updates rewrite the whole file (debounced, on
  change) — acceptable at this size.
- Public and private bookmarks both live in the same file, told
  apart by each entry's restrict field (REQUIRED — user,
  2026-12-04: without tags/restrict in the cache, private-only
  or tag-only sorted views cannot be built from it).

Tag collection (method CONFIRMED by user, 2026-12-04: 「その
集め方をしてほしい」): the plain bookmark list response does NOT
carry the user's bookmark tags. The API filters server-side by
`tag`, so membership is collected by fetching the bookmark list
once per tag (tag names come from /v1/user/bookmark-tags/illust)
and marking every returned item with that tag — done during full
refreshes, and opportunistically whenever the user opens a
tag-filtered list. Note the tags meant here are the user's
personal bookmark tags (private organization labels stored
server-side under his account, invisible to others, NOT the
work's public tags). Restrict has no such problem: each sync
pass knows which restrict it fetched.

20,000 rows ≈ a few MB. Only metadata is stored — never full
images (same rule as v2 auto-fetching).

## Display flow (toggle ON, cache exists)

1. Read all rows for the current user, order by total_bookmarks
   DESC, build lightweight Illust objects from the cached fields,
   and show the list immediately. No network wait.
2. Kick off a background sync (below). As sync updates counts,
   re-sort the visible list in place.

## Sync flow (background)

Bookmarks come from the API newest-first.

- Page from the front, upserting every item (fresh count, title,
  thumbnail) into the cache.
- **Early stop**: if a full page contains no illust_id that is new
  to the cache AND no count changed by more than a small epsilon,
  the remaining tail is almost certainly unchanged — stop. Routine
  syncs should be a handful of pages, not 670.
- **Removals** (user un-bookmarked something):
  - **In-app removals (REQUIRED — user, 2026-12-04: 「アプリで
    検知するのはやっておいて」)**: when the user removes a bookmark
    from inside this app, the app itself issues the API call, so
    hook that action and delete the cache row immediately. Find
    the un-bookmark call site (bookmark delete in the illust
    detail / bookmark stores) and drop the row on success.
  - Removals made in other apps / the web are only detectable by
    comparison: the front sync notices the sequence shift within
    the range it pages through, and a full pass deletes cached
    rows not seen. With early stop, deep stale rows can linger.
  - **Full refresh policy (DECIDED — user approved, 2026-12-04)**:
    both, auto primary. If the last full refresh is ~7 days old,
    the next visit to the bookmark page starts a quiet background
    full pass while the user browses the cached list. A manual
    "full refresh" button in the bookmark page menu also exists
    for right-after-a-cleanup moments. The very first run is a
    full pass by definition. Rationale: deep stale rows are
    low-harm (an un-bookmarked work merely lingers in the list),
    so weekly is plenty; manual-only would eventually be skipped.
- **Count drift** for the tail: on each app launch / sync, also
  refresh a rotating slice of the oldest-updated rows via the
  normal paging when a full pass happens; between full passes,
  accept drift (rankings of old items move slowly).
- **Failure / rate limit**: stop sync silently, keep the cache,
  resume next time. Never block display on sync.

## First run (no cache)

Exactly the v2.3 behavior (progressive full fetch + sort), except
every fetched item is also upserted into the cache. When it
finishes, the cache is complete and later runs are instant.

## Integration points

- lib/page/user/bookmark/bookmark_page.dart — the toggle already
  lives here (source.sortByBookmarks). v3 adds: when ON, prefer
  the cache path for this page's store.
- lib/lighting/lighting_store.dart — keep v2.3 generic behavior
  for other sources; add a bookmark-source flag that switches
  fetch() to cache-first + background sync.
- lib/models/bookmark_cache.dart — new file: load/save the JSON
  cache via path_provider (already a dependency), keep entries
  sorted on every mutation, expose filter scans (by restrict
  and/or tag).

## Open questions

- The bookmark page has two store setups (illust list and a
  second list around line 226 — check whether it is the
  private-bookmarks tab or the novel tab). Cache the illust
  public list first; decide on the second after looking.
- Early-stop epsilon: "count unchanged" is rarely exact for
  popular works. Alternative early stop: stop after 2 consecutive
  pages with no NEW illust_ids, regardless of count changes
  (counts on those pages are still updated). Simpler and robust;
  drift in the deep tail is handled by full refresh. Lean: this.
- Should sync run only on Wi-Fi? Metadata-only traffic is small
  per page, but a full refresh is ~670 requests. Add a settings
  toggle later if it matters; default: sync allowed, full refresh
  manual only.

## Verification plan

1. v2.3 verified on device first (agreed order): full fetch sorts
   the true #1 (a ~16,000-bookmark work) to the top.
2. v3 in this copy: build, install as update, first run builds
   the cache; second open of the bookmark sort must be instant.
3. Add one new bookmark, reopen: it must appear in the sorted
   list after a short background sync.
