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

import 'package:easy_refresh/easy_refresh.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_mobx/flutter_mobx.dart';
import 'package:pixez/component/pixez_default_header.dart';
import 'package:pixez/i18n.dart';
import 'package:pixez/main.dart';
import 'package:pixez/models/bookmark_cache.dart';
import 'package:pixez/models/bookmark_tag_cache.dart';
import 'package:pixez/models/illust_bookmark_tags_response.dart';
import 'package:pixez/page/user/bookmark/tag/bookmark_tag_store.dart';
import 'package:pixez/utils/haptic_util.dart';

class UserBookmarkTagPage extends StatefulWidget {
  final String? currentTag;

  const UserBookmarkTagPage({Key? key, this.currentTag}) : super(key: key);

  @override
  _UserBookmarkTagPageState createState() => _UserBookmarkTagPageState();
}

class _UserBookmarkTagPageState extends State<UserBookmarkTagPage>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  late String? currentTag;
  late TextEditingController _tagController;
  String? _suggestedTag;
  late EasyRefreshController _publicRefreshController;
  late EasyRefreshController _privateRefreshController;
  late BookMarkTagStore _publicTagStore;
  late BookMarkTagStore _privateTagStore;

  // PixEz Sort (v3.8, prepared — not built yet): tag suggestions
  // with counts computed from the local bookmark cache (how
  // many bookmarked works carry each of the user's tags), so
  // suggestions are complete and instant instead of depending
  // on how much of the API tag list has been paged in.
  Map<String, int> _cacheTagCountsPublic = <String, int>{};
  Map<String, int> _cacheTagCountsPrivate = <String, int>{};
  bool _cacheLoaded = false;

  Future<void> _loadCacheTagCounts() async {
    final userId = int.parse(accountStore.now!.userId);
    final cache = BookmarkCache.forUser(userId);
    await cache.load();
    final pub = <String, int>{};
    final priv = <String, int>{};
    for (final e in cache.entries) {
      final map = e.restrict == 'private' ? priv : pub;
      for (final t in e.myTags) {
        map[t] = (map[t] ?? 0) + 1;
      }
    }
    if (!mounted) return;
    setState(() {
      _cacheTagCountsPublic = pub;
      _cacheTagCountsPrivate = priv;
      _cacheLoaded = true;
    });
  }

  @override
  void initState() {
    _tabController = TabController(length: 2, vsync: this);
    currentTag = widget.currentTag;
    _tagController = TextEditingController(text: currentTag);
    _publicRefreshController = EasyRefreshController(
      controlFinishLoad: true,
      controlFinishRefresh: true,
    );
    _privateRefreshController = EasyRefreshController(
      controlFinishLoad: true,
      controlFinishRefresh: true,
    );
    final userId = int.parse(accountStore.now!.userId);
    _publicTagStore = BookMarkTagStore(userId, _publicRefreshController);
    _privateTagStore = BookMarkTagStore(userId, _privateRefreshController);
    _loadCacheTagCounts();
    _loadPersistedTags();
    _tabController.addListener(() {
      if (!_tabController.indexIsChanging) _loadAllTagPages();
    });
    super.initState();
    _loadAllTagPages();
  }

  @override
  void dispose() {
    _tabController.dispose();
    _tagController.dispose();
    _publicRefreshController.dispose();
    _privateRefreshController.dispose();
    super.dispose();
  }

  BookMarkTagStore get _currentTagStore =>
      _tabController.index == 0 ? _publicTagStore : _privateTagStore;

  bool _tagListFresh = false;

  String _tagCacheSavedLabel() {
    final at = DateTime.fromMillisecondsSinceEpoch(_tagCacheSavedAt);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${at.month}/${at.day} ${two(at.hour)}:${two(at.minute)}';
  }

  // PixEz Sort (v3.9): tag-list cache status for the small
  // line under the display controls (his ask: make the tag
  // cache's freshness visible) — counts per restrict plus
  // when the cache file was last saved.
  int _tagCachePublicCount = 0;
  int _tagCachePrivateCount = 0;
  int _tagCacheSavedAt = 0;

  // PixEz Sort (v3.8): seed the stores from the persisted
  // tag list so suggestions are complete from the first
  // keystroke, before any API page has loaded.
  Future<void> _loadPersistedTags() async {
    final userId = int.parse(accountStore.now!.userId);
    final tagCache = BookmarkTagCache.forUser(userId);
    await tagCache.load();
    if (!mounted) return;
    // His tag list changes slowly; a copy saved within the
    // last few hours is fresh enough, and the background
    // re-paging below stands down (his ask: no frequent
    // refreshes).
    _tagListFresh = tagCache.savedAt > 0 &&
        DateTime.now().millisecondsSinceEpoch - tagCache.savedAt <
            6 * 60 * 60 * 1000;
    _tagCachePublicCount = tagCache.publicTags.length;
    _tagCachePrivateCount = tagCache.privateTags.length;
    _tagCacheSavedAt = tagCache.savedAt;
    if (_publicTagStore.bookmarkTags.isEmpty &&
        tagCache.publicTags.isNotEmpty) {
      _publicTagStore.bookmarkTags.addAll(tagCache.publicTags);
    }
    if (_privateTagStore.bookmarkTags.isEmpty &&
        tagCache.privateTags.isNotEmpty) {
      _privateTagStore.bookmarkTags.addAll(tagCache.privateTags);
    }
    setState(() {});
  }

  bool _loadingAllTagPages = false;

  // PixEz Sort (v3.8): the suggestion strip only ever covered
  // the tag pages the user had scrolled into existence — a
  // tag deep in the list (his プロセカ sits far down) never
  // became a suggestion until he paged it in by hand. Page
  // the rest of the current tab's list in quietly, at the
  // usual fetch pacing, while this page is open.
  Future<void> _loadAllTagPages() async {
    if (_loadingAllTagPages) return;
    if (_tagListFresh) return;
    _loadingAllTagPages = true;
    try {
      var waitedForFirstPage = 0;
      var completed = false;
      var pagedAny = false;
      while (mounted) {
        final store = _currentTagStore;
        final next = store.nextUrl;
        if (next != null && next.isNotEmpty) {
          await Future.delayed(
              Duration(milliseconds: userSetting.fetchIntervalMs));
          if (!mounted) break;
          final before = store.bookmarkTags.length;
          await store.next();
          pagedAny = true;
          if (store.bookmarkTags.length == before) break;
        } else if (store.bookmarkTags.isEmpty &&
            waitedForFirstPage < 6) {
          // the initial fetch() may still be in flight
          waitedForFirstPage++;
          await Future.delayed(const Duration(milliseconds: 600));
        } else {
          completed = next == null || next.isEmpty;
          break;
        }
      }
      // A pass that reached the end of the list refreshes
      // the persisted tag cache for the next visit. (Only
      // when this visit actually paged the API — never stamp
      // a seeded list as freshly refreshed.)
      if (completed && pagedAny && mounted) {
        final store = _currentTagStore;
        if (store.bookmarkTags.isNotEmpty) {
          final userId = int.parse(accountStore.now!.userId);
          final tagCache = BookmarkTagCache.forUser(userId);
          tagCache.setTags(
            _tabController.index == 0 ? 'public' : 'private',
            store.bookmarkTags.toList(),
          );
          await tagCache.save();
          if (mounted) {
            setState(() {
              _tagCachePublicCount = tagCache.publicTags.length;
              _tagCachePrivateCount = tagCache.privateTags.length;
              _tagCacheSavedAt = tagCache.savedAt;
            });
          }
        }
      }
    } catch (e) {
      // best effort: the pages that did arrive still serve
    } finally {
      _loadingAllTagPages = false;
    }
  }

  void _chooseTag(String tag) {
    Navigator.of(context).pop({
      'tag': tag,
      'restrict': _tabController.index == 0 ? 'public' : 'private',
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: _buildTabBar(context), elevation: 0.0),
      body: Column(
        children: [
          Container(
            height: 50,
            margin: EdgeInsets.symmetric(horizontal: 14.0, vertical: 8.0),
            child: Row(
              children: [
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      border: Border.all(
                        color: Theme.of(
                          context,
                        ).textTheme.bodyLarge!.color!.withValues(alpha: 0.4),
                      ),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Container(
                            padding: EdgeInsets.symmetric(horizontal: 16.0),
                            child: TextField(
                              controller: _tagController,
                              decoration: InputDecoration(
                                border: InputBorder.none,
                                hintText: 'Enter tag name',
                              ),
                              onSubmitted: (v) {
                                Navigator.of(context).pop({
                                  'tag': v,
                                  'restrict': _tabController.index == 0
                                      ? 'public'
                                      : 'private',
                                });
                              },
                              onChanged: (v) {
                                setState(() {
                                  _suggestedTag = v;
                                });
                                _loadAllTagPages();
                              },
                            ),
                          ),
                        ),

                        if (_suggestedTag != null && _suggestedTag!.isNotEmpty)
                          IconButton(
                            onPressed: () {
                              setState(() {
                                _suggestedTag = null;
                                _tagController.clear();
                              });
                            },
                            icon: Icon(Icons.clear),
                          ),
                        IconButton(
                          icon: Icon(Icons.check),
                          onPressed: () {
                            final text = _tagController.text.trim();
                            if (text.isEmpty) {
                              return;
                            }

                            Navigator.of(context).pop({
                              'tag': text,
                              'restrict': _tabController.index == 0
                                  ? 'public'
                                  : 'private',
                            });
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          Observer(
            builder: (_) {
              final query = _tagController.text.trim().toLowerCase();
              // PixEz Sort (v3.8): prefer cache-based suggestions
              // (complete, with per-tag bookmarked-work counts);
              // fall back to the API store list when the cache
              // has nothing for this restrict.
              final cacheCounts = _tabController.index == 0
                  ? _cacheTagCountsPublic
                  : _cacheTagCountsPrivate;
              if (_cacheLoaded && cacheCounts.isNotEmpty) {
                if (query.isEmpty) return const SizedBox.shrink();
                final entries = cacheCounts.entries
                    .where((e) => e.key.toLowerCase().contains(query))
                    .toList()
                  ..sort((a, b) {
                    final byCount = b.value.compareTo(a.value);
                    if (byCount != 0) return byCount;
                    return _compareTagNames(a.key, b.key);
                  });
                final top = entries.take(8).toList();
                if (top.isEmpty) return const SizedBox.shrink();
                return SizedBox(
                  height: top.length * 48.0,
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final e in top)
                        ListTile(
                          dense: true,
                          title: Text(e.key),
                          trailing: Text(e.value.toString()),
                          onTap: () => _chooseTag(e.key),
                        ),
                    ],
                  ),
                );
              }
              final suggestions = _currentTagStore.bookmarkTags
                  .where((tag) => tag.name.toLowerCase().contains(query))
                  .toList()
                ..sort(_compareTagsForDisplay);
              final topSuggestions = suggestions.take(8).toList();
              if (query.isEmpty || topSuggestions.isEmpty) {
                return const SizedBox.shrink();
              }
              return SizedBox(
                height: topSuggestions.length * 48.0,
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final tag in topSuggestions)
                      ListTile(
                        dense: true,
                        title: Text(tag.name),
                        trailing: Text(tag.count.toString()),
                        onTap: () => _chooseTag(tag.name),
                      ),
                  ],
                ),
              );
            },
          ),
          // PixEz Sort (v3.8): tag list display controls —
          // sort order (count / name) and hiding one-work
          // tags, which otherwise clutter the list (his ask).
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 14.0),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () async {
                    await userSetting.setTagListSortByCount(
                        !userSetting.tagListSortByCount);
                    setState(() {});
                  },
                  child: Text(userSetting.tagListSortByCount
                      ? '並び: 件数の多い順'
                      : '並び: 名前順'),
                ),
                Text('1件のタグを隠す',
                    style: TextStyle(fontSize: 12)),
                Switch(
                  value: userSetting.hideSingleTags,
                  onChanged: (v) async {
                    await userSetting.setHideSingleTags(v);
                    setState(() {});
                  },
                ),
              ],
            ),
          ),
          // PixEz Sort (v3.9): tag-list cache status line —
          // how many tags the persisted list holds for the
          // current tab and when it was last saved, so its
          // freshness is visible at a glance (his ask).
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 14.0),
            child: Align(
              alignment: Alignment.centerRight,
              child: Text(
                _tagCacheSavedAt == 0
                    ? 'タグ一覧キャッシュ未保存'
                    : 'タグ ${_tabController.index == 0 ? _tagCachePublicCount : _tagCachePrivateCount}件 · 最終更新 ${_tagCacheSavedLabel()}',
                style: TextStyle(fontSize: 11, color: Colors.grey),
              ),
            ),
          ),
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                NewWidget(
                  restrict: "public",
                  tagStore: _publicTagStore,
                  refreshController: _publicRefreshController,
                ),
                NewWidget(
                  restrict: "private",
                  tagStore: _privateTagStore,
                  refreshController: _privateRefreshController,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  TabBar _buildTabBar(BuildContext context) {
    return TabBar(
      onTap: (i) {
        HapticUtil.selectionClick();
        setState(() {});
      },
      controller: _tabController,
      tabs: <Widget>[
        Tab(text: I18n.of(context).public),
        Tab(text: I18n.of(context).private),
      ],
    );
  }
}

