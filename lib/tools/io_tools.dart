import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart' hide ZipFile, ZLibDecoder;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_file_dialog/flutter_file_dialog.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/cache_manager.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/page_translation/page_translation_service.dart';
import 'package:pica_comic/foundation/page_translation/translation_backup.dart';
import 'package:pica_comic/foundation/page_translation/translation_settings.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/webdav.dart';
import 'package:pica_comic/tools/file_move_pool.dart';
import 'package:pica_comic/tools/io_extensions.dart';
import 'package:pica_comic/tools/keep_screen_on.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:pica_comic/tools/user_data_categories.dart';
import 'package:pica_comic/tools/zip_stream.dart';
import 'package:pica_comic/tools/zip_writer.dart';
import 'package:zip_flutter/zip_flutter.dart';

import '../foundation/app.dart';

export 'package:pica_comic/tools/user_data_categories.dart';

Future<double> getFolderSize(Directory path) async {
  double total = 0;
  for (var f in path.listSync(recursive: true)) {
    if (FileSystemEntity.typeSync(f.path) == FileSystemEntityType.file) {
      total += File(f.path).lengthSync() / 1024 / 1024;
    }
  }
  return total;
}

Future<bool> exportComic(String id, String name,
    [List<String>? epNames]) async {
  try {
    name = sanitizeFileName(name);
    var data = ExportComicData(
      id,
      downloadManager.path!,
      name,
      epNames,
      downloadManager.getDirectory(id),
    );
    var res = await compute(runningExportComic, data);
    if (!res) {
      return false;
    }

    if (App.isMobile) {
      var params =
          SaveFileDialogParams(sourceFilePath: '${data.path}$pathSep$name.zip');
      await FlutterFileDialog.saveFile(params: params);
    } else {
      final FileSaveLocation? result =
          await getSaveLocation(suggestedName: '$name.zip');

      if (result != null) {
        const String mimeType = 'application/zip';
        final XFile textFile =
            XFile('${data.path}$pathSep$name.zip', mimeType: mimeType);
        await textFile.saveTo(result.path);
      }
    }

    var file = File('${data.path}$pathSep$name.zip');
    file.delete();
    return true;
  } catch (e) {
    return false;
  }
}

Future<bool> exportComics(List<DownloadedItem> comics) async {
  try {
    var exportDatas = <ExportComicData>[];
    for (var comic in comics) {
      var id = comic.id;
      var name = sanitizeFileName(comic.name);
      var path = downloadManager.path;
      var epNames = comic.eps;
      exportDatas.add(ExportComicData(
        id,
        path!,
        name,
        epNames,
        downloadManager.getDirectory(id),
      ));
    }
    await Isolate.run(() => runningExportComics(exportDatas));
    if (App.isMobile) {
      var params = SaveFileDialogParams(
          sourceFilePath: '${downloadManager.path}/comics.zip');
      await FlutterFileDialog.saveFile(params: params);
    } else {
      final FileSaveLocation? result =
          await getSaveLocation(suggestedName: 'comics.zip');

      if (result != null) {
        const String mimeType = 'application/zip';
        final XFile textFile =
            XFile('${downloadManager.path}/comics.zip', mimeType: mimeType);
        await textFile.saveTo(result.path);
      }
    }
    var file = File('${downloadManager.path}/comics.zip');
    if (file.existsSync()) {
      file.delete();
    }
    return true;
  } catch (e) {
    return false;
  }
}

Future<bool> exportPdf(String pdfPath) async {
  try {
    if (App.isMobile) {
      var params = SaveFileDialogParams(sourceFilePath: pdfPath);
      await FlutterFileDialog.saveFile(params: params);
    } else {
      final FileSaveLocation? result = await getSaveLocation(
        suggestedName: File(pdfPath).name,
        acceptedTypeGroups: [const XTypeGroup(label: 'pdf', extensions: ['pdf'])],
      );

      if (result != null) {
        const String mimeType = 'application/pdf';
        final XFile textFile = XFile(pdfPath, mimeType: mimeType);
        await textFile.saveTo(result.path);
      }
    }
    if (File(pdfPath).existsSync()) {
      File(pdfPath).delete();
    }
    return true;
  } catch (e) {
    return false;
  }
}

class ExportComicData {
  String id;
  String path;
  String name;
  String directory;
  List<String>? epNames;

  ExportComicData(this.id, this.path, this.name, this.epNames, this.directory);
}

Future<bool> runningExportComic(ExportComicData data) async {
  final fileName = '${data.path}/${data.name}.zip';
  try {
    final path = Directory("${data.path}/${data.directory}");
    var zipFile = ZipFile.open(fileName);
    String? currentDirName;

    void walk(String path) {
      for (var entry in Directory(path).listSync()) {
        if (entry is Directory) {
          var index = int.parse(entry.name) - 1;
          currentDirName = sanitizeFileName(
              data.epNames?.elementAtOrNull(index) ?? "Chapter ${index + 1}");
          walk(entry.path);
        } else {
          var filePathInZip = sanitizeFileName(data.name);
          if (currentDirName != null) {
            filePathInZip += "/$currentDirName";
          }
          filePathInZip += "/${entry.name}";
          zipFile.addFile(filePathInZip, entry.path);
        }
      }
    }

    walk(path.path);
    zipFile.close();
    return true;
  } catch (e, s) {
    LogManager.addLog(LogLevel.error, "IO", "$e\n$s");
    return false;
  }
}

Future<bool> runningExportComics(List<ExportComicData> datas) async {
  try {
    var result = "${datas.first.path}/comics.zip";
    if (File(result).existsSync()) {
      File(result).deleteSync();
    }
    var zipFile = ZipFile.open(result);
    for (var data in datas) {
      final directory = Directory('${data.path}/${data.directory}');

      String? currentDirName;

      void walk(String path) {
        for (var entry in Directory(path).listSync()) {
          if (entry is Directory) {
            var index = int.parse(entry.name) - 1;
            currentDirName = sanitizeFileName(
                data.epNames?.elementAtOrNull(index) ?? "Chapter ${index + 1}");
            walk(entry.path);
          } else {
            var filePathInZip = sanitizeFileName(data.name);
            if (currentDirName != null) {
              filePathInZip += "/$currentDirName";
            }
            filePathInZip += "/${entry.name}";
            zipFile.addFile(filePathInZip, entry.path);
          }
        }
      }

      walk(directory.path);
    }
    zipFile.close();
    return true;
  } catch (e, s) {
    LogManager.addLog(LogLevel.error, "IO", "$e\n$s");
    return false;
  }
}

Future<void> eraseCache() async {
  return CacheManager().clear();
}

/// Copies the contents of [source] into [destination]; names in [skip] are
/// left out at the top level.
Future<void> copyDirectory(Directory source, Directory destination,
    {Set<String> skip = const {}}) async {
  try {
    List<FileSystemEntity> contents = source.listSync();
    for (FileSystemEntity content in contents) {
      if (skip.contains(content.name)) continue;
      String newPath = destination.path + Platform.pathSeparator + content.name;

      if (content is File) {
        content.copySync(newPath);
      } else if (content is Directory) {
        Directory newDirectory = Directory(newPath);
        newDirectory.createSync(recursive: true);
        await copyDirectory(content.absolute, newDirectory.absolute);
      }
    }
  } catch (e, s) {
    LogManager.addLog(LogLevel.error, "IO", "$e\n$s");
    rethrow;
  }
}

