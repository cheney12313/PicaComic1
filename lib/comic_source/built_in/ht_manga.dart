import 'package:flutter/material.dart' show IconButton, Icons, ListTile;
import 'package:flutter/widgets.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/def.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/htmanga_network/htmanga_main_network.dart';
import 'package:pica_comic/network/htmanga_network/models.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/htmanga/ht_comic_page.dart';
import 'package:pica_comic/pages/htmanga/ht_login_page.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/tools/translations.dart';
import '../comic_source.dart';

final htManga = ComicSource.named(
  name: '绅士漫画',
  key: 'htmanga',
  filePath: 'built-in',
  favoriteData: FavoriteData(
    key: "htmanga",
    title: "绅士漫画",
    multiFolder: true,
    loadComic: (i, [folder]) =>
        HtmangaNetwork().getFavoriteFolderComics(folder!, i),
    loadFolders: ([String? comicId]) => HtmangaNetwork().getFolders(),
    allFavoritesId: "0",
    deleteFolder: (id) async {
      var res = await HtmangaNetwork().deleteFolder(id);
      return res
          ? const Res(true)
          : const Res(false, errorMessage: "Network Error");
    },
    addFolder: (name) async {
      var res = await HtmangaNetwork().createFolder(name);
      return res
          ? const Res(true)
          : const Res(false, errorMessage: "Network Error");
    },
    addOrDelFavorite: (id, folder, isAdding) async {
      if (isAdding) return const Res.error("invalid");
      var res = await HtmangaNetwork().delFavorite(id);
      return res;
    },
  ),
  categoryData: const CategoryData(
    title: "绅士漫画",
    key: "htmanga",
    categories: [
      FixedCategoryPart(
        "最新",
        ["最新漫画"],
        "category",
        ["/albums.html"],
      ),
      FixedCategoryPart(
        "同人志",
        [
          "同人志",
          "同人志-汉化",
          "同人志-日语",
          "同人志-English",
          "同人志-CG画集",
          "同人志-3D漫画",
          "同人志-Cosplay"
        ],
        "category",
        [
          "/albums-index-cate-5.html",
          "/albums-index-cate-1.html",
          "/albums-index-cate-12.html",
          "/albums-index-cate-16.html",
          "/albums-index-cate-2.html",
          "/albums-index-cate-22.html",
          "/albums-index-cate-3.html",
        ],
      ),
      FixedCategoryPart(
        "单行本",
        ["单行本", "单行本-汉化", "单行本-日语", "单行本-English"],
        "category",
        [
          "/albums-index-cate-6.html",
          "/albums-index-cate-9.html",
          "/albums-index-cate-13.html",
          "/albums-index-cate-17.html",
        ],
      ),
      FixedCategoryPart(
        "杂志&短篇",
        ["杂志&短篇", "杂志&短篇-汉化", "杂志&短篇-日语", "杂志&短篇-English"],
        "category",
        [
          "/albums-index-cate-7.html",
          "/albums-index-cate-10.html",
          "/albums-index-cate-14.html",
          "/albums-index-cate-18.html",
        ],
      ),
      FixedCategoryPart(
        "韩漫",
        ["韩漫", "韩漫-汉化", "韩漫-其它"],
        "category",
        [
          "/albums-index-cate-19.html",
          "/albums-index-cate-20.html",
          "/albums-index-cate-21.html",
        ],
      ),
    ],
    enableRankingPage: true,
  ),
  categoryComicsData: CategoryComicsData.named(
    load: (category, param, options, page) async {
      if (!param!.startsWith("http")) {
        param = HtmangaNetwork.baseUrl + param;
      }
      return HtmangaNetwork().getComicList(
        param,
        page,
      );
    },
    rankingData: RankingData.named(
      options: {
        "/albums-favorite_ranking-type-day.html": "今日",
        "/albums-favorite_ranking-type-week.html": "本週",
        "/albums-favorite_ranking-type-month.html": "本月",
      },
      load: (option, page) {
        return HtmangaNetwork().getComicList(
          "${HtmangaNetwork.baseUrl}$option",
          page,
        );
      },
    ),
  ),
  account: AccountConfig.named(
    registerWebsite: "https://www.wnacg.com/albums.html",
    // 站点(2026-10 起)登录必须过滑块拼图，账号密码接口拿不到 slider_pass
    // 就一律返回「請先完成滑塊驗證」，所以改用内置浏览器登录后同步 cookie。
    onLogin: (context) async {
      var name = await htMangaLoginByWebview();
      // null 表示用户关掉了网页、没有完成登录
      if (name == null) return;
      var htManga = ComicSource.find('htmanga')!;
      htManga.data['account'] = 'webview';
      if (name.isNotEmpty) {
        htManga.data['name'] = name;
      }
      await htManga.saveData();
      showToast(message: "登录成功".tl);
    },
    infoItems: [
      AccountInfoItem(
        title: "用户名",
        // 网页登录拿不到表单里的账号，所以用户名从「我的空間」页面抓，
        // 历史登录态（没有存 name）进来时也会自动补一次
        builder: (context) => const _HtUserNameTile(),
      ),
      AccountInfoItem(
        title: "登录方式",
        data: () => "内置浏览器登录（Cookie）".tl,
      ),
    ],
    // 保存的不是账号密码，无法自动重登
    allowReLogin: false,
    logout: () {
      var htManga = ComicSource.find('htmanga')!;
      htManga.data['name'] = null;
      htManga.data['account'] = null;
      HtmangaNetwork().logout();
      htManga.saveData();
    },
  ),
  comicTileBuilderOverride: (context, comic, options) {
    return _HtComicTile(
      comic: comic as HtComicBrief,
      addonMenuOptions: options,
    );
  },
  explorePages: [
    ExplorePageData.named(
      title: "绅士漫画",
      type: ExplorePageType.singlePageWithMultiPart,
      loadMultiPart: () async {
        var homepage = await HtmangaNetwork().getHomePage();
        if (homepage.error) {
          return Res.fromErrorRes(homepage);
        }
        var res = <ExplorePagePart>[];
        for (int i = 0; i < homepage.data.comics.length; i++) {
          var name = homepage.data.links.keys.elementAt(i);
          res.add(
            ExplorePagePart(
              name,
              homepage.data.comics[i],
              "category:$name@${homepage.data.links[name]}",
            ),
          );
        }
        return Res(res);
      },
    ),
  ],
  searchPageData: SearchPageData.named(
    loadPage: (keyword, page, options) {
      return HtmangaNetwork().search(keyword, page);
    },
  ),
  comicPageBuilder: (context, id, cover) {
    return HtComicPage(
      id,
      comicCover: cover,
    );
  },
);

