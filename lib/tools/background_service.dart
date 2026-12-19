import 'dart:ui';
import 'package:flutter/cupertino.dart';
import 'package:pica_comic/comic_source/built_in/picacg.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:workmanager/workmanager.dart';
import '../base.dart';
import '../network/picacg_network/methods.dart';
import 'notification.dart';

/// 后台任务跑在独立 isolate 里，日志页（内存里那份）看不到，
/// 所以除了写日志文件，同时打一行到控制台，方便 release 版用 adb 排查。
void _logCheckIn(String message) {
  LogManager.addLog(LogLevel.info, "CheckIn", "PicACG: $message");
  // ignore: avoid_print
  print("CheckIn: PicACG: $message");
}

@pragma('vm:entry-point')
void onStart() {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  Workmanager().executeTask((taskName, inputData) async {
    try {
      await App.init();
      appdata = Appdata();
      await appdata.readData();
      // 后台 isolate 里没跑过 ComicSource.init()，picacg.data 是空的；
      // 少了这一步 token 永远是 ""，签到会被当成"未登录"直接跳过。
      await picacg.loadData();
      var notifications = Notifications();
      await notifications.init();
      if (picacg.data['token'] == "") {
        _logCheckIn("未登录，跳过");
        return true;
      }
      var userInfo = await network.getProfile(false);
      if (userInfo.error) {
        // 登录态失效时以前是静默 return，用户永远不知道签到没签上
        _logCheckIn("获取账号信息失败: ${userInfo.errorMessageWithoutNull}");
        notifications.showCheckInResult(
            success: false,
            platform: "PicACG",
            detail: userInfo.errorMessageWithoutNull);
        return true;
      }
      // 同时登录多个站点时，「签到成功」看不出是谁，通知里带上平台和账号
      final account = userInfo.data.name;
      if (userInfo.data.isPunched == false) {
        var res = await network.punchIn();
        if (res) {
          _logCheckIn("签到成功");
          notifications.showCheckInResult(
              success: true,
              platform: "PicACG",
              account: account,
              detail: "自动签到完成 +10 exp");
          return true;
        }
        _logCheckIn("签到接口返回失败");
        notifications.showCheckInResult(
            success: false,
            platform: "PicACG",
            account: account,
            detail: "自动签到没有成功，可打开应用手动签到");
      } else {
        // 今天已经签过了：不打扰
        _logCheckIn("今天已签到，跳过");
      }
      return true;
    } catch (e, s) {
      _logCheckIn("任务异常: $e");
      LogManager.addLog(LogLevel.error, "CheckIn", "PicACG failed: $e\n$s");
      return false;
    }
  });
}

void runBackgroundService() async {
  await Workmanager().cancelAll();
  await Workmanager().registerPeriodicTask(
    "Piacg PunchIn",
    "打卡",
    frequency: const Duration(minutes: 1440),
    constraints: Constraints(networkType: NetworkType.connected),
  );
}

void cancelBackgroundService() async {
  await Workmanager().cancelAll();
}
