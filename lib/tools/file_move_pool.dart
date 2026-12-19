import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

/// 临时目录在应用私有空间 (/data)，下载目录在公共存储 (/sdcard)，
/// 两者不是同一个文件系统，rename 会抛 EXDEV，所以导入最后必须整棵复制一遍。
/// 15GB 单线程 copySync 实测约 84s，这里是它的并行版本。
///
/// 设计要点：
/// - 主 isolate 只做扫描 / 建目录 / 派活，不碰数据；
/// - N 个 worker 各自开句柄，按 LPT（大的先跑）分派，避免长尾；
/// - 每个 worker 用 1MB 缓冲，比 dart:io copySync 的 64KB 少几十万次
///   write 系统调用 —— 目标目录是 FUSE 挂载，每次写都有固定开销；
/// - 进度按已复制字节回传，界面上的百分比能真实走动。

const int defaultCopyWorkers = 4;

/// 自动模式的门槛：小备份多线程反而更慢（起 isolate 的开销盖过收益）。
const int _autoMinFiles = 200;
const int _autoMinBytes = 200 << 20;

const int _bufferSize = 1 << 20;

class DirCopyStats {
  int files = 0;
  int bytes = 0;
  int dirs = 0;
  int workers = 0;
  int totalMicros = 0;
  int scanMicros = 0;
  int mkdirMicros = 0;
  int readMicros = 0;
  int writeMicros = 0;
  int openCloseMicros = 0;

  /// 只合并计时：文件数 / 字节数由主 isolate 的扫描结果算准，
  /// worker 那边再报一遍会双计。
  void merge(Map<Object?, Object?> other) {
    readMicros += (other["read"] as num?)?.toInt() ?? 0;
    writeMicros += (other["write"] as num?)?.toInt() ?? 0;
    openCloseMicros += (other["openClose"] as num?)?.toInt() ?? 0;
  }

  Map<String, Object?> toJson() => <String, Object?>{
        "files": files,
        "bytes": bytes,
        "dirs": dirs,
        "workers": workers,
        "total": totalMicros,
        "scan": scanMicros,
        "mkdir": mkdirMicros,
        "read": readMicros,
        "write": writeMicros,
        "openClose": openCloseMicros,
      };

  /// 一行摘要，口径与 Perf/Import 相同：读 / 写 / 开关机三段占比。
  String get summary {
    final total = readMicros + writeMicros + openCloseMicros;
    String pct(int v) =>
        total > 0 ? "${(v * 100 / total).round()}%" : "-";
    final mb = (bytes / 1024 / 1024).toStringAsFixed(1);
    final parallel = workers > 1 ? "并行${workers}线程" : "串行";
    return "搬运 $files 文件，${mb}MB 合计 ${totalMicros ~/ 1000}ms"
        " | 调度 $parallel"
        " | 扫描 ${scanMicros ~/ 1000}ms 建目录 ${mkdirMicros ~/ 1000}ms"
        " | 读 ${readMicros ~/ 1000}ms(${pct(readMicros)})"
        " 写 ${writeMicros ~/ 1000}ms(${pct(writeMicros)})"
        " 开关 ${openCloseMicros ~/ 1000}ms(${pct(openCloseMicros)})";
  }
}

class _CopyItem {
  _CopyItem(this.rel, this.size);

  /// 相对路径，统一用 '/' 分隔（Android / 桌面都吃）。
  final String rel;
  final int size;

  List<Object> pack(String srcBase, String dstBase) =>
      <Object>["$srcBase/$rel", "$dstBase/$rel", size];
}

