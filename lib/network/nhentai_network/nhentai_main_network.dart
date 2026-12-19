import 'dart:convert';
import 'dart:io' as io;

import 'package:dio/dio.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/nhentai_network/tags.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/tools/time.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:pica_comic/pages/pre_search_page.dart';
import '../app_dio.dart';
import 'login_flow.dart';
import 'models.dart';

export 'models.dart';

class NhentaiNetwork {
  factory NhentaiNetwork() => _cache ?? (_cache = NhentaiNetwork._create());

  NhentaiNetwork._create();

  static NhentaiNetwork? _cache;

  SingleInstanceCookieJar? cookieJar;

  bool logged = false;

  String baseUrl = "https://nhentai.net";

  late Dio dio;

  Future<void> init() async {
    cookieJar = SingleInstanceCookieJar.instance;
    // 新接口用 access_token, 老网页登录只留 sessionid, 两者都算已登录;
    // 失效的 cookie 会在请求 401 时被清掉, 不会卡住列表。
    logged = hasNhentaiSession({
      for (final cookie in cookieJar!.loadForRequest(Uri.parse(baseUrl)))
        cookie.name: cookie.value,
    });
    dio = logDio(BaseOptions(
      headers: {
        "Accept":
            "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,image/apng,*/*;q=0.8,application/signed-exchange;v=b3;q=0.7",
        "Accept-Language": "zh-CN,zh-TW;q=0.9,zh;q=0.8,en-US;q=0.7,en;q=0.6",
        "Referer": "$baseUrl/",
      },
      validateStatus: (i) => i != null && i >= 200 && i < 400,
    ));
    dio.interceptors.add(CookieManagerSql(cookieJar!));
    dio.interceptors.add(CloudflareInterceptor());
  }

  void logout() async {
    logged = false;
    for (final name in const ["sessionid", "access_token", "refresh_token"]) {
      cookieJar?.delete(Uri.parse(baseUrl), name);
    }
  }

  Future<Res<String>> get(String url, [int redirects = 0]) async {
    if (cookieJar == null) {
      await init();
    }
    try {
      var res =
          await dio.get<String>(url, options: Options(followRedirects: false));
      // 站点会 301/302/307/308 迁移路径, 手动跟随并保留 cookie
      if ((res.statusCode == 301 ||
              res.statusCode == 302 ||
              res.statusCode == 307 ||
              res.statusCode == 308) &&
          redirects < 5) {
        var location = res.headers["Location"]?.first ??
            res.headers["location"]?.first ??
            "";
        if (location.isNotEmpty) {
          var next = Uri.parse(location).hasScheme
              ? Uri.parse(location)
              : Uri.parse(url).resolve(location);
          return get(next.toString(), redirects + 1);
        }
      }
      return Res(res.data);
    } catch (e) {
      return Res(null, errorMessage: e.toString());
    }
  }

  Future<Res<String>> post(String url, dynamic data,
      [Map<String, String>? headers]) async {
    if (cookieJar == null) {
      await init();
    }
    try {
      var res =
          await dio.post<String>(url, data: data, options: Options(headers: headers));
      return Res(res.data);
    } catch (e) {
      return Res(null, errorMessage: e.toString());
    }
  }

  Future<Res<String>> delete(String url,
      [Map<String, String>? headers]) async {
    if (cookieJar == null) {
      await init();
    }
    try {
      var res = await dio.delete<String>(url,
          options: Options(headers: headers));
      return Res(res.data);
    } catch (e) {
      return Res(null, errorMessage: e.toString());
    }
  }

  // ---------------------------------------------------------------------------
  // 图片服务器
  //
  // 2026-11 起网页改成前端渲染, 旧的 HTML 选择器全部失效, 图片路径改为由
  // /api/v2/cdn 下发。这里缓存拿到的服务器, 失败时退回已知可用的一组。
  // ---------------------------------------------------------------------------

  String imageServer = 'https://i1.nhentai.net';
  String thumbServer = 'https://t1.nhentai.net';
  bool _cdnKnown = false;

