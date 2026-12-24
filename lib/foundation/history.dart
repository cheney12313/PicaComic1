import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/webdav.dart';
import 'package:sqlite3/sqlite3.dart';

part "image_favorites.dart";

abstract mixin class HistoryMixin {
  String get title;

  String? get subTitle;

  String get cover;

  String get target;

  Object? get maxPage => null;

  HistoryType get historyType;
}

final class HistoryType {
  static HistoryType get picacg => const HistoryType(0);

  static HistoryType get ehentai => const HistoryType(1);

  static HistoryType get jmComic => const HistoryType(2);

  static HistoryType get hitomi => const HistoryType(3);

  static HistoryType get htmanga => const HistoryType(4);

  static HistoryType get nhentai => const HistoryType(5);

  final int value;

  String get name {
    if (value >= 0 && value <= 5) {
      return ["picacg", "ehentai", "jm", "hitomi", "htmanga", "nhentai"][value];
    } else {
      return ComicSource.fromIntKey(value)?.name ?? "Unknown";
    }
  }

  const HistoryType(this.value);

  @override
  bool operator ==(Object other) =>
      other is HistoryType && other.value == value;

  @override
  int get hashCode => value.hashCode;

  ComicSource? get comicSource {
    if (value >= 0 && value <= 5) {
      return ComicSource.find(name);
    } else {
      return ComicSource.fromIntKey(value);
    }
  }
}

base class History extends LinkedListEntry<History> {
  HistoryType type;

  DateTime time;

  String title;

  String subtitle;

  String cover;

  /// 标记为0表示没有阅读位置记录
  int ep;

  int page;

  String target;

  Set<int> readEpisode;

  int? maxPage;

  History(this.type, this.time, this.title, this.subtitle, this.cover, this.ep,
      this.page, this.target,
      [this.readEpisode = const <int>{}, this.maxPage]);

  History.fromModel(
      {required HistoryMixin model,
      required this.ep,
      required this.page,
      this.readEpisode = const <int>{},
      DateTime? time})
      : type = model.historyType,
        title = model.title,
        subtitle = model.subTitle ?? '',
        cover = model.cover,
        target = model.target,
        time = time ?? DateTime.now();

  Map<String, dynamic> toMap() => {
        "type": type.value,
        "time": time.millisecondsSinceEpoch,
        "title": title,
        "subtitle": subtitle,
        "cover": cover,
        "ep": ep,
        "page": page,
        "target": target,
        "readEpisode": readEpisode.toList(),
        "max_page": maxPage
      };

  History.fromMap(Map<String, dynamic> map)
      : type = HistoryType(map["type"]),
        time = DateTime.fromMillisecondsSinceEpoch(map["time"]),
        title = map["title"],
        subtitle = map["subtitle"],
        cover = map["cover"],
        ep = map["ep"],
        page = map["page"],
        target = map["target"],
        readEpisode = Set<int>.from(
            (map["readEpisode"] as List<dynamic>?)?.toSet() ?? const <int>{}),
        maxPage = map["max_page"];

  @override
  String toString() {
    return 'NewHistory{type: $type, time: $time, title: $title, subtitle: $subtitle, cover: $cover, ep: $ep, page: $page, target: $target}';
  }

  History.fromRow(Row row)
      : type = HistoryType(row["type"]),
        time = DateTime.fromMillisecondsSinceEpoch(row["time"]),
        title = row["title"],
        subtitle = row["subtitle"],
        cover = row["cover"],
        ep = row["ep"],
        page = row["page"],
        target = row["target"],
        readEpisode = Set<int>.from((row["readEpisode"] as String)
            .split(',')
            .where((element) => element != "")
            .map((e) => int.parse(e))),
        maxPage = row["max_page"];

  static Future<History> findOrCreate(
    HistoryMixin model, {
    int ep = 0,
    int page = 0,
  }) async {
    var history = await HistoryManager().find(model.target);
    if (history != null) {
      return history;
    }
    history = History.fromModel(model: model, ep: ep, page: page);
    HistoryManager().addHistory(history);
    return history;
  }

  static Future<History> createIfNull(
      History? history, HistoryMixin model) async {
    if (history != null) {
      return history;
    }
    history = History.fromModel(model: model, ep: 0, page: 0);
    HistoryManager().addHistory(history);
    return history;
  }
}

class HistoryManager {
  static HistoryManager? cache;

  HistoryManager.create();

  factory HistoryManager() =>
      cache == null ? (cache = HistoryManager.create()) : cache!;

  late Database _db;

  int get length => _db.select("select count(*) from history;").first[0] as int;

  Map<String, bool>? _cachedHistory;

  bool get isInitialized => _cachedHistory != null;

