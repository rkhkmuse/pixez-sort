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

import 'dart:async';
import 'dart:math';

import 'package:easy_refresh/easy_refresh.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_mobx/flutter_mobx.dart';
import 'package:pixez/component/illust_card.dart';
import 'package:pixez/component/pixez_default_header.dart';
import 'package:pixez/component/sort_group.dart';
import 'package:pixez/er/sharer.dart';
import 'package:pixez/exts.dart';
import 'package:pixez/i18n.dart';
import 'package:pixez/lighting/lighting_page.dart';
import 'package:pixez/lighting/lighting_store.dart';
import 'package:pixez/main.dart';
import 'package:pixez/models/bookmark_cache.dart';
import 'package:pixez/network/api_client.dart';
import 'package:pixez/page/user/bookmark/tag/user_bookmark_tag_page.dart';
import 'package:pixez/page/user/works/works_page.dart';
import 'package:waterfall_flow/waterfall_flow.dart';

class BookmarkPage extends StatefulWidget {
  final int id;
  final String restrict;
  final bool isNested;

  const BookmarkPage({
    Key? key,
    required this.id,
    this.restrict = "public",
    this.isNested = false,
  }) : super(key: key);

  @override
  _BookmarkPageState createState() => _BookmarkPageState();
}

class _BookmarkPageState extends State<BookmarkPage> {
  late LightSource futureGet;
  String restrict = 'public';
  late ScrollController _scrollController;
  late StreamSubscription<String> subscription;
  String? currentTag;

  // PixEz Sort (v1): 「ブックマーク数順」 toggle state for this page.
  bool sortByBookmarks = false;

  // PixEz Sort (v3): client-side work-tag filter for the cached
  // bookmark view (null = no filter).
  String? workTagFilter;

  // PixEz Sort (v3.9): post-date range filter (either end may
  // be null) and the hide-low-bookmarks threshold (works with
  // at most this many bookmarks are hidden), both over the
  // cached view only.
  DateTime? dateFromFilter;
  DateTime? dateToFilter;
  int? hideCountFilter;

  // PixEz Sort (v3.4): bookmark cache size readout for the header
  // (entry count + JSON file size), refreshed on page open and
  // after cache-affecting actions. Null until first measured.
  int? _cacheCount;
  double? _cacheSizeMb;

  // PixEz Sort (v3.6): sync status line under the cache readout,
  // refreshed by a timer while the page is open so progress (or
  // a stop) is visible while the user leaves the page sitting.
  String? _syncStatusText;
  Timer? _infoTimer;