  static Duration rateLimitDelay = const Duration(seconds: 5);
  static Duration maxRateLimitDelay = const Duration(seconds: 20);

  Future<void> _loadCdn() async {
    if (_cdnKnown) return;
    var res = await api('/api/v2/cdn');
    if (res.error || res.data is! Map) return;
    String? first(Object? servers) =>
        servers is List && servers.isNotEmpty ? '${servers.first}' : null;
    imageServer = first((res.data as Map)['image_servers']) ?? imageServer;
    thumbServer = first((res.data as Map)['thumb_servers']) ?? thumbServer;
    _cdnKnown = true;
  }

  String imageUrl(String path) => _join(imageServer, path);

  String thumbUrl(String path) => _join(thumbServer, path);

  static String _join(String server, String path) {
    if (path.startsWith('http')) return path;
    return '${server.replaceFirst(RegExp(r'/+$'), '')}/'
        '${path.replaceFirst(RegExp(r'^/+'), '')}';
  }

  /// 新版 JSON 接口。登录后带上 access_token, 顺带把限速额度翻倍;
  /// 429 等一会儿重试一次, 401 用 refresh_token 换新令牌再试。
  Future<Res<dynamic>> api(
    String path, {
    Map<String, String>? query,
    String method = 'GET',
    Object? data,
    bool needsLogin = false,
  }) async {
    if (cookieJar == null) {
      await init();
    }
    var uri = Uri.parse(baseUrl).resolve(path);
    if (query != null) {
      uri = uri.replace(queryParameters: query);
    }
    var token = await _getAccessToken();
    if (needsLogin && token == null) {
      return const Res(null, errorMessage: 'login required');
    }
    var refreshed = false;
    var waited = false;
    var clearedStale = false;
    while (true) {
      try {
        var res = await dio.requestUri<String>(
          uri,
          data: data,
          options: Options(
            method: method,
            headers: {
              'Accept': 'application/json',
              if (token != null) 'Authorization': 'User $token',
            },
            contentType: data == null ? null : Headers.jsonContentType,
            responseType: ResponseType.plain,
          ),
        );
        var body = res.data ?? '';
        return Res(body.trim().isEmpty ? null : jsonDecode(body));
      } on DioException catch (e) {
        var status = e.response?.statusCode;
        if (status == 429 && !waited) {
          waited = true;
          await Future.delayed(_retryAfter(e.response!));
          continue;
        }
        if (status == 401 && token != null && !refreshed) {
          refreshed = true;
          await _refreshAccessToken();
          var newToken = await _getAccessToken();
          token = newToken != token ? newToken : null;
          if (token != null || !needsLogin) continue;
        }
        // 只有失效的老 cookie(sessionid) 时服务端会直接 401：清掉再匿名试一次,
        // 否则一进源就只有 "login required"
        if (status == 401 && token == null && !needsLogin && !clearedStale) {
          clearedStale = true;
          logout();
          continue;
        }
        return Res(null, errorMessage: _apiError(e));
      } catch (e) {
        return Res(null, errorMessage: e.toString());
      }
    }
  }

  Duration _retryAfter(Response response) {
    var seconds =
        int.tryParse(response.headers.value('retry-after')?.trim() ?? '');
    if (seconds == null) return rateLimitDelay;
    var wait = Duration(seconds: seconds);
    return wait > maxRateLimitDelay ? maxRateLimitDelay : wait;
  }

  String _apiError(DioException e) {
    if (e is CloudflareException) return e.toString();
    var status = e.response?.statusCode;
    if (status == 429) return '请求太频繁, 请稍后再试'.tl;
    if (status == 401) return 'login required';
    if (status == 404) return 'Not Found';
    var data = e.response?.data;
    if (data is String && data.trim().startsWith('{')) {
      try {
        var json = jsonDecode(data);
        if (json is Map && json['error'] != null) {
          return '${json['error']}${json['details'] == null ? '' : ': ${json['details']}'}';
        }
      } catch (_) {
        // 不是 JSON, 退回状态码
      }
    }
    return e.message ?? 'HTTP $status';
  }

