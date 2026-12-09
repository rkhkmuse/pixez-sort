/*
 * Copyright (C) 2020. by perol_notsf, All rights reserved
 *
 * This program is free software: you can redistribute it and/or modify it under
 * the terms of the GNU General Public License as published by the Free Software
 * Foundation, either version 3 of the License, or (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful, but WITHOUT ANY
 * WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS
 * FOR A PARTICULAR PURPOSE.  See the GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License along with
 * this program. If not, see <http://www.gnu.org/licenses/>.
 *
 */

import 'package:dio/dio.dart';
import 'package:easy_refresh/easy_refresh.dart';
import 'package:mobx/mobx.dart';
import 'package:pixez/exts.dart';
import 'package:pixez/main.dart';
import 'package:pixez/models/bookmark_cache.dart';
import 'package:pixez/models/bookmark_tag_cache.dart';
import 'package:pixez/models/glance_illust_persist.dart';
import 'package:pixez/models/illust_bookmark_tags_response.dart';
import 'package:pixez/models/illust.dart';
import 'package:pixez/models/recommend.dart';
import 'package:pixez/network/api_client.dart';
import 'package:pixez/page/picture/illust_store.dart';

part 'lighting_store.g.dart';

class LightingStore = _LightingStoreBase with _$LightingStore;

typedef Future<Response> FutureGet();
typedef Future<Response> FutureRefreshGet(bool force);

abstract class LightSource {
  String? glanceKey;

  // PixEz Sort (v1): opt-in, defaults to OFF. When true, LightingStore
  // keeps the already-loaded items sorted by totalBookmarks descending.
  // PixEz Sort (v2): when true, fetch() additionally auto-fetches the
  // following pages (see _fetchRemainingPagesForSort) so the whole
  // fetched set — not just the first page — is sorted.
  // Plain field on purpose: no @observable/@action members are added
  // anywhere for this feature, so lighting_store.g.dart does NOT need
  // MobX build_runner regeneration.
  bool sortByBookmarks = false;

  // PixEz Sort (v3): bookmark cache opt-in, set only by the user
  // bookmark page. When useBookmarkCache is true (and sortByBookmarks
  // is on), LightingStore serves the list from the local JSON cache
  // (models/bookmark_cache.dart) and syncs it in the background.
  // Plain fields for the same no-codegen reason as sortByBookmarks.
  bool useBookmarkCache = false;
  int? bookmarkUserId;
  String? bookmarkRestrict;
  String? bookmarkTag; // page's selected bookmark tag, if any
  String? bookmarkWorkTag; // client-side work-tag filter, if any

  // PixEz Sort (v3.9): more client-side filters over the cached
  // view, set only by the user bookmark page. Plain fields for
  // the same no-codegen reason as above.
  DateTime? bookmarkDateFrom; // post-date range, inclusive
  DateTime? bookmarkDateTo;
  int? bookmarkHideAtOrBelow; // hide works with <= this many bookmarks
}

class ApiSource extends LightSource {
  FutureGet futureGet;

  String? g;

  ApiSource({required this.futureGet}) : super();

  Future<Response> fetch() {
    return futureGet();
  }
}

class ApiForceSource extends LightSource {
  FutureRefreshGet futureGet;

  ApiForceSource({required this.futureGet, String? glanceKey = null})
    : super() {
    this.glanceKey = glanceKey;
  }

  Future<Response> fetch(bool force) {
    return futureGet(force);
  }
}

abstract class _LightingStoreBase with Store {
  late LightSource source;
  String? nextUrl;
  EasyRefreshController? easyRefreshController;
  Function? onChange;
  String? portal;
  @observable
  ObservableList<IllustStore> iStores = ObservableList();
  @observable
  bool refreshing = false;

  GlanceIllustPersistProvider glanceIllustPersistProvider =
      GlanceIllustPersistProvider();

  dispose() {
    // iStores.forEach((element) {
    //   final provider = ExtendedNetworkImageProvider(
    //     element.illusts.imageUrls.medium,
    //   );
    //   provider.evict();
    // });
    // iStores.clear();
  }

  @observable
  String? errorMessage;

  _LightingStoreBase(this.source);