// PixEz Sort (v3.8): display ordering for the bookmark-tag
// list and suggestions. Name order compares a kana-normalized
// key (katakana folded to hiragana, case folded) by code
// unit. Kanji-initial tags cluster after the kana ones in
// codepoint order: Pixiv provides no readings for tags, so
// ordering kanji by pronunciation is not possible.
String _tagSortKey(String name) {
  final buf = StringBuffer();
  for (final code in name.runes) {
    if (code >= 0x30A1 && code <= 0x30F6) {
      buf.writeCharCode(code - 0x60);
    } else {
      buf.writeCharCode(code);
    }
  }
  return buf.toString().toLowerCase();
}

int _compareTagNames(String a, String b) =>
    _tagSortKey(a).compareTo(_tagSortKey(b));

// Count-descending (when enabled) with name order breaking
// ties — his call: same-count tags line up in gojuuon order.
int _compareTagsForDisplay(BookmarkTag a, BookmarkTag b) {
  if (userSetting.tagListSortByCount) {
    final byCount = b.count.compareTo(a.count);
    if (byCount != 0) return byCount;
  }
  return _compareTagNames(a.name, b.name);
}

class NewWidget extends StatefulWidget {
  final String restrict;
  final BookMarkTagStore tagStore;
  final EasyRefreshController refreshController;

