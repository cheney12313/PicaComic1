import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:zip_flutter/src/generated_bindings.dart';

/// 直接用 zip_flutter 的 C 接口写包, 不经过它的 `ZipFile` 包装。
///
/// 两个原因:
/// 1. 多线程写要把同一个 `zip_t*` 交给多个 native 线程, 而 [ZipFile] 把句柄
///    藏在私有字段里, 外部拿不到;
/// 2. 它的 `addFilesAsync` 用 Finalizer 托管传给 native 的字符串, 轮询等待
///    期间只要 GC 跑一次, native 线程就可能读到已释放的路径 —— 在几分钟的
///    大备份上这不是"可能", 是迟早。这里自己 malloc / free, 生命周期明确。
///
/// native 侧的 `zip_entry_thread_write_files` 每个调用起一个线程, 文件小于
/// 20MB 时"读文件 + crc32 + deflate"都在锁外, 只有写包是串行的; 大于等于
/// 20MB 或空文件则整段持锁 (见 `src/zip.cc: compressFile`)。
class ZipWriter {
  ZipWriter._(this._zip);

  final ffi.Pointer<zip_t> _zip;

  /// 20MB: 与 `src/zip.cc: compressFile` 里那个整段持锁的阈值一致。
  static const int bigEntryBytes = 20 * 1024 * 1024;

  static final NativeLibrary _lib = NativeLibrary(_openLib());

  static ffi.DynamicLibrary _openLib() {
    if (Platform.isAndroid || Platform.isLinux) {
      return ffi.DynamicLibrary.open('libzip_flutter.so');
    }
    if (Platform.isMacOS || Platform.isIOS) {
      return ffi.DynamicLibrary.open('zip_flutter.framework/zip_flutter');
    }
    if (Platform.isWindows) {
      return ffi.DynamicLibrary.open('zip_flutter.dll');
    }
    throw UnsupportedError('Unknown platform: ${Platform.operatingSystem}');
  }

  /// 创建新包 (覆盖同名文件), 压缩级别默认 6 —— 与 [ZipFile.open] 一致。
  factory ZipWriter.open(String path, {int level = 6}) {
    final name = path.toNativeUtf8();
    try {
      final zip = _lib.zip_open(name.cast(), level, 0x77 /* 'w' */);
      if (zip == ffi.nullptr) {
        throw ZipWriteException("无法创建压缩包: $path", -1);
      }
      return ZipWriter._(zip);
    } finally {
      malloc.free(name);
    }
  }

  /// 单文件串行写入。大于 20MB 的条目走这条, 反正它会把整个包锁住。
  void addFile(String entryName, String filePath) {
    final name = entryName.toNativeUtf8();
    final file = filePath.toNativeUtf8();
    try {
      var res = _lib.zip_entry_open(_zip, name.cast());
      if (res < 0) {
        throw ZipWriteException("打开条目失败: $entryName", res);
      }
      res = _lib.zip_entry_fwrite(_zip, file.cast());
      if (res < 0) {
        throw ZipWriteException("写入失败: $filePath → $entryName", res);
      }
      res = _lib.zip_entry_close(_zip);
      if (res < 0) {
        throw ZipWriteException("关闭条目失败: $entryName", res);
      }
    } finally {
      malloc.free(name);
      malloc.free(file);
    }
  }

  /// 把 [items] (每项是 `[包内名字, 源文件路径]`) 交给一个 native 线程写。
  ///
  /// 可以同时 await 多个调用, 每个调用一个线程; 内部按 5ms 轮询状态,
  /// 不阻塞所在 isolate 的事件循环 (所以多个调用才能真正并行)。
  Future<void> addFilesAsync(List<List<String>> items,
      {int pollMillis = 5}) async {
    if (items.isEmpty) {
      return;
    }
    final count = items.length;
    final names = malloc<ffi.Pointer<ffi.Char>>(count);
    final files = malloc<ffi.Pointer<ffi.Char>>(count);
    final allocated = <ffi.Pointer<Utf8>>[];
    try {
      for (var i = 0; i < count; i++) {
        final name = items[i][0].toNativeUtf8();
        allocated.add(name);
        names[i] = name.cast();
        final file = items[i][1].toNativeUtf8();
        allocated.add(file);
        files[i] = file.cast();
      }
      final handler =
          _lib.zip_entry_thread_write_files(_zip, names, files, count);
      while (true) {
        final status = _lib.zip_thread_write_status(_zip, handler);
        if (status == 1 /* OK */) {
          return;
        }
        if (status == 2 /* ERROR */) {
          throw const ZipWriteException("多线程写入失败", -1);
        }
        await Future<void>.delayed(Duration(milliseconds: pollMillis));
      }
    } finally {
      // 线程到这里已经结束 (正常返回或 ERROR), 释放是安全的
      for (final p in allocated) {
        malloc.free(p);
      }
      malloc.free(names);
      malloc.free(files);
    }
  }

  /// 收尾: 内部会 join 所有线程并写中央目录。
  void close() {
    _lib.zip_close(_zip);
  }
}

class ZipWriteException implements Exception {
  const ZipWriteException(this.message, this.code);

  final String message;
  final int code;

  @override
  String toString() => "$message (code $code)";
}
