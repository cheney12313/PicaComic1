import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

/// 单次读盘大小。解压过程中常驻内存只有这一个缓冲区，
/// 与备份体积、条目数量都无关。
const int _zipChunkSize = 256 * 1024;

/// 并行解压的 worker 数。
///
/// 4 是实测甜点：导入里 inflate 占 58%（Amdahl 上限 1.77x），
/// 再往上加线程，剩下的 IO 段不会跟着变快，只会多抢读盘队列。
const int _extractWorkers = 4;

/// 自动并行的门槛：条目太少或总量太小，isolate 启动 + 预建目录的开销
/// 比省下来的 inflate 时间还多。
const int _autoParallelMinEntries = 200;
const int _autoParallelMinBytes = 200 * 1024 * 1024;

/// zip 中央目录里的一条记录。
class _ZipEntry {
  final String name;
  final int method;
  final int compressedSize;
  final int uncompressedSize;
  final int localOffset;

  const _ZipEntry(this.name, this.method, this.compressedSize,
      this.uncompressedSize, this.localOffset);

  /// 调度用的权重：未知大小时退回压缩后大小，至少不会把大条目算成 0。
  int get weight => uncompressedSize > 0 ? uncompressedSize : compressedSize;

  List<Object> pack() => <Object>[
        name,
        method,
        compressedSize,
        uncompressedSize,
        localOffset,
      ];

  factory _ZipEntry.unpack(List<Object> v) => _ZipEntry(
        v[0] as String,
        v[1] as int,
        v[2] as int,
        v[3] as int,
        v[4] as int,
      );
}

int _u16(List<int> b, int o) => b[o] | (b[o + 1] << 8);

int _u32(List<int> b, int o) =>
    b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24);

int _u64(List<int> b, int o) => _u32(b, o) + (_u32(b, o + 4) * 0x100000000);

/// 解析出来的中央目录。
class _ParsedZip {
  final List<_ZipEntry> entries;

  /// zip 文件总长度，worker 用它做越界校验
  final int length;

  const _ParsedZip(this.entries, this.length);
}

/// 解压过程的分段耗时/字节统计。
///
/// 用途只有一个：判断"多线程解压到底值不值得"。
/// 分段是按瓶颈划分的 —— inflate 是纯 CPU（可并行），读盘/写盘是 I/O
/// （并行收益有限），建目录是文件系统元数据（并发反而更慢）。
class ZipExtractStats {
  /// 实际解压的条目数（已排除目录项、不安全路径和同名重复项）
  int entries = 0;

  /// 其中"未压缩存储"（method=0）的条目数，这部分没有 CPU 开销
  int storedEntries = 0;

  /// 同名（解压后路径相同）的重复条目数，已按"保留最后一个"去重
  int duplicates = 0;

  int compressedBytes = 0;
  int uncompressedBytes = 0;

  /// 整个调用从进入到返回的墙钟时间
  int wallMicros = 0;

  /// 解析 EOCD / zip64 / 中央目录
  int parseMicros = 0;

  /// 为每个条目建目录（File.create 的父目录）
  int mkdirMicros = 0;

  /// 从 zip 里读压缩块
  int readMicros = 0;

  /// inflate 解码（纯 CPU，唯一真正吃单核的部分）
  int inflateMicros = 0;

  /// 把解压结果写盘
  int writeMicros = 0;

  /// 打开输出文件 + 关闭（每条目一次，小文件多时占比很高）
  int openCloseMicros = 0;

  /// 并行 worker 数；0 表示串行。只用于日志，不参与合并。
  int workers = 0;

  int get segmentMicros => parseMicros +
      mkdirMicros +
      readMicros +
      inflateMicros +
      writeMicros +
      openCloseMicros;

  /// 未被上面任何一段覆盖的时间（打开/关闭文件、进度回调等）
  int get otherMicros => wallMicros > segmentMicros
      ? wallMicros - segmentMicros
      : 0;