/// 复制整棵目录。返回分段耗时，供 Perf/Import 使用。
///
/// [ioMode] 与解压/导出一致：0 自动、1 强制串行、2 强制并行。
Future<DirCopyStats> copyTreeParallel(Directory source, Directory destination,
    {int ioMode = 0,
    int workers = defaultCopyWorkers,
    void Function(int done, int total)? onProgress}) async {
  final st = DirCopyStats();
  final wall = Stopwatch()..start();
  // 必须用绝对路径来 list：listSync 给出的 path 是以构造时的 path 为前缀拼的，
  // 相对路径目录配绝对 base 会让相对路径全部对不上（结果是 0 个文件）。
  final srcDir = source.absolute;
  final dstDir = destination.absolute;
  final srcBase = _trimTrailingSep(srcDir.path);
  final dstBase = _trimTrailingSep(dstDir.path);

  // 1. 扫描：一次递归 list + 每个文件一次 length。
  final sw = Stopwatch()..start();
  final files = <_CopyItem>[];
  final dirSet = <String>{};
  for (final entity
      in srcDir.listSync(recursive: true, followLinks: false)) {
    final rel = _relativeTo(entity.path, srcBase);
    if (rel == null) {
      continue;
    }
    if (entity is Directory) {
      dirSet.add(rel);
    } else if (entity is File) {
      var size = 0;
      try {
        size = entity.lengthSync();
      } catch (_) {
        // 扫描期间被删掉的文件，按 0 处理，后面复制时会报错并被上层捕获
      }
      files.add(_CopyItem(rel, size));
      st.files++;
      st.bytes += size;
    }
  }
  st.scanMicros = sw.elapsedMicroseconds;
  dirSet.addAll(_allParents(files));
  st.dirs = dirSet.length;

  // 2. 父目录在主 isolate 一次性建好：几百个 mkdir 比 16000 个 worker 里的
  //    create(recursive: true) 便宜得多，也不会让多个 isolate 同时 mkdir。
  sw.reset();
  final ordered = dirSet.toList()..sort((a, b) => a.length.compareTo(b.length));
  for (final dir in ordered) {
    Directory("$dstBase/$dir").createSync(recursive: true);
  }
  Directory(dstBase).createSync(recursive: true);
  st.mkdirMicros = sw.elapsedMicroseconds;

  final parallel = ioMode == 2 ||
      (ioMode == 0 && st.files >= _autoMinFiles && st.bytes >= _autoMinBytes);

  if (!parallel || files.length <= 1) {
    st.workers = 1;
    await _copySerial(files, srcBase, dstBase, st, onProgress);
    st.totalMicros = wall.elapsedMicroseconds;
    return st;
  }

  final count = math.min(workers, files.length);
  st.workers = count;

  // 3. LPT：按大小降序，每次塞进当前负载最小的 worker。
  final bins = List.generate(count, (_) => <_CopyItem>[]);
  final load = List<int>.filled(count, 0);
  final order = List<int>.generate(files.length, (i) => i)
    ..sort((a, b) => files[b].size.compareTo(files[a].size));
  for (final i in order) {
    var best = 0;
    for (var k = 1; k < count; k++) {
      if (load[k] < load[best]) {
        best = k;
      }
    }
    bins[best].add(files[i]);
    load[best] += files[i].size;
  }

  // 4. 起 worker，进度按 100ms 节流汇总
  final port = ReceivePort();
  final doneBytes = List<int>.filled(count, 0);
  final finished = <int>{};
  final isolates = <Isolate>[];
  final completer = Completer<void>();
  Object? failure;
  var lastReport = 0;
  final total = st.bytes;

  void fail(Object e) {
    if (completer.isCompleted) {
      return;
    }
    failure = e;
    completer.complete();
  }

  port.listen((msg) {
    // onError 端口送来的是一条 List: [error, stackTrace]
    if (msg is List) {
      fail("复制线程出错: ${msg.isNotEmpty ? msg[0] : msg}");
      return;
    }
    if (msg is! Map) {
      return;
    }
    switch (msg["t"]) {
      case "p":
        doneBytes[(msg["w"] as num).toInt()] = (msg["d"] as num).toInt();
        if (onProgress != null) {
          final done =
              math.min(doneBytes.fold<int>(0, (a, b) => a + b), total);
          final now = DateTime.now().millisecondsSinceEpoch;
          if (done >= total || now - lastReport >= 100) {
            lastReport = now;
            onProgress(done, total);
          }
        }
        break;
      case "d":
        final w = (msg["w"] as num).toInt();
        if (finished.add(w)) {
          st.merge((msg["s"] as Map).cast<Object?, Object?>());
        }
        if (finished.length == count && !completer.isCompleted) {
          completer.complete();
        }
        break;
      case "e":
        fail("复制失败: ${msg["m"]}");
        break;
    }
  });

  try {
    for (var i = 0; i < count; i++) {
      isolates.add(await Isolate.spawn(
        _copyWorker,
        <Object>[
          port.sendPort,
          i,
          <List<Object>>[for (final item in bins[i]) item.pack(srcBase, dstBase)],
        ],
        errorsAreFatal: true,
        onError: port.sendPort,
      ));
    }
    onProgress?.call(0, total);
    await completer.future;
    if (failure != null) {
      throw failure!;
    }
    // 最后一个 worker 的收尾进度可能被节流吞掉，补一次免得停在 99%
    onProgress?.call(total, total);
  } finally {
    for (final iso in isolates) {
      iso.kill(priority: Isolate.immediate);
    }
    port.close();
  }
  st.totalMicros = wall.elapsedMicroseconds;
  return st;
}

