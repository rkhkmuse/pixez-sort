# PixEz Sort — v1 changes

Working copy of Notsfsssf/pixez-flutter @ c97ab6c, prepared 2026-12-04.
The investigation clone (`../pixez-investigation/pixez-flutter`) is untouched.
Nothing has been pushed anywhere and nothing has been built yet.

## Feature summary

v1 = coexistence rename + opt-in "sort already-loaded items by bookmark
count" for the three target lists (search results, own bookmarks,
follow-new), plus a cloud build workflow. Sorting re-orders only items
already fetched; it does not fetch extra pages (that is v2).

Sort order: `totalBookmarks` **descending**, tie-break illust `id`
**ascending** (stable, deterministic). There is no separate like-count
field in the Pixiv API, so "bookmark order" is the sort key, as noted
in the fork assessment.

## Files changed

### `android/app/build.gradle.kts`
- `packageName` is now the constant `"jp.reita.pixezsort"` (was
  `com.perol.play.pixez` / `com.perol.pixez`), so `applicationId`
  becomes `jp.reita.pixezsort` and this build installs alongside the
  official Pixiv app (`jp.pxv.android`) and stock PixEz. `namespace`
  stays `com.perol.pixez` (namespace is not the install identity).
- Signing fallback: when `android/key.properties` does **not** exist,
  the release build type now uses the **debug signing config**. This
  makes a secret-free CI release APK installable by sideloading. If a
  real `key.properties` is added later, the original release signing
  takes over automatically. (The debug build type's `.debug`
  applicationId suffix does not apply to release builds.)

### `android/app/src/main/AndroidManifest.xml`
- `android:label` : `PixEz` → `PixEz Sort`.
- Deep-link scheme `pixez` → `pixezsort` in the MainActivity VIEW
  intent-filter, so link taps cannot collide with stock PixEz.
  (The `http`/`https` and `pixiv` schemes were left as-is.)

### `lib/lighting/lighting_store.dart`  ← the single shared insertion point
- `LightSource` gains a plain field `bool sortByBookmarks = false;`
  (opt-in, default OFF — every other list keeps its original order).
- New private helper `_sortIStoresByBookmarks()`: no-ops unless the
  current source opted in; otherwise sorts a copy of `iStores` by
  `illusts.totalBookmarks` descending / `id` ascending and writes it
  back into the `ObservableList`.
- `fetch()` calls the helper after the initial `addAll`;
  `fetchNext()` calls it after each appended page, so the whole
  loaded set stays in bookmark order as more pages load.
- **No MobX codegen needed**: no `@observable` / `@action` members were
  added — the flag is a plain field on the (non-store) source classes,
  the helper is a plain method, and it is only called from inside the
  existing `@action` methods `fetch()` / `fetchNext()`, so
  `lighting_store.g.dart` is unchanged and valid as-is.

### `lib/page/user/bookmark/bookmark_page.dart` (own bookmarks)
- `_BookmarkPageState`: added `sortByBookmarks` state and a
  `_makeSource()` helper that builds the `ApiForceSource` with the
  flag applied; init / public-private `SortGroup` / tag-picker paths
  now all go through it (previously each built its own source, which
  would have dropped the flag). Added a `FilterChip`
  labelled 「ブックマーク数順」 next to the existing chips; toggling it
  recreates the source, which makes `LightingList` refetch and show
  the loaded items sorted.
- `_BookMarkNestedPageState` (the bookmarks tab inside a user page):
  same treatment — `sortByBookmarks` state, a `_setSource()` helper
  that stamps the flag onto every replacement source before
  `fetch()`, and the same 「ブックマーク数順」 `FilterChip`.

### `lib/page/hello/new/illust/new_illust_page.dart` (follow-new)
- Added `sortByBookmarks` state, `_restrict` tracking, and a
  `_makeSource(restrict)` helper (keeps `glanceKey: "follow_illust"`).
  The all/public/private `SortGroup` now rebuilds through the helper,
  and a 「ブックマーク数順」 `FilterChip` sits next to it in the top
  bar; toggling refetches with the flag on.
- The unused `buildContainer()` bottom-sheet variant in this file was
  left untouched (it is not wired into the UI).