  bool okForUser(Illusts illust) {
    // if (userSetting.hIsNotAllow)
    //   for (int i = 0; i < illust.tags.length; i++)
    //     if (illust.tags[i].name.startsWith('R-18')) return false;
    for (var t in muteStore.banTags) {
      for (var f in illust.tags) {
        if (f.name == t.name) return false;
      }
    }
    for (var j in muteStore.banUserIds) {
      if (j.userId == illust.user.id.toString()) {
        return false;
      }
    }
    for (var i in muteStore.banillusts)
      if (illust.id == i.id) {
        return false;
      }
    return true;
  }

  bool _lock = false;

  // PixEz Sort (v3): ids seen by the current network pass, used to
  // prune cache entries that were un-bookmarked elsewhere.
  final Set<int> _cacheSeen = <int>{};
  bool _cacheSyncRunning = false;

  bool get _cacheMode =>
      source.useBookmarkCache &&
      source.sortByBookmarks &&
      source.bookmarkUserId != null;

  String get _cacheRestrict => source.bookmarkRestrict ?? 'public';

  void _fillFromCache(BookmarkCache cache) {
    final items = cache.query(
      restrict: source.bookmarkRestrict,
      myTag: source.bookmarkTag,
      workTag: source.bookmarkWorkTag,
      dateFrom: source.bookmarkDateFrom,
      dateTo: source.bookmarkDateTo,
      hideAtOrBelow: source.bookmarkHideAtOrBelow,
    );
    iStores
      ..clear()
      ..addAll(items.map((e) => IllustStore(e.id, e)));
  }

  // Serves the list from the cache when possible. Returns false to
  // fall through to the normal network flow (no cache yet, or no
  // tag-membership data for the page's selected bookmark tag).
  Future<bool> _tryServeFromCache() async {
    try {
      final cache = BookmarkCache.forUser(source.bookmarkUserId!);
      await cache.load();
      if (cache.entries.isEmpty) return false;
      final tag = source.bookmarkTag;
      // PixEz Sort (v3.5): serve a tag view from the cache only
      // when that tag's membership collection has completed at
      // least once (see BookmarkCache.completedTagSyncs). The old
      // check — any entry carrying the tag — let a half-collected
      // membership pose as the complete sorted result.
      // PixEz Sort (v3.8): a manual per-tag refresh serves the
      // cached view immediately and re-fetches that tag's
      // membership in the background, swapping the corrected
      // list in when it lands.
      if (tag != null &&
          BookmarkCache.consumeTagRefreshRequest(
              source.bookmarkUserId!, _cacheRestrict, tag)) {
        _fillFromCache(cache);
        nextUrl = null;
        refreshing = false;
        easyRefreshController?.finishRefresh(IndicatorResult.success);
        _refreshTagMembershipInBackground(cache, tag);
        return true;
      }
      if (tag != null && !cache.isTagSyncComplete(_cacheRestrict, tag)) {
        return false;
      }
      _fillFromCache(cache);
      nextUrl = null;
      refreshing = false;
      easyRefreshController?.finishRefresh(IndicatorResult.success);
      // PixEz Sort (v3.7): throttle the automatic sync (new
      // bookmarks are only a few a day; checking on every open
      // was friction). A manual full-sync request always
      // overrides the throttle.
      // PixEz Sort (v3.8): the interval is 6 hours (his call,
      // 2026-12-07 — down from v3.7's 24 hours).
      if (BookmarkCache.fullSyncRequested(source.bookmarkUserId!) ||
          BookmarkCache.recentSyncRequested(source.bookmarkUserId!) ||
          DateTime.now().millisecondsSinceEpoch - cache.lastAnySyncAt >
              6 * 3600 * 1000) {
        _syncBookmarkCacheInBackground();
      }
      return true;
    } catch (e) {
      return false;
    }
  }

