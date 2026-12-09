/*
 * PixEz Sort (v3): local bookmark cache.
 *
 * One JSON file per Pixiv account (bookmark_cache_<userId>.json in
 * the app documents directory). Entries are kept sorted by
 * totalBookmarks descending at all times, so any filtered view is a
 * single top-down scan of [entries] in rank order.
 *
 * Each entry stores the full illust JSON (so display can rebuild
 * real Illusts objects), the restrict (public/private) it was
 * fetched under, and the user's own bookmark tags for the work
 * (myTags). The work's public tags ride inside the illust JSON.
 *
 * Design: DESIGN_V3.md in the repository root of the v3 work copy.
 */

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:pixez/models/illust.dart';

class CachedBookmark {
  Illusts illust;
  String restrict; // 'public' or 'private'
  List<String> myTags;
  int updatedAt; // epoch ms of last refresh of this entry

  CachedBookmark({
    required this.illust,
    required this.restrict,
    List<String>? myTags,
    this.updatedAt = 0,
  }) : myTags = myTags ?? <String>[];

  Map<String, dynamic> toJson() => <String, dynamic>{
        'illust': illust.toJson(),
        'restrict': restrict,
        'myTags': myTags,
        'updatedAt': updatedAt,
      };

  factory CachedBookmark.fromJson(Map<String, dynamic> json) =>
      CachedBookmark(
        illust:
            Illusts.fromJson(json['illust'] as Map<String, dynamic>),
        restrict: json['restrict'] as String? ?? 'public',
        myTags: (json['myTags'] as List<dynamic>?)
                ?.map((e) => e.toString())
                .toList() ??
            <String>[],
        updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
      );
}

class BookmarkCache {
  static final Map<int, BookmarkCache> _instances = <int, BookmarkCache>{};

  static BookmarkCache forUser(int userId) =>
      _instances.putIfAbsent(userId, () => BookmarkCache._(userId));

  // Manual "full refresh" requests, set from the bookmark page.
  static final Set<int> _fullSyncRequests = <int>{};

  static void requestFullSync(int userId) =>
      _fullSyncRequests.add(userId);

  static bool consumeFullSyncRequest(int userId) =>
      _fullSyncRequests.remove(userId);

  // PixEz Sort (v3.7): non-consuming peek, used to let a manual
  // request override the once-a-day auto-sync throttle.
  static bool fullSyncRequested(int userId) =>
      _fullSyncRequests.contains(userId);

  // Manual "recent only" requests (v3.8, his ask): run the
  // light difference pass now — newest pages until the pass
  // reaches works the cache already knows — instead of a
  // full traversal.
  static final Set<int> _recentSyncRequests = <int>{};

  static void requestRecentSync(int userId) =>
      _recentSyncRequests.add(userId);

  static bool consumeRecentSyncRequest(int userId) =>
      _recentSyncRequests.remove(userId);

  static bool recentSyncRequested(int userId) =>
      _recentSyncRequests.contains(userId);

  // Manual per-tag membership refresh requests (v3.8): force
  // one tag's membership to be re-fetched, bypassing the
  // count check (repairs e.g. a same-count tag swap fixed
  // outside the app, which the count check cannot see).
  static final Set<String> _tagRefreshRequests = <String>{};

  static String _tagRefreshKey(
          int userId, String restrict, String tag) =>
      '$userId|$restrict|$tag';

  static void requestTagRefresh(
          int userId, String restrict, String tag) =>
      _tagRefreshRequests.add(_tagRefreshKey(userId, restrict, tag));

  static bool consumeTagRefreshRequest(
          int userId, String restrict, String tag) =>
      _tagRefreshRequests.remove(_tagRefreshKey(userId, restrict, tag));

  final int userId;

  /// Always sorted by totalBookmarks DESC, illust id ASC.
  List<CachedBookmark> entries = <CachedBookmark>[];
  bool loaded = false;
  int lastFullSyncAt = 0; // epoch ms, 0 = never

