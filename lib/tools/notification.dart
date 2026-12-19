import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:pica_comic/pages/downloading_page.dart';
import 'package:pica_comic/pages/settings/settings_page.dart';
import '../foundation/app.dart';

class Notifications {
  FlutterLocalNotificationsPlugin? flutterLocalNotificationsPlugin;
  final progressId = 72382;

  /// 备份（导入/导出）的通知 id。与下载进度、普通提示分开，
  /// 免得打包 15GB 的通知把正在下载的进度条顶掉。
  /// 进度和结果复用这一个槽位：结束时直接覆盖，不用先 cancel。
  static const int backupProgressId = 74001;

  /// 每日签到结果的通知 id。
  static const int checkInResultId = 74003;

  Future<bool?> requestPermission() async {
    try {
      if (App.isAndroid) {
        return await flutterLocalNotificationsPlugin!
            .resolvePlatformSpecificImplementation<
                AndroidFlutterLocalNotificationsPlugin>()!
            .requestNotificationsPermission();
      } else if (App.isIOS) {
        return await flutterLocalNotificationsPlugin
            ?.resolvePlatformSpecificImplementation<
                IOSFlutterLocalNotificationsPlugin>()
            ?.requestPermissions(
              alert: true,
              badge: true,
              sound: true,
            );
      }
      return true;
    } catch (e) {
      return false;
    }
  }

  Future<void> init() async {
    if (!(App.isAndroid || App.isIOS)) return;
    flutterLocalNotificationsPlugin = FlutterLocalNotificationsPlugin();
    const AndroidInitializationSettings initializationSettingsAndroid =
        AndroidInitializationSettings('@drawable/notification');
    final DarwinInitializationSettings initializationSettingsDarwin =
        DarwinInitializationSettings(
            onDidReceiveLocalNotification: onDidReceiveLocalNotification);
    InitializationSettings initializationSettings = InitializationSettings(
      android: initializationSettingsAndroid,
      iOS: initializationSettingsDarwin,
    );
    await flutterLocalNotificationsPlugin!.initialize(initializationSettings,
        onDidReceiveNotificationResponse: onDidReceiveNotificationResponse);
  }

  void onDidReceiveNotificationResponse(
      NotificationResponse notificationResponse) async {
    if (!(App.isAndroid || App.isIOS)) return;
    final String? payload = notificationResponse.payload;
    if (payload == "backup") {
      // 点备份通知回到设置页，用户能直接看结果/再导一次
      SettingsPage.open();
      return;
    }
    if (payload == "checkin") {
      return;
    }
    if (payload != "item y") {
      App.globalTo(() => const DownloadingPage());
    }
  }

  void onDidReceiveLocalNotification(
      int id, String? title, String? body, String? payload) async {
    if (payload != "item y") {
      App.globalTo(() => const DownloadingPage());
    }
  }

  void sendProgressNotification(
      int progress, int total, String title, String content) async {
    if (!(App.isAndroid || App.isIOS)) return;
    AndroidNotificationDetails androidNotificationDetails =
        AndroidNotificationDetails('download', '下载漫画'.tl,
            channelDescription: '显示下载进度'.tl,
            importance: Importance.low,
            priority: Priority.low,
            showProgress: true,
            maxProgress: total,
            progress: progress,
            ongoing: true,
            onlyAlertOnce: true,
            autoCancel: false);
    DarwinNotificationDetails ios = const DarwinNotificationDetails(
        presentSound: false, presentAlert: false, presentBadge: false,
        presentBanner: false);
    NotificationDetails notificationDetails =
        NotificationDetails(android: androidNotificationDetails, iOS: ios);
    await flutterLocalNotificationsPlugin!.show(
        progressId, title, content, notificationDetails,
        payload: 'item x');
  }

  void endProgress() async {
    if (!(App.isAndroid || App.isIOS)) return;
    await flutterLocalNotificationsPlugin!.cancel(progressId);
  }

  void cancelAll() async {
    if (!(App.isAndroid || App.isIOS)) return;
    try {
      await flutterLocalNotificationsPlugin!.cancelAll();
    } catch (e) {
      // ignore
    }
  }