  @action
  Future<bool> fetch({String? url, bool force = false}) async {
    if (_lock) return false;
    _lock = true;
    nextUrl = null;
    errorMessage = null;
    refreshing = true;
    // PixEz Sort (v3): cache fast path (see _tryServeFromCache).
    if (_cacheMode) {
      final served = await _tryServeFromCache();
      if (served) {
        _lock = false;
        return true;
      }
    }
    bool success = false;
    try {
      Response? result = null;
      if (source is ApiSource) {
        result = await (source as ApiSource).fetch();
      } else if (source is ApiForceSource) {
        result = await (source as ApiForceSource).fetch(force);
      }

      Recommend recommend = Recommend.fromJson(result!.data);
      //https://app-api.pixiv.net/v1/user/illusts?filter=for_android&user_id=${user_id}&type=illust&offset=30
      nextUrl = recommend.nextUrl;
      iStores.clear();
      iStores.addAll(recommend.illusts.map((e) => IllustStore(e.id, e)));
      _sortIStoresByBookmarks();
      // PixEz Sort (v3): record this page in the bookmark cache.
      if (_cacheMode) {
        final cache = BookmarkCache.forUser(source.bookmarkUserId!);
        await cache.load();
        _cacheSeen
          ..clear()
          ..addAll(recommend.illusts.map((e) => e.id));
        cache.upsertAll(recommend.illusts, _cacheRestrict,
            addTag: source.bookmarkTag);
      }
      String? glanceKey = source.glanceKey;
      refreshing = false;
      if (glanceKey != null && glanceKey.isNotEmpty) {
        await glanceIllustPersistProvider.open();
        await glanceIllustPersistProvider.insertAll(
          recommend.illusts
              .where((element) => !element.hateByUser(includeR18Setting: true))
              .toGlancePersist(
                glanceKey,
                DateTime.now().microsecondsSinceEpoch,
              ),
        );
      }
      easyRefreshController?.finishRefresh(IndicatorResult.success);
      success = true;
    } catch (e) {
      refreshing = false;
      errorMessage = e.toString();
      easyRefreshController?.finishRefresh(IndicatorResult.fail);
    } finally {
      _lock = false;
    }
    if (success && source.sortByBookmarks) {
      await _fetchRemainingPagesForSort();
    }
    if (success && _cacheMode) {
      await _finalizeCacheSyncIfComplete();
    }
    return success;
  }

  // PixEz Sort (v3): after a network pass, if it reached the end of
  // the untagged bookmark list, the cache is authoritative: prune
  // entries that were un-bookmarked elsewhere, refresh bookmark-tag
  // membership, and swap the display to the (possibly work-tag
  // filtered) cache view. A tag-scoped or incomplete pass never
  // prunes.
  Future<void> _finalizeCacheSyncIfComplete() async {
    if (nextUrl != null && nextUrl!.isNotEmpty) return;
    // PixEz Sort (v3.5): a tag-scoped pass that reached the end
    // of the tag's list has collected that tag's full membership
    // (fetchNext upserts with addTag): record it and swap to the
    // authoritative cache view. A tag pass never prunes.
    if (source.bookmarkTag != null) {
      try {
        final cache = BookmarkCache.forUser(source.bookmarkUserId!);
        await cache.load();
        cache.markTagSyncComplete(_cacheRestrict, source.bookmarkTag!);
        await cache.saveNow();
        _fillFromCache(cache);
      } catch (e) {
        // Cache maintenance must never break the list.
      }
      return;
    }
    try {
      final cache = BookmarkCache.forUser(source.bookmarkUserId!);
      await cache.load();
      cache.pruneUnseen(_cacheRestrict, _cacheSeen);
      cache.lastFullSyncAt = DateTime.now().millisecondsSinceEpoch;
      await _syncBookmarkTags(cache);
      await cache.saveNow();
      _fillFromCache(cache);
    } catch (e) {
      // Cache maintenance must never break the list.
    }
  }