/// move all files and directories from source to destination
Future<void> moveDirectory(Directory source, Directory destination) async {
  try {
    source = source.absolute;
    destination = destination.absolute;
    List<FileSystemEntity> contents = source.listSync();
    for (FileSystemEntity content in contents) {
      if (content is File) {
        await content
            .rename(destination.path + Platform.pathSeparator + content.name);
      } else if (content is Directory) {
        Directory newDirectory =
            Directory(destination.path + Platform.pathSeparator + content.name);
        newDirectory.createSync(recursive: true);
        await moveDirectory(content, newDirectory);
      }
    }
    await source.deleteIgnoreError(recursive: true);
  } catch (e, s) {
    LogManager.addLog(LogLevel.error, "IO", "$e\n$s");
    rethrow;
  }
}

///检查下载目录是否可用, 不可用则重置
Future<void> checkDownloadPath() async {
  var path = appdata.settings[22];
  if (path != "") {
    var directory = Directory(path);
    if (!directory.existsSync()) {
      appdata.settings[22] = "";
      appdata.updateSettings();
    }
  }
}

/// 导出时收集到的一个待打包条目。
class _ExportEntry {
  const _ExportEntry(this.name, this.path, this.size);

  /// zip 内的路径, 统一用 `/` 分隔
  final String name;

  /// 源文件绝对路径
  final String path;

  /// 文件字节数, 遍历时取, 用于调度 (LPT) 和统计
  final int size;
}

/// 打包并发度: 4 线程是实测的甜点.
///
/// 8 核机器上 t8 只比 t4 快 15%, 但效率掉到 54% —— 小核参与 deflate 反而
/// 拖长了大核上的关键路径, 还多占一倍内存 (每个线程会把整个文件读进内存)。
int _exportThreads(int fileCount) {
  final cores = Platform.numberOfProcessors;
  var threads = cores >= 4 ? 4 : 2;
  if (threads > fileCount) {
    threads = fileCount;
  }
  return threads < 1 ? 1 : threads;
}

/// 打包导出, 同时统计耗时构成.
///
/// 返回 null 表示成功(统计信息写进返回的 Map 由调用方记录), 返回 String
/// 表示失败原因. 不能直接用对象当返回值: 这个函数跑在 `compute` 的 isolate
/// 里, 只能传可序列化的 Map.
///
/// [ioMode]: 0-自动, 1-只用单线程, 2-强制并行. 自动模式下备份太小就不折腾,
/// 开线程的固定开销比省下来的那几秒还多.
Future<Object?> _exportData(
  String path,
  String? appdataString,
  String? downloadPath,
  String outPath,
  int ioMode,
  List<String>? categoryNames,
  List<String> extraFiles,
) async {
  final wall = Stopwatch()..start();
  final sw = Stopwatch();
  final items = <_ExportEntry>[];
  final written = <UserDataCategory>{};
  final selected = categoryNames == null
      ? null
      : {
          for (final name in categoryNames)
            if (UserDataCategory.fromName(name) case final c?) c,
        };
  bool wants(UserDataCategory c) => selected == null || selected.contains(c);
  var walkMicros = 0;
  var packMicros = 0;
  String? error;

  void collect(String name, File file) {
    int size;
    try {
      size = file.lengthSync();
    } catch (_) {
      size = 0;
    }
    items.add(_ExportEntry(name, file.path, size));
  }

  // ---- 1. 先只遍历文件系统, 不写包 ----
  // 原来的做法是边遍历边 addFile。必须先收集再写, 才能按大小决定谁进线程池、
  // 谁单独串行 —— 大文件在 native 侧是整段持锁的, 混进去会把并行变成串行。
  File? manifestFile;
  try {
    if (appdataString != null &&
        (wants(UserDataCategory.settings) ||
            wants(UserDataCategory.syncConfig))) {
      var filePath = "$path${pathSep}appdata";
      var file = File(filePath);
      if (file.existsSync()) {
        file.deleteSync();
      }
      file.createSync();
      file.writeAsStringSync(appdataString);
      collect(file.uri.pathSegments.last, file);
      if (wants(UserDataCategory.settings)) {
        written.add(UserDataCategory.settings);
      }
      if (wants(UserDataCategory.syncConfig)) {
        written.add(UserDataCategory.syncConfig);
      }
    }
    if (wants(UserDataCategory.localFavorites)) {
      var localFavorite = File("$path${pathSep}local_favorite.db");
      if (!localFavorite.existsSync()) {
        localFavorite.createSync();
      }
      collect(localFavorite.name, localFavorite);
      written.add(UserDataCategory.localFavorites);
    }
    if (wants(UserDataCategory.history)) {
      var history = File("$path${pathSep}history.db");
      if (!history.existsSync()) {
        history.createSync();
      }
      collect(history.name, history);
      written.add(UserDataCategory.history);
    }
    if (wants(UserDataCategory.accounts)) {
      final cookies = File("$path/cookies.db");
      if (cookies.existsSync() || selected == null) {
        collect('cookies.db', cookies);
        written.add(UserDataCategory.accounts);
      }
    }
    for (final extra in extraFiles) {
      final f = File(extra);
      if (!f.existsSync()) continue;
      final name = f.name;
      collect(name, f);
      if (name == TranslationBackup.settingsFile) {
        if (wants(UserDataCategory.translationSettings)) {
          written.add(UserDataCategory.translationSettings);
        }
        if (wants(UserDataCategory.translationKeys)) {
          written.add(UserDataCategory.translationKeys);
        }
      } else if (name == TranslationBackup.pagesFile) {
        written.add(UserDataCategory.translatedPages);
      }
    }
    if (wants(UserDataCategory.comicSources)) {
      sw.start();
      final csDir = Directory("$path/comic_source");
      if (csDir.existsSync()) {
        await for (var entry in csDir.list()) {
          if (entry is File) {
            collect('comic_source/${entry.name}', entry);
          }
        }
        written.add(UserDataCategory.comicSources);
      }
      walkMicros += sw.elapsedMicroseconds;
      sw.stop();
      sw.reset();
    }
    if (downloadPath != null && wants(UserDataCategory.downloads)) {
      downloadPath = downloadPath.replaceAll('\\', '/');
      if (downloadPath.endsWith('/')) {
        downloadPath = downloadPath.substring(0, downloadPath.length - 1);
      }
      // 备份包内固定以 download/ 作为顶层目录, 与导入端约定一致.
      // 不能再用“下载目录的上一级”作基准: 下载目录可被设置为 /sdcard/xxx,
      // 那样会生成 xxx/... 的路径, 导入时会被整体塞进 download/ 多套一层.
      final base = downloadPath;
      final out = outPath.replaceAll('\\', '/');
      var addedDownload = false;
      void walk(String path) {
        sw.start();
        final entries = Directory(path).listSync();
        walkMicros += sw.elapsedMicroseconds;
        sw.stop();
        sw.reset();
        for (var entry in entries) {
          if (entry is Directory) {
            walk(entry.path);
          } else {
            final filePath = entry.path.replaceAll('\\', '/');
            // 输出文件恰好位于下载目录内时跳过, 否则会边写边读自身
            if (filePath == out) {
              continue;
            }
            var relative = filePath.substring(base.length);
            if (relative.startsWith('/')) {
              relative = relative.substring(1);
            }
            if (relative.isEmpty) {
              continue;
            }
            collect('download/$relative', entry as File);
            addedDownload = true;
          }
        }
      }

      walk(downloadPath);
      if (addedDownload) {
        written.add(UserDataCategory.downloads);
      }
    }
    manifestFile = File("$outPath.manifest.json");
    manifestFile.writeAsStringSync(jsonEncode(encodeUserDataManifest(written)));
    collect(userDataManifestFile, manifestFile);
  } catch (e) {
    error = e.toString();
  }
  if (error != null) {
    return error;
  }

  // ---- 2. 决定调度方式 ----
  final big = <_ExportEntry>[];
  final small = <_ExportEntry>[];
  var smallBytes = 0;
  for (final e in items) {
    if (e.size == 0 || e.size > ZipWriter.bigEntryBytes) {
      big.add(e);
    } else {
      small.add(e);
      smallBytes += e.size;
    }
  }
  final parallel = switch (ioMode) {
    1 => false,
    2 => small.length > 1,
    _ => small.length >= 200 && smallBytes >= 100 * 1024 * 1024,
  };
  final threads = parallel ? _exportThreads(small.length) : 1;

  // ---- 3. 写包 ----
  var entries = 0;
  var bytes = 0;
  var maxEntryBytes = 0;
  ZipWriter? writer;
  sw.start();
  try {
    writer = ZipWriter.open(outPath);
    if (parallel) {
      // 大于 20MB 的条目在 native 侧整段持锁, 先串行写完再开线程池
      for (final e in big) {
        writer.addFile(e.name, e.path);
        entries++;
      }
      // LPT: 按大小降序轮转分配, 各线程的总字节数尽量相等, 减少长尾
      final order = List<int>.generate(small.length, (i) => i)
        ..sort((a, b) => small[b].size.compareTo(small[a].size));
      final chunks = List.generate(threads, (_) => <List<String>>[]);
      for (var i = 0; i < order.length; i++) {
        final e = small[order[i]];
        chunks[i % threads].add([e.name, e.path]);
      }
      await Future.wait([
        for (final chunk in chunks)
          if (chunk.isNotEmpty) writer.addFilesAsync(chunk),
      ]);
      entries += small.length;
    } else {
      for (final e in items) {
        writer.addFile(e.name, e.path);
        entries++;
      }
    }
  } catch (e) {
    error = e.toString();
  } finally {
    try {
      writer?.close();
    } catch (e) {
      error ??= e.toString();
    }
    packMicros = sw.elapsedMicroseconds;
    sw.stop();
    sw.reset();
    wall.stop();
    try {
      if (manifestFile != null && manifestFile.existsSync()) {
        manifestFile.deleteSync();
      }
    } catch (_) {}
  }
  if (error != null) {
    return error;
  }

  for (final e in items) {
    bytes += e.size;
    if (e.size > maxEntryBytes) {
      maxEntryBytes = e.size;
    }
  }

  final wallMicros = wall.elapsedMicroseconds;
  final otherMicros = wallMicros > packMicros + walkMicros
      ? wallMicros - packMicros - walkMicros
      : 0;
  String ms(int v) => (v / 1000).toStringAsFixed(0);
  String mb(int v) => (v / 1024 / 1024).toStringAsFixed(1);
  final schedule = parallel ? "并行${threads}线程(大文件${big.length})" : "串行";
  return <String, Object?>{
    "entries": entries,
    "bytes": bytes,
    "maxEntry": maxEntryBytes,
    "wall": wallMicros,
    "pack": packMicros,
    "walk": walkMicros,
    "threads": threads,
    "summary": "导出 $entries 文件 ${mb(bytes)}MB(最大单文件 ${mb(maxEntryBytes)}MB)，"
        "总 ${ms(wallMicros)}ms | "
        "打包 ${ms(packMicros)}ms(${wallMicros == 0 ? 0 : (packMicros * 100 / wallMicros).round()}%) "
        "遍历 ${ms(walkMicros)}ms "
        "其它 ${ms(otherMicros)}ms "
        "调度 $schedule",
  };
}