  void sendNotification(String title, String content) async {
    if (!(App.isAndroid || App.isIOS)) return;
    AndroidNotificationDetails androidNotificationDetails =
        const AndroidNotificationDetails(
      'PicaComic',
      'notification',
      channelDescription: 'notification',
      importance: Importance.max,
      priority: Priority.max,
    );
    DarwinNotificationDetails ios = const DarwinNotificationDetails();
    NotificationDetails notificationDetails =
        NotificationDetails(android: androidNotificationDetails, iOS: ios);
    await flutterLocalNotificationsPlugin!
        .show(1145140, title, content, notificationDetails, payload: 'item x');
  }

  void sendUnimportantNotification(String title, String content) async {
    if (!(App.isAndroid || App.isIOS)) return;
    AndroidNotificationDetails androidNotificationDetails =
        const AndroidNotificationDetails(
      'punchIN',
      '打卡',
      channelDescription: '打卡',
      importance: Importance.low,
      priority: Priority.low,
    );

    DarwinNotificationDetails ios = const DarwinNotificationDetails(
        presentAlert: false, presentSound: false, presentBadge: false);

    NotificationDetails notificationDetails =
        NotificationDetails(android: androidNotificationDetails, iOS: ios);
    await flutterLocalNotificationsPlugin!
        .show(51515568, title, content, notificationDetails, payload: 'item y');
  }

  /// 备份进度通知：导入/导出动辄几分钟到几十分钟，用户切出去以后
  /// 至少还能在通知栏看到进展。[progress]/[total] 为 null 时显示不确定进度。
  ///
  /// 全程静默、只响一次（onlyAlertOnce），避免每 500ms 刷一次把手机震麻。
  Future<void> showBackupProgress({
    required String title,
    required String content,
    int? progress,
    int? total,
  }) async {
    if (!(App.isAndroid || App.isIOS)) return;
    final plugin = flutterLocalNotificationsPlugin;
    if (plugin == null) return;
    final hasBar = progress != null && total != null && total! > 0;
    var value = hasBar ? progress! : 0;
    // 插件 Android 侧把 progress / maxProgress 按 java.lang.Integer 读，
    // 超过 int32（例如 15GB 的字节数）会抛 ClassCastException 且整条通知不更新。
    const maxInt32 = 0x7fffffff;
    var max = hasBar ? total! : 0;
    if (max > maxInt32) {
      value = (value * maxInt32 / max).round();
      max = maxInt32;
    }
    if (hasBar) {
      if (value < 0) value = 0;
      if (value > max) value = max;
    }
    final androidNotificationDetails = AndroidNotificationDetails(
      'backup',
      '备份与恢复'.tl,
      channelDescription: '导入/导出用户数据的进度与结果'.tl,
      importance: Importance.defaultImportance,
      priority: Priority.defaultPriority,
      showProgress: true,
      indeterminate: !hasBar,
      maxProgress: hasBar ? max : 0,
      progress: value,
      ongoing: true,
      onlyAlertOnce: true,
      silent: true,
      autoCancel: false,
      styleInformation: BigTextStyleInformation(content),
    );
    final ios = const DarwinNotificationDetails(
        presentAlert: false, presentSound: false, presentBadge: false);
    try {
      await plugin.show(
        backupProgressId,
        title,
        content,
        NotificationDetails(android: androidNotificationDetails, iOS: ios),
        payload: 'backup',
      );
    } catch (_) {
      // 通知失败不能影响备份本身
    }
  }

  /// 撤掉备份进度条（用户取消、或还没生成结果时用）。
  Future<void> cancelBackupProgress() async {
    if (!(App.isAndroid || App.isIOS)) return;
    try {
      await flutterLocalNotificationsPlugin?.cancel(backupProgressId);
    } catch (_) {}
  }