  Future<void> tryUpdateDb() async {
    var file = File("${App.dataPath}/history_temp.db");
    if (!file.existsSync()) {
      LogManager.addLog(
          LogLevel.info, "HistoryManager.tryUpdateDb", "db file not exist");
      return;
    }
    Database? db;
    // TEMP(perf): 分段计时，定位合并阶段的真实耗时分布。测完删。
    final sw = Stopwatch()..start();
    try {
      db = sqlite3.open(file.path);
      final tables = db
          .select("SELECT name FROM sqlite_master WHERE type='table';")
          .map((element) => element["name"] as String)
          .toSet();
      if (!tables.contains("history")) {
        LogManager.addLog(LogLevel.warning, "HistoryManager.tryUpdateDb",
            "no history table in imported database");
        return;
      }
      var newHistory0 = db.select("""
      select * from history
      order by time DESC;
    """);
      final tRead = sw.elapsedMilliseconds;
      var newHistory = <History>[];
      var invalid = 0;
      for (var element in newHistory0) {
        try {
          newHistory.add(History.fromRow(element));
        } catch (e) {
          // 旧版本备份里的行可能缺少 readEpisode / max_page 等字段
          invalid++;
          if (invalid <= 5) {
            LogManager.addLog(LogLevel.warning,
                "HistoryManager.tryUpdateDb", "skip invalid history row: $e");
          }
        }
      }
      final tBuild = sw.elapsedMilliseconds;
      // 判重改成读一次内存集合：原来是每条一次 findSync，缓存命中之后还要
      // select * from history 把整行拉出来（只是为了判断"存在"）。
      // 插入用预编译语句 + 一个事务，并且不再走 addHistory —— addHistory 每条
      // 都会 updateCache()（全表重扫，O(N²)）和 saveData()（settings 原子写 +
      // SharedPreferences + Webdav），几千条时能吃掉好几分钟。
      if (_cachedHistory == null) {
        updateCache();
      }
      final existing = Set<String>.of(_cachedHistory!.keys);
      var skips = 0;
      var added = 0;
      PreparedStatement? insert;
      var inTransaction = false;
      try {
        insert = _db.prepare("""
          insert or ignore into history
            (target, title, subtitle, cover, time, type, ep, page, readEpisode, max_page)
          values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """);
        _db.execute("begin;");
        inTransaction = true;
        for (var history in newHistory) {
          if (existing.contains(history.target)) {
            skips++;
            continue;
          }
          insert.execute([
            history.target,
            history.title,
            history.subtitle,
            history.cover,
            history.time.millisecondsSinceEpoch,
            history.type.value,
            history.ep,
            history.page,
            history.readEpisode.join(','),
            history.maxPage,
          ]);
          existing.add(history.target);
          added++;
        }
        _db.execute("commit;");
        inTransaction = false;
      } catch (e) {
        if (inTransaction) {
          try {
            _db.execute("rollback;");
          } catch (_) {
            // ignore
          }
        }
        // 批量失败不做逐条降级重试：宁可这一次历史没并进来，也不要再掉回
        // 那条 O(N²) 的慢路径（一次回滚比卡几分钟好）。
        LogManager.addLog(
            LogLevel.error, "HistoryManager.tryUpdateDb", "bulk merge failed: $e");
      } finally {
        insert?.dispose();
      }
      final tMerge = sw.elapsedMilliseconds;
      if (added > 0) {
        updateCache();
      }
      LogManager.addLog(LogLevel.info, "HistoryManager",
          "merge history, skipped $skips, added $added (invalid $invalid)");
      LogManager.addLog(
          LogLevel.info,
          "Perf/Merge",
          "历史合计 ${sw.elapsedMilliseconds}ms | 读表 ${tRead}ms "
              "构造 ${tBuild - tRead}ms 判重+插入 ${tMerge - tBuild}ms "
              "| ${newHistory.length} 条, 跳过 $skips, 新增 $added, 非法 $invalid");

      //import favorite images
      // 旧版本备份里可能根本没有这张表
      if (tables.contains("image_favorites")) {
        skips = 0;
        ImageFavoriteManager.init();
        var newImages0 = db.select("select * from image_favorites;");
        var newImages = <ImageFavorite>[];
        for (var row in newImages0) {
          try {
            newImages.add(ImageFavorite(row["id"], row["cover"], row["title"],
                row["ep"], row["page"], jsonDecode(row["other"])));
          } catch (e) {
            LogManager.addLog(LogLevel.warning,
                "HistoryManager.tryUpdateDb", "skip invalid image row: $e");
          }
        }
        for (var image in newImages) {
          try {
            if (ImageFavoriteManager.exist(image.id, image.ep, image.page)) {
              skips++;
            } else {
              ImageFavoriteManager.add(image);
              LogManager.addLog(LogLevel.info, "HistoryManager",
                  "merge favorite image ep ${image.ep} page ${image.page} @ ${image.id}");
            }
          } catch (e) {
            LogManager.addLog(LogLevel.warning, "HistoryManager.tryUpdateDb",
                "skip image ${image.id}: $e");
          }
        }
        LogManager.addLog(LogLevel.info, "HistoryManager",
            "merge favorite images, skipped $skips, added ${newImages.length - skips}");
      }
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error, "HistoryManager.tryUpdateDb", "$e\n$s");
    } finally {
      try {
        db?.dispose();
      } catch (e) {
        // ignore
      }
      try {
        if (file.existsSync()) {
          file.deleteSync();
        }
      } catch (e) {
        // ignore
      }
      LogManager.addLog(LogLevel.info, "Perf/Merge",
          "历史收尾 ${sw.elapsedMilliseconds}ms (dispose+删临时库)");
    }
  }

  Future<void> init() async {
    _db = sqlite3.open("${App.dataPath}/history.db");

    _db.execute("""
        create table if not exists history  (
          target text primary key,
          title text,
          subtitle text,
          cover text,
          time int,
          type int,
          ep int,
          page int,
          readEpisode text,
          max_page int
        );
      """);

    // 检查是否有max_page字段, 如果没有则添加
    var res = _db.select("""
      PRAGMA table_info(history);
    """);
    if (res.every((row) => row["name"] != "max_page")) {
      _db.execute("""
        alter table history
        add column max_page int;
      """);
    }

    // 迁移早期版本的数据
    var file = File("${App.dataPath}/history.json");
    if (file.existsSync()) {
      readDataFromJson(jsonDecode(file.readAsStringSync()));
      file.deleteSync();
    }

    ImageFavoriteManager.init();
  }

  void readDataFromJson(List<dynamic> json) {
    var history = LinkedList<History>();
    for (var h in json) {
      history.add(History.fromMap((h as Map<String, dynamic>)));
    }
    // do not clear previous history
    for (var element in history) {
      if (findSync(element.target) == null) addHistory(element);
    }
    vacuum();
  }

  void saveData() async {
    Webdav.uploadData();
  }

  /// add history. if exists, update time.
  ///
  /// This function would be called when user start reading.
  Future<void> addHistory(History newItem) async {
    var res = _db.select("""
      select * from history
      where target == ?;
    """, [newItem.target]);
    if (res.isEmpty) {
      _db.execute("""
        insert into history (target, title, subtitle, cover, time, type, ep, page, readEpisode, max_page)
        values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
      """, [
        newItem.target,
        newItem.title,
        newItem.subtitle,
        newItem.cover,
        newItem.time.millisecondsSinceEpoch,
        newItem.type.value,
        newItem.ep,
        newItem.page,
        newItem.readEpisode.join(','),
        newItem.maxPage
      ]);
    } else {
      _db.execute("""
        update history
        set time = ${DateTime.now().millisecondsSinceEpoch}
        where target == ?;
      """, [newItem.target]);
    }
    saveData();
    updateCache();
  }

  ///退出阅读器时调用此函数, 修改阅读位置
  Future<void> saveReadHistory(History history,
      [bool updateMePage = true]) async {
    _db.execute("""
        update history
        set time = ${DateTime.now().millisecondsSinceEpoch}, ep = ?, page = ?, readEpisode = ?, max_page = ?
        where target == ?;
    """, [
      history.ep,
      history.page,
      history.readEpisode.join(','),
      history.maxPage,
      history.target
    ]);
    if (updateMePage) {
      scheduleMicrotask(() {
        StateController.findOrNull(tag: "me_page")?.update();
      });
    }
  }

  void clearHistory() {
    _db.execute("delete from history;");
    updateCache();
  }

  void remove(String id) async {
    _db.execute("""
      delete from history
      where target == '$id';
    """);
    updateCache();
  }

  Future<History?> find(String target) async {
    return findSync(target);
  }

  void updateCache() {
    _cachedHistory = {};
    var res = _db.select("""
        select * from history;
      """);
    for (var element in res) {
      _cachedHistory![element["target"] as String] = true;
    }
  }

  History? findSync(String target) {
    if(_cachedHistory == null) {
      updateCache();
    }
    if (!_cachedHistory!.containsKey(target)) {
      return null;
    }

    var res = _db.select("""
      select * from history
      where target == ?;
    """, [target]);
    if (res.isEmpty) {
      return null;
    }
    return History.fromRow(res.first);
  }

  List<History> getAll() {
    var res = _db.select("""
      select * from history
      order by time DESC;
    """);
    return res.map((element) => History.fromRow(element)).toList();
  }

  void vacuum() {
    _db.execute("""
      vacuum;
    """);
  }

  /// 获取最近一周的阅读数据, 用于生成图表, List中的元素是当天阅读的漫画数量
  List<int> getWeekData(int days) {
    var res = _db.select("""
      select * from history
      where time > ${DateTime.now().add(Duration(days: 1 - days)).millisecondsSinceEpoch}
      order by time ASC;
    """);
    var data = List<int>.filled(days, 0);
    for (var element in res) {
      var time = DateTime.fromMillisecondsSinceEpoch(element["time"] as int);
      data[DateTime.now().difference(time).inDays]++;
    }
    return data.reversed.toList();
  }

  /// 获取最近阅读的漫画
  List<History> getRecent() {
    var res = _db.select("""
      select * from history
      order by time DESC
      limit 20;
    """);
    return res.map((element) => History.fromRow(element)).toList();
  }

  /// 获取历史记录的数量
  int count() {
    var res = _db.select("""
      select count(*) from history;
    """);
    return res.first[0] as int;
  }
}