Future<String> exportDataToFile(
  bool includeDownload,
  String outPath, {
  Set<UserDataCategory>? categories,
}) async {
  var path = App.dataPath;
  final extraFiles = <String>[];
  final tempDir = Directory('${App.cachePath}/export_tmp_${DateTime.now().microsecondsSinceEpoch}');
  try {
    final effective = categories ??
        {
          for (final c in UserDataCategory.values)
            if (c != UserDataCategory.downloads || includeDownload) c,
        };
    final includeSync = effective.contains(UserDataCategory.syncConfig);
    final includeSettings = effective.contains(UserDataCategory.settings);
    String? appdataString;
    if (includeSettings || includeSync) {
      final map = appdata.toJson();
      final settings = List<dynamic>.from(map['settings'] as List);
      if (!includeSync) {
        // Keep WebDAV URL/user/password strictly on this device.
        if (settings.length > 45) settings[45] = '';
      }
      map['settings'] = settings;
      appdataString = const JsonEncoder().convert(map);
    }
    if (effective.contains(UserDataCategory.translationSettings) ||
        effective.contains(UserDataCategory.translationKeys) ||
        effective.contains(UserDataCategory.translatedPages)) {
      tempDir.createSync(recursive: true);
      extraFiles.addAll(
        TranslationBackup.write(
          tempDir,
          settings: TranslationSettings.instance,
          store: PageTranslationService.instance.store,
          includeSettings:
              effective.contains(UserDataCategory.translationSettings),
          keys: effective.contains(UserDataCategory.translationKeys),
          pages: effective.contains(UserDataCategory.translatedPages),
        ),
      );
    }
    final downloadPath = (effective.contains(UserDataCategory.downloads) &&
            DownloadManager().unavailablePath == null)
        ? DownloadManager().path
        : null;
    final categoryNames = [for (final c in effective) c.name];
    var res = await compute<List<Object?>, Object?>(
        (message) => _exportData(
              message[0] as String,
              message[1] as String?,
              message[2] as String?,
              message[3] as String,
              message[4] as int,
              (message[5] as List?)?.cast<String>(),
              (message[6] as List).cast<String>(),
            ),
        [
          path,
          appdataString,
          downloadPath,
          outPath,
          appdata.parallelIoMode,
          categoryNames,
          extraFiles,
        ]);

    if (res is String) {
      throw Exception(res);
    }
    if (res is Map) {
      LogManager.addLog(
          LogLevel.info, "Perf/Export", "导出 ${res["summary"]}");
    }
  } catch (e, s) {
    LogManager.addLog(LogLevel.error, "IO", "$e\n$s");
    rethrow;
  } finally {
    await tempDir.deleteIgnoreError(recursive: true);
  }
  return outPath;
}

/// 导出备份的默认文件名: 类别 + 日期, 例如 `PicaComic_全部数据_2026-12-06.picadata`。
///
/// 以前固定叫 `userdata.picadata`, 下载目录里攒几份之后完全分不清哪份是哪天、
/// 含不含下载内容。
String exportFileName(bool includeDownload, {Set<UserDataCategory>? categories}) {
  final now = DateTime.now();
  String two(int v) => v.toString().padLeft(2, "0");
  final hasDownloads =
      categories?.contains(UserDataCategory.downloads) ?? includeDownload;
  final kind = hasDownloads
      ? "全部数据"
      : (categories != null &&
              categories.length != UserDataCategory.defaultExportCategories.length)
          ? "自选数据"
          : "用户数据";
  return "PicaComic_${kind}_${now.year}-${two(now.month)}-${two(now.day)}"
      ".picadata";
}