  /// 备份结果通知：成功/失败都留一条可点的记录，点开回到设置页。
  ///
  /// 复用进度通知的 id：插件在 release 混淆后 `cancel()` 会抛
  /// "Missing type parameter"（gson TypeToken 被裁剪），直接覆盖更稳，
  /// 也避免"进度条已撤、结果还没出来"的空档。
  Future<void> showBackupResult({
    required String title,
    required String content,
    bool success = true,
  }) async {
    if (!(App.isAndroid || App.isIOS)) return;
    final plugin = flutterLocalNotificationsPlugin;
    if (plugin == null) return;
    final androidNotificationDetails = AndroidNotificationDetails(
      'backup',
      '备份与恢复'.tl,
      channelDescription: '导入/导出用户数据的进度与结果'.tl,
      importance: Importance.defaultImportance,
      priority: Priority.defaultPriority,
      autoCancel: true,
      styleInformation: BigTextStyleInformation(content),
    );
    final ios = DarwinNotificationDetails(
        presentAlert: true, presentSound: success, presentBadge: false);
    try {
      await plugin.show(
        backupProgressId,
        title,
        content,
        NotificationDetails(android: androidNotificationDetails, iOS: ios),
        payload: 'backup',
      );
    } catch (_) {}
  }

  /// 每日签到结果。后台任务跑完时用户通常不在应用里，
  /// 之前那条走的是 low 重要度通道，连横幅都不弹，等于没提示。
  ///
  /// [platform] 是账号所属平台（PicACG / 禁漫天堂 …）。同时登录多个站点时
  /// 光一条「签到成功」分不清是谁，标题里带上平台；它同时决定通知槽位，
  /// 不同平台各占一条，不会互相覆盖。
  /// [account] 是账号名，能拿到就放在正文第一行。
  Future<void> showCheckInResult({
    required bool success,
    String? detail,
    String? platform,
    String? account,
  }) async {
    if (!(App.isAndroid || App.isIOS)) return;
    var plugin = flutterLocalNotificationsPlugin;
    if (plugin == null) {
      // 启动时的自动登录可能早于 MyApp.initState 里的 init()，这里补一次
      await init();
      plugin = flutterLocalNotificationsPlugin;
    }
    if (plugin == null) return;
    final baseTitle = success ? "签到成功".tl : "签到失败".tl;
    final title = (platform == null || platform.isEmpty)
        ? baseTitle
        : "$baseTitle · $platform";
    final body = <String>[];
    if (account != null && account.trim().isNotEmpty) {
      body.add("${"账号".tl}: ${account.trim()}");
    }
    body.add((detail == null || detail.isEmpty)
        ? (success ? "今日签到已完成".tl : "请打开应用检查登录状态".tl)
        : detail);
    final content = body.join("\n");
    final androidNotificationDetails = AndroidNotificationDetails(
      'checkin',
      '每日签到'.tl,
      channelDescription: '每日自动签到的结果'.tl,
      importance: Importance.defaultImportance,
      priority: Priority.defaultPriority,
      autoCancel: true,
      styleInformation: BigTextStyleInformation(content),
    );
    final ios = DarwinNotificationDetails(
        presentAlert: true, presentSound: success, presentBadge: false);
    try {
      await plugin.show(
        checkInIdFor(platform),
        title,
        content,
        NotificationDetails(android: androidNotificationDetails, iOS: ios),
        payload: 'checkin',
      );
    } catch (_) {}
  }

  /// 同一平台复用同一条通知，不同平台各自一条。
  ///
  /// 已知平台用固定槽位：之前两个平台各算一次 hash，PicACG 和禁漫天堂正好
  /// 撞在同一条上，后签到的那个把前一条覆盖掉。固定槽位也不会随 Dart
  /// 版本变 hash 而漂移。
  static const Map<String, int> _checkInSlots = <String, int>{
    "PicACG": 1,
    "禁漫天堂": 2,
  };

  static int checkInIdFor(String? platform) {
    if (platform == null || platform.isEmpty) {
      return checkInResultId;
    }
    final fixed = _checkInSlots[platform];
    if (fixed != null) {
      return checkInResultId + fixed;
    }
    var h = 0;
    for (final c in platform.codeUnits) {
      h = (h * 31 + c) & 0x7fffffff;
    }
    return checkInResultId + 10 + h % 40;
  }
}
