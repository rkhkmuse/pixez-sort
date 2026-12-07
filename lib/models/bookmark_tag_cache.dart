/*
 * PixEz Sort (v3.8): persists the user's bookmark-tag lists
 * (name + count, per restrict) in a tiny JSON file, so the
 * tag page's suggestions and list are complete the moment
 * the page opens instead of depending on how much of the
 * API tag list has been paged in during this visit. The
 * file is refreshed whenever a full paging pass over the
 * API list completes, and saved atomically (tmp + rename)
 * like the bookmark cache. Size is tens of KB at most.
 */

import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:pixez/models/illust_bookmark_tags_response.dart';

class BookmarkTagCache {
  final int userId;
  List<BookmarkTag> publicTags = <BookmarkTag>[];
  List<BookmarkTag> privateTags = <BookmarkTag>[];
  int savedAt = 0; // ms epoch of the last completed refresh
  bool _loaded = false;

  BookmarkTagCache(this.userId);

  static final Map<int, BookmarkTagCache> _instances =
      <int, BookmarkTagCache>{};

  factory BookmarkTagCache.forUser(int userId) =>
      _instances.putIfAbsent(userId, () => BookmarkTagCache(userId));

  Future<File> _file() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/pixez_sort_bookmark_tags_$userId.json');
  }

  List<BookmarkTag> tagsFor(String restrict) =>
      restrict == 'private' ? privateTags : publicTags;

  void setTags(String restrict, List<BookmarkTag> tags) {
    if (restrict == 'private') {
      privateTags = List<BookmarkTag>.of(tags);
    } else {
      publicTags = List<BookmarkTag>.of(tags);
    }
  }

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final f = await _file();
      if (await f.exists()) {
        final decoded = jsonDecode(await f.readAsString());
        if (decoded is Map<String, dynamic>) {
          publicTags = _parse(decoded['public']);
          privateTags = _parse(decoded['private']);
          final s = decoded['savedAt'];
          if (s is int) savedAt = s;
        }
      }
    } catch (e) {
      // An unreadable tag cache just means the page falls
      // back to paging the API list in, as before.
      publicTags = <BookmarkTag>[];
      privateTags = <BookmarkTag>[];
    }
  }

  List<BookmarkTag> _parse(dynamic value) {
    if (value is! List) return <BookmarkTag>[];
    return value
        .whereType<Map<String, dynamic>>()
        .map((e) => BookmarkTag.fromJson(e))
        .toList();
  }

  Future<void> save() async {
    try {
      final f = await _file();
      savedAt = DateTime.now().millisecondsSinceEpoch;
      final payload = jsonEncode(<String, dynamic>{
        'public': publicTags.map((t) => t.toJson()).toList(),
        'private': privateTags.map((t) => t.toJson()).toList(),
        'savedAt': savedAt,
      });
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(payload, flush: true);
      await tmp.rename(f.path);
    } catch (e) {
      // best effort only
    }
  }
}