/// 清掉缓存目录里残留的旧导出包。
///
/// 文件名带上日期后每次导出都会产生新文件, 而保存对话框被取消或复制失败时
/// 缓存文件不会删, 不清理会越攒越多 (GB 级的备份很占空间)。
void _cleanupStaleExports(String keep) {
  try {
    final dir = Directory(App.cachePath);
    if (!dir.existsSync()) {
      return;
    }
    for (final entry in dir.listSync()) {
      if (entry is! File) {
        continue;
      }
      final name = entry.uri.pathSegments.last;
      if (name == keep) {
        continue;
      }
      // 只清带 PicaComic_ 前缀的导出包: WebDAV 上传用的是 userdata.picadata,
      // 那是另一条流程的临时文件, 不能在这里误删。
      if (name.startsWith("PicaComic_") && name.endsWith(".picadata")) {
        entry.deleteIgnoreError();
      }
    }
  } catch (e) {
    LogManager.addLog(LogLevel.error, "export", "cleanup stale exports: $e");
  }
}

Future<bool> runExportData(
  bool includeDownload, {
  Set<UserDataCategory>? categories,
}) async {
  final awake = appdata.ioKeepAwake;
  if (awake) {
    beginIoKeepAwake();
  }
  // 打包 15GB 要几分钟，通知栏给个"还在跑"的凭据
  notifications.showBackupProgress(
      title: "正在导出用户数据".tl, content: "正在打包, 数据较多时需要几分钟".tl);
  var ok = false;
  var canceled = false;
  try {
    final fileName = exportFileName(includeDownload, categories: categories);
    _cleanupStaleExports(fileName);
    var outPath = '${App.cachePath}/$fileName';
    if (App.isDesktop) {
      final FileSaveLocation? result =
          await getSaveLocation(suggestedName: fileName);
      if (result == null) {
        // 用户在保存对话框按了取消：不算失败，也不该留下"导出完成"的通知
        canceled = true;
        return true;
      }
      outPath = result.path;
    }
    if (await File(outPath).exists()) {
      await File(outPath).delete();
    }
    await exportDataToFile(includeDownload, outPath, categories: categories);

    var dialog = showLoadingDialog(
      App.globalContext!,
      barrierDismissible: false,
      allowCancel: false,
    );

    if (App.isMobile) {
      // 保存对话框之后的实际复制由系统完成，15GB 也要几十秒
      notifications.showBackupProgress(
          title: "正在导出用户数据".tl, content: "正在保存备份文件".tl);
      var params = SaveFileDialogParams(sourceFilePath: outPath);
      await FlutterFileDialog.saveFile(params: params);
      File(outPath).delete();
    }

    dialog.close();
    ok = true;
  } catch (e, s) {
    LogManager.addLog(LogLevel.error, "IO", "$e\n$s");
    ok = false;
  } finally {
    // 打包十几分钟期间设备不能睡: 一睡, 进度条就停在原地
    if (awake) {
      endIoKeepAwake();
    }
    if (canceled) {
      notifications.cancelBackupProgress();
    } else {
      notifications.showBackupResult(
        title: ok ? "导出完成".tl : "导出失败".tl,
        content: ok ? "备份文件已生成".tl : "导出失败, 可在日志中查看原因".tl,
        success: ok,
      );
    }
  }
  return ok;
}

/// 导入的四个阶段。文案见 [ImportStage.label]，由调用方负责本地化。
class ImportProgress {
  const ImportProgress(this.stage, this.done, this.total);

  final ImportStage stage;
  final int done;
  final int total;

  /// 本阶段进度 0~1；total 未知（例如 SAF 拿不到文件大小）时为 null，
  /// 此时界面按"不确定进度"转圈。
  ///
  /// 为什么不用全局加权进度：各阶段耗时差别太大（13GB 的复制要一分钟，
  /// 写入只要几百毫秒），固定权重会让复制阶段几十秒都停在 2%，看着像卡死。
  /// 现在每个阶段各自从 0 走到 100%，界面同时显示阶段名。
  double? get fraction => total > 0 ? (done / total).clamp(0.0, 1.0) : null;
}

enum ImportStage {
  /// 系统文件选择器把所选文件复制进应用缓存（只有走选择器时才有）
  copying,
  extracting,
  applying,
  merging;

  String get label {
    switch (this) {
      case ImportStage.copying:
        return "正在读取备份文件";
      case ImportStage.extracting:
        return "正在解压数据";
      case ImportStage.applying:
        return "正在写入数据";
      case ImportStage.merging:
        return "正在合并历史记录";
    }
  }
}

/// 导入用户数据。
///
/// [filePath] 仅 WebDAV 同步时传入；为 null 时弹出文件选择器。
/// [onProgress] 覆盖全流程：复制 → 解压 → 写入 → 合并。
///
/// 旧实现在任何一步出错都会把异常抛给调用方（而调用方没有 catch），
/// 导致加载对话框永远关不掉，看起来就是"导入时卡死/闪退"。
/// 现在所有步骤都做了防护：坏文件、旧版本备份、损坏的子数据库
/// 最多只是返回 false，不会让 App 卡在不可取消的弹窗里。
Future<bool> importData([
  String? filePath,
  void Function(ImportProgress progress)? onProgress,
  Set<UserDataCategory>? categories,
  bool excludeSyncConfig = false,
]) async {
  final awake = appdata.ioKeepAwake;
  if (awake) {
    beginIoKeepAwake();
  }
  // 备份动辄十几分钟，通知栏留一份进度：用户切出去、锁屏后
  // 也能确认还在跑，不用反复切回来盯进度条。
  var lastNotify = 0;
  void notifyProgress(ImportProgress p) {
    final now = DateTime.now().millisecondsSinceEpoch;
    // 进度本身 100ms 一次，通知是跨进程调用，降到 500ms 一次足够
    if (now - lastNotify < 500) {
      return;
    }
    lastNotify = now;
    final fraction = p.fraction;
    // 进度条用百分比而不是字节：15GB 的字节数超过 int32，
    // 插件 Android 侧按 Integer 解析会抛 ClassCastException（通知直接不更新）。
    notifications.showBackupProgress(
      title: "正在导入用户数据".tl,
      content: fraction == null
          ? p.stage.label.tl
          : "${p.stage.label.tl} ${(fraction * 100).round()}%",
      progress: fraction == null ? null : (fraction * 100).round(),
      total: fraction == null ? null : 100,
    );
  }

  notifications.showBackupProgress(
      title: "正在导入用户数据".tl, content: "准备中".tl);
  var ok = false;
  try {
    ok = await _importData(
      filePath,
      (progress) {
        onProgress?.call(progress);
        notifyProgress(progress);
      },
      categories,
      excludeSyncConfig,
    );
  } catch (e, s) {
    // 调用方（设置页 / WebDAV 同步）以前各自兜底，这里统一收口，
    // 至少保证结果通知一定会发出去。
    LogManager.addLog(LogLevel.error, "importData", "import failed: $e\n$s");
    ok = false;
  } finally {
    // 复制 + 解压 + 写库全程要几分钟, 中途休眠会让进度卡死
    if (awake) {
      endIoKeepAwake();
    }
  }
  notifications.showBackupResult(
    title: ok ? "导入完成".tl : "导入失败".tl,
    content: ok ? "用户数据已恢复".tl : "导入失败, 可在日志中查看原因".tl,
    success: ok,
  );
  return ok;
}