  /// 列表项 (`GalleryListItem`)。
  NhentaiComicBrief parseComic(Map<String, dynamic> json) {
    var tagIds = <String>{
      for (var id in json['tag_ids'] as List? ?? const []) '$id',
    };
    var title = json['english_title'] as String?;
    if (title == null || title.isEmpty) {
      title = json['japanese_title'] as String? ?? '';
    }
    var lang = "Unknown";
    if (tagIds.contains("12227")) {
      lang = "English";
    } else if (tagIds.contains("6346")) {
      lang = "日本語";
    } else if (tagIds.contains("29963")) {
      lang = "中文";
    }
    return NhentaiComicBrief(
      title,
      thumbUrl(json['thumbnail'] as String? ?? ''),
      '${json['id']}',
      lang,
      [
        for (var id in tagIds)
          if (nhentaiTags[id] != null) nhentaiTags[id]!,
      ],
    );
  }

  List<NhentaiComicBrief> _comics(Object? list) => [
        for (var item in list as List? ?? const [])
          if (item is Map && item['blacklisted'] != true)
            parseComic(Map<String, dynamic>.from(item)),
      ];

  /// 一页列表, `subData` 是总页数。
  Future<Res<List<NhentaiComicBrief>>> _list(String path,
      {Map<String, String>? query, bool needsLogin = false}) async {
    await _loadCdn();
    var res = await api(path, query: query, needsLogin: needsLogin);
    if (res.error) return Res.fromErrorRes(res);
    try {
      var data = res.data as Map;
      var pages = data['num_pages'];
      return Res(_comics(data['result']), subData: pages is int ? pages : 1);
    } catch (e, s) {
      LogManager.addLog(LogLevel.error, "Data Analyse", "$e\n$s");
      return Res(null, errorMessage: "Failed to Parse Data: $e");
    }
  }

  Future<Res<NhentaiHomePageData>> getHomePage([int? page]) async {
    await _loadCdn();
    page ??= 1;
    var popular = page == 1
        ? await api('/api/v2/galleries/popular')
        : const Res<dynamic>([]);
    var latest = await _list('/api/v2/galleries', query: {'page': '$page'});
    if (latest.error) return Res.fromErrorRes(latest);
    // 热门只是附带的, 拿不到也让最新列表显示
    var data = NhentaiHomePageData(
      popular.error ? [] : _comics(popular.data),
      latest.data as List<NhentaiComicBrief>,
    );
    data.page = page;
    return Res(data);
  }

  Future<Res<bool>> loadMoreHomePageData(NhentaiHomePageData data) async {
    var res =
        await _list('/api/v2/galleries', query: {'page': '${data.page + 1}'});
    if (res.error) return Res.fromErrorRes(res);
    data.latest.addAll(res.data);
    data.page++;
    return const Res(true);
  }

  Future<Res<List<NhentaiComicBrief>>> search(String keyword, int page,
      [NhentaiSort sort = NhentaiSort.recent]) async {
    if (appdata.searchHistory.contains(keyword)) {
      appdata.searchHistory.remove(keyword);
    }
    appdata.searchHistory.add(keyword);
    appdata.writeHistory();
    return _search(keyword, page, sort);
  }

  Future<Res<List<NhentaiComicBrief>>> _search(
      String keyword, int page, NhentaiSort sort) async {
    Future.microtask(() {
      try {
        StateController.find<PreSearchController>().update();
      } catch (e) {
        //
      }
    });
    if (keyword.trim().isEmpty && sort == NhentaiSort.recent) {
      return _list('/api/v2/galleries', query: {'page': '$page'});
    }
    return _list('/api/v2/search', query: {
      // 接口要求至少一个字符, 空格表示全部
      'query': keyword.trim().isEmpty ? ' ' : keyword,
      'sort': sort.apiValue,
      'page': '$page',
    });
  }

  static const _fields = {
    'parody': 'Parodies',
    'character': 'Characters',
    'tag': 'Tags',
    'artist': 'Artists',
    'group': 'Groups',
    'language': 'Languages',
    'category': 'Categories',
  };

