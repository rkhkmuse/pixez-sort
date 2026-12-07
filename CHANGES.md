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