  /// 并行时分段是各 worker 累加的 CPU 时间，合计会大于墙钟；
  /// 百分比按分段合计算（即"各部分占用了多少 CPU"），墙钟单独给出。
  String _pct(int v) {
    final total = segmentMicros;
    return total <= 0 ? "0" : (v * 100 / total).round().toString();
  }

  String _ms(int micros) => (micros / 1000).toStringAsFixed(0);

  String _mb(int bytes) => (bytes / 1024 / 1024).toStringAsFixed(1);

  String get _schedule => workers > 0
      ? "并行${workers}线程(CPU合计${_ms(segmentMicros)}ms)"
      : "串行";

  String summary() =>
      "解压 $entries 条目(stored $storedEntries${duplicates > 0 ? ", 去重 $duplicates" : ""})，"
      "${_mb(compressedBytes)}MB → ${_mb(uncompressedBytes)}MB，"
      "总 ${_ms(wallMicros)}ms | 调度 $_schedule | "
      "读 ${_ms(readMicros)}ms(${_pct(readMicros)}%) "
      "inflate ${_ms(inflateMicros)}ms(${_pct(inflateMicros)}%) "
      "写 ${_ms(writeMicros)}ms(${_pct(writeMicros)}%) "
      "开关文件 ${_ms(openCloseMicros)}ms(${_pct(openCloseMicros)}%) "
      "建目录 ${_ms(mkdirMicros)}ms(${_pct(mkdirMicros)}%) "
      "解析 ${_ms(parseMicros)}ms(${_pct(parseMicros)}%) "
      "其它 ${_ms(otherMicros)}ms";

  Map<String, Object?> toJson() => {
        "entries": entries,
        "stored": storedEntries,
        "duplicates": duplicates,
        "compressed": compressedBytes,
        "uncompressed": uncompressedBytes,
        "wall": wallMicros,
        "parse": parseMicros,
        "mkdir": mkdirMicros,
        "read": readMicros,
        "inflate": inflateMicros,
        "write": writeMicros,
        "openClose": openCloseMicros,
        "workers": workers,
        "summary": summary(),
      };

  /// 把 worker 回传的统计合并进来（墙钟与解析/建目录时间由主 isolate 负责）。
  void merge(Map<Object?, Object?> m) {
    int v(String k) => (m[k] as num?)?.toInt() ?? 0;
    entries += v("entries");
    storedEntries += v("stored");
    compressedBytes += v("compressed");
    uncompressedBytes += v("uncompressed");
    readMicros += v("read");
    inflateMicros += v("inflate");
    writeMicros += v("write");
    openCloseMicros += v("openClose");
  }
}