  Future<Res<NhentaiComic>> getComicInfo(String id) async {
    await _loadCdn();
    if (id == "") {
      var random = await api('/api/v2/galleries/random');
      if (random.error) return Res.fromErrorRes(random);
      id = '${(random.data as Map)['id']}';
    }
    var res = await api('/api/v2/galleries/$id', query: {
      'include': logged ? 'related,favorite' : 'related',
    });
    if (res.error) return Res.fromErrorRes(res);
    try {
      return Res(parseComicInfo(Map<String, dynamic>.from(res.data as Map)));
    } catch (e, s) {
      LogManager.addLog(LogLevel.error, "Data Analyse", "$e\n$s");
      return Res(null, errorMessage: "Failed to Parse Data: $e");
    }
  }

  NhentaiComic parseComicInfo(Map<String, dynamic> json) {
    var title = json['title'] as Map? ?? const {};
    var tags = <String, List<String>>{
      for (var field in _fields.values) field: <String>[],
    };
    for (var tag in json['tags'] as List? ?? const []) {
      var field = _fields[tag['type']];
      if (field != null) tags[field]!.add('${tag['name']}');
    }
    tags['Pages'] = ['${json['num_pages']}'];
    if (json['upload_date'] case int date) {
      tags["时间".tl] = [
        timeToString(DateTime.fromMillisecondsSinceEpoch(date * 1000))
      ];
    }
    String? path(Object? info) => info is Map ? info['path'] as String? : null;
    return NhentaiComic(
      '${json['id']}',
      '${title['english'] ?? title['pretty'] ?? ''}',
      '${title['japanese'] ?? ''}',
      thumbUrl(path(json['cover']) ?? path(json['thumbnail']) ?? ''),
      tags,
      logged && json['is_favorited'] == true,
      [
        for (var page in json['pages'] as List? ?? const [])
          if (page['thumbnail'] case String thumb) thumbUrl(thumb),
      ],
      _comics(json['related']),
      "",
    );
  }

  Future<Res<List<NhentaiComment>>> getComments(String id) async {
    await _loadCdn();
    var comments = <NhentaiComment>[];
    for (var page = 1; page <= 4; page++) {
      var res = await api('/api/v2/galleries/$id/comments',
          query: {'page': '$page'});
      if (res.error) {
        if (comments.isNotEmpty) break;
        return Res.fromErrorRes(res);
      }
      try {
        var data = res.data as Map;
        for (var c in data['result'] as List) {
          var avatar = c['poster']?['avatar_url'] as String?;
          comments.add(NhentaiComment(
            '${c['poster']?['username'] ?? ''}',
            avatar == null || avatar.isEmpty ? '' : imageUrl(avatar),
            '${c['body'] ?? ''}',
            c['post_date'] as int? ?? 0,
          ));
        }
        if (page >= (data['num_pages'] as int? ?? 1)) break;
      } catch (e, s) {
        LogManager.addLog(LogLevel.error, "Data Analyse", "$e\n$s");
        return Res(null, errorMessage: "Failed to Parse Data: $e");
      }
    }
    return Res(comments);
  }

  Future<Res<List<String>>> getImages(String id) async {
    await _loadCdn();
    var res = await api('/api/v2/galleries/$id');
    if (res.error) return Res.fromErrorRes(res);
    try {
      return Res([
        for (var page in res.data['pages'] as List)
          imageUrl(page['path'] as String),
      ]);
    } catch (e, s) {
      LogManager.addLog(LogLevel.error, "Data Analyse", "$e\n$s");
      return Res(null, errorMessage: "Failed to Parse Data: $e");
    }
  }

  // 一页 25 个
  Future<Res<List<NhentaiComicBrief>>> getFavorites(int page) async {
    if (!logged) {
      return const Res(null, errorMessage: "login required");
    }
    return _list('/api/v2/favorites', query: {'page': '$page'},
        needsLogin: true);
  }

  /// 新版收藏接口需要 Authorization 头里的 access_token
  Future<Res<bool>> _favoriteRequest(String method, String id) async {
    var res =
        await api('/api/v2/galleries/$id/favorite', method: method, needsLogin: true);
    if (res.error) return Res.fromErrorRes(res);
    return const Res(true);
  }