Future<bool> _importData([
  String? filePath,
  void Function(ImportProgress progress)? onProgress,
  Set<UserDataCategory>? categories,
  bool excludeSyncConfig = false,
]) async {
  final enableCheck = filePath != null;
  final path = (await getApplicationSupportDirectory()).path;
  var pickedCopy = false;

  // 1. 选择文件
  try {
    if (filePath == null) {
      if (App.isMobile) {
        // Android 走自己的 SAF 通道：复制阶段就能拿到字节进度。
        // flutter_file_dialog 把复制藏在插件里，13GB 要静默几十秒。
        filePath = await _pickBackupFile(
            (done, total) => onProgress
                ?.call(ImportProgress(ImportStage.copying, done, total)));
        // 只有我们自己复制进缓存的文件才删，其它平台的插件路径不碰
        pickedCopy = Platform.isAndroid && filePath != null;
      } else {
        const XTypeGroup typeGroup = XTypeGroup(label: 'data');
        final XFile? file =
            await openFile(acceptedTypeGroups: <XTypeGroup>[typeGroup]);
        filePath = file?.path;
      }
    }
  } catch (e, s) {
    LogManager.addLog(
        LogLevel.error, "importData", "failed to pick file: $e\n$s");
    return false;
  }
  if (filePath == null) {
    LogManager.addLog(LogLevel.error, "importData", "filePath is null");
    return false;
  }
  final pickedPath = filePath;

  try {
    return await _importFromFile(
      pickedPath,
      path,
      enableCheck: enableCheck,
      onProgress: onProgress,
      categories: categories,
      excludeSyncConfig: excludeSyncConfig,
    );
  } finally {
    // 缓存副本是我们自己复制进来的，导入一结束就删：
    // GB 级的备份留在 cache 里会把用户的存储吃光。
    if (pickedCopy) {
      final w = Stopwatch()..start();
      await File(pickedPath).deleteIgnoreError();
      // TEMP(perf): 15GB 的删除也在「合并」到弹窗消失这段时间里，得单独看
      LogManager.addLog(
          LogLevel.info, "Perf/Merge", "删缓存副本 ${w.elapsedMilliseconds}ms");
    }
  }
}

/// 校验 → 解压到临时目录 → 写入 → 合并。拆出来只是为了用 finally 清理缓存副本。
Future<bool> _importFromFile(
    String filePath, String path,
    {required bool enableCheck,
    void Function(ImportProgress progress)? onProgress,
    Set<UserDataCategory>? categories,
    bool excludeSyncConfig = false}) async {
  // 2. 基本校验：存在、非空、且真的是 zip（.picadata 就是 zip）
  try {
    final file = File(filePath);
    if (!await file.exists() || await file.length() < 4) {
      LogManager.addLog(
          LogLevel.error, "importData", "not a valid file: $filePath");
      return false;
    }
    var header = <int>[];
    final raf = await file.open();
    try {
      header = await raf.read(4);
    } finally {
      await raf.close();
    }
    if (header.length < 4 || header[0] != 0x50 || header[1] != 0x4B) {
      LogManager.addLog(
          LogLevel.error, "importData", "not a zip archive: $filePath");
      return false;
    }
  } catch (e, s) {
    LogManager.addLog(
        LogLevel.error, "importData", "failed to check file: $e\n$s");
    return false;
  }

  final downloadPath = DownloadManager().path;
  if (downloadPath == null) {
    LogManager.addLog(LogLevel.error, "importData", "download path is null");
    return false;
  }

  // 3. 解压到独立的临时目录，先校验内容再动现有数据
  final tempDir = "$path/dataTemp_${DateTime.now().millisecondsSinceEpoch}";
  try {
    SingleInstanceCookieJar.instance?.dispose();
  } catch (e, s) {
    LogManager.addLog(
        LogLevel.error, "importData", "failed to dispose cookie jar: $e\n$s");
  }
  try {
    DownloadManager().dispose();
  } catch (e, s) {
    LogManager.addLog(LogLevel.error, "importData",
        "failed to dispose download manager: $e\n$s");
  }

  // TEMP(perf): 合并阶段分段计时，用来定位「合并 318s」到底花在哪。测完删。
  final perf = <String>[];
  final perfWatch = Stopwatch()..start();
  var perfLast = 0;
  int perfLap() {
    final now = perfWatch.elapsedMilliseconds;
    final d = now - perfLast;
    perfLast = now;
    return d;
  }

  String? data;
  try {
    data = await _runImportTask(<String>[
      path,
      filePath,
      tempDir,
      downloadPath,
      appdata.settings[46],
      enableCheck ? "1" : "0",
      appdata.parallelIoMode.toString(),
      categories == null ? "" : categories.map((c) => c.name).join(','),
    ], onProgress: onProgress);
    perf.add("导入任务 ${perfLap()}ms");
  } catch (e, s) {
    LogManager.addLog(LogLevel.error, "importData", "$e\n$s");
    data = null;
    perfLap();
  } finally {
    // 清理临时目录和旧版本残留，任何清理失败都不能影响返回值
    await Directory(tempDir).deleteIgnoreError(recursive: true);
    final tCleanTemp = perfLap();
    await Directory("$path/dataTemp").deleteIgnoreError(recursive: true);
    final tCleanOld = perfLap();
    await _restoreAfterImport();
    perf.add("清temp $tCleanTemp / 清旧temp $tCleanOld / restore ${perfLap()}");
  }

  if (data == null || data.isEmpty) {
    return false;
  }

  // 4. 解析并校验 appdata
  onProgress?.call(const ImportProgress(ImportStage.merging, 0, 4));
  final wantsAppdata = categories == null ||
      categories.contains(UserDataCategory.settings) ||
      categories.contains(UserDataCategory.syncConfig);
  Map<String, dynamic> json = const {};
  if (wantsAppdata && data != "{}") {
    try {
      final decoded = const JsonDecoder().convert(data);
      if (decoded is! Map<String, dynamic>) {
        LogManager.addLog(LogLevel.error, "importData", "appdata is not a map");
        return false;
      }
      if (decoded["settings"] is! List) {
        LogManager.addLog(
            LogLevel.error, "importData", "appdata has no settings");
        return false;
      }
      json = decoded;
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error, "importData", "failed to decode appdata: $e\n$s");
      return false;
    }
  }
  perf.add("json解析 ${perfLap()}ms");

  if (json["settings"] is List) {
    try {
      final settings = json["settings"] as List;
      final rawVersion = settings.elementAtOrNull(46);
      final fileVersion = int.tryParse("$rawVersion") ?? 1;
      final appVersion = int.tryParse(appdata.settings[46]) ?? 0;
      if (enableCheck && fileVersion <= appVersion) {
        LogManager.addLog(
            LogLevel.info,
            "Appdata",
            "The data file version is $fileVersion, while the app data version is "
                "$appVersion\nStop importing data");
        return false;
      }
    } catch (e) {
      // 版本号解析失败时按最新版本处理，继续导入
    }
  }

  // 5. 合并：先写 appdata，再合并历史与本地收藏
  onProgress?.call(const ImportProgress(ImportStage.merging, 1, 4));
  final webdavBefore = appdata.settings[45];
  // 合并期间关掉云端同步。这些子库的写入是逐条 saveData()/Webdav.uploadData()，
  // 而一次同步会先把整包导出（GB 级要几分钟）再上传，导入时被触发是灾难。
  final webdavWasMuted = Webdav.muted;
  Webdav.muted = true;
  final keepLocalSyncConfig = excludeSyncConfig ||
      (categories != null && !categories.contains(UserDataCategory.syncConfig));
  final savedSyncConfig = appdata.settings[45];
  final savedSyncVersion = appdata.settings[46];
  try {
    bool dataReadRes;
    try {
      if (json.containsKey("settings") &&
          (categories == null ||
              categories.contains(UserDataCategory.settings))) {
        dataReadRes = appdata.readDataFromJson(json);
      } else {
        dataReadRes = true;
      }
      if (keepLocalSyncConfig) {
        appdata.settings[45] = savedSyncConfig;
        appdata.settings[46] = savedSyncVersion;
        await appdata.updateSettings(false);
      } else if (categories != null &&
          !categories.contains(UserDataCategory.settings) &&
          categories.contains(UserDataCategory.syncConfig)) {
        final s = json["settings"] as List;
        if (s.length > 45 && s[45] is String) {
          appdata.settings[45] = s[45] as String;
          await appdata.updateSettings(false);
        }
      }
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error, "Appdata", "readDataFromJson failed: $e\n$s");
      dataReadRes = false;
    }
    final tAppdata = perfLap();
    if (!dataReadRes) {
      LogManager.addLog(
          LogLevel.error, "Appdata", "appdata.readDataFromJson(json) failed");
      return false;
    }
    onProgress?.call(const ImportProgress(ImportStage.merging, 2, 4));

    // 这些子库可能来自旧版本，失败不影响导入结果
    if (categories == null ||
        categories.contains(UserDataCategory.localFavorites)) {
      try {
        await LocalFavoritesManager().readData();
        LocalFavoritesManager().updateUI();
      } catch (e, s) {
        LogManager.addLog(LogLevel.error, "importData",
            "failed to read local favorites: $e\n$s");
      }
    }
    final tFav = perfLap();
    onProgress?.call(const ImportProgress(ImportStage.merging, 3, 4));
    if (categories == null || categories.contains(UserDataCategory.history)) {
      try {
        await HistoryManager().tryUpdateDb();
      } catch (e, s) {
        LogManager.addLog(
            LogLevel.error, "importData", "failed to read history: $e\n$s");
      }
    }
    try {
      TranslationBackup.read(
        Directory(path),
        settings: TranslationSettings.instance,
        store: PageTranslationService.instance.store,
        importSettings: categories == null ||
            categories.contains(UserDataCategory.translationSettings),
        importKeys: categories == null ||
            categories.contains(UserDataCategory.translationKeys),
        importPages: categories == null ||
            categories.contains(UserDataCategory.translatedPages),
      );
      for (final f in [
        File("$path/${TranslationBackup.settingsFile}"),
        File("$path/${TranslationBackup.pagesFile}"),
      ]) {
        if (f.existsSync()) f.deleteSync();
      }
    } catch (e, s) {
      LogManager.addLog(LogLevel.error, "importData",
          "failed to import translation backup: $e\n$s");
    }
    final tHistory = perfLap();
    onProgress?.call(const ImportProgress(ImportStage.merging, 4, 4));

    // TEMP(perf): 导入小结。写日志页一份，同时落盘到下载目录方便 adb 直读
    // （应用 files 目录在 Android 13 上 adb 读不到）。
    final summary = "全流程 ${perfWatch.elapsedMilliseconds}ms | ${perf.join(' | ')}"
        " | 合并细分: appdata $tAppdata 收藏 $tFav 历史 $tHistory"
        " | webdav 导入前=${webdavBefore.isEmpty ? "无" : "有"}"
        " 导入后=${appdata.settings[45].isEmpty ? "无" : "有"}";
    LogManager.addLog(LogLevel.info, "Perf/Merge", summary);
    try {
      File("$downloadPath/import_perf.txt").writeAsStringSync(
          "${DateTime.now().toIso8601String()} $summary\n",
          mode: FileMode.append,
          flush: true);
    } catch (_) {
      // 下载目录不可写就算了，日志页里也有一份
    }
    return true;
  } finally {
    Webdav.muted = webdavWasMuted;
  }
}