/// 流式解压 zip 到 [dest]，全程不把单个条目读进内存。
///
/// 旧实现用 `ZipDecoder().decodeBuffer()`，它有两个致命问题：
/// 1. 构造每个条目时就把该条目的压缩数据整段读入内存
///    （archive 3.6.1 `zip_file.dart:78`），所有条目累计下来等于
///    整个备份的大小 —— GB 级备份必然把 isolate 撑爆，表现为"闪退"；
/// 2. 找不到 EOCD 时逐字节向前扫整个文件，未导出完/损坏的备份
///    表现为"卡在导入界面"。
///
/// 这里自己解析中央目录，再按条目分块解压：内存占用恒定，损坏的备份
/// 会在极短时间内抛出可读的异常，由调用方转成"导入失败"提示。
///
/// [ioMode] 与导出共用同一个设置项：0 自动（按规模判断）、1 强制串行、
/// 2 强制并行。并行时 inflate 分散到多个 isolate —— Dart 的 isolate 是
/// 单线程事件循环，同一个 isolate 里再多异步任务也无法让 inflate 并行。
///
/// [onProgress] 按已解压字节数回调（done / total），调用频率被节流到
/// 每 100ms 一次左右，避免大备份上每 256KB 就往主 isolate 发一条消息。
///
/// [stats] 传入时填充分段耗时，用于判断是否需要并行化。
Future<void> extractZipStreaming(String zipPath, String dest,
    {void Function(int done, int total)? onProgress,
    ZipExtractStats? stats,
    int ioMode = 0}) async {
  final st = stats ?? ZipExtractStats();
  final wall = Stopwatch()..start();
  try {
    final parsed = await _parseZip(zipPath, st);

    // 过滤目录项和不安全路径；同名条目保留最后一个 —— 串行解压时
    // 后写的本来就会覆盖先写的，显式去重只是把这件事变成确定行为，
    // 并行时不会出现两个 worker 抢着写同一个文件。
    final byName = <String, _ZipEntry>{};
    var skipped = 0;
    for (final entry in parsed.entries) {
      final name = entry.name.replaceAll('\\', '/');
      if (name.isEmpty ||
          name.endsWith('/') ||
          name.startsWith('/') ||
          name.split('/').contains('..')) {
        skipped++;
        continue;
      }
      byName[name] = entry;
    }
    final todo = byName.values.toList();
    st.duplicates = parsed.entries.length - skipped - todo.length;
    if (todo.isEmpty) {
      st.wallMicros = wall.elapsedMicroseconds;
      onProgress?.call(0, 0);
      return;
    }

    var totalBytes = 0;
    for (final entry in todo) {
      totalBytes += entry.weight;
    }

    if (_useParallel(ioMode, todo.length, totalBytes)) {
      await _extractParallel(
          zipPath, parsed.length, todo, dest, st, totalBytes, onProgress);
    } else {
      await _extractSerial(
          zipPath, parsed.length, todo, dest, st, totalBytes, onProgress);
    }
  } finally {
    st.wallMicros = wall.elapsedMicroseconds;
  }
}

bool _useParallel(int ioMode, int entries, int bytes) {
  if (ioMode == 1) {
    return false;
  }
  if (entries < 2) {
    return false;
  }
  if (ioMode == 2) {
    return true;
  }
  return entries >= _autoParallelMinEntries && bytes >= _autoParallelMinBytes;
}