  Future<Res<bool>> favoriteComic(String id, [String? token]) =>
      _favoriteRequest("POST", id);

  Future<Res<bool>> unfavoriteComic(String id, [String? token]) =>
      _favoriteRequest("DELETE", id);

  /// 分类页(如 `/tag/big-breasts`)转成搜索接口认的查询串。
  static String categoryQuery(String path) {
    final parts =
        Uri.parse(path).pathSegments.where((s) => s.isNotEmpty).toList();
    if (parts.length != 2 ||
        !const {
          'tag',
          'artist',
          'group',
          'parody',
          'character',
          'language',
          'category',
        }.contains(parts.first)) {
      throw const FormatException('Invalid nhentai category path');
    }
    final name = parts.last
        .replaceAll('-', ' ')
        .replaceAll('\\', '\\\\')
        .replaceAll('"', '\\"');
    return '${parts.first}:"$name"';
  }

  Future<Res<List<NhentaiComicBrief>>> getCategoryComics(
      String path, int page, NhentaiSort sort) async {
    if (path.startsWith('/search/')) {
      return _search(Uri.decodeComponent(path.substring(8)), page, sort);
    }
    String query;
    try {
      query = categoryQuery(path);
    } on FormatException {
      return Res(null, errorMessage: 'Unknown nhentai category: $path');
    }
    return _search(query, page, sort);
  }

  /// 新版 API 的 access_token(网页登录时已存进 cookie)
  Future<String?> _getAccessToken() async {
    for (var cookie in cookieJar!.loadForRequest(Uri.parse(baseUrl))) {
      if (cookie.name == "access_token" && cookie.value.isNotEmpty) {
        return cookie.value;
      }
    }
    return null;
  }

  Future<void> _refreshAccessToken() async {
    String? refreshToken;
    for (var cookie in cookieJar!.loadForRequest(Uri.parse(baseUrl))) {
      if (cookie.name == "refresh_token" && cookie.value.isNotEmpty) {
        refreshToken = cookie.value;
      }
    }
    if (refreshToken == null) return;
    try {
      var res = await dio.post<String>(
        '$baseUrl/api/v2/auth/refresh',
        data: {'refresh_token': refreshToken},
        options: Options(
          headers: {'Accept': 'application/json'},
          contentType: Headers.jsonContentType,
          responseType: ResponseType.plain,
        ),
      );
      var data = jsonDecode(res.data ?? '');
      if (data is! Map) return;
      cookieJar!.saveFromResponse(Uri.parse(baseUrl), [
        for (var name in const ['access_token', 'refresh_token'])
          if (data[name] case String value when value.isNotEmpty)
            io.Cookie(name, value)
              ..domain = '.nhentai.net'
              ..path = '/',
      ]);
    } catch (_) {
      // 会话失效/网络错误时忽略, 由调用方处理
    }
  }
}

enum NhentaiSort {
  recent(""),
  popularToday("&sort=popular-today"),
  popularWeek("&sort=popular-week"),
  popularMonth("&sort=popular-month"),
  popularAll("&sort=popular");

  final String value;

  const NhentaiSort(this.value);

  /// `/api/v2/search` 的 sort 参数
  String get apiValue => switch (this) {
        NhentaiSort.recent => 'date',
        NhentaiSort.popularToday => 'popular-today',
        NhentaiSort.popularWeek => 'popular-week',
        NhentaiSort.popularMonth => 'popular-month',
        NhentaiSort.popularAll => 'popular',
      };

  static NhentaiSort fromValue(String value) {
    switch (value) {
      case "":
        return NhentaiSort.recent;
      case "&sort=popular-today":
        return NhentaiSort.popularToday;
      case "&sort=popular-week":
        return NhentaiSort.popularWeek;
      case "&sort=popular-month":
        return NhentaiSort.popularMonth;
      case "&sort=popular":
        return NhentaiSort.popularAll;
      default:
        return NhentaiSort.recent;
    }
  }
}
