import 'dart:async';
import 'dart:io' as io;

import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/nhentai_network/nhentai_main_network.dart';
import 'package:pica_comic/pages/webview.dart';
import 'package:pica_comic/tools/translations.dart';

import 'login_flow.dart';

/// 打开 nhentai 的登录页, 等它把会话交出来。
///
/// 站点换成前端渲染后, 登录令牌可能只存在 localStorage 里, 光读 cookie 会
/// 一直判定"没登录"。这里同时读 cookie 和浏览器存储, 两边拼一下再看有没有
/// sessionid / access_token。
void nhLogin(void Function() onFinished) async {
  var finished = false;
  Timer? timer;
  Future<void> Function()? probe;

  void stop() {
    timer?.cancel();
    timer = null;
  }

  void done() {
    if (finished) return;
    finished = true;
    stop();
    onFinished();
  }

  /// 拿到会话就落盘并关闭登录窗口
  Future<void> persist(Map<String, String> cookies, String? ua) async {
    if (!hasNhentaiSession(cookies)) return;
    if (ua != null && ua.isNotEmpty) {
      appdata.implicitData[3] = ua;
      appdata.writeImplicitData();
    }
    final persistable = <io.Cookie>[
      for (final entry in cookies.entries)
        if (entry.value.isNotEmpty && entry.key != 'cf_clearance')
          io.Cookie(entry.key, entry.value)
            ..domain = '.nhentai.net'
            ..path = '/',
    ];
    NhentaiNetwork().cookieJar!.saveFromResponse(
        Uri.parse(NhentaiNetwork().baseUrl), persistable);
    NhentaiNetwork().logged = true;
    done();
    App.globalBack();
  }

  Future<void> mergeAndPersist(
      Map<String, String> cookies, dynamic storage, String? ua) async {
    if (finished) return;
    final merged = Map<String, String>.from(cookies);
    final saved = decodeNhentaiAuthStorage(storage);
    // cookie 优先, 只从存储里补缺失的登录用键
    for (final name in nhentaiAuthCookieNames) {
      if ((merged[name]?.isEmpty ?? true) && (saved[name]?.isNotEmpty ?? false)) {
        merged[name] = saved[name]!;
      }
    }
    try {
      await persist(merged, ua);
    } catch (e) {
      LogManager.addLog(LogLevel.warning, 'nhentai login',
          'persist failed: ${e.runtimeType}');
    }
  }

  try {
    if (App.isDesktop && await DesktopWebview.isAvailable()) {
      late DesktopWebview webview;
      Future<void> check() async {
        if (finished) return;
        try {
          final cookies =
              await webview.getCookies('${NhentaiNetwork().baseUrl}/');
          dynamic storage;
          try {
            storage = await webview.evaluateJavascript(nhentaiAuthStorageScript);
          } catch (_) {
            storage = null;
          }
          await mergeAndPersist(cookies, storage, webview.userAgent);
        } catch (e) {
          // 页面还没就绪时取不到, 下一轮再试
        }
      }

      webview = DesktopWebview(
        initialUrl: '${NhentaiNetwork().baseUrl}/login/?next=/',
        onNavigation: (url, _) {
          if (!url.contains('/login')) check();
        },
        onTitleChange: (_, __) => check(),
        onClose: stop,
      );
      timer = Timer.periodic(const Duration(milliseconds: 800), (_) => check());
      webview.open();
    } else if (App.isMobile) {
      App.globalTo(() => AppWebview(
            initialUrl: '${NhentaiNetwork().baseUrl}/login/?next=/',
            singlePage: true,
            onStarted: (controller) {
              Future<void> check() async {
                if (finished) return;
                try {
                  final cookies = await controller
                          .getCookies('${NhentaiNetwork().baseUrl}/') ??
                      {};
                  dynamic storage;
                  try {
                    storage = await controller
                        .evaluateJavascript(source: nhentaiAuthStorageScript);
                  } catch (_) {
                    storage = null;
                  }
                  await mergeAndPersist(
                      cookies, storage, await controller.getUA());
                } catch (e) {
                  // 页面还在加载, 下一轮再试
                }
              }

              probe = check;
              timer = Timer.periodic(
                  const Duration(milliseconds: 800), (_) => check());
              check();
            },
            onNavigation: (url) {
              if (!url.contains('/login')) probe?.call();
              return false;
            },
            onTitleChange: (title, controller) {
              if (!title.contains('Login') && !title.contains('Register')) {
                probe?.call();
              }
            },
          ));
    } else {
      stop();
      showToast(message: "当前设备不支持".tl);
    }
  } catch (e) {
    stop();
    LogManager.addLog(
        LogLevel.warning, 'nhentai login', 'open failed: ${e.runtimeType}');
  }
}