/// 解析 EOCD / zip64 / 中央目录。
Future<_ParsedZip> _parseZip(String zipPath, ZipExtractStats st) async {
  final sw = Stopwatch();
  final raf = await File(zipPath).open();
  try {
    final length = await raf.length();
    if (length < 22) {
      throw const FormatException("备份文件太小，不是有效的 zip");
    }

    // 1. 读取文件尾部，从后向前找 EOCD（最多回退 64KB + 注释长度）
    sw.start();
    final tailLen = length < 22 + 0xFFFF ? length : 22 + 0xFFFF;
    final tailStart = length - tailLen;
    await raf.setPosition(tailStart);
    final tail = await raf.read(tailLen);

    var eocdAt = -1;
    for (var i = tail.length - 22; i >= 0; i--) {
      if (_u32(tail, i) != 0x06054b50) {
        continue;
      }
      final commentLen = _u16(tail, i + 20);
      if (i + 22 + commentLen <= tail.length) {
        eocdAt = i;
        break;
      }
    }
    if (eocdAt < 0) {
      throw const FormatException(
          "备份文件不完整：找不到 zip 目录记录，导出可能被中断");
    }

    var entries = _u16(tail, eocdAt + 10);
    var cdSize = _u32(tail, eocdAt + 12);
    var cdOffset = _u32(tail, eocdAt + 16);

    // 2. zip64：>4GB 的备份（带下载内容）必须走这里
    if (entries == 0xFFFF ||
        cdSize == 0xFFFFFFFF ||
        cdOffset == 0xFFFFFFFF) {
      final eocdAbs = tailStart + eocdAt;
      if (eocdAbs < 20) {
        throw const FormatException("备份文件不完整：zip64 目录缺失");
      }
      await raf.setPosition(eocdAbs - 20);
      final locator = await raf.read(20);
      if (locator.length == 20 && _u32(locator, 0) == 0x07064b50) {
        final z64Pos = _u64(locator, 8);
        if (z64Pos + 56 <= length) {
          await raf.setPosition(z64Pos);
          final z64 = await raf.read(56);
          if (z64.length == 56 && _u32(z64, 0) == 0x06064b50) {
            entries = _u64(z64, 32);
            cdSize = _u64(z64, 40);
            cdOffset = _u64(z64, 48);
          }
        }
      }
    }

    // 3. 目录本身要落在文件范围内，并且不能大到离谱
    if (cdOffset < 0 || cdSize <= 0 || cdOffset + cdSize > length) {
      throw const FormatException("备份文件不完整：zip 目录越界，导出可能被中断");
    }
    if (entries > 2000000 || cdSize > 128 * 1024 * 1024) {
      throw const FormatException("备份文件异常：zip 目录过大");
    }

    await raf.setPosition(cdOffset);
    final cd = await raf.read(cdSize);
    if (cd.length < cdSize) {
      throw const FormatException("备份文件不完整：zip 目录读取不完整");
    }

    // 4. 解析中央目录
    final list = <_ZipEntry>[];
    var p = 0;
    while (p + 46 <= cd.length) {
      if (_u32(cd, p) != 0x02014b50) {
        break;
      }
      final method = _u16(cd, p + 10);
      var compSize = _u32(cd, p + 20);
      var uncompSize = _u32(cd, p + 24);
      final nameLen = _u16(cd, p + 28);
      final extraLen = _u16(cd, p + 30);
      final commentLen = _u16(cd, p + 32);
      var localOffset = _u32(cd, p + 42);
      if (p + 46 + nameLen + extraLen > cd.length) {
        break;
      }
      final name =
          utf8.decode(cd.sublist(p + 46, p + 46 + nameLen), allowMalformed: true);

      // zip64 扩展字段（id = 0x0001）按「未压缩、压缩、偏移」顺序补齐
      if (compSize == 0xFFFFFFFF ||
          uncompSize == 0xFFFFFFFF ||
          localOffset == 0xFFFFFFFF) {
        final ex = cd.sublist(
            p + 46 + nameLen, p + 46 + nameLen + extraLen);
        var q = 0;
        while (q + 4 <= ex.length) {
          final id = _u16(ex, q);
          final size = _u16(ex, q + 2);
          if (id == 0x0001) {
            var r = q + 4;
            if (uncompSize == 0xFFFFFFFF && r + 8 <= ex.length) {
              uncompSize = _u64(ex, r);
              r += 8;
            }
            if (compSize == 0xFFFFFFFF && r + 8 <= ex.length) {
              compSize = _u64(ex, r);
              r += 8;
            }
            if (localOffset == 0xFFFFFFFF && r + 8 <= ex.length) {
              localOffset = _u64(ex, r);
            }
            break;
          }
          q += 4 + size;
        }
      }

      list.add(_ZipEntry(name, method, compSize, uncompSize, localOffset));
      p += 46 + nameLen + extraLen + commentLen;
    }
    if (list.isEmpty && entries > 0) {
      throw const FormatException("备份文件异常：zip 目录为空");
    }
    st.parseMicros += sw.elapsedMicroseconds;
    return _ParsedZip(list, length);
  } finally {
    await raf.close();
  }
}