  const NewWidget({
    Key? key,
    required this.restrict,
    required this.tagStore,
    required this.refreshController,
  }) : super(key: key);

  @override
  State<NewWidget> createState() => _NewWidgetState();
}

class _NewWidgetState extends State<NewWidget> {
  late String restrict;

  @override
  void initState() {
    restrict = widget.restrict;
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((duration) {
      widget.tagStore.fetch(restrict);
    });
  }

  @override
  void dispose() {
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Observer(
      builder: (_) {
        // PixEz Sort (v3.8): display copy — optionally drop
        // one-work tags, then order per the display setting.
        // The store's own order (paging / persistence) is
        // left untouched.
        final visibleTags = widget.tagStore.bookmarkTags
            .where(
                (t) => !(userSetting.hideSingleTags && t.count <= 1))
            .toList()
          ..sort(_compareTagsForDisplay);
        return EasyRefresh(
          controller: widget.refreshController,
          refreshOnStart: true,
          header: PixezDefault.header(context),
          footer: PixezDefault.footer(context),
          child: ListView(
            children: [
              ListTile(
                title: Text(I18n.of(context).all),
                onTap: () {
                  Navigator.pop(context, {"tag": null, "restrict": restrict});
                },
              ),
              ListTile(
                title: Text(I18n.of(context).unclassified),
                onTap: () {
                  Navigator.pop(context, {
                    "tag": "未分類",
                    "restrict": restrict,
                  }); //日语
                },
              ),
              for (var bookmarkTag in visibleTags)
                ListTile(
                  title: Text(bookmarkTag.name),
                  trailing: Text(bookmarkTag.count.toString()),
                  onTap: () {
                    Navigator.pop(context, {
                      "tag": bookmarkTag.name,
                      "restrict": restrict,
                    });
                  },
                ),
            ],
          ),
          onRefresh: () async {
            await widget.tagStore.fetch(restrict);
          },
          onLoad: () async {
            await widget.tagStore.next();
          },
        );
      },
    );
  }
}