/// 导入结束后把被 dispose 的服务重新拉起来，每一步都单独兜底。
Future<void> _restoreAfterImport() async {
  try {
    await ComicSource.reload();
  } catch (e, s) {
    LogManager.addLog(
        LogLevel.error, "importData", "failed to reload comic source: $e\n$s");
  }
  try {
    SingleInstanceCookieJar.instance?.init();
  } catch (e, s) {
    LogManager.addLog(
        LogLevel.error, "importData", "failed to init cookie jar: $e\n$s");
  }
  try {
    await DownloadManager().init();
  } catch (e, s) {
    LogManager.addLog(LogLevel.error, "importData",
        "failed to init download manager: $e\n$s");
  }
}

/// Android 侧的备份选择通道：选完文件由原生分块复制并回传字节进度。
const _filePickChannel = MethodChannel('pica_comic/filePick');

void Function(int done, int total)? _copyProgress;

/// 让用户选一个备份文件并复制到应用缓存，返回缓存路径；取消返回 null。
///
/// Android 用自己的 SAF 实现，复制阶段能回传进度；其它平台退回
/// flutter_file_dialog（它的复制在插件内部，拿不到进度）。
Future<String?> _pickBackupFile(
    void Function(int done, int total)? onProgress) async {
  if (!Platform.isAndroid) {
    return FlutterFileDialog.pickFile(params: const OpenFileDialogParams());
  }
  _copyProgress = onProgress;
  _filePickChannel.setMethodCallHandler((call) async {
    if (call.method == "progress") {
      final args = call.arguments;
      if (args is Map) {
        _copyProgress?.call((args["done"] as num?)?.toInt() ?? 0,
            (args["total"] as num?)?.toInt() ?? 0);
      }
    }
    return null;
  });
  try {
    return await _filePickChannel.invokeMethod<String>("pickAndCopy");
  } finally {
    _copyProgress = null;
  }
}

/// 旧的 zip_flutter / archive 解压路径在大备份上会闪退，这里统一走流式实现。
///
/// [ioMode] 与导出共用同一个设置项：0 自动、1 强制串行、2 强制并行。
///
/// 返回解压的分段耗时统计，用于判断并行化收益。
Future<ZipExtractStats> _extractZip(String zipPath, String dest,
    {void Function(int done, int total)? onProgress, int ioMode = 0}) async {
  final stats = ZipExtractStats();
  await extractZipStreaming(zipPath, dest,
      onProgress: onProgress, stats: stats, ioMode: ioMode);
  return stats;
}