/// 单线程解压。worker 池不可用、或备份太小时走这条。
Future<void> _extractSerial(
    String zipPath,
    int length,
    List<_ZipEntry> todo,
    String dest,
    ZipExtractStats st,
    int totalBytes,
    void Function(int done, int total)? onProgress) async {
  final sw = Stopwatch();
  int lap() {
    final v = sw.elapsedMicroseconds;
    sw.stop();
    sw.reset();
    return v;
  }

  final raf = await File(zipPath).open();
  try {
    var doneBytes = 0;
    var lastReport = 0;
    void report({bool force = false}) {
      if (onProgress == null) {
        return;
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      if (!force && now - lastReport < 100) {
        return;
      }
      lastReport = now;
      onProgress(doneBytes, totalBytes);
    }

    report(force: true);
    for (final entry in todo) {
      final name = entry.name.replaceAll('\\', '/');
      if (entry.localOffset + 30 > length) {
        throw FormatException("备份文件不完整：条目 $name 越界");
      }
      await raf.setPosition(entry.localOffset);
      final local = await raf.read(30);
      if (local.length < 30 || _u32(local, 0) != 0x04034b50) {
        throw FormatException("备份文件损坏：条目 $name 的头记录无效");
      }
      final dataStart =
          entry.localOffset + 30 + _u16(local, 26) + _u16(local, 28);
      if (dataStart + entry.compressedSize > length) {
        throw FormatException(
            "备份文件不完整：条目 $name 的数据被截断，导出可能被中断");
      }
      final out = File('$dest/$name');
      sw.start();
      await out.parent.create(recursive: true);
      st.mkdirMicros += lap();
      final base = doneBytes;
      await _extractEntry(raf, dataStart, entry, out, st, (written) {
        doneBytes = base + written;
        report();
      });
      // 条目结束也走节流：几万个小文件的备份否则会把端口塞满消息
      report();
      st.entries++;
      if (entry.method == 0) {
        st.storedEntries++;
      }
      st.compressedBytes += entry.compressedSize;
      st.uncompressedBytes += entry.uncompressedSize > 0 ? entry.uncompressedSize : 0;
    }
    // 收尾对齐到 100%，避免末尾条目大小未知时停在 99%
    doneBytes = totalBytes;
    report(force: true);
  } finally {
    await raf.close();
  }
}

/// 多 worker 解压：每个 worker 各开自己的 [RandomAccessFile]。
///
/// 共用一个句柄是不行的 —— `setPosition` 会互相践踏。
Future<void> _extractParallel(
    String zipPath,
    int length,
    List<_ZipEntry> todo,
    String dest,
    ZipExtractStats st,
    int totalBytes,
    void Function(int done, int total)? onProgress) async {
  final workers = todo.length < _extractWorkers ? todo.length : _extractWorkers;

  // 1. 父目录在这里一次性建好。
  //    几万条目通常只对应几百个不同目录，预建后 worker 里就不用
  //    create(recursive: true) —— 否则多个 isolate 会同时 mkdir 同一目录，
  //    在 Android 上表现为偶发的 PathExistsException / PathNotFoundException。
  final sw = Stopwatch();
  final dirs = <String>{dest};
  for (final e in todo) {
    final name = e.name.replaceAll('\\', '/');
    final slash = name.lastIndexOf('/');
    if (slash > 0) {
      dirs.add('$dest/${name.substring(0, slash)}');
    }
  }
  // 短的先建，父目录自然先于子目录存在
  final ordered = dirs.toList()..sort((a, b) => a.length.compareTo(b.length));
  for (final d in ordered) {
    sw.start();
    await Directory(d).create(recursive: true);
    st.mkdirMicros += sw.elapsedMicroseconds;
    sw.stop();
    sw.reset();
  }

  // 2. LPT：按大小降序，每次放进当前累计字节最少的那个 worker。
  //    比"降序后 i%N 轮转"更均衡 —— 大文件先各占一个 worker 起跑，
  //    小文件填平差距，长尾更短。
  final bins = List.generate(workers, (_) => <_ZipEntry>[]);
  final load = List.filled(workers, 0);
  final order = List<int>.generate(todo.length, (i) => i)
    ..sort((a, b) => todo[b].weight.compareTo(todo[a].weight));
  for (final i in order) {
    var best = 0;
    for (var k = 1; k < workers; k++) {
      if (load[k] < load[best]) {
        best = k;
      }
    }
    bins[best].add(todo[i]);
    load[best] += todo[i].weight;
  }

  // 3. 起 worker
  final port = ReceivePort();
  final doneBytes = List.filled(workers, 0);
  final finished = <int>{};
  final isolates = <Isolate>[];
  final completer = Completer<void>();
  var lastReport = 0;
  Object? failure;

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
      fail("解压线程出错: ${msg.isNotEmpty ? msg[0] : msg}");
      return;
    }
    if (msg is! Map) {
      return;
    }
    switch (msg["t"]) {
      case "p":
        doneBytes[(msg["w"] as num).toInt()] = (msg["d"] as num).toInt();
        if (onProgress != null) {
          final done = doneBytes.fold<int>(0, (a, b) => a + b);
          final now = DateTime.now().millisecondsSinceEpoch;
          if (done >= totalBytes || now - lastReport >= 100) {
            lastReport = now;
            onProgress(done, totalBytes);
          }
        }
        break;
      case "d":
        final w = (msg["w"] as num).toInt();
        if (finished.add(w)) {
          st.merge((msg["s"] as Map).cast<Object?, Object?>());
        }
        if (finished.length == workers && !completer.isCompleted) {
          completer.complete();
        }
        break;
      case "e":
        fail("解压失败: ${msg["m"]}");
        break;
    }
  });

  st.workers = workers;
  try {
    for (var i = 0; i < workers; i++) {
      isolates.add(await Isolate.spawn(
        _extractWorker,
        <Object>[
          port.sendPort,
          zipPath,
          length,
          dest,
          <List<Object>>[for (final e in bins[i]) e.pack()],
          i,
        ],
        errorsAreFatal: true,
        onError: port.sendPort,
      ));
    }
    onProgress?.call(0, totalBytes);
    await completer.future;
    if (failure != null) {
      throw failure!;
    }
    // 最后一个 worker 的收尾进度可能被节流吞掉, 这里补一次, 免得停在 99%
    onProgress?.call(totalBytes, totalBytes);
  } finally {
    for (final iso in isolates) {
      iso.kill(priority: Isolate.immediate);
    }
    port.close();
  }
}

