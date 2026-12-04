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
import 'package:pixez/models/glance_illust_persist.dart';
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

  @action
  Future<bool> fetch({String? url, bool force = false}) async {
    if (_lock) return false;
    _lock = true;
    nextUrl = null;
    errorMessage = null;
    refreshing = true;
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
    return success;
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