### `lib/page/search/result_illust_list.dart` (search results)
- `_ResultIllustListState`: added `sortByBookmarks` state;
  `_changeQueryParams()` now stamps it onto the created
  `ApiForceSource` (`futureGet.sortByBookmarks = sortByBookmarks;`),
  covering both the plain and the "N users入り" query variants.
- `ResultIllustSortWidget` (the filter bottom sheet): new
  `sortByBookmarks` field/constructor parameter, threaded through
  `onSateChange` (new required named parameter — the widget has
  exactly one call site, in this file), and a new `SwitchListTile`
  labelled 「ブックマーク数順」 under the AI-generated switch. The
  choice is applied when the sheet's Apply button runs
  `_changeQueryParams()`, like the other sheet settings. It is
  independent of the server-side sort (date/popular) — it re-orders
  whatever the server returned, after loading.
- The "Popular Preview" path (`onPremium`) intentionally does not
  carry the flag; it is a different list mode.

## Files added

### `.github/workflows/build-apk.yml`
- Triggers: `workflow_dispatch` and push to `main`.
- `ubuntu-latest`, JDK 17 (temurin), Flutter pinned to **3.47.9**
  (the version upstream pins in `mise.toml`) via
  `subosito/flutter-action@v2`, then `flutter pub get` and
  `flutter build apk --release`.
- Signing: **no secrets, no keystore** — the APK is installable
  because of the debug-signing fallback in `build.gradle.kts`
  (documented in comments at the top of the workflow file too).
- Uploads `build/app/outputs/flutter-apk/*.apk` (the project builds
  ABI splits plus a universal APK) as artifact `pixez-sort-apk`,
  retention **3 days**, `if-no-files-found: error`.

### `CHANGES.md` (this file)

## Risks / unverified points