/// 在独立 isolate 里跑导入任务，并把解压进度回传到主 isolate。
///
/// 不用 `compute`：它只能拿到最终返回值，没法把中间进度传回来。
/// 这里的消息协议只有两种：
/// - `[done, total]`：解压字节进度；
/// - `String`：任务结果（空串表示因版本检查而跳过）。
///
/// 出错时 isolate 内的异常走 onError 端口，进程不会因为 isolate 崩掉而
/// 留下一个永远关不掉的加载框 —— 任何一条路径都把 completer 收口。
Future<String?> _runImportTask(List<String> args,
    {void Function(ImportProgress progress)? onProgress}) async {
  final messages = ReceivePort();
  final errors = ReceivePort();
  final exits = ReceivePort();
  final completer = Completer<String?>();
  Isolate? isolate;

  messages.listen((msg) {
    if (completer.isCompleted) {
      return;
    }
    if (msg is Map) {
      if (msg["t"] == "p") {
        onProgress?.call(ImportProgress(
          _stageFromName(msg["s"] as String?),
          (msg["d"] as num?)?.toInt() ?? 0,
          (msg["n"] as num?)?.toInt() ?? 0,
        ));
        return;
      }
      if (msg["t"] == "r") {
        final value = msg["v"];
        completer.complete(value is String ? value : null);
        return;
      }
      if (msg["t"] == "s") {
        // 解压分段耗时：isolate 里的 LogManager 是独立实例, 写不到界面日志,
        // 所以由 isolate 回传、在主 isolate 记录。
        final stats = msg["v"];
        LogManager.addLog(
            LogLevel.info, "Perf/Import", "${stats["summary"] ?? stats}");
        return;
      }
      if (msg["t"] == "a") {
        // 写入（搬运）阶段的分段耗时，同样由主 isolate 记录
        final stats = msg["v"];
        LogManager.addLog(
            LogLevel.info, "Perf/Apply", "${stats["summary"] ?? stats}");
        return;
      }
    }
    completer.complete(null);
  });

  errors.listen((msg) {
    if (completer.isCompleted) {
      return;
    }
    final text = msg is List && msg.isNotEmpty ? "${msg[0]}" : "$msg";
    LogManager.addLog(LogLevel.error, "importData", "isolate error: $text");
    completer.completeError(Exception(text));
  });

  // isolate 退出时若还没收到结果（例如被系统杀掉），稍等一下再收口，
  // 免得结果消息和退出消息跨端口竞争时被误判成失败。
  exits.listen((_) async {
    await Future.delayed(const Duration(milliseconds: 300));
    if (!completer.isCompleted) {
      LogManager.addLog(
          LogLevel.error, "importData", "import isolate exited without result");
      completer.complete(null);
    }
  });

  try {
    isolate = await Isolate.spawn(
      _importDataTaskEntry,
      <Object>[messages.sendPort, args],
      onError: errors.sendPort,
      onExit: exits.sendPort,
      errorsAreFatal: true,
    );
    return await completer.future;
  } finally {
    isolate?.kill(priority: Isolate.immediate);
    messages.close();
    errors.close();
    exits.close();
  }
}

/// isolate 入口：跑 [_importDataTask]，进度通过 [SendPort] 回传。
///
/// 消息协议（Map）：
/// - `{"t": "p", "s": 阶段名, "d": 已完成, "n": 总量}`：进度
/// - `{"t": "s", "v": {...}}`：解压分段耗时统计
/// - `{"t": "a", "v": {...}}`：写入（搬运）分段耗时统计
/// - `{"t": "r", "v": 结果}`：最终结果
void _importDataTaskEntry(List<Object> args) async {
  final port = args[0] as SendPort;
  final input = args[1] as List<String>;
  final result = await _importDataTask(
    input,
    (stage, done, total) {
      port.send(<String, Object>{
        "t": "p",
        "s": stage.name,
        "d": done,
        "n": total,
      });
    },
    (stats) {
      port.send(<String, Object>{"t": "s", "v": stats});
    },
    (stats) {
      port.send(<String, Object>{"t": "a", "v": stats});
    },
  );
  port.send(<String, Object>{"t": "r", "v": result});
}

/// 阶段名反查回枚举；名字对不上（版本不一致）时按解压中处理。
ImportStage _stageFromName(String? name) => ImportStage.values.firstWhere(
    (stage) => stage.name == name,
    orElse: () => ImportStage.extracting);