/// 单线程复制：串行模式，或文件太少不值得起 isolate 时走这里。
///
/// 仍然用 1MB 缓冲，比 copySync 快一些（尤其目标在 FUSE 上）。
Future<void> _copySerial(List<_CopyItem> files, String srcBase, String dstBase,
    DirCopyStats st, void Function(int done, int total)? onProgress) async {
  final buf = Uint8List(_bufferSize);
  var done = 0;
  var lastReport = 0;
  final total = st.bytes;
  for (final item in files) {
    final r = await _copyFile("$srcBase/${item.rel}", "$dstBase/${item.rel}",
        buf, st,
        onChunk: (n) {
      done += n;
      if (onProgress != null) {
        final now = DateTime.now().millisecondsSinceEpoch;
        if (now - lastReport >= 100) {
          lastReport = now;
          onProgress(math.min(done, total), total);
        }
      }
    });
    if (r != item.size) {
      done += item.size - r;
    }
  }
  onProgress?.call(total, total);
}

/// 复制单个文件，返回实际写入字节数。
Future<int> _copyFile(String src, String dst, Uint8List buf, DirCopyStats st,
    {void Function(int chunk)? onChunk}) async {
  final openSw = Stopwatch()..start();
  final srcFile = File(src);
  final dstFile = File(dst);
  RandomAccessFile? r;
  RandomAccessFile? w;
  var copied = 0;
  try {
    r = await srcFile.open();
    w = await dstFile.open(mode: FileMode.writeOnly);
    st.openCloseMicros += openSw.elapsedMicroseconds;
    while (true) {
      final rt = Stopwatch()..start();
      final n = await r.readInto(buf);
      st.readMicros += rt.elapsedMicroseconds;
      if (n <= 0) {
        break;
      }
      final wt = Stopwatch()..start();
      await w.writeFrom(buf, 0, n);
      st.writeMicros += wt.elapsedMicroseconds;
      copied += n;
      onChunk?.call(n);
    }
    return copied;
  } finally {
    final ct = Stopwatch()..start();
    try {
      await r?.close();
    } catch (_) {}
    try {
      await w?.close();
    } catch (_) {}
    st.openCloseMicros += ct.elapsedMicroseconds;
  }
}

/// worker 入口：复制分到的那批文件，进度按 100ms 节流回传。
///
/// 消息协议：
/// - `{"t": "p", "w": worker, "d": 已复制字节}`：进度
/// - `{"t": "d", "w": worker, "s": {...}}`：该 worker 的统计，完成
/// - `{"t": "e", "w": worker, "m": 错误}`：失败
void _copyWorker(List<Object> args) async {
  final port = args[0] as SendPort;
  final index = args[1] as int;
  final raw = args[2] as List<List<Object>>;
  final st = DirCopyStats();
  final buf = Uint8List(_bufferSize);
  var done = 0;
  var lastSent = 0;
  try {
    for (final item in raw) {
      final copied = await _copyFile(item[0] as String, item[1] as String, buf,
          st, onChunk: (n) {
        done += n;
        final now = DateTime.now().millisecondsSinceEpoch;
        if (now - lastSent >= 100) {
          lastSent = now;
          port.send(<String, Object>{"t": "p", "w": index, "d": done});
        }
      });
      // 扫描时的大小和真实读到的字节可能不一致（源文件被改过），
      // 用真实值补差，保证主 isolate 的汇总进度单调。
      final size = (item[2] as num).toInt();
      if (copied != size) {
        done += size - copied;
      }
    }
    port.send(<String, Object>{"t": "p", "w": index, "d": done});
    port.send(<String, Object>{"t": "d", "w": index, "s": st.toJson()});
  } catch (e) {
    try {
      port.send(<String, Object>{"t": "e", "w": index, "m": "$e"});
    } catch (_) {
      // 主 isolate 已经关掉端口（例如别的 worker 先失败了）
    }
  }
}