/// worker 入口：解压分到的那一条目，进度按 100ms 节流回传。
///
/// 消息协议：
/// - `{"t": "p", "w": worker, "d": 已完成字节}`：进度
/// - `{"t": "d", "w": worker, "s": {...}}`：该 worker 的统计，完成
/// - `{"t": "e", "w": worker, "m": 错误}`：失败
///
/// 出错时立刻回传并退出，由主 isolate 杀掉其余 worker —— 临时目录
/// 本来就在调用方的 finally 里整个删掉，不会污染现有数据。
void _extractWorker(List<Object> args) async {
  final port = args[0] as SendPort;
  final zipPath = args[1] as String;
  final length = args[2] as int;
  final dest = args[3] as String;
  final raw = args[4] as List<List<Object>>;
  final index = args[5] as int;

  final st = ZipExtractStats();
  RandomAccessFile? raf;
  try {
    raf = await File(zipPath).open();
    var done = 0;
    var lastSent = 0;
    for (final e in raw) {
      final entry = _ZipEntry.unpack(e);
      final name = entry.name.replaceAll('\\', '/');
      if (entry.localOffset + 30 > length) {
        throw FormatException("备份文件不完整：条目 $name 越界");
      }
      await raf.setPosition(entry.localOffset);
      final local = await raf.read(30);
      if (local.length < 30 || _u32(local, 0) != 0x04034b50) {
        throw FormatException("备份文件损坏：条目 $name 的头记录无效");
      }
      final dataStart =
          entry.localOffset + 30 + _u16(local, 26) + _u16(local, 28);
      if (dataStart + entry.compressedSize > length) {
        throw FormatException(
            "备份文件不完整：条目 $name 的数据被截断，导出可能被中断");
      }
      // 父目录由主 isolate 预建，这里只开文件
      final base = done;
      await _extractEntry(
          raf, dataStart, entry, File('$dest/$name'), st, (written) {
        done = base + written;
        final now = DateTime.now().millisecondsSinceEpoch;
        if (now - lastSent >= 100) {
          lastSent = now;
          port.send(<String, Object>{"t": "p", "w": index, "d": done});
        }
      });
      st.entries++;
      if (entry.method == 0) {
        st.storedEntries++;
      }
      st.compressedBytes += entry.compressedSize;
      st.uncompressedBytes +=
          entry.uncompressedSize > 0 ? entry.uncompressedSize : 0;
    }
    port.send(<String, Object>{"t": "p", "w": index, "d": done});
    port.send(<String, Object>{"t": "d", "w": index, "s": st.toJson()});
  } catch (e) {
    try {
      port.send(<String, Object>{"t": "e", "w": index, "m": "$e"});
    } catch (_) {
      // 主 isolate 已经关掉端口（例如别的 worker 先失败了）
    }
  } finally {
    try {
      await raf?.close();
    } catch (_) {}
  }
}