  // PixEz Sort (v3): background sync behind the cached view. Light
  // syncs page from the front and stop after 2 consecutive pages
  // with no new ids; a full pass (first run, weekly, or manual
  // request) goes to the end, prunes, and refreshes tag membership.
  Future<void> _syncBookmarkCacheInBackground() async {
    if (_cacheSyncRunning) return;
    _cacheSyncRunning = true;
    // PixEz Sort (v3.6): publish live progress on the cache so
    // the bookmark page can show "syncing / stopped / done"
    // instead of leaving the user guessing while they wait.
    final cache = BookmarkCache.forUser(source.bookmarkUserId!);
    cache.syncRunning = true;
    cache.syncPhase = 'sync';
    cache.syncPages = 0;
    cache.syncAdded = 0;
    cache.syncStoppedReason = null;
    // PixEz Sort (v3.6): hoisted so the catch block can still
    // save the resume checkpoint of an interrupted full pass.
    var full = false;
    var reachedEnd = false;
    String? pendingNext;
    final seen = <int>{};
    final restrict = _cacheRestrict;
    try {
      final userId = source.bookmarkUserId!;
      await cache.load();
      final now = DateTime.now().millisecondsSinceEpoch;
      // PixEz Sort (v3.5): a manual request always runs a full
      // pass, but an AUTOMATIC full pass (first run / weekly)
      // starts at most once a day — an interrupted pass no longer
      // restarts from page one on every open, re-reading entries
      // the cache already has until the rate limit bites.
      final manualFull = BookmarkCache.consumeFullSyncRequest(userId);
      // PixEz Sort (v3.8): a manual "recent only" request runs
      // the light pass even when a full pass would be due —
      // the button promises recent-only. (A manual full
      // request still wins if both are somehow pending.)
      final manualRecent =
          BookmarkCache.consumeRecentSyncRequest(userId);
      final autoFullDue = cache.lastFullSyncAt == 0 ||
          now - cache.lastFullSyncAt > 7 * 24 * 3600 * 1000;
      // PixEz Sort (v3.6): a pass holding a resume checkpoint
      // is exempt from the once-a-day gate — continuing it is
      // the whole point; the gate only throttles fresh starts.
      final hasCheckpoint = cache.fullSyncNextUrl != null &&
          cache.fullSyncRestrict == restrict;
      full = manualFull ||
          (autoFullDue &&
              !manualRecent &&
              (hasCheckpoint ||
                  now - cache.lastFullSyncAttemptAt >
                      24 * 3600 * 1000));
      if (full) {
        cache.lastFullSyncAttemptAt = now;
        await cache.saveNow();
      }
      var pages = 0;
      var noNewStreak = 0;
      // PixEz Sort (v3.6): resume an interrupted full pass from
      // its stored cursor instead of restarting at the front;
      // the seen set continues from the checkpoint so the final
      // prune stays correct.
      final resumeUrl = (full && cache.fullSyncRestrict == restrict)
          ? cache.fullSyncNextUrl
          : null;
      if (resumeUrl != null) seen.addAll(cache.fullSyncSeenIds);
      Response res = resumeUrl != null
          ? await apiClient.getNext(resumeUrl)
          : await apiClient.getBookmarksIllust(userId, restrict, null);
      while (true) {
        final recommend = Recommend.fromJson(res.data);
        final items = recommend.illusts;
        final fresh =
            items.where((e) => !cache.containsId(e.id, restrict)).length;
        cache.upsertAll(items, restrict);
        seen.addAll(items.map((e) => e.id));
        pages++;
        cache.syncPages = pages;
        cache.syncAdded += fresh;
        final next = recommend.nextUrl;
        pendingNext = next;
        if (next == null || next.isEmpty) {
          reachedEnd = true;
          break;
        }
        if (!full) {
          if (fresh == 0) {
            noNewStreak++;
            if (noNewStreak >= 2) break;
          } else {
            noNewStreak = 0;
          }
          if (pages >= 50) break;
        } else if (pages >= 1000) {
          break;
        }
        // PixEz Sort (v3.1): pace page fetches. Bursting through
        // hundreds of pages makes Pixiv answer with its rate-limit
        // ("please wait") response; this sync is background and
        // best-effort, so slow is fine.
        await Future.delayed(
          Duration(milliseconds: userSetting.fetchIntervalMs));
        res = await apiClient.getNext(next);
      }
      if (full && reachedEnd) {
        cache.pruneUnseen(restrict, seen);
        cache.fullSyncNextUrl = null;
        cache.fullSyncRestrict = null;
        cache.fullSyncSeenIds = <int>{};
        cache.lastFullSyncAt = DateTime.now().millisecondsSinceEpoch;
        cache.syncPhase = 'tags';
        await _syncBookmarkTags(cache);
      } else if (full &&
          pendingNext != null &&
          pendingNext.isNotEmpty) {
        // Stopped mid-pass (page cap): keep the checkpoint.
        cache.fullSyncNextUrl = pendingNext;
        cache.fullSyncRestrict = restrict;
        cache.fullSyncSeenIds = seen;
      }
      if (!full) {
        // PixEz Sort (v3.8): light syncs refresh tag membership
        // too — cheap thanks to the count check inside
        // _syncBookmarkTags. (Up to v3.7 membership only moved
        // with full passes, so tags changed elsewhere could
        // stay stale for a week.)
        cache.syncPhase = 'tags';
        await _syncBookmarkTags(cache);
      }
      cache.lastSyncCompleted = true;
      cache.lastAnySyncAt = DateTime.now().millisecondsSinceEpoch;
      await cache.saveNow();
      if (_cacheMode) {
        // PixEz Sort (v3.8): never swap a tag view whose
        // membership collection has not completed over to the
        // cache query — the cache only knows a handful of that
        // tag's works (e.g. in-app edits) and the broader
        // network list on screen would collapse to those.
        final viewTag = source.bookmarkTag;
        if (viewTag == null ||
            cache.isTagSyncComplete(restrict, viewTag)) {
          _fillFromCache(cache);
        }
      }
    } catch (e) {
      // Sync is best-effort; the cached view stays usable. The
      // stop is still recorded (v3.6) so the page can say why,
      // and an interrupted full pass keeps its checkpoint.
      if (full) {
        if (!reachedEnd &&
            pendingNext != null &&
            pendingNext.isNotEmpty) {
          cache.fullSyncNextUrl = pendingNext;
          cache.fullSyncRestrict = restrict;
          cache.fullSyncSeenIds = seen;
        }
        await cache.saveNow();
      }
      final msg = e.toString();
      cache.syncStoppedReason =
          (msg.contains('お待ちください') ||
                  msg.contains('403') ||
                  msg.contains('429'))
              ? '制限'
              : 'エラー';
      cache.lastSyncCompleted = false;
    } finally {
      cache.syncRunning = false;
      cache.syncPhase = '';
      cache.lastSyncFinishedAt = DateTime.now().millisecondsSinceEpoch;
      _cacheSyncRunning = false;
    }
  }

