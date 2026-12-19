import 'dart:async';
import 'dart:io' as io;

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/htmanga_network/htmanga_main_network.dart';
import 'package:pica_comic/pages/webview.dart';
import 'package:pica_comic/tools/translations.dart';

/// 绅士漫画(wnacg)的登录。
///
/// 站点在 2026-10 给账号登录加了自建滑块拼图验证：提交
/// `users-check_login.html` 时必须带一次性通行证 `slider_pass`，否则无论
/// 账号密码对错都会返回「請先完成滑塊驗證」。App 无法在后台完成拼图，因此
/// 改成用内置浏览器登录：用户在网页里自己过滑块，登录成功后把浏览器的
/// cookie 同步到 cookieJar，再请求一次需要登录的页面确认身份。
///
/// 返回登录后的用户名；用户取消/关闭网页返回 null；登录成功但没抓到用户名
/// 返回空字符串。
Future<String?> htMangaLoginByWebview() async {
  if (!App.isMobile) {
    showToast(message: "请使用手机端完成网页登录".tl);
    return null;
  }

  final base = HtmangaNetwork.baseUrl;
  final completer = Completer<String?>();
  Timer? pollTimer;

  void stopPolling() {
    pollTimer?.cancel();
    pollTimer = null;
  }

  void finish(String? name) {
    stopPolling();
    if (!completer.isCompleted) {
      completer.complete(name);
    }
  }

  Future<bool> syncCookies(Map<String, String> cookies) async {
    if (cookies.isEmpty) return false;
    final list = <io.Cookie>[];
    for (var entry in cookies.entries) {
      // cf_clearance 与浏览器 UA 绑定，塞进 App 的请求里反而会被 Cloudflare 拒
      if (entry.key == "cf_clearance") continue;
      list.add(io.Cookie(entry.key, entry.value)
        ..domain = ".wnacg.com"
        ..path = "/");
    }
    final jar = SingleInstanceCookieJar.instance;
    if (jar == null) return false;
    jar.saveFromResponse(Uri.parse(base), list);
    return true;
  }

  /// 登录成功后取用户名：先在当前页面 DOM 里找，找不到再请求「我的空間」页面
  Future<String> fetchUserName(InAppWebViewController c) async {
    const js = r'''
      (function(){
        try{
          // 两个 top_utab（提醒/用户栏），只有用户栏的 a 是 div 直接子元素
          var as = document.querySelectorAll('div.top_utab > a');
          for(var i=0;i<as.length;i++){
            var h = as[i].getAttribute('href') || '';
            if(!/(^|\/)users\.html$/.test(h)) continue;
            var t = (as[i].innerText || '').trim();
            if(t) return t;
          }
        }catch(e){}
        return '';
      })()
    ''';
    try {
      var r = await c.evaluateJavascript(source: js);
      if (r is String) {
        var t = r.trim();
        if (t.length > 1 && t.startsWith('"') && t.endsWith('"')) {
          t = t.substring(1, t.length - 1);
        }
        if (t.isNotEmpty) return t;
      }
    } catch (_) {
      // 页面可能已跳走或 WebView 正在销毁，退回网络请求
    }
    var res = await HtmangaNetwork().getUserName();
    return res.error ? "" : res.data;
  }

  void startPolling(InAppWebViewController c) {
    // 5 秒一次：站点有 Cloudflare 风控，2 秒一次的高频请求容易被判定为爬虫
    String? lastSnapshot;
    var failedChecks = 0;
    pollTimer = Timer.periodic(const Duration(seconds: 5), (t) async {
      if (completer.isCompleted) {
        t.cancel();
        return;
      }
      try {
        // 读 WebView 的 cookie 是本地操作，不会给站点带来请求
        final cookies = await c.getCookies("$base/") ?? {};
        final snapshot = _cookieSnapshot(cookies);
        final changed = snapshot != lastSnapshot;
        // cookie 没变就不再打扰服务器；只有上一次校验失败（网络抖动）时补试两次
        if (!changed && failedChecks >= 2) return;
        lastSnapshot = snapshot;
        if (!await syncCookies(cookies)) return;
        if (completer.isCompleted) return;
        // 需要登录才能访问的页面，未登录时会被重定向到 users-login
        var res = await HtmangaNetwork()
            .get("$base/users-addfav-id-210814.html", cache: false);
        if (res.error) {
          failedChecks = changed ? 1 : failedChecks + 1;
          return;
        }
        var name = await fetchUserName(c);
        if (completer.isCompleted) return;
        finish(name);
        if (App.canPop) App.globalBack();
      } catch (_) {
        // 单次请求失败不影响，继续等用户完成登录
      }
    });
  }

  var route = App.globalTo(
    () => AppWebview(
      initialUrl: "$base/users-login.html",
      singlePage: true,
      onStarted: startPolling,
    ),
  );

  // 用户自己返回/关掉网页时，结束等待，避免 Future 一直挂着
  route.whenComplete(stopPolling);
  route.then((_) => finish(null));

  return completer.future;
}

/// 把 cookie 表压成一个可比较的字符串，用来判断登录状态是否发生了变化
String _cookieSnapshot(Map<String, String> cookies) {
  final items = cookies.entries.map((e) => "${e.key}=${e.value}").toList()
    ..sort();
  return items.join(";");
}