/// 并行删除整棵目录。
///
/// 15GB 备份的旧下载目录有上万个文件，单线程 recursive delete 在 FUSE 上
/// 要十几秒；这里先并行 unlink 文件，最后主 isolate 收掉空目录。
Future<DirCopyStats> deleteTreeParallel(Directory dir,
    {int ioMode = 0, int workers = defaultCopyWorkers}) async {
  final st = DirCopyStats();
  final wall = Stopwatch()..start();
  if (!dir.existsSync()) {
    return st;
  }
  final base = _trimTrailingSep(dir.absolute.path);
  final absDir = dir.absolute;

  final sw = Stopwatch()..start();
  final files = <String>[];
  for (final entity in absDir.listSync(recursive: true, followLinks: false)) {
    if (entity is File) {
      final rel = _relativeTo(entity.path, base);
      if (rel != null) {
        files.add("$base/$rel");
      }
    }
  }
  st.scanMicros = sw.elapsedMicroseconds;
  st.files = files.length;

  final parallel = ioMode == 2 ||
      (ioMode == 0 && files.length >= _autoMinFiles);
  final count = parallel ? math.min(workers, files.length) : 1;
  st.workers = count;

  sw.reset();
  if (count <= 1) {
    for (final f in files) {
      try {
        File(f).deleteSync();
      } catch (_) {}
    }
  } else {
    final port = ReceivePort();
    final finished = <int>{};
    final completer = Completer<void>();
    final isolates = <Isolate>[];
    Object? failure;
    port.listen((msg) {
      if (msg is List) {
        failure ??= "删除线程出错: ${msg.isNotEmpty ? msg[0] : msg}";
        if (!completer.isCompleted) {
          completer.complete();
        }
        return;
      }
      if (msg is! Map) {
        return;
      }
      if (msg["t"] == "e") {
        failure ??= "删除失败: ${msg["m"]}";
        if (!completer.isCompleted) {
          completer.complete();
        }
        return;
      }
      if (msg["t"] == "d" && finished.add((msg["w"] as num).toInt())) {
        if (finished.length == count && !completer.isCompleted) {
          completer.complete();
        }
      }
    });
    try {
      for (var i = 0; i < count; i++) {
        isolates.add(await Isolate.spawn(
          _deleteWorker,
          <Object>[
            port.sendPort,
            i,
            <String>[
              for (var k = i; k < files.length; k += count) files[k]
            ],
          ],
          errorsAreFatal: true,
          onError: port.sendPort,
        ));
      }
      await completer.future;
      if (failure != null) {
        throw Exception(failure);
      }
    } finally {
      for (final iso in isolates) {
        iso.kill(priority: Isolate.immediate);
      }
      port.close();
    }
  }

  // 空目录一次性收掉；失败也不影响后续复制（目标目录会被重新 create）
  try {
    dir.deleteSync(recursive: true);
  } catch (_) {}
  st.mkdirMicros = sw.elapsedMicroseconds;
  st.totalMicros = wall.elapsedMicroseconds;
  return st;
}

void _deleteWorker(List<Object> args) {
  final port = args[0] as SendPort;
  final index = args[1] as int;
  final files = (args[2] as List).cast<String>();
  try {
    for (final f in files) {
      try {
        File(f).deleteSync();
      } catch (_) {}
    }
    port.send(<String, Object>{"t": "d", "w": index});
  } catch (e) {
    try {
      port.send(<String, Object>{"t": "e", "w": index, "m": "$e"});
    } catch (_) {}
  }
}

String _trimTrailingSep(String path) {
  var p = path;
  while (p.length > 1 && (p.endsWith('/') || p.endsWith('\\'))) {
    p = p.substring(0, p.length - 1);
  }
  return p;
}

/// 返回 [path] 相对 [base] 的路径（'/' 分隔），不在其下则返回 null。
String? _relativeTo(String path, String base) {
  if (path.length <= base.length) {
    return null;
  }
  if (!path.startsWith(base)) {
    return null;
  }
  var rel = path.substring(base.length);
  while (rel.startsWith('/') || rel.startsWith('\\')) {
    rel = rel.substring(1);
  }
  if (rel.isEmpty) {
    return null;
  }
  return rel.replaceAll('\\', '/');
}

Set<String> _allParents(List<_CopyItem> files) {
  final dirs = <String>{};
  for (final f in files) {
    var i = f.rel.lastIndexOf('/');
    while (i > 0) {
      final dir = f.rel.substring(0, i);
      if (!dirs.add(dir)) {
        break;
      }
      i = dir.lastIndexOf('/');
    }
  }
  return dirs;
}
