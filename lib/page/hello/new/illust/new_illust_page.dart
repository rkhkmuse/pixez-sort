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

import 'package:material_ui/material_ui.dart';
import 'package:pixez/component/sort_group.dart';
import 'package:pixez/i18n.dart';
import 'package:pixez/lighting/lighting_page.dart';
import 'package:pixez/lighting/lighting_store.dart';
import 'package:pixez/main.dart';
import 'package:pixez/network/api_client.dart';

class NewIllustPage extends StatefulWidget {
  final String restrict;

  const NewIllustPage({Key? key, this.restrict = "all"}) : super(key: key);

  @override
  _NewIllustPageState createState() => _NewIllustPageState();
}

class _NewIllustPageState extends State<NewIllustPage> {
  late ApiForceSource futureGet;
  late StreamSubscription<String> subscription;
  late ScrollController _scrollController;

  // PixEz Sort (v1): 「ブックマーク数順」 toggle state for this page,
  // plus the currently selected restrict (all/public/private).
  bool sortByBookmarks = false;
  late String _restrict;

  // Builds the follow-feed source, carrying the current sort toggle.
  // Recreating the source is what makes LightingList refetch (and,
  // with the flag on, present the loaded items in bookmark order).
  ApiForceSource _makeSource(String restrict) {
    return ApiForceSource(
        futureGet: (e) => apiClient.getFollowIllusts(restrict, force: e),
        glanceKey: "follow_illust")
      ..sortByBookmarks = sortByBookmarks;
  }

  @override
  void initState() {
    _scrollController = ScrollController();
    _restrict = widget.restrict;
    futureGet = _makeSource(widget.restrict);
    super.initState();
    subscription = topStore.topStream.listen((event) {
      if (event == "301") {
        _scrollController.position.jumpTo(0);
      }
    });
  }

  @override
  void dispose() {
    subscription.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        LightingList(
          source: futureGet,
          scrollController: _scrollController,
          header: Container(
            height: 45.0,
          ),
          portal: "new",
        ),
        Align(
          alignment: Alignment.topCenter,
          child: Container(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SortGroup(
                  onChange: (index) {
                    const restricts = ['all', 'public', 'private'];
                    setState(() {
                      _restrict = restricts[index];
                      futureGet = _makeSource(_restrict);
                    });
                  },
                  children: [
                    I18n.of(context).all,
                    I18n.of(context).public,
                    I18n.of(context).private
                  ],
                ),
                // PixEz Sort (v1): bookmark-count sort toggle.
                Padding(
                  padding: const EdgeInsets.only(left: 8.0),
                  child: FilterChip(
                    label: Text('ブックマーク数順'),
                    selected: sortByBookmarks,
                    onSelected: (value) {
                      setState(() {
                        sortByBookmarks = value;
                        futureGet = _makeSource(_restrict);
                      });
                    },
                  ),
                ),
              ],
            ),
          ),
        )
      ],
    );
  }

  Container buildContainer(BuildContext context) {
    return Container(
        child: Align(
      alignment: Alignment.centerRight,
      child: IconButton(
          icon: Icon(Icons.list),
          onPressed: () {
            showModalBottomSheet(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.vertical(
                    top: Radius.circular(16),
                  ),
                ),
                context: context,
                builder: (context) => SafeArea(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          ListTile(
                            title: Text(I18n.of(context).all),
                            onTap: () {
                              Navigator.of(context).pop();
                              setState(() {
                                futureGet = ApiForceSource(
                                    futureGet: (e) => apiClient
                                        .getFollowIllusts('all', force: e),
                                    glanceKey: "follow_illust");
                              });
                            },
                          ),
                          ListTile(
                            title: Text(I18n.of(context).public),
                            onTap: () {
                              Navigator.of(context).pop();
                              setState(() {
                                futureGet = ApiForceSource(
                                    futureGet: (e) => apiClient
                                        .getFollowIllusts('public', force: e),
                                    glanceKey: "follow_illust");
                              });
                            },
                          ),
                          ListTile(
                            title: Text(I18n.of(context).private),
                            onTap: () {
                              Navigator.of(context).pop();
                              setState(() {
                                futureGet = ApiForceSource(
                                    futureGet: (e) => apiClient
                                        .getFollowIllusts('private', force: e),
                                    glanceKey: "follow_illust");
                              });
                            },
                          ),
                        ],
                      ),
                    ));
          }),
    ));
  }
}