  bool _tagRefreshRunning = false;

  // PixEz Sort (v3.8): force-refresh ONE tag's membership —
  // re-fetch its full list, upsert with the tag, reconcile
  // removals, mark the tag complete, and swap the display in.
  Future<void> _refreshTagMembershipInBackground(
      BookmarkCache cache, String tag) async {
    if (_tagRefreshRunning) return;
    _tagRefreshRunning = true;
    final restrict = _cacheRestrict;
    try {
      final fetchedIds = <int>{};
      var reachedEnd = false;
      var pages = 0;
      Response res = await apiClient.getBookmarksIllust(
          source.bookmarkUserId!, restrict, tag);
      while (true) {
        final recommend = Recommend.fromJson(res.data);
        cache.upsertAll(recommend.illusts, restrict, addTag: tag);
        fetchedIds.addAll(recommend.illusts.map((e) => e.id));
        pages++;
        final next = recommend.nextUrl;
        if (next == null || next.isEmpty) {
          reachedEnd = true;
          break;
        }
        if (pages >= 200) break;
        await Future.delayed(
            Duration(milliseconds: userSetting.fetchIntervalMs));
        res = await apiClient.getNext(next);
      }
      if (reachedEnd) {
        for (final e in cache.entries) {
          if (e.restrict == restrict &&
              e.myTags.contains(tag) &&
              !fetchedIds.contains(e.illust.id)) {
            e.myTags.remove(tag);
          }
        }
        cache.markTagSyncComplete(restrict, tag);
      }
      await cache.saveNow();
      if (_cacheMode && source.bookmarkTag == tag) {
        _fillFromCache(cache);
      }
    } catch (e) {
      // best effort: the cached view stays as it was
    } finally {
      _tagRefreshRunning = false;
    }
  }

