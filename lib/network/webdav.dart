import 'dart:math';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/tools/extensions.dart';
import 'package:pica_comic/tools/io_tools.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:webdav_client/webdav_client.dart';

import '../base.dart';

Future<bool> _retryZone(Future<bool> Function() fn) async {
  int time = 1;
  while (time < 1 << 3) {
    var res = await fn();
    if (res) {
      return true;
    }
    await Future.delayed(Duration(seconds: time));
    time *= 2;
  }
  return false;
}

class Webdav {
  static bool _isOperating = false;

  static bool _haveWaitingTask = false;

  /// 批量导入期间置 true：逐条写入不再触发云端同步。
  /// 同步一次会先把整包导出（GB 级要几分钟）再上传，导入时被逐条触发是灾难。
  static bool muted = false;

  /// Sync current data to webdav server. Return true if success.
  static Future<bool> uploadData([String? config]) async {
    if (muted) {
      return true;
    }
    if (_haveWaitingTask) {
      return true;
    }
    if (_isOperating) {
      _haveWaitingTask = true;
      while (_isOperating) {
        await Future.delayed(const Duration(milliseconds: 100));
      }
    }
    _haveWaitingTask = false;
    _isOperating = true;
    appdata.settings[46] =
        (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
    appdata.updateSettings(false);
    config ??= appdata.settings[45];
    var configs = config.split(';');
    if (configs.length != 4 || configs.elementAtOrNull(0) == "") {
      _isOperating = false;
      return true;
    }
    if (!configs[3].endsWith('/') && !configs[3].endsWith('\\')) {
      configs[3] += '/';
    }
    LogManager.addLog(LogLevel.info, "network", "Uploading Data");
    var client = newClient(
      configs[0],
      user: configs[1],
      password: configs[2],
      debug: false,
    );
    client.setHeaders({'content-type': 'text/plain'});
    try {
      var files = await client.readDir(configs[3]);
      for (var file in files) {
        var name = file.name;
        if (name != null) {
          var version = name.split(".").first;
          if (version.isNum) {
            var days = int.parse(version) ~/ 86400;
            var currentDays =
                DateTime.now().millisecondsSinceEpoch ~/ 1000 ~/ 86400;
            if (currentDays == days && file.path != null) {
              client.remove(file.path!);
              break;
            }
          }
        }
      }
      // TEMP(perf): 同步会先整包导出再上传，导入过程中被误触发会平白多花几分钟，
      // 这里把两段耗时记下来（长期保留也无害）。测完可删掉 Export 那行。
      final exportWatch = Stopwatch()..start();
      final exported = await exportDataToFile(
        false,
        "${App.cachePath}/userdata.picadata",
        categories: UserDataCategory.webdavSyncCategories,
      );
      final exportMs = exportWatch.elapsedMilliseconds;
      await client.writeFromFile(
          exported, "${configs[3]}${appdata.settings[46]}.picadata");
      exportWatch.stop();
      LogManager.addLog(
          LogLevel.info,
          "Perf/Webdav",
          "导出 $exportMs ms, 上传 ${exportWatch.elapsedMilliseconds - exportMs} ms");
    } catch (e, s) {
      LogManager.addLog(LogLevel.error, "Sync",
          "Failed to upload data to webdav server.\n$e\n$s");
      _isOperating = false;
      return false;
    }
    _isOperating = false;
    return true;
  }

  static Future<bool> downloadData(
      [String? config,
      void Function(ImportProgress progress)? onProgress]) async {
    _isOperating = true;
    bool force = config != null;
    try {
      config ??= appdata.settings[45];
      var configs = config.split(';');
      if (configs.length != 4 || configs.elementAtOrNull(0) == "") {
        return true;
      }
      if (!configs[3].endsWith('/') && !configs[3].endsWith('\\')) {
        configs[3] += '/';
      }
      LogManager.addLog(LogLevel.info, "network", "Downloading Data");
      var client = newClient(
        configs[0],
        user: configs[1],
        password: configs[2],
        debug: false,
      );
      client.setConnectTimeout(8000);
      try {
        var files = await client.readDir(configs[3]);
        int? maxVersion;
        for (var file in files) {
          var name = file.name;
          if (name != null) {
            var version = name.split(".").first;
            if (version.isNum) {
              maxVersion = max(maxVersion ?? 0, int.parse(version));
            }
          }
        }

        if (!force && maxVersion.toString() == appdata.settings[46]) {
          LogManager.addLog(LogLevel.info, "Sync",
              "No updated version of data.\nStop downloading data.");
          return true;
        }

        final fileName =
            maxVersion != null ? "$maxVersion.picadata" : "picadata";

        var cachePath = (await getApplicationCacheDirectory()).path;
        await client.read2File("${configs[3]}$fileName", "$cachePath/picadata");
        var res = await importData("$cachePath/picadata", onProgress, null, true);
        return res;
      } catch (e, s) {
        LogManager.addLog(LogLevel.error, "Sync",
            "Failed to download data from webdav server.\n$e\n$s");
        return false;
      }
    } finally {
      _isOperating = false;
    }
  }

  static void syncData() async {
    var configs = appdata.settings[45].split(';');
    if (configs.length != 4 || configs.elementAtOrNull(0) == "") {
      return;
    }
    var controller = showLoadingDialog(
      App.globalContext!,
      barrierDismissible: false,
      allowCancel: true,
      message: "同步数据中".tl,
      cancelButtonText: "隐藏".tl,
    );
    var res = await _retryZone(() => Webdav.downloadData(null, (progress) {
          final fraction = progress.fraction;
          controller.setProgress(fraction);
          controller.setMessage(fraction == null
              ? progress.stage.label.tl
              : "${progress.stage.label.tl} ${(fraction * 100).round()}%");
        }));
    await Future.delayed(const Duration(milliseconds: 50));
    if (!res) {
      controller.close();
      appdata.settings[45] = "${appdata.settings[45]};0";
      showToast(
        message: "下载数据失败, 已禁用同步".tl,
        trailing: Button.icon(
          onPressed: () {
            appdata.settings[45] = configs.join(';');
            syncData();
          },
          icon: const Icon(Icons.refresh),
        ),
      );
    } else {
      controller.close();
    }
  }
}