/// 在独立 isolate 里解压并应用备份，返回 appdata 的 JSON 文本。
///
/// 返回空字符串表示因版本检查而跳过；内容不合法时抛异常，由调用方捕获。
Future<String> _importDataTask(List<String> args,
    [void Function(ImportStage stage, int done, int total)? onProgress,
    void Function(Map<String, Object?> stats)? onStats,
    void Function(Map<String, Object?> stats)? onApplyStats]) async {
  final path = args[0];
  final filePath = args[1];
  final tempDir = args[2];
  final downloadPath = args[3];
  final currentVersion = args[4];
  final enableCheck = args[5] == "1";
  final ioMode = int.tryParse(args[6]) ?? 0;
  final rawCats = args.length > 7 ? args[7] : "";
  final selectedCats = rawCats.isEmpty
      ? null
      : {
          for (final name in rawCats.split(','))
            if (UserDataCategory.fromName(name) case final c?) c,
        };
  bool wants(UserDataCategory c) =>
      selectedCats == null || selectedCats.contains(c);

  final temp = Directory(tempDir);
  if (temp.existsSync()) {
    temp.deleteSync(recursive: true);
  }
  // 流式解压：内存占用与备份体积无关，GB 级备份也不会撑爆 isolate。
  final extractStats = await _extractZip(filePath, tempDir,
      ioMode: ioMode,
      onProgress: (done, total) =>
          onProgress?.call(ImportStage.extracting, done, total));
  onStats?.call(extractStats.toJson());

  final appdataFile = File("$tempDir/appdata");
  var jsonString = "";
  if (appdataFile.existsSync()) {
    jsonString = appdataFile.readAsStringSync();
    final decoded = const JsonDecoder().convert(jsonString);
    if (decoded is! Map<String, dynamic> || decoded["settings"] is! List) {
      throw Exception("Invalid backup: appdata format error");
    }
    final settings = decoded["settings"] as List;
    final rawVersion = settings.elementAtOrNull(46);
    final fileVersion = int.tryParse("$rawVersion") ?? 1;
    final appVersion = int.tryParse(currentVersion) ?? 0;
    if (enableCheck && fileVersion <= appVersion) {
      return "";
    }
  } else if (selectedCats == null ||
      wants(UserDataCategory.settings) ||
      wants(UserDataCategory.syncConfig)) {
    throw Exception("Invalid backup: appdata not found");
  } else {
    jsonString = "{}";
  }

  // 后面几步是纯文件操作，也报一下，免得解压完 100% 卡住不动
  onProgress?.call(ImportStage.applying, 0, 4);
  final applySw = Stopwatch()..start();

  // 旧版本可能把内容放在别的目录名里，统一归到 download 下
  final downloadDir = Directory("$tempDir/download");
  for (var item in temp.listSync()) {
    if (item is Directory &&
        item.name != "comic_source" &&
        item.name != "download") {
      downloadDir.createSync(recursive: true);
      item.renameSync("${downloadDir.path}/${item.name}");
    }
  }
  final tNormalize = applySw.elapsedMilliseconds;

  onProgress?.call(ImportStage.applying, 1, 4);
  if (wants(UserDataCategory.localFavorites)) {
    final localFavorite = File("$tempDir/localFavorite");
    if (localFavorite.existsSync()) {
      localFavorite.copySync("$path/localFavorite");
    } else {
      final legacyFavorite = File("$tempDir/local_favorite.db");
      if (legacyFavorite.existsSync()) {
        legacyFavorite.copySync("$path/local_favorite_temp.db");
      }
    }
  }

  onProgress?.call(ImportStage.applying, 2, 4);
  if (wants(UserDataCategory.history)) {
    final history = File("$tempDir/history.db");
    if (history.existsSync()) {
      history.copySync("$path/history_temp.db");
    }
  }

  if (wants(UserDataCategory.comicSources)) {
    final comicSource = Directory("$tempDir/comic_source");
    if (comicSource.existsSync()) {
      final current = Directory("$path/comic_source");
      if (current.existsSync()) {
        current.deleteSync(recursive: true);
      }
      comicSource.renameSync("$path/comic_source");
    }
  }

  if (wants(UserDataCategory.accounts)) {
    final cookies = File("$tempDir/cookies.db");
    if (cookies.existsSync()) {
      cookies.copySync("$path/cookies.db");
    }
  }
  for (final name in [
    TranslationBackup.settingsFile,
    TranslationBackup.pagesFile,
  ]) {
    final backupFile = File("$tempDir/$name");
    if (backupFile.existsSync()) {
      backupFile.copySync("$path/$name");
    }
  }
  final tDbs = applySw.elapsedMilliseconds - tNormalize;

  onProgress?.call(ImportStage.applying, 3, 4);
  var deleteTargetMs = 0;
  var deleteSourceMs = 0;
  var renameMs = 0;
  DirCopyStats? copyStats;
  final downloadData = Directory("$tempDir/download");
  if (wants(UserDataCategory.downloads) && downloadData.existsSync()) {
    // 路径里可能带尾部斜杠，rename 的目标必须是干净的路径
    final targetPath = _stripTrailingSep(downloadPath);
    final target = Directory(targetPath);
    // 目标目录在公共存储上，旧的多媒体文件可能上万个，递归删除在 FUSE 上
    // 也要十几秒，这里同样并行 unlink。删不掉的文件会让后面复制报错，
    // 所以失败时退回一次整体删除（宁可慢，也不要留下半新半旧的目录）。
    final delSw = Stopwatch()..start();
    if (target.existsSync()) {
      try {
        await deleteTreeParallel(target, ioMode: ioMode);
      } catch (e, s) {
        LogManager.addLog(
            LogLevel.warning, "importData", "并行清理旧目录失败: $e\n$s");
        target.deleteSync(recursive: true);
      }
    }
    deleteTargetMs = delSw.elapsedMilliseconds;

    // 下载目录默认在应用私有空间 (/data)，和解压的临时目录同一个文件系统，
    // 这种情况整棵改名即可 —— 15GB 是 O(1)，不必真的读一遍写一遍。
    // 用户把下载目录改到 /sdcard 时会抛 EXDEV，落到下面的并行复制。
    final mvSw = Stopwatch()..start();
    var renamed = false;
    if (!target.existsSync()) {
      try {
        downloadData.renameSync(targetPath);
        renamed = true;
      } on FileSystemException catch (e) {
        LogManager.addLog(LogLevel.info, "importData",
            "同盘改名不可用，退回复制: ${e.osError?.message ?? e.message}");
      }
    }
    renameMs = mvSw.elapsedMilliseconds;

    if (renamed) {
      // 改名之后源已经不存在了，别再 delete，否则会把刚搬过去的目录删掉
      deleteSourceMs = 0;
      onProgress?.call(ImportStage.applying, 4, 4);
      onApplyStats?.call(<String, Object?>{
        "summary": "写入 ${applySw.elapsedMilliseconds}ms"
            " | 归一化 ${tNormalize}ms 子库 ${tDbs}ms"
            " 删旧目录 ${deleteTargetMs}ms 改名 ${renameMs}ms"
            " | 调度 同盘改名(未复制)",
      });
      return jsonString;
    }

    target.createSync(recursive: true);
    // 复制走并行池：LPT 分派 + 每线程 1MB 缓冲，进度按字节回传。
    copyStats = await copyTreeParallel(downloadData, target,
        ioMode: ioMode,
        onProgress: (done, total) =>
            onProgress?.call(ImportStage.applying, done, total));
    final delSrcSw = Stopwatch()..start();
    await downloadData.deleteIgnoreError(recursive: true);
    deleteSourceMs = delSrcSw.elapsedMilliseconds;
  }
  onProgress?.call(ImportStage.applying, 4, 4);

  if (copyStats != null) {
    onApplyStats?.call(<String, Object?>{
      "summary": "写入 ${applySw.elapsedMilliseconds}ms"
          " | 归一化 ${tNormalize}ms 子库 ${tDbs}ms"
          " 删旧目录 ${deleteTargetMs}ms 删源 ${deleteSourceMs}ms"
          " | ${copyStats.summary}",
    });
  }

  return jsonString;
}

void saveLog(String log) async {
  var path = (await getTemporaryDirectory()).path;
  var file = File("$path${pathSep}logs.txt");
  file.writeAsStringSync(log);
  if (App.isMobile) {
    var params =
        SaveFileDialogParams(sourceFilePath: "$path${pathSep}logs.txt");
    await FlutterFileDialog.saveFile(params: params);
  } else {
    final String? directoryPath = await getDirectoryPath();
    if (directoryPath != null) {
      await file.copy("$directoryPath${pathSep}logs.txt");
    }
  }
}

Future<void> exportStringDataAsFile(String data, String fileName) async {
  if (App.isMobile) {
    var cachePath = (await getApplicationCacheDirectory()).path;
    var file = File("$cachePath$pathSep$fileName");
    if (!file.existsSync()) {
      file.createSync();
    }
    file.writeAsStringSync(data);
    var params = SaveFileDialogParams(sourceFilePath: file.path);
    await FlutterFileDialog.saveFile(params: params);
  } else {
    final FileSaveLocation? result =
        await getSaveLocation(suggestedName: fileName);
    if (result == null) {
      return;
    }

    final Uint8List fileData =
        Uint8List.fromList(const Utf8Encoder().convert(data));
    const String mimeType = 'text/plain';
    final XFile textFile =
        XFile.fromData(fileData, mimeType: mimeType, name: fileName);
    await textFile.saveTo(result.path);
  }
}

Future<String?> getDataFromUserSelectedFile(List<String> extensions) async {
  String? filePath;
  if (App.isMobile) {
    var params = const OpenFileDialogParams();
    filePath = await FlutterFileDialog.pickFile(params: params);
  } else {
    XTypeGroup typeGroup = XTypeGroup(
      label: 'data',
      extensions: extensions,
    );
    final XFile? file =
        await openFile(acceptedTypeGroups: <XTypeGroup>[typeGroup]);
    filePath = file?.path;
  }
  if (filePath == null) {
    return null;
  }
  return File(filePath).readAsStringSync();
}

extension FileExtension on File {
  String get name => uri.pathSegments.last;
}

/// 去掉末尾的路径分隔符：`rename` 的目标带尾斜杠在部分实现上会失败。
String _stripTrailingSep(String path) {
  var p = path;
  while (p.length > 1 &&
      (p.endsWith('/') || p.endsWith('\\'))) {
    p = p.substring(0, p.length - 1);
  }
  return p;
}

String bytesLengthToReadableSize(int size) {
  if (size < 1024) {
    return "$size B";
  } else if (size < 1024 * 1024) {
    return "${(size / 1024).toStringAsFixed(2)} KB";
  } else if (size < 1024 * 1024 * 1024) {
    return "${(size / 1024 / 1024).toStringAsFixed(2)} MB";
  } else {
    return "${(size / 1024 / 1024 / 1024).toStringAsFixed(2)} GB";
  }
}