  Future<void> _refreshCacheInfo() async {
    final cache = BookmarkCache.forUser(widget.id);
    await cache.load();
    int? sizeBytes;
    try {
      final f = await cache.cacheFile();
      if (await f.exists()) sizeBytes = await f.length();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _cacheCount = cache.entries.length;
      _cacheSizeMb =
          sizeBytes == null ? null : sizeBytes / (1024 * 1024);
      _syncStatusText = _buildSyncStatusText(cache);
    });
  }

  static String _twoDigits(int v) => v.toString().padLeft(2, '0');

  String? _buildSyncStatusText(BookmarkCache cache) {
    if (cache.syncRunning) {
      if (cache.syncPhase == 'tags') {
        return 'タグ収集中 ${cache.syncTagIndex}/${cache.syncTagTotal}';
      }
      return '同期中 ${cache.syncPages}ページ・新規${cache.syncAdded}件';
    }
    if (cache.lastSyncFinishedAt == 0) {
      // PixEz Sort (v3.8): the runtime stamp dies with the app
      // process, which made the status line vanish after a
      // restart even though a sync had run. Fall back to the
      // persisted last-sync time.
      if (cache.lastAnySyncAt == 0) return null;
      final at =
          DateTime.fromMillisecondsSinceEpoch(cache.lastAnySyncAt);
      return '前回同期 ${_twoDigits(at.month)}/${_twoDigits(at.day)} ${_twoDigits(at.hour)}:${_twoDigits(at.minute)}';
    }
    final at = DateTime.fromMillisecondsSinceEpoch(
        cache.lastSyncFinishedAt);
    final hhmm = '${_twoDigits(at.hour)}:${_twoDigits(at.minute)}';
    if (cache.syncStoppedReason != null) {
      return '同期停止（${cache.syncStoppedReason}） $hhmm';
    }
    if (cache.lastSyncCompleted) return '同期完了 $hhmm';
    return null;
  }

  static String _withCommas(int v) => v.toString().replaceAllMapped(
      RegExp(r'(\d)(?=(\d{3})+(?!\d))'), (m) => '${m[1]},');

  // PixEz Sort (v3.9): '2024/1/1〜2024/12/31' style label for
  // the current post-date filter (open ends show as 〜のみ).
  String _dateRangeLabel() {
    String fmt(DateTime d) => '${d.year}/${d.month}/${d.day}';
    if (dateFromFilter != null && dateToFilter != null) {
      return '${fmt(dateFromFilter!)}〜${fmt(dateToFilter!)}';
    }
    if (dateFromFilter != null) return '${fmt(dateFromFilter!)}〜';
    if (dateToFilter != null) return '〜${fmt(dateToFilter!)}';
    return '';
  }

  // PixEz Sort (v3.9): one-line summary of the active view
  // filters, shown under the cache readout so a hidden-works
  // filter can never silently swallow part of the list.
  String? _activeFilterText() {
    final parts = <String>[];
    if (dateFromFilter != null || dateToFilter != null) {
      parts.add('投稿日 ${_dateRangeLabel()}');
    }
    if (hideCountFilter != null) {
      parts.add('ブクマ数 ${_withCommas(hideCountFilter!)}件以下を非表示');
    }
    if (parts.isEmpty) return null;
    return '絞り込み中: ${parts.join(' · ')}';
  }

  Future<void> _showDateFilterDialog() async {
    final result = await showDialog<({DateTime? from, DateTime? to})>(
      context: context,
      builder: (_) => _DateRangeFilterDialog(
        initialFrom: dateFromFilter,
        initialTo: dateToFilter,
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      dateFromFilter = result.from;
      dateToFilter = result.to;
      futureGet = _makeSource();
    });
  }

  Future<void> _showMinCountDialog() async {
    final result = await showDialog<({int? value})>(
      context: context,
      builder: (_) => _MinBookmarkCountDialog(
        initialValue: hideCountFilter,
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      hideCountFilter = result.value;
      futureGet = _makeSource();
    });
  }

  // Builds the bookmark source, carrying the current sort toggle.
  // Recreating the source is what makes LightingList refetch (and,
  // with the flag on, present the loaded items in bookmark order).
  ApiForceSource _makeSource({String? restrictValue, String? tag}) {
    return ApiForceSource(
      futureGet: (e) => apiClient.getBookmarksIllust(
        widget.id,
        restrictValue ?? restrict,
        tag ?? currentTag,
      ),
    )
      ..sortByBookmarks = sortByBookmarks
      // PixEz Sort (v3): opt this source into the bookmark cache.
      // The cache only engages for the account owner's own page.
      ..useBookmarkCache = accountStore.now != null &&
          int.tryParse(accountStore.now!.userId) == widget.id
      ..bookmarkUserId = widget.id
      ..bookmarkRestrict = restrictValue ?? restrict
      ..bookmarkTag = tag ?? currentTag
      ..bookmarkWorkTag = workTagFilter
      // PixEz Sort (v3.9): the chosen end day is inclusive, so
      // the source carries its last moment.
      ..bookmarkDateFrom = dateFromFilter
      ..bookmarkDateTo = dateToFilter == null
          ? null
          : DateTime(dateToFilter!.year, dateToFilter!.month,
              dateToFilter!.day, 23, 59, 59)
      ..bookmarkHideAtOrBelow = hideCountFilter;
  }

  @override
  void initState() {
    _scrollController = ScrollController();
    restrict = widget.restrict;
    futureGet = _makeSource(tag: null);
    _refreshCacheInfo();
    _infoTimer = Timer.periodic(
        const Duration(seconds: 2), (_) => _refreshCacheInfo());
    super.initState();
    subscription = topStore.topStream.listen((event) {
      if (event == "302") {
        if (_scrollController.hasClients) _scrollController.position.jumpTo(0);
      }
    });
  }

  @override
  void dispose() {
    _infoTimer?.cancel();
    subscription.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (accountStore.now != null) {
      if (int.parse(accountStore.now!.userId) == widget.id) {
        return Stack(
          children: [
            LightingList(
              source: futureGet,
              scrollController: _scrollController,
              isNested: widget.isNested,
              header: Container(height: 130),
            ),
            buildTopChip(context),
          ],
        );
      }
      return LightingList(
        isNested: widget.isNested,
        scrollController: _scrollController,
        source: futureGet,
      );
    } else {
      return Container();
    }
  }

  // PixEz Sort (v3.2, menu entry since v3.3): export the bookmark
  // cache JSON through the share sheet. The cache file lives in
  // app-private storage, which file managers cannot read, so
  // sharing a copy out is the way for the user to inspect it.
  Future<void> _exportCacheJson() async {
    final cache = BookmarkCache.forUser(widget.id);
    await cache.load();
    await cache.saveNow();
    final f = await cache.cacheFile();
    if (!await f.exists()) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('キャッシュがまだありません')),
      );
      return;
    }
    final bytes = await f.readAsBytes();
    if (!mounted) return;
    await Sharer.exportUint8List(
        context, bytes, 'pixez_sort_bookmark_cache_${widget.id}.json');

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
          content: Text('キャッシュJSONを書き出しました（共有先で保存してください）')),
    );
  }

  // PixEz Sort (v3.8): the full-refresh menu item sits where a
  // stray tap lands easily, so it asks first (his wording).
  Future<void> _confirmFullRefresh() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('キャッシュを全件更新'),
        content: Text('本当に全件更新しますか？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text('キャンセル'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text('更新する'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    BookmarkCache.requestFullSync(widget.id);
    setState(() {
      futureGet = _makeSource();
    });
    _refreshCacheInfo();
  }

  // PixEz Sort (v3.6): let the user tune the automatic fetch
  // pacing (sync / tag passes / sort fetch loop). Applies to
  // fetches started after the change; manual scroll-triggered
  // loads are not paced by it.
  Future<void> _showIntervalDialog() async {
    const options = <int>[1000, 1500, 2000, 2500, 3000, 5000];
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('取得間隔'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final ms in options)
              RadioListTile<int>(
                title: Text('${(ms / 1000).toStringAsFixed(1)}秒'),
                value: ms,
                groupValue: userSetting.fetchIntervalMs,
                onChanged: (v) async {
                  if (v != null) {
                    await userSetting.setFetchIntervalMs(v);
                  }
                  if (dialogContext.mounted) {
                    Navigator.of(dialogContext).pop();
                  }
                },
              ),
          ],
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  Widget buildTopChip(BuildContext context) {
    // PixEz Sort (v3.1): two-row layout. The single row overflowed
    // with long tag names (e.g. "Fate/GrandOrder"), pushing the
    // sort toggle off the right edge of the screen; the tag label
    // is now also width-capped with an ellipsis.
    return Align(
      alignment: Alignment.topCenter,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SortGroup(
                children: [I18n.of(context).public, I18n.of(context).private],
                onChange: (index) {
                  if (index == 0)
                    setState(() {
                      restrict = 'public';
                      futureGet = _makeSource();
                    });
                  if (index == 1)
                    setState(() {
                      restrict = 'private';
                      futureGet = _makeSource();
                    });
                },
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8.0),
                child: GestureDetector(
                  onTap: () async {
                    final result = await Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) =>
                            UserBookmarkTagPage(currentTag: currentTag),
                      ),
                    );
                    if (result != null) {
                      String? tag = result['tag'];
                      String restrict = result['restrict'];
                      setState(() {
                        currentTag = tag;
                        futureGet =
                            _makeSource(restrictValue: restrict, tag: tag);
                      });
                    }
                  },
                  behavior: HitTestBehavior.opaque,
                  child: Chip(
                    label: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.tag, size: 18),
                        if (currentTag != null)
                          Padding(
                            padding: const EdgeInsets.only(left: 8.0),
                            child: ConstrainedBox(
                              constraints: BoxConstraints(maxWidth: 110),
                              child: Text(
                                currentTag!,
                                style: Theme.of(context).textTheme.bodySmall,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                      ],
                    ),
                    backgroundColor: Theme.of(context).cardColor,
                    elevation: 4.0,
                    padding: EdgeInsets.all(0.0),
                  ),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: 2.0),
            // PixEz Sort (v3.8): the button strip scrolls
            // sideways on its own (his ask) — a long work-tag
            // filter label no longer pushes the ⋮ menu off
            // screen (the v3.2 failure mode). Drags starting
            // on the strip scroll the strip; drags elsewhere
            // still switch tabs (ブックマーク ↔ Watch list).
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: MediaQuery.of(context).size.width,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                // PixEz Sort (v1): bookmark-count sort toggle.
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4.0),
                  child: FilterChip(
                    label: Text('ブックマーク数順'),
                    selected: sortByBookmarks,
                    onSelected: (value) {
                      setState(() {
                        sortByBookmarks = value;
                        futureGet = _makeSource();
                      });
                    },
                  ),
                ),
                // PixEz Sort (v3): work-tag filter over the cached
                // view, and a manual full-refresh of the cache.
                if (sortByBookmarks)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4.0),
                    child: FilterChip(
                      label: Text(workTagFilter == null
                          ? '作品タグで絞る'
                          : '作品タグ: $workTagFilter'),
                      selected: workTagFilter != null,
                      onSelected: (value) async {
                        if (!value) {
                          setState(() {
                            workTagFilter = null;
                            futureGet = _makeSource();
                          });
                          return;
                        }
                        final result = await showDialog<String>(
                          context: context,
                          builder: (_) => _WorkTagFilterDialog(
                            userId: widget.id,
                            restrict: restrict,
                          ),
                        );
                        if (result != null && result.isNotEmpty) {
                          setState(() {
                            workTagFilter = result;
                            futureGet = _makeSource();
                          });
                        }
                      },
                    ),
                  ),
                // PixEz Sort (v3.3): the refresh and export actions
                // live in one overflow menu. As separate icon
                // buttons they overflowed the row and the export
                // button was pushed off-screen (v3.2 bug).
                if (sortByBookmarks)
                  PopupMenuButton<String>(
                    icon: Icon(Icons.more_vert),
                    tooltip: 'キャッシュ操作',
                    onSelected: (value) {
                      if (value == 'recent') {
                        // Light pass: no confirmation (the
                        // confirmation guards the full pass).
                        BookmarkCache.requestRecentSync(widget.id);
                        setState(() {
                          futureGet = _makeSource();
                        });
                        _refreshCacheInfo();
                      } else if (value == 'tagrefresh') {
                        if (currentTag != null) {
                          BookmarkCache.requestTagRefresh(
                              widget.id, restrict, currentTag!);
                          setState(() {
                            futureGet = _makeSource();
                          });
                          _refreshCacheInfo();
                        }
                      } else if (value == 'refresh') {
                        _confirmFullRefresh();
                      } else if (value == 'export') {
                        _exportCacheJson();
                      } else if (value == 'interval') {
                        _showIntervalDialog();
                      } else if (value == 'datefilter') {
                        _showDateFilterDialog();
                      } else if (value == 'mincount') {
                        _showMinCountDialog();
                      }
                    },
                    itemBuilder: (context) => [
                      // Always listed (greyed out unless a
                      // tag is selected) so its presence is
                      // verifiable at a glance — a missing item
                      // then unambiguously means an old build,
                      // not a hidden condition.
                      PopupMenuItem(
                        value: 'tagrefresh',
                        enabled: currentTag != null,
                        child: Text('このタグの所属を更新'),
                      ),
                      PopupMenuItem(
                        value: 'recent',
                        child: Text('最新だけ更新'),
                      ),
                      PopupMenuItem(
                        value: 'refresh',
                        child: Text('キャッシュを全件更新'),
                      ),
                      PopupMenuItem(
                        value: 'export',
                        child: Text('キャッシュJSONを書き出す'),
                      ),
                      // PixEz Sort (v3.9): the two view filters
                      // live in this menu (opened as dialogs) —
                      // as chips they could push the ⋮ button
                      // off-screen (the v3.2 lesson). The labels
                      // carry the current setting so an active
                      // filter is visible before opening.
                      PopupMenuItem(
                        value: 'datefilter',
                        child: Text(dateFromFilter == null &&
                                dateToFilter == null
                            ? '投稿日で絞る'
                            : '投稿日: ${_dateRangeLabel()}'),
                      ),
                      PopupMenuItem(
                        value: 'mincount',
                        child: Text(hideCountFilter == null
                            ? 'ブクマ数の下限を設定'
                            : 'ブクマ数: ${_withCommas(hideCountFilter!)}件以下を隠す'),
                      ),
                      PopupMenuItem(
                        value: 'interval',
                        child: Text(
                            '取得間隔を設定（現在 ${(userSetting.fetchIntervalMs / 1000).toStringAsFixed(1)}秒）'),
                      ),
                    ],
                  ),
              ],
                ),
              ),
            ),
          ),
          // PixEz Sort (v3.4): always-visible cache readout —
          // how many entries the bookmark cache JSON holds and
          // how large the file is.
          if (_cacheCount != null)
            Padding(
              padding: const EdgeInsets.only(top: 2.0),
              child: Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 8.0, vertical: 2.0),
                decoration: BoxDecoration(
                  color: Theme.of(context).cardColor.withOpacity(0.9),
                  borderRadius: BorderRadius.circular(8.0),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _cacheSizeMb == null
                          ? 'キャッシュ ${_withCommas(_cacheCount!)}件'
                          : 'キャッシュ ${_withCommas(_cacheCount!)}件 · ${_cacheSizeMb!.toStringAsFixed(1)} MB',
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(fontSize: 11),
                    ),
                    if (_syncStatusText != null)
                      Text(
                        _syncStatusText!,
                        style: Theme.of(context)
                            .textTheme
                            .bodySmall
                            ?.copyWith(fontSize: 11),
                      ),
                    if (_activeFilterText() != null)
                      Text(
                        _activeFilterText()!,
                        style: Theme.of(context)
                            .textTheme
                            .bodySmall
                            ?.copyWith(fontSize: 11),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// PixEz Sort (v3): input dialog for the work-tag filter.
// PixEz Sort (v3.4): live tag suggestions from the bookmark
// cache itself — tags containing the typed text, most frequent
// first (the number is how many of the user's cached bookmarks
// carry the tag). Tapping a suggestion applies it; OK applies
// the raw typed text as a partial-match filter.
class _WorkTagFilterDialog extends StatefulWidget {
  final int userId;
  final String restrict;

  const _WorkTagFilterDialog({
    required this.userId,
    required this.restrict,
  });

  @override
  State<_WorkTagFilterDialog> createState() =>
      _WorkTagFilterDialogState();
}

class _WorkTagFilterDialogState extends State<_WorkTagFilterDialog> {
  final TextEditingController _controller = TextEditingController();
  List<MapEntry<String, int>> _rankedTags = <MapEntry<String, int>>[];
  String _input = '';

  @override
  void initState() {
    super.initState();
    _loadTags();
  }

  Future<void> _loadTags() async {
    final cache = BookmarkCache.forUser(widget.userId);
    await cache.load();
    final counts = <String, int>{};
    for (final e in cache.entries) {
      if (e.restrict != widget.restrict) continue;
      // Both tag kinds, counted once per entry per name — the
      // filter matches both, so the suggestions cover both.
      final names = <String>{
        for (final t in e.illust.tags) t.name,
        ...e.myTags,
      };
      for (final name in names) {
        counts[name] = (counts[name] ?? 0) + 1;
      }
    }
    final ranked = counts.entries.toList()
      ..sort((a, b) {
        final byCount = b.value.compareTo(a.value);
        if (byCount != 0) return byCount;
        return a.key.compareTo(b.key);
      });
    if (!mounted) return;
    setState(() {
      _rankedTags = ranked;
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final input = _input.trim();
    final suggestions = _rankedTags
        .where((e) => input.isEmpty || e.key.contains(input))
        .take(30)
        .toList();
    return AlertDialog(
      title: Text('作品タグで絞る'),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _controller,
              autofocus: true,
              decoration: InputDecoration(hintText: 'タグ名（部分一致）'),
              onChanged: (value) {
                setState(() {
                  _input = value;
                });
              },
              onSubmitted: (value) =>
                  Navigator.pop(context, value.trim()),
            ),
            if (suggestions.isNotEmpty)
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: 240),
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: suggestions.length,
                  itemBuilder: (context, index) {
                    final s = suggestions[index];
                    return ListTile(
                      dense: true,
                      title: Text(s.key),
                      trailing: Text('${s.value}'),
                      onTap: () => Navigator.pop(context, s.key),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text('キャンセル'),
        ),
        TextButton(
          onPressed: () =>
              Navigator.pop(context, _controller.text.trim()),
          child: Text('OK'),
        ),
      ],
    );
  }
}

class BookMarkNestedPage extends StatefulWidget {
  final int id;
  final LightingStore store;
  final String portal;

  const BookMarkNestedPage({
    Key? key,
    required this.id,
    required this.store,
    required this.portal,
  }) : super(key: key);

  @override
  State<BookMarkNestedPage> createState() => _BookMarkNestedPageState();
}

class _BookMarkNestedPageState extends State<BookMarkNestedPage> {
  late ScrollController _scrollController;
  late EasyRefreshController _easyRefreshController;
  late LightingStore _store;
  String restrict = 'public';
  String? currentTag;

  // PixEz Sort (v1): 「ブックマーク数順」 toggle state for this page.
  bool sortByBookmarks = false;

  // Applies the sort toggle to a replacement source, swaps it in and
  // refetches (fetch sorts the loaded items when the flag is on).
  void _setSource(ApiForceSource source) {
    source.sortByBookmarks = sortByBookmarks;
    _store.source = source;
    _store.fetch();
  }

  @override
  void initState() {
    _scrollController = ScrollController();
    _easyRefreshController = EasyRefreshController(
      controlFinishRefresh: true,
      controlFinishLoad: true,
    );
    _store = widget.store;
    _store.easyRefreshController = _easyRefreshController;
    super.initState();
    _store.fetch();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _easyRefreshController.dispose();
    super.dispose();
  }

  Widget _buildWorks(BuildContext context) {
    return SafeArea(
      top: false,
      bottom: false,
      child: Builder(
        builder: (BuildContext context) {
          return EasyRefresh.builder(
            controller: _easyRefreshController,
            onLoad: () {
              _store.fetchNext();
            },
            onRefresh: () {
              _store.fetch(force: true);
            },
            header: PixezDefault.header(
              context,
              position: IndicatorPosition.locator,
              safeArea: false,
            ),
            footer: PixezDefault.footer(
              context,
              position: IndicatorPosition.locator,
            ),
            childBuilder: (context, phy) {
              return Observer(
                builder: (_) {
                  final userIsMe =
                      accountStore.now != null &&
                      accountStore.now!.userId == widget.id.toString();
                  return CustomScrollView(
                    physics: phy,
                    key: PageStorageKey<String>(widget.portal),
                    slivers: [
                      userIsMe
                          ? SliverPinnedOverlapInjector(
                              handle:
                                  NestedScrollView.sliverOverlapAbsorberHandleFor(
                                    context,
                                  ),
                            )
                          : SliverOverlapInjector(
                              handle:
                                  NestedScrollView.sliverOverlapAbsorberHandleFor(
                                    context,
                                  ),
                            ),
                      if (userIsMe)
                        SliverPersistentHeader(
                          delegate: SliverChipDelegate(
                            Container(
                              child: Center(child: buildTopChip(context)),
                            ),
                            height: 92,
                          ),
                          pinned: true,
                        ),
                      const HeaderLocator.sliver(),
                      if (_store.refreshing && _store.iStores.isEmpty)
                        SliverToBoxAdapter(
                          child: Container(
                            height: 200,
                            child: Center(child: CircularProgressIndicator()),
                          ),
                        ),
                      SliverWaterfallFlow(
                        gridDelegate: _buildGridDelegate(),
                        delegate: _buildSliverChildBuilderDelegate(context),
                      ),
                      const FooterLocator.sliver(),
                    ],
                  );
                },
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildContent(context) {
    return _store.errorMessage != null && _store.iStores.isEmpty
        ? _buildErrorContent(context)
        : _buildWorks(context);
  }

  Widget _buildErrorContent(context) {
    return Container(
      child: Column(
        mainAxisSize: MainAxisSize.max,
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          Container(height: 50),
          Padding(
            padding: const EdgeInsets.all(8.0),
            child: Text(
              ':(',
              style: Theme.of(context).textTheme.headlineMedium,
            ),
          ),
          TextButton(
            onPressed: () {
              _store.fetch(force: true);
            },
            child: Text(I18n.of(context).retry),
          ),
          Padding(
            padding: const EdgeInsets.all(16.0),
            child: Text(
              (_store.errorMessage?.contains("400") == true
                  ? '${I18n.of(context).error_400_hint}\n ${_store.errorMessage}'
                  : '${_store.errorMessage}'),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Observer(
      builder: (_) {
        return _buildContent(context);
      },
    );
  }

  SliverWaterfallFlowDelegate _buildGridDelegate() {
    var count = 2;
    if (MediaQuery.of(context).orientation == Orientation.portrait
        ? userSetting.crossAdapt
        : userSetting.hCrossAdapt) {
      count = _buildSliderValue();
    } else {
      count = (MediaQuery.of(context).orientation == Orientation.portrait)
          ? userSetting.crossCount
          : userSetting.hCrossCount;
    }
    return SliverWaterfallFlowDelegateWithFixedCrossAxisCount(
      crossAxisCount: count,
    );
  }

  SliverChildBuilderDelegate _buildSliverChildBuilderDelegate(
    BuildContext context,
  ) {
    _store.iStores.removeWhere(
      (element) => element.illusts!.hateByUser(ai: false),
    );
    return SliverChildBuilderDelegate((BuildContext context, int index) {
      return IllustCard(
        lightingStore: _store,
        store: _store.iStores[index],
        iStores: _store.iStores,
      );
    }, childCount: _store.iStores.length);
  }

  int _buildSliderValue() {
    final currentValue =
        (MediaQuery.of(context).orientation == Orientation.portrait
                ? userSetting.crossAdapterWidth
                : userSetting.hCrossAdapterWidth)
            .toDouble();
    var nowAdaptWidth = max(currentValue, 50.0);
    nowAdaptWidth = min(nowAdaptWidth, 2160.0);
    final screenWidth = MediaQuery.of(context).size.width;
    final result = max(screenWidth / nowAdaptWidth, 1.0).toInt();
    return result;
  }

  Widget buildTopChip(BuildContext context) {
    // PixEz Sort (v3.1): two-row layout, same fix as BookmarkPage —
    // a long tag name pushed the sort toggle off-screen, and the
    // tag label is now width-capped with an ellipsis.
    return Align(
      alignment: Alignment.topCenter,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SortGroup(
                children: [I18n.of(context).public, I18n.of(context).private],
                onChange: (index) {
                  if (index == 0) {
                    _setSource(
                      ApiForceSource(
                        futureGet: (bool e) => apiClient.getBookmarksIllust(
                          widget.id,
                          restrict = 'public',
                          currentTag,
                        ),
                      ),
                    );
                  } else if (index == 1) {
                    _setSource(
                      ApiForceSource(
                        futureGet: (bool e) => apiClient.getBookmarksIllust(
                          widget.id,
                          restrict = 'private',
                          currentTag,
                        ),
                      ),
                    );
                  }
                },
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8.0),
                child: InkWell(
                  onTap: () async {
                    final result = await Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => UserBookmarkTagPage()),
                    );
                    if (result != null) {
                      String? tag = result['tag'];
                      String restrict = result['restrict'];
                      setState(() {
                        currentTag = tag;
                        _setSource(
                          ApiForceSource(
                            futureGet: (bool e) => apiClient.getBookmarksIllust(
                              widget.id,
                              restrict,
                              tag,
                            ),
                          ),
                        );
                      });
                    }
                  },
                  child: Chip(
                    label: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.sort),
                        ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: 110),
                          child: Text(
                            currentTag ?? I18n.of(context).all,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                    backgroundColor: Theme.of(context).cardColor,
                    elevation: 4.0,
                    padding: EdgeInsets.all(0.0),
                  ),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: 2.0),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                // PixEz Sort (v1): bookmark-count sort toggle.
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4.0),
                  child: FilterChip(
                    label: Text('ブックマーク数順'),
                    selected: sortByBookmarks,
                    onSelected: (value) {
                      setState(() {
                        sortByBookmarks = value;
                      });
                      _setSource(
                        ApiForceSource(
                          futureGet: (bool e) => apiClient.getBookmarksIllust(
                            widget.id,
                            restrict,
                            currentTag,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// PixEz Sort (v3.9): post-date range picker for the cached
// bookmark view. Two date buttons (either may stay unset for
// an open-ended range) plus a clear action; OK returns the
// chosen range, and clearing returns (from: null, to: null).
class _DateRangeFilterDialog extends StatefulWidget {
  final DateTime? initialFrom;
  final DateTime? initialTo;

  const _DateRangeFilterDialog({this.initialFrom, this.initialTo});

  @override
  State<_DateRangeFilterDialog> createState() =>
      _DateRangeFilterDialogState();
}

class _DateRangeFilterDialogState extends State<_DateRangeFilterDialog> {
  DateTime? _from;
  DateTime? _to;

  @override
  void initState() {
    super.initState();
    _from = widget.initialFrom;
    _to = widget.initialTo;
  }

  String _fmt(DateTime? d) =>
      d == null ? '未設定' : '${d.year}/${d.month}/${d.day}';

  Future<void> _pick(bool isFrom) async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: (isFrom ? _from : _to) ?? now,
      firstDate: DateTime(2007, 9),
      lastDate: now,
    );
    if (picked == null) return;
    setState(() {
      if (isFrom) {
        _from = picked;
      } else {
        _to = picked;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('投稿日で絞る'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            title: Text('開始日'),
            trailing: Text(_fmt(_from)),
            onTap: () => _pick(true),
          ),
          ListTile(
            title: Text('終了日'),
            trailing: Text(_fmt(_to)),
            onTap: () => _pick(false),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context)
              .pop((from: null, to: null)),
          child: Text('クリア'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text('キャンセル'),
        ),
        TextButton(
          onPressed: () =>
              Navigator.of(context).pop((from: _from, to: _to)),
          child: Text('OK'),
        ),
      ],
    );
  }
}

// PixEz Sort (v3.9): threshold picker for hiding low-bookmark
// works. Preset choices plus a free numeric input (his ask:
// the number is typed or selected, never hard-coded). The
// custom field wins when it holds a valid number.
class _MinBookmarkCountDialog extends StatefulWidget {
  final int? initialValue;

  const _MinBookmarkCountDialog({this.initialValue});

  @override
  State<_MinBookmarkCountDialog> createState() =>
      _MinBookmarkCountDialogState();
}

class _MinBookmarkCountDialogState
    extends State<_MinBookmarkCountDialog> {
  static const List<int> _presets = [100, 500, 1000, 5000];
  int? _selected;
  final TextEditingController _customController =
      TextEditingController();

  @override
  void initState() {
    super.initState();
    _selected = widget.initialValue;
    if (_selected != null && !_presets.contains(_selected)) {
      _customController.text = _selected.toString();
    }
  }

  @override
  void dispose() {
    _customController.dispose();
    super.dispose();
  }

  int? _effectiveValue() {
    final custom = int.tryParse(_customController.text.trim());
    if (custom != null && custom > 0) return custom;
    return _selected;
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('ブクマ数の下限'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            RadioListTile<int?>(
              title: Text('隠さない'),
              value: null,
              groupValue: _selected,
              onChanged: (v) => setState(() {
                _selected = v;
                _customController.clear();
              }),
            ),
            for (final p in _presets)
              RadioListTile<int?>(
                title: Text('$p件以下を隠す'),
                value: p,
                groupValue: _selected,
                onChanged: (v) => setState(() {
                  _selected = v;
                  _customController.clear();
                }),
              ),
            TextField(
              controller: _customController,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: '自由入力（件数）',
                hintText: '例: 300',
              ),
              onChanged: (_) => setState(() {}),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text('キャンセル'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context)
              .pop((value: _effectiveValue())),
          child: Text('OK'),
        ),
      ],
    );
  }
}