  // PixEz Sort (v3): bookmark-tag membership is collected by
  // fetching each tag's list once (the plain list response does not
  // carry the user's bookmark tags).
  // PixEz Sort (v3.8): the tag-names endpoint is paged to the
  // end first. Up to v3.7 only its first page (~30 tags) was
  // enumerated, so a tag deep in the list (his プロセカ) never got
  // its membership collected at all — its tag view could only
  // show works whose tag was learned another way (in-app edits).
  // The phase also runs after light syncs now (his ask), made
  // cheap by a count check: a tag whose API count still matches
  // its cached membership count is skipped, only changed tags
  // are re-fetched, and their membership is reconciled both
  // ways (a work that lost the tag loses it in the cache too).
  Future<void> _syncBookmarkTags(BookmarkCache cache) async {
    final userId = source.bookmarkUserId!;
    final restrict = _cacheRestrict;
    try {
      final resp = await apiClient.getUserBookmarkTagsIllust(userId,
          restrict: restrict);
      final allTags = <BookmarkTag>[...resp.bookmarkTags];
      var nextTagUrl = resp.nextUrl;
      while (nextTagUrl != null && nextTagUrl.isNotEmpty) {
        await Future.delayed(
          Duration(milliseconds: userSetting.fetchIntervalMs));
        final r = await apiClient.getNext(nextTagUrl);
        final parsed = IllustBookmarkTagsResponse.fromJson(r.data);
        allTags.addAll(parsed.bookmarkTags);
        nextTagUrl = parsed.nextUrl;
      }
      cache.syncTagTotal = allTags.length;
      cache.syncTagIndex = 0;
      // PixEz Sort (v3.9): this pass has just enumerated the
      // complete tag list (names + counts) for this restrict —
      // hand it to the tag-list cache as well, so a bookmark
      // sync also refreshes what the tag page seeds from,
      // instead of the tag page re-enumerating the same list
      // on its own (his ask, 2026-12-07).
      try {
        final tagCache = BookmarkTagCache.forUser(userId);
        await tagCache.load();
        tagCache.setTags(restrict, allTags);
        await tagCache.save();
      } catch (e) {
        // best effort: membership collection continues
      }
      final apiTagNames = allTags.map((t) => t.name).toSet();
      for (final tag in allTags) {
        cache.syncTagIndex++;
        // PixEz Sort (v3.5): isolate each tag's pass — one tag
        // hitting the rate limit no longer aborts the remaining
        // tags — and record which tags' passes reached the end.
        try {
          final cachedCount = cache.entries
              .where((e) =>
                  e.restrict == restrict && e.myTags.contains(tag.name))
              .length;
          if (cachedCount == tag.count &&
              cache.isTagSyncComplete(restrict, tag.name)) {
            continue; // unchanged: skip the re-fetch
          }
          var pages = 0;
          var reachedEnd = false;
          final fetchedIds = <int>{};
          Response res =
              await apiClient.getBookmarksIllust(userId, restrict, tag.name);
          while (true) {
            final recommend = Recommend.fromJson(res.data);
            cache.upsertAll(recommend.illusts, restrict,
                addTag: tag.name);
            fetchedIds.addAll(recommend.illusts.map((e) => e.id));
            pages++;
            final next = recommend.nextUrl;
            if (next == null || next.isEmpty) {
              reachedEnd = true;
              break;
            }
            if (pages >= 200) break;
            // PixEz Sort (v3.1): pacing, same reason as the cache
            // sync above — unpaced bursts trip Pixiv's rate limit.
            await Future.delayed(
          Duration(milliseconds: userSetting.fetchIntervalMs));
            res = await apiClient.getNext(next);
          }
          if (reachedEnd) {
            // Reconcile removals: works that no longer carry
            // this tag lose it in the cache as well.
            for (final e in cache.entries) {
              if (e.restrict == restrict &&
                  e.myTags.contains(tag.name) &&
                  !fetchedIds.contains(e.illust.id)) {
                e.myTags.remove(tag.name);
              }
            }
            cache.markTagSyncComplete(restrict, tag.name);
          }
        } catch (e) {
          // This tag stays unmarked; a later sync retries it.
        }
        await Future.delayed(
          Duration(milliseconds: userSetting.fetchIntervalMs));
      }
      // Tags that vanished from the API list entirely (their
      // last work was untagged) are stripped from this
      // restrict's entries as well. Only reached when the
      // tag-names paging above completed, so a partial list
      // can never strip valid tags.
      for (final e in cache.entries) {
        if (e.restrict != restrict) continue;
        e.myTags.removeWhere((t) => !apiTagNames.contains(t));
      }
    } catch (e) {
      // Tag membership is best-effort.
    }
  }