class _HtComicTile extends ComicTile {
  const _HtComicTile({required this.comic, this.addonMenuOptions});

  final HtComicBrief comic;

  @override
  String get description => comic.time.trim();

  @override
  Widget get image => AnimatedImage(
        image: CachedImageProvider(
          comic.image,
          headers: {
            "User-Agent": webUA,
          },
        ),
        fit: BoxFit.cover,
        height: double.infinity,
        width: double.infinity,
        filterQuality: FilterQuality.medium,
      );

  @override
  void onTap_() {
    App.mainNavigatorKey!.currentContext!.to(() => ComicPage(
          sourceKey: 'htmanga',
          id: comic.id,
          cover: comic.cover,
        ));
  }

  @override
  String get subTitle => "${comic.pages} Pages";

  @override
  ActionFunc? get read => () async {
        bool cancel = false;
        var dialog = showLoadingDialog(App.globalContext!,
            onCancel: () => cancel = true);
        var res = await HtmangaNetwork().getComicInfo(comic.id);
        if (cancel) {
          return;
        }
        dialog.close();
        if (res.error) {
          showToast(message: res.errorMessage ?? "Error");
        } else if (res.data.isCollection && !res.data.hasChapters) {
          showToast(message: "暂无章节".tl);
        } else {
          var history = await History.findOrCreate(res.data);
          App.globalTo(
            () => ComicReadingPage.htmanga(
              res.data.id,
              comic.name,
              eps: res.data.chapters,
              initialEp: res.data.hasChapters ? history.ep : 1,
              initialPage: history.page,
            ),
          );
        }
      };

  @override
  String get title => comic.name.trim();

  @override
  FavoriteItem? get favoriteItem => FavoriteItem.fromHtcomic(comic);

  @override
  String get comicID => comic.id;

  @override
  final List<ComicTileMenuOption>? addonMenuOptions;
}

/// 账号管理里的「用户名」行。
///
/// 网页登录没有账号密码表单，用户名只能从站点「我的空間」页面抓取；
/// 早期版本登录留下的数据里没有 name，所以这里发现为空时会自动补一次。
class _HtUserNameTile extends StatefulWidget {
  const _HtUserNameTile();

  @override
  State<_HtUserNameTile> createState() => _HtUserNameTileState();
}

class _HtUserNameTileState extends State<_HtUserNameTile> {
  /// 早期版本可能误把菜单文字当成用户名存了下来，这些值要重新抓
  static const _invalidNames = {"關注更新", "我的空間", "提醒", "登錄"};

  String? _name;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    var saved = ComicSource.find('htmanga')?.data['name'];
    if (saved is String && saved.isNotEmpty && !_invalidNames.contains(saved)) {
      _name = saved;
    } else {
      // initState 里不能直接 setState，推到下一帧
      Future.microtask(_fetch);
    }
  }

  Future<void> _fetch() async {
    if (_loading) return;
    setState(() {
      _loading = true;
    });
    var res = await HtmangaNetwork().getUserName();
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (!res.error) {
        _name = res.data;
      }
    });
    if (res.error) {
      showToast(message: res.errorMessage ?? "获取失败");
      return;
    }
    var htManga = ComicSource.find('htmanga')!;
    htManga.data['name'] = res.data;
    await htManga.saveData();
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      title: Text("用户名".tl),
      subtitle: Text(_loading ? "获取中…".tl : (_name ?? "未获取".tl)),
      trailing: IconButton(
        icon: const Icon(Icons.refresh),
        onPressed: _fetch,
      ),
    );
  }
}