  // PixEz Sort (v3.5): when a full sync was last STARTED (epoch
  // ms). A full pass over ~20k bookmarks takes many minutes and
  // is often interrupted (app closed, rate limit); without this,
  // an uncompleted pass restarts from page one on every open and
  // hammers the API re-reading entries the cache already has.
  int lastFullSyncAttemptAt = 0;

  // PixEz Sort (v3.5): "restrict:tag" keys whose bookmark-tag
  // membership collection has run to the end of that tag's list
  // at least once. The cached tag view is only trustworthy for
  // these tags: a half-collected membership would silently show
  // an incomplete list as if it were the full sorted result.
  Set<String> completedTagSyncs = <String>{};

  static String _tagKey(String restrict, String tag) =>
      '$restrict:$tag';

  // PixEz Sort (v3.7): when any background sync last finished
  // (epoch ms, persisted). The automatic sync is throttled to
  // about once a day — new bookmarks are only a handful a day,
  // and checking on every open was pure friction (his words).
  int lastAnySyncAt = 0;

  // PixEz Sort (v3.6): resume checkpoint for an interrupted
  // full sync. Passes read newest-first, so an interrupted pass
  // used to restart at the front and re-read the same newest
  // segment forever, never reaching the older tail (the user's
  // cache sat at ~8,000 of ~20,000 entries). The stored cursor
  // is Pixiv's next_url (it keys on bookmark id, so it stays
  // valid while new bookmarks pile onto the front), plus the
  // ids seen so far — pruning on completion must use the
  // accumulated set, not just the final session's.
  String? fullSyncNextUrl;
  String? fullSyncRestrict;
  Set<int> fullSyncSeenIds = <int>{};

  // PixEz Sort (v3.6): live sync status, written by the
  // lighting store's background sync and read by the bookmark
  // page's readout, so the user can tell "still working" from
  // "stopped" while leaving the page open. Plain fields — the
  // page re-reads them on a timer; nothing here is persisted.
  bool syncRunning = false;
  String syncPhase = ''; // '' idle, 'sync' pages, 'tags' tag passes
  int syncPages = 0;
  int syncAdded = 0;
  int syncTagIndex = 0;
  int syncTagTotal = 0;
  String? syncStoppedReason; // null when the last run ended cleanly
  int lastSyncFinishedAt = 0; // epoch ms
  bool lastSyncCompleted = false;

  bool isTagSyncComplete(String restrict, String tag) =>
      completedTagSyncs.contains(_tagKey(restrict, tag));

  void markTagSyncComplete(String restrict, String tag) {
    if (completedTagSyncs.add(_tagKey(restrict, tag))) {
      scheduleSave();
    }
  }

  BookmarkCache._(this.userId);