  // PixEz Sort (v2): when bookmark-count sort is ON, keep fetching
  // subsequent pages after the initial fetch() so the final sorted
  // order covers the whole fetched set, not just the first page.
  //
  // Caps bound the extra API traffic: at most 999 extra pages and
  // at most 30000 items (about 1000 pages total at 30 items per
  // page). Raised in stages (300 -> 3000 -> 30000) at the user's
  // request: his bookmark collection is about 20000 items, and any
  // lower cap means the sorted #1 is not the true #1. The loop also
  // stops as soon as a page adds no new items, which protects
  // against a nextUrl that repeats without progress, and when
  // fetchNext() reports failure (e.g. Pixiv rate limiting), leaving
  // a correctly sorted partial list.
  //
  // fetchNext() is reused as-is: it re-sorts after every append (v1),
  // manages _lock itself, and is the @action, so no new MobX members
  // are needed here.
  Future<void> _fetchRemainingPagesForSort() async {
    var extraPages = 0;
    while (nextUrl != null &&
        nextUrl!.isNotEmpty &&
        extraPages < 999 &&
        iStores.length < 30000) {
      // PixEz Sort (v3.1): pace the extra page fetches; an
      // unpaced burst trips Pixiv's rate limit ("please wait").
      // PixEz Sort (v3.5): the interval became user-configurable
      // in v3.6 (default 2.5s; 1s tripped the limit).
      await Future.delayed(
          Duration(milliseconds: userSetting.fetchIntervalMs));
      final before = iStores.length;
      final ok = await fetchNext();
      if (!ok) break;
      extraPages++;
      if (iStores.length <= before) break;
    }
  }

  @action
  update(LightSource futureGet) async {
    source = futureGet;
    await fetch();
  }

  // PixEz Sort (v1): re-orders the items loaded so far by bookmark
  // count (totalBookmarks descending, illust id ascending as a stable
  // tie-break), but only when the current source opted in via
  // LightSource.sortByBookmarks. Called at the end of fetch() and
  // fetchNext(), which are both @action methods, so the ObservableList
  // mutation stays inside an action. No-op for every other list.
  void _sortIStoresByBookmarks() {
    if (!source.sortByBookmarks) return;
    final sorted = iStores.toList()
      ..sort((a, b) {
        final byBookmarks = (b.illusts?.totalBookmarks ?? 0)
            .compareTo(a.illusts?.totalBookmarks ?? 0);
        if (byBookmarks != 0) return byBookmarks;
        return a.id.compareTo(b.id);
      });
    iStores
      ..clear()
      ..addAll(sorted);
  }

  @action
  Future<bool> fetchNext() async {
    if (_lock) return false;
    _lock = true;
    errorMessage = null;
    try {
      if (nextUrl != null && nextUrl!.isNotEmpty) {
        Response result = await apiClient.getNext(nextUrl!);
        Recommend recommend = Recommend.fromJson(result.data);
        nextUrl = recommend.nextUrl;
        var map = recommend.illusts.map((e) => IllustStore(e.id, e));
        if (portal == "new") {
          var iterable = iStores.map((element) => element.id);
          map = map.where((element) => !iterable.contains(element.id));
        }
        iStores.addAll(map);
        _sortIStoresByBookmarks();
        // PixEz Sort (v3): record this page in the bookmark cache.
        if (_cacheMode) {
          final cache = BookmarkCache.forUser(source.bookmarkUserId!);
          _cacheSeen.addAll(recommend.illusts.map((e) => e.id));
          cache.upsertAll(recommend.illusts, _cacheRestrict,
              addTag: source.bookmarkTag);
        }
        easyRefreshController?.finishLoad(IndicatorResult.success);
      } else {
        easyRefreshController?.finishLoad(IndicatorResult.noMore);
      }
      return true;
    } catch (e) {
      easyRefreshController?.finishLoad(IndicatorResult.fail);
      return false;
    } finally {
      _lock = false;
    }
  }
}