1. **Not built.** This VM has no Flutter/JDK/Android toolchain, so
   nothing here has been compiled. Delimiter balance and a diff
   against the pristine clone were checked; Dart type/analysis
   errors can only surface in the first Actions run (or a local
   `flutter analyze`). Most likely friction points: the untyped
   `Function onChange` callbacks in the edited pages (index/dynamic
   handling follows the original code's patterns).
2. **MobX**: the design deliberately avoids codegen (see
   lighting_store.dart above) and `lighting_store.g.dart` is
   unmodified. If a future change adds `@observable`/`@action`
   members to the store, `build_runner` must be run and the
   generated file committed.
3. **Signing**: a debug-signed release APK is installable but
   (a) cannot be updated by a differently-signed build — switching
   to a real keystore later means uninstall/reinstall (Pixiv login
   state would be lost), and (b) Android may label it a debug-signed
   app in some installer dialogs. Fine for personal sideloading.
4. **Flutter 3.47.9 / SDK versions**: taken from upstream's
   `mise.toml` and pubspec (Dart SDK ≥ 3.13, compileSdk 37,
   NDK 28.2). The Actions runner must download the matching NDK via
   the Flutter/Gradle tooling; first-run time and any version drift
   are unverified.
5. **UI fit**: the added `FilterChip`s sit in top bars designed for
   a ~45px header (bookmark and follow pages). They may render
   slightly taller than the original chips; cosmetic only, to be
   confirmed on device.
6. **Fluent (Windows) UI not touched**: the shared store change
   applies there too, but no toggle was added to `lib/fluent/…`
   (out of scope — the target device is the Galaxy phone).
7. **GPL-3.0** (upstream licence) still applies to this modified
   source.

---

# PixEz Sort — v2 changes

v2 builds on v1 (same working copy). One behaviour change plus CI
housekeeping.

## Whole-list sort (`lib/lighting/lighting_store.dart`)

In v1 the bookmark-count sort only re-ordered items that were
already loaded, so turning the toggle ON effectively sorted just
the first page until the user scrolled. In v2, when
`LightSource.sortByBookmarks` is ON, a successful `fetch()` now
automatically keeps fetching subsequent pages and sorts the
**whole fetched set** by bookmark count.

- New helper `_fetchRemainingPagesForSort()` calls the existing
  `fetchNext()` (reused as-is — it re-sorts after every append,
  manages `_lock` itself, and is the `@action`, so still no new
  MobX members and `lighting_store.g.dart` is unchanged).
- **Caps** (to bound API calls): at most **9 extra pages** and at
  most **300 items** — about 10 pages total at 30 items per page.
  The loop also stops early when a page adds no new items
  (protects against a repeating `nextUrl`), when `nextUrl` runs
  out, or when `fetchNext()` returns false (error).
- `fetch()` was restructured minimally to support this: the
  in-try `return true` / in-catch `return false` became a local
  `bool success` flag; after the existing try/catch/finally
  (glance insert, refresh-controller calls and error handling are
  unchanged), a successful fetch with the sort flag ON awaits
  `_fetchRemainingPagesForSort()` and then returns `success`.
  Callers see the same `Future<bool>` contract as before.
- When the flag is OFF, behaviour is exactly the upstream/v1
  behaviour: no extra requests are made.

## Deleted upstream workflows

Deleted `.github/workflows/build_windows.yml`,
`.github/workflows/build_linux.yml`, and
`.github/workflows/build_ios.yml`. Only
`.github/workflows/build-apk.yml` (unchanged) remains.

Why: the repository is now **private**, and on the GitHub Free
plan private repositories get **2,000 Actions minutes/month**.
The upstream Windows/Linux/iOS workflows trigger on every push
and took roughly **20–40 minutes each** per run, so a single push
could burn a large share of the monthly quota building desktop
and iOS binaries this project never uses. The APK workflow is the
only one needed.

## Risks / unverified points (v2)

1. **Not built.** As with v1, nothing here has been compiled
   locally (no Flutter toolchain in the VM); correctness can only
   be verified by the next GitHub Actions build and on device.
2. **Refresh-controller chatter**: each chained `fetchNext()`
   call also fires `easyRefreshController.finishLoad(...)`, so a
   v2 fetch can call it up to ~10 times in a row. This is expected
   to be harmless (the calls just report load success), but the
   pull-to-load UI behaviour during the auto-fetch has not been
   observed on a real device.
3. **Latency / data use**: with the toggle ON, opening one of the
   three lists now costs up to ~10 API requests back-to-back
   instead of 1. That is the intended trade-off for a whole-list
   sort, and the caps keep it bounded, but first paint is slower
   than v1 while the extra pages stream in (items re-sort live as
   each page arrives).

---

# PixEz Sort — v2.1 workflow fix

Run #4 (v2) failed twice for infrastructure reasons, not code:
attempt 1 lost the hosted runner mid-build; attempt 2 (re-run)
failed in `:app:mergeReleaseNativeLibs` with
`No space left on device` while Jetifier transformed the Flutter
x86_64 engine jar. All Dart/build_runner steps had succeeded.

Fix in `.github/workflows/build-apk.yml`:
- New "Free disk space" step after checkout (removes preinstalled
  dotnet / GHC / Boost / Android system images this build never
  uses).
- Build now targets `android-arm64` only (the Galaxy device ABI):
  skips the x86_64 engine jar entirely, roughly halves APK size
  and build disk usage.

---

# PixEz Sort — v2.2

- Whole-list sort fetch cap raised from 300 items / 10 pages to
  3000 items / 100 pages (user: with only 300, the sorted #1 was
  not the true #1 of the whole list).
- Fixed release signing: keytool-generated keystore committed as
  pixezsort.keystore.b64 (password in repository secrets), with a
  keytool readability check before the build. All builds from #10
  on share this signature, so APKs install as updates.

# PixEz Sort — v2.3

- Fetch cap raised again, 3000 -> 30000 items (1000 pages): the
  user's bookmark collection is about 20000 items, so 3000 still
  could not guarantee the true #1. Fetching the whole set takes
  minutes; the list displays progressively and re-sorts as pages
  arrive.

# PixEz Sort — v3.8 (build authorized by Reita 2026-12-07 15:17)

- [incident 2026-12-07] His cache dropped from ~8,000 entries
  / 32.2 MB to 894 entries / 3.4 MB (he recalls it once being
  ~80 MB). App updates do not wipe the cache by design; the
  only mass-deletion path is pruneUnseen, so a "completed"
  pass must have pruned against a seen set of ~894 — i.e. a
  pass whose population was truncated/filtered was treated as
  complete. PREPARED fix: pruneUnseen now refuses to prune
  when the seen set is smaller than half the cached entries
  for that restrict (guard inside the cache, so both call
  sites are covered). File: lib/models/bookmark_cache.dart.
  The lost entries are re-collected by the resumable full
  sync; no data other than the cache copy was lost (the
  bookmarks themselves live on Pixiv).
  Follow-up hardening PREPARED the same day: saves are now
  atomic (write .tmp, snapshot the previous good file to
  .bak, rename over) and load() falls back to the .bak file
  when the main file is unreadable; the sync status line
  falls back to the persisted lastAnySyncAt after an app
  restart (「前回同期 M/D HH:MM」). Files:
  lib/models/bookmark_cache.dart,
  lib/page/user/bookmark/bookmark_page.dart.

- [decided 2026-12-07] Tag membership refresh cadence: up
  to v3.7 it only ran with full passes (auto full = weekly),
  so tags changed on the web/other apps could stay stale
  for a week. He pointed out membership alone should be
  light, and asked for the change. PREPARED: the tag phase
  now runs after light syncs too, made cheap by a count
  check — a tag whose API count matches its cached
  membership count is skipped; only changed tags are
  re-fetched, with membership reconciled both ways (works
  that lost a tag lose it in the cache; tags that vanished
  from the API list are stripped). A full re-fetch of every
  tag every time would NOT have been light (hundreds of
  tags × their lists), hence the count check. Files:
  lib/lighting/lighting_store.dart.
  Known blind spot, accepted by him 2026-12-07: a same-count
  tag swap fixed outside the app (one work untagged, another
  tagged, count unchanged) is invisible to the count check
  and only heals at the next full pass. In-app edits are
  recorded directly and never go stale. A round-robin
  re-verification of a few unchanged tags per sync was
  offered and declined ("そんなことあんまりない").
  Follow-up the same day at his ask ("手動でそのタグ直し
  できる？"): PREPARED a manual escape hatch — while a tag
  view is open, the ⋮ menu gains 「このタグの所属を更新」,
  which force-re-fetches just that tag's membership
  (bypassing the count check), reconciles removals, and
  swaps the corrected list in. Files:
  lib/models/bookmark_cache.dart (request flags),
  lib/lighting/lighting_store.dart
  (_refreshTagMembershipInBackground + serve-path hook),
  lib/page/user/bookmark/bookmark_page.dart (menu item).
  The item is ALWAYS listed in the menu, greyed out unless
  a tag is selected — his worry was the fix-rebuild loop if
  it silently didn't appear; this way a missing item
  unambiguously means an old build, not a hidden condition.

- [requested 2026-12-07] The bookmark page's button strip
  scrolls horizontally on its own (his ask: swiping the
  strip currently switches tabs ブックマーク → Watch list).
  PREPARED: the strip is wrapped in a horizontal
  SingleChildScrollView (centered via a min-width
  ConstrainedBox when it fits). Drags starting on the strip
  scroll the strip; drags elsewhere still switch tabs. This
  also ends the overflow class of bug where a long
  work-tag filter label could push the ⋮ menu off screen.
  File: lib/page/user/bookmark/bookmark_page.dart
  (BookmarkPage's strip; the nested page's similar strip is
  untouched — it has no cache UI).

- [requested 2026-12-07] Tag list declutter: one-work tags
  make the main tag list ugly. PREPARED: display controls
  on the tag page — a sort toggle (件数の多い順 / 名前順,
  default 多い順; equal counts fall back to name order) and
  a 「1件のタグを隠す」 switch (list only; suggestions are
  unaffected). Both persist in UserSetting. Name order uses
  a kana-normalized key (katakana folded to hiragana);
  kanji-initial tags cluster after the kana ones in
  codepoint order — Pixiv gives no readings, so sorting
  kanji by pronunciation is impossible (explained to him).
  The same ordering now applies to the suggestion strips.
  Files: lib/store/user_setting.dart,
  lib/page/user/bookmark/tag/user_bookmark_tag_page.dart.

- [bug found 2026-12-07] The プロセカ tag view showed only
  works he had re-tagged inside this app. Root cause:
  _syncBookmarkTags enumerated only the FIRST page of the
  tag-names endpoint (~30 tags; the code comment admitted
  pagination was ignored), and プロセカ sits deep in his
  tag list, so its membership was never collected — the
  cache knew the tag only from in-app edits. A background
  sync finishing while the tag view was open then swapped
  the display to that incomplete cache query. PREPARED
  fixes: (1) _syncBookmarkTags pages the tag-names endpoint
  to the end before collecting; (2) the background sync's
  completion no longer swaps a tag view to the cache query
  unless that tag's collection is complete. File:
  lib/lighting/lighting_store.dart. (On the installed build
  the workaround is to open the tag view and let it page to
  the end once, which collects the membership directly.)

- [requested 2026-12-07] A 「最新だけ更新」 button beside the
  full refresh. PREPARED: new ⋮ menu item that requests the
  light difference pass (newest pages until two consecutive
  pages hold nothing new, 50-page cap; counts of recent
  works refresh along the way). It bypasses the 6-hour
  throttle, never escalates into a full pass even when one
  is due, and asks for no confirmation (the confirmation
  guards only the heavy full pass). Files:
  lib/models/bookmark_cache.dart (request flags),
  lib/lighting/lighting_store.dart (gate + full-pass
  suppression), lib/page/user/bookmark/bookmark_page.dart
  (menu item).

- [decided 2026-12-07] Automatic sync interval: 6 hours
  for BOTH the bookmark cache and the tag-list cache (he
  floated 1–2h, then 5h, then settled on 6h for both).
  PREPARED: the v3.7 gate in _tryServeFromCache compares
  against 6 * 3600 * 1000 instead of 24h, and the tag
  page's freshness window is 6 hours. Files:
  lib/lighting/lighting_store.dart,
  lib/page/user/bookmark/tag/user_bookmark_tag_page.dart.

- [requested 2026-12-07] Main tag screen suggestions only
  covered the tag pages he had scrolled into existence —
  プロセカ sits deep in his tag list, so it never suggested
  until he paged it in by hand. PREPARED: while the tag page
  is open, the rest of the current tab's tag list pages in
  automatically in the background at the configured fetch
  interval (also re-triggered on tab switch and on typing),
  so suggestions cover the whole list. File:
  lib/page/user/bookmark/tag/user_bookmark_tag_page.dart.
  Extended the same day at his suggestion ("それもキャッシュ
  で保存しておく？"): the full tag list (name + API count,
  per restrict) is now also persisted in a tiny JSON file
  (pixez_sort_bookmark_tags_<userId>.json, tens of KB —
  "そんなに容量食わん"), seeded into the stores on page
  open so suggestions are complete from the first keystroke,
  and rewritten whenever a paging pass reaches the end of
  the API list. New file: lib/models/bookmark_tag_cache.dart
  (atomic tmp+rename save, per-user singleton like the
  bookmark cache).

- [confirmed 2026-12-07] The two tag searches stay separate
  by design (his words: main screen = 独自タグのみ, filter =
  全体): the main tag screen's suggestions/counts come from
  his bookmark tags ONLY (never work tags), while the
  作品タグで絞る filter searches everything (work tags +
  his tags). The v3.8 preparations already follow this
  split; no change needed.

- [requested 2026-12-07] The 作品タグで絞る free-text filter
  did not feel like partial matching to him, and space-
  separated AND did not work at all (the whole string was
  treated as one substring). PREPARED: query()'s workTag
  condition now splits the input on half/full-width spaces
  and ANDs the terms — each term must substring-match the
  work's tags or his bookmark tags. The main bookmark-tag
  filter deliberately stays a single substring (a tag name
  may itself contain a space). File:
  lib/models/bookmark_cache.dart.

- [requested 2026-12-07] The ⋮ menu's 「キャッシュを全件更新」
  is too easy to tap by accident (he may have started the
  fateful refresh himself). PREPARED: it now asks first —
  a confirmation dialog with his wording 「本当に全件更新し
  ますか？」 (キャンセル / 更新する); the refresh only starts
  on 更新する. File:
  lib/page/user/bookmark/bookmark_page.dart.

Pending requests collected 2026-12-07 (he explicitly said not
to start a build yet):

- Main bookmark-tag search (UserBookmarkTagPage, not the
  additional-tag filter): suggestions while typing, WITH
  counts — his definition of the count: how many works in his
  bookmarks carry that tag. PREPARED: the page now computes
  per-tag counts from the local bookmark cache (complete and
  instant) and shows cache-based suggestions (substring,
  count-desc, top 8, tap to choose) per restrict tab, falling
  back to the existing API-store suggestions when the cache
  has nothing. File:
  lib/page/user/bookmark/tag/user_bookmark_tag_page.dart.
- The "refresh bookmark counts of works posted within the
  last 30 days" idea was from the v4 search-cache design; on
  the bookmark side, count refreshes ride on the difference
  check, which v3.7 already throttled to once a day — told
  him so 2026-12-07; no separate change prepared unless he
  asks again.

# PixEz Sort — v3.7 (prepared 2026-12-07, NOT pushed)

- [requested 2026-12-07] The automatic background sync is
  throttled to about once a day. His words: the cache is
  complete, so syncing on every open is friction — yet new
  bookmarks (a few a day) should still be picked up. The
  cache persists lastAnySyncAt (stamped when a sync finishes
  cleanly); the cache-serve path starts the background sync
  only when the last one is over 24 h old, or when a manual
  full-sync request is pending (menu 「キャッシュを全件更新」
  always works). Display is served from the cache either
  way, so opens between syncs are fully local and calm.
  Files: lib/models/bookmark_cache.dart,
  lib/lighting/lighting_store.dart, version.txt, CHANGES.md.

# PixEz Sort — v3.6 (pushed 2026-12-07; commits 3d6426d..4b67035; build #29)

- [requested 2026-12-07] The automatic fetch interval is now
  user-configurable: UserSetting.fetchIntervalMs (persisted,
  default 2500 ms, clamped 500–10000) drives all four paced
  waits in the lighting store (background sync, tag passes,
  sort fetch loop). The bookmark page's ⋮ menu gains
  「取得間隔を設定（現在 X.X秒）」, opening a radio dialog
  (1.0 / 1.5 / 2.0 / 2.5 / 3.0 / 5.0 s). Applies to fetches
  started after the change; manual scroll-triggered loads are
  not paced. Files: lib/store/user_setting.dart,
  lib/lighting/lighting_store.dart,
  lib/page/user/bookmark/bookmark_page.dart, version.txt,
  CHANGES.md. (v3.5 was already building when this was
  requested, so it ships as v3.6.)

- [requested 2026-12-07] Sync status is now visible: the
  background sync publishes live progress on the cache
  (phase, pages fetched, new entries, tag pass x/y, stop
  reason), and the header readout gains a second 11sp line —
  「同期中 Nページ・新規M件」 / 「タグ収集中 x/y」 /
  「同期完了 HH:MM」 / 「同期停止（制限） HH:MM」 — refreshed
  every 2 s while the page is open. This answers his report
  that he could not tell whether leaving the page open was
  making progress (and that the MB readout alone, 32.2 MB,
  did not move: most entries were already cached). Header
  reserve height 112 → 130. Files:
  lib/models/bookmark_cache.dart,
  lib/lighting/lighting_store.dart,
  lib/page/user/bookmark/bookmark_page.dart.

- [reported 2026-12-07] Resumable full sync. His cache held
  only ~8,000 of ~20,000 entries (32.2 MB): passes read
  newest-first and every interruption restarted at the front,
  so the same newest segment was re-read forever and the
  older tail was never reached. A full pass now persists a
  resume checkpoint (Pixiv next_url cursor + restrict +
  accumulated seen ids) whenever it stops mid-pass — error,
  rate limit, or page cap — and the next pass continues from
  there; the checkpoint is exempt from the v3.5 once-a-day
  auto-start gate, and completion prunes against the
  accumulated seen set and clears the checkpoint. Files:
  lib/models/bookmark_cache.dart,
  lib/lighting/lighting_store.dart.

# PixEz Sort — v3.5 (pushed 2026-12-07; build #28 succeeded; superseded by v3.6)

Reported on v3.4 (2026-12-07): opening the プロセカ bookmark-tag
view fetched heavily and hit Pixiv's rate limit ("please
wait"), leaving a partially sorted list (the true #3 work not
yet on top); the untagged view was fine, and the cache size did
not change. Diagnosis: the tag's bookmark-tag membership had
never been fully collected, so the cache fast path refused and
the app paged the whole tag list over the network; the rate
limit broke that pass midway. The cache size was no signal —
the tag's works were already cached as entries; only the small
membership data was missing.

Fixes:
- Per-tag membership completion tracking
  (BookmarkCache.completedTagSyncs, persisted): the cached tag
  view is served only for tags whose collection has reached
  the end of the tag's list at least once. Tag-scoped network
  passes and background tag passes record completion; each
  tag's background pass is isolated so one failure no longer
  aborts the remaining tags.
- Automatic full syncs start at most once a day
  (lastFullSyncAttemptAt, persisted): an interrupted full pass
  no longer restarts from page one on every open. Manual
  full-refresh requests are unaffected.
- Pacing raised 1.0–1.5s → 2.5s in the background sync, the
  tag passes, and the sort fetch loop.
Files: lib/models/bookmark_cache.dart,
lib/lighting/lighting_store.dart, version.txt, CHANGES.md.

# PixEz Sort — v3.4 (pushed 2026-12-07; build #27 succeeded)

Status: code is ready in the work copy, but the user asked to
hold the build (2026-12-06 23:55) — first collect issues from
v3.3 on-device testing, then ship fixes + this feature together.

Issue list for v3.4:
- [reported 2026-12-06 23:56, on v3.2] The work-tag filter
  （作品タグで絞る） only matches illust.tags: typing プロセカ
  does not surface works the user himself tagged プロセカ
  (myTags). Fix: the filter matches BOTH tag kinds (work tags
  and the user's own bookmark tags). — implemented in the work
  copy 2026-12-06 (query() + suggestion counts cover both
  kinds, counted once per entry per name).

- Work-tag filter dialog now shows live tag suggestions from
  the bookmark cache: as the user types, tags containing the
  text are listed with the number of cached bookmarks carrying
  them, most frequent first (top tags are shown before typing).
  Tapping a suggestion applies it; OK still applies the raw
  typed text as a partial-match filter. No network involved.

- [requested 2026-12-07] Save filename format gains two tokens
  so the official app's naming can be reproduced with the plain
  format setting (user prefers the format setting over the JS
  script page): {save_date} → yyyyMMdd and {save_time} → HHmmss
  of the save moment, added in buildSaveFileName
  (lib/store/save_store.dart). Setting the format to
  "illust_{illust_id}_{save_date}_{save_time}" yields e.g.
  illust_152910193_20261206_200518.png. Caveat (unchanged):
  without {part}, multi-page works can collide — same as the
  official format; PixEz batches pages within the same second.
  — implemented in the work copy 2026-12-07.
  Background: the JS route also exists but the script must be
  `function eval(illust, index, mime) {...}` — an earlier
  `main(...)`-style script given to the user silently fell back
  to the format name (152870451_p0.jpg). The user typed the
  corrected eval script himself and verified it on device
  (example output illust_100000_20261207_010511_1.png), so the
  tokens are now a fallback for the format setting rather than
  the main route.

- [requested 2026-12-07] The bookmark page header always shows
  the cache readout: entry count and JSON file size
  ("キャッシュ 20,123件 · 12.3 MB"), as a third compact row under
  the chips; the reserved header height grows 92 → 112. Values
  refresh on page open and after a manual full-refresh request.
  — implemented in the work copy 2026-12-07
  (lib/page/user/bookmark/bookmark_page.dart).

# PixEz Sort — v3.3 (2026-12-06)

- Header fix: the full-refresh and cache-export actions now live
  in a single "⋮" overflow menu on the bookmark page. As separate
  icon buttons they overflowed the second header row and the
  export button was pushed off-screen in v3.2.
- Tag filters are now partial (substring) matches, for both the
  user's bookmark tags and work tags: typing プロ also matches
  プロセカ and プロジェクトセカイ. The work-tag dialog hint says
  so. (Server-side tag fetches still use the exact picked tag;
  only the cached-view filtering is partial.)

# PixEz Sort — v3.2 (2026-12-06)

- Bookmark cache export: a share icon next to the full-refresh
  button on the bookmark page (visible while the bookmark-count
  sort is ON) writes the cache JSON out through the Android share
  sheet (via the existing Sharer helper), so the user can save or
  send the file somewhere they can open it. The cache file itself
  stays in app-private storage. A snackbar confirms the export,
  or reports that no cache exists yet.
- Build workflow: ~/.gradle is now cached between Actions runs
  (actions/cache), so later builds restore the previous build's
  Gradle downloads instead of starting cold.

# PixEz Sort — v3.1 fixes (2026-12-06, from on-device testing)

- Build workflow: the APK file is now named with the app version
  (pixez-sort-v<version>.apk, version read from version.txt at the
  repo root; the Actions artifact is named the same way). Pure
  file rename — Android update identity (applicationId + fixed
  signing key) is unaffected. The master Release publish step
  uploads the versioned file name too.

- bookmark_page.dart: the bookmark header chips are now a two-row
  layout (both BookmarkPage and BookMarkNestedPage), and the tag
  label is width-capped (110px, ellipsis). A long tag name such as
  "Fate/GrandOrder" previously pushed the 「ブックマーク数順」
  toggle off the right edge of the screen, leaving only a sliver
  of it visible and untappable. Header heights adjusted 45 -> 92.
- lighting_store.dart: page fetches are now paced — 1.5s between
  pages in the background cache sync and the bookmark-tag passes,
  1s between extra pages in the foreground whole-list fetch. The
  unpaced bursts tripped Pixiv's rate limit ("しばらくお待ちくだ
  さい") during the first full sync.

# PixEz Sort — v3 (in progress, work copy only — NOT pushed)

Bookmark cache, per DESIGN_V3.md (single JSON per account):
- NEW lib/models/bookmark_cache.dart: entries hold the full illust
  JSON + restrict + the user's bookmark tags, kept sorted by
  totalBookmarks DESC; filter scans by restrict / myTag / workTag.
- lighting_store.dart: LightSource gains useBookmarkCache +
  bookmarkUserId/Restrict/Tag/WorkTag (plain fields, no codegen).
  Cache-first display in fetch(), upserts on every fetched page,
  prune + tag passes after a complete untagged pass, background
  sync (light: early stop; full: weekly / manual / first run).
- bookmark_page.dart (BookmarkPage only; BookMarkNestedPage not
  wired yet): opts its source into the cache for the owner's own
  page, adds a 作品タグで絞る chip (input dialog) and a manual
  full-refresh button, both visible while the sort toggle is ON.
- illust_store.dart star(): in-app bookmark add upserts into the
  cache with the chosen tags; in-app un-bookmark removes the
  entry immediately.

# PixEz Sort — v3.9 (requested by Reita 2026-12-07, built 2026-12-09)

Four additions, all over the cached bookmark view / tag list:

1. **Post-date filter** (his ask): `BookmarkCache.query()` gains
   `dateFrom`/`dateTo`, compared against each entry's stored
   `createDate`. Set from the ⋮ menu item 「投稿日で絞る」, which
   opens a dialog with two date pickers (either end may stay
   unset) and a clear action. The chosen end day is inclusive.
2. **Hide low-bookmark works** (his ask): query gains
   `hideAtOrBelow`; works with `totalBookmarks <= N` are
   hidden. Set from 「ブクマ数の下限を設定」 — presets
   100/500/1000/5000 or a free numeric input (never hard-coded).
   Both filters ride the LightSource as plain fields
   (`bookmarkDateFrom/To`, `bookmarkHideAtOrBelow`), are
   summarized in the menu labels, and an always-visible
   「絞り込み中: …」 line under the cache readout names the
   active filters so hidden works never vanish silently.
   The filters live in the ⋮ menu dialogs, not chips, so no
   control can be pushed off-screen (v3.2 lesson).
3. **Tag-list cache status on the tag page** (his ask):
   a small line under the display controls shows
   「タグ ○件 · 最終更新 M/D HH:MM」 for the current tab
   (or 未保存 when no cache exists yet).
4. **Sync refreshes the tag-list cache** (his ask): when
   `_syncBookmarkTags` finishes enumerating the complete
   tag-names list for a restrict, it also writes those
   names+counts into `BookmarkTagCache`, so a bookmark sync
   keeps the tag page's seed data fresh without the tag page
   re-enumerating the same list.