  Future<File> _file() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/pixez_sort_bookmark_cache_$userId.json');
  }

  /// The on-disk cache file (app-private storage). Exposed for
  /// the export action on the bookmark page: the file itself is
  /// not reachable by file managers, so the page shares a copy
  /// out via the share sheet.
  Future<File> cacheFile() => _file();

  Future<void> load() async {
    if (loaded) return;
    loaded = true; // set early: a failed load leaves an empty cache
    final f = await _file();
    if (await f.exists()) {
      if (await _tryLoadFrom(f)) return;
      // PixEz Sort (v3.8): the main file is unreadable (e.g.
      // truncated by a killed save) — fall back to the backup
      // instead of silently starting from an empty cache.
      final bak = File('${f.path}.bak');
      if (await bak.exists()) {
        await _tryLoadFrom(bak);
      }
    }
  }

  Future<bool> _tryLoadFrom(File file) async {
    try {
      {
        final data = jsonDecode(await file.readAsString())
            as Map<String, dynamic>;
        lastFullSyncAt =
            (data['lastFullSyncAt'] as num?)?.toInt() ?? 0;
        lastFullSyncAttemptAt =
            (data['lastFullSyncAttemptAt'] as num?)?.toInt() ?? 0;
        lastAnySyncAt = (data['lastAnySyncAt'] as num?)?.toInt() ?? 0;
        completedTagSyncs = (data['completedTagSyncs'] as List<dynamic>? ??
                <dynamic>[])
            .map((e) => e.toString())
            .toSet();
        fullSyncNextUrl = data['fullSyncNextUrl'] as String?;
        fullSyncRestrict = data['fullSyncRestrict'] as String?;
        fullSyncSeenIds = (data['fullSyncSeenIds'] as List<dynamic>? ??
                <dynamic>[])
            .map((e) => (e as num).toInt())
            .toSet();
        entries = (data['entries'] as List<dynamic>? ?? <dynamic>[])
            .map((e) =>
                CachedBookmark.fromJson(e as Map<String, dynamic>))
            .toList();
        _resort();
      }
      return true;
    } catch (e) {
      entries = <CachedBookmark>[];
      return false;
    }
  }

  Timer? _saveTimer;

  void scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 2), () {
      saveNow();
    });
  }

  Future<void> saveNow() async {
    _saveTimer?.cancel();
    try {
      final f = await _file();
      final data = jsonEncode(<String, dynamic>{
        'lastFullSyncAt': lastFullSyncAt,
        'lastFullSyncAttemptAt': lastFullSyncAttemptAt,
        'lastAnySyncAt': lastAnySyncAt,
        'completedTagSyncs': completedTagSyncs.toList(),
        'fullSyncNextUrl': fullSyncNextUrl,
        'fullSyncRestrict': fullSyncRestrict,
        'fullSyncSeenIds': fullSyncSeenIds.toList(),
        'entries': entries.map((e) => e.toJson()).toList(),
      });
      // PixEz Sort (v3.8): write atomically and keep a backup.
      // The old direct writeAsString could leave a truncated
      // file if the app was killed mid-save (the file is tens
      // of MB), and load() then silently started from empty —
      // the likely cause of the 2026-12-07 cache loss
      // (~8,000 entries -> 894). Now: write to .tmp, snapshot
      // the current good file to .bak, then rename over.
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(data);
      if (await f.exists()) {
        try {
          await f.copy('${f.path}.bak');
        } catch (_) {}
      }
      await tmp.rename(f.path);
    } catch (e) {
      // Cache persistence must never break browsing.
    }
  }

  void _resort() {
    entries.sort((a, b) {
      final byBookmarks =
          b.illust.totalBookmarks.compareTo(a.illust.totalBookmarks);
      if (byBookmarks != 0) return byBookmarks;
      return a.illust.id.compareTo(b.illust.id);
    });
  }

  bool containsId(int illustId, String restrict) => entries.any(
      (e) => e.illust.id == illustId && e.restrict == restrict);

  /// Insert or refresh items fetched under [restrict]. When
  /// [addTag] is given (a tag-filtered fetch), every item is marked
  /// with that bookmark tag. [myTags] replaces/merges explicit tags
  /// (used by the in-app bookmark-add hook).
  void upsertAll(
    List<Illusts> items,
    String restrict, {
    String? addTag,
    List<String>? myTags,
  }) {
    if (items.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final item in items) {
      final idx = entries.indexWhere(
          (e) => e.illust.id == item.id && e.restrict == restrict);
      if (idx >= 0) {
        final entry = entries[idx];
        // Preserve known bookmark tags when the fresh payload has
        // none to offer (list responses never carry them).
        final keptTags = entry.myTags;
        entry.illust = item;
        entry.updatedAt = now;
        entry.myTags = keptTags;
        if (addTag != null && !entry.myTags.contains(addTag)) {
          entry.myTags.add(addTag);
        }
        if (myTags != null) {
          for (final t in myTags) {
            if (!entry.myTags.contains(t)) entry.myTags.add(t);
          }
        }
      } else {
        entries.add(CachedBookmark(
          illust: item,
          restrict: restrict,
          myTags: <String>[
            if (addTag != null) addTag,
            ...?myTags,
          ],
          updatedAt: now,
        ));
      }
    }
    _resort();
    scheduleSave();
  }

  /// Remove a work entirely (both restricts). Used by the in-app
  /// un-bookmark hook, so removals made inside this app are
  /// reflected in the cache immediately.
  Future<void> removeById(int illustId) async {
    await load();
    final before = entries.length;
    entries.removeWhere((e) => e.illust.id == illustId);
    if (entries.length != before) scheduleSave();
  }

  /// Delete entries of [restrict] that a completed full pass did
  /// not see (they were un-bookmarked elsewhere).
  ///
  /// Safety guard (v3.8, after the 2026-12-07 incident where his
  /// cache dropped from ~8,000 entries / 32 MB to 894 entries /
  /// 3.4 MB): a pass that saw drastically fewer entries than the
  /// cache holds for this restrict did not really traverse the
  /// whole list — its population was truncated or filtered
  /// somehow — and pruning against it wipes most of the cache.
  /// Only prune when the seen population is at least half of
  /// what the cache holds; a genuine external mass
  /// un-bookmarking beyond that is far rarer than a bad pass.
  void pruneUnseen(String restrict, Set<int> seenIds) {
    final current =
        entries.where((e) => e.restrict == restrict).length;
    if (current > 0 && seenIds.length < current ~/ 2) return;
    entries.removeWhere(
        (e) => e.restrict == restrict && !seenIds.contains(e.illust.id));
  }

  /// Filtered view in rank order. Null filters match everything.
  /// Tag filters are partial (substring) matches (v3.3, user
  /// request): typing プロ also hits プロセカ and
  /// プロジェクトセカイ.
  /// PixEz Sort (v3.9): dateFrom/dateTo filter by the work's
  /// POST date (illust create_date, already stored in every
  /// entry) — both bounds inclusive, compared as instants, so
  /// the page passes the local start/end of the chosen days.
  /// hideAtOrBelow hides works whose totalBookmarks is at or
  /// below the threshold (his 「○○件以下を隠す」).
  List<Illusts> query({
    String? restrict,
    String? myTag,
    String? workTag,
    DateTime? dateFrom,
    DateTime? dateTo,
    int? hideAtOrBelow,
  }) {
    return entries
        .where((e) {
          if (restrict != null && e.restrict != restrict) return false;
          if (hideAtOrBelow != null &&
              e.illust.totalBookmarks <= hideAtOrBelow) {
            return false;
          }
          if (dateFrom != null || dateTo != null) {
            final posted = DateTime.tryParse(e.illust.createDate);
            if (posted == null) return false;
            if (dateFrom != null && posted.isBefore(dateFrom)) {
              return false;
            }
            if (dateTo != null && posted.isAfter(dateTo)) return false;
          }
          if (myTag != null &&
              !e.myTags.any((t) => t.contains(myTag))) {
            return false;
          }
          // The text filter matches BOTH tag kinds (v3.4 fix):
          // the work's public tags and the user's own bookmark
          // tags. From the user's side both are just "tags" —
          // typing プロセカ must also surface works he tagged
          // プロセカ himself.
          // Space-separated terms are ANDed (v3.8, his request):
          // "プロセカ ミク" must match works carrying both, each
          // term as a substring of either tag kind. (The main
          // bookmark-tag filter above stays a single substring —
          // a tag name itself may contain a space.)
          if (workTag != null) {
            final terms = workTag
                .split(RegExp(r'[\s　]+'))
                .where((t) => t.isNotEmpty)
                .toList();
            final allMatch = terms.every((term) =>
                e.illust.tags.any((t) => t.name.contains(term)) ||
                e.myTags.any((t) => t.contains(term)));
            if (!allMatch) return false;
          }
          return true;
        })
        .map((e) => e.illust)
        .toList();
  }
}