/// 解压单条目：分块读、分块 inflate、分块落盘。
///
/// 落盘用 [RandomAccessFile.writeFrom] 并逐块 await —— 不能用 IOSink：
/// 它只是把数据塞进异步队列，喂得比写得快时整条流会滞留在内存里
/// （实测 800MB 的单条目会让峰值涨到 700MB 以上）。
Future<void> _extractEntry(RandomAccessFile src, int dataStart, _ZipEntry entry,
    File out, ZipExtractStats st, void Function(int written) onWritten) async {
  final openSw = Stopwatch()..start();
  final dst = await out.open(mode: FileMode.writeOnly);
  st.openCloseMicros += openSw.elapsedMicroseconds;
  final sw = Stopwatch();
  int lap() {
    final v = sw.elapsedMicroseconds;
    sw.stop();
    sw.reset();
    return v;
  }

  var written = 0;
  try {
    await src.setPosition(dataStart);
    var remaining = entry.compressedSize;

    if (entry.method == 0) {
      // stored：直接搬运
      while (remaining > 0) {
        sw.start();
        final chunk = await src.read(
            remaining > _zipChunkSize ? _zipChunkSize : remaining);
        st.readMicros += lap();
        if (chunk.isEmpty) {
          throw FormatException("条目 ${entry.name} 读取不完整");
        }
        sw.start();
        await dst.writeFrom(chunk);
        st.writeMicros += lap();
        written += chunk.length;
        remaining -= chunk.length;
        onWritten(written);
      }
    } else if (entry.method == 8) {
      // deflate：同步 inflate，输出立刻写盘
      final filter = RawZLibFilter.inflateFilter(raw: true);
      while (remaining > 0) {
        sw.start();
        final chunk = await src.read(
            remaining > _zipChunkSize ? _zipChunkSize : remaining);
        st.readMicros += lap();
        if (chunk.isEmpty) {
          throw FormatException("条目 ${entry.name} 读取不完整");
        }
        remaining -= chunk.length;
        sw.start();
        filter.process(chunk, 0, chunk.length);
        st.inflateMicros += lap();
        List<int>? outChunk;
        while (true) {
          sw.start();
          outChunk = filter.processed(flush: false);
          st.inflateMicros += lap();
          if (outChunk == null) {
            break;
          }
          sw.start();
          await dst.writeFrom(outChunk);
          st.writeMicros += lap();
          written += outChunk.length;
        }
        onWritten(written);
      }
      List<int>? tail;
      while (true) {
        sw.start();
        tail = filter.processed(flush: true, end: true);
        st.inflateMicros += lap();
        if (tail == null) {
          break;
        }
        sw.start();
        await dst.writeFrom(tail);
        st.writeMicros += lap();
        written += tail.length;
      }
      onWritten(written);
    } else {
      throw FormatException(
          "不支持的压缩方式 ${entry.method}（条目 ${entry.name}）");
    }

    if (entry.uncompressedSize > 0 && written != entry.uncompressedSize) {
      throw FormatException(
          "条目 ${entry.name} 解压后大小不符（$written/${entry.uncompressedSize}），备份已损坏");
    }
  } finally {
    sw.start();
    await dst.close();
    st.openCloseMicros += lap();
  }
}
