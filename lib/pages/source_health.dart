// 放到 lib/pages/source_health.dart
// 给 Venera 增加「批量失效检查」：逐个用源自己的接口发真实请求，
// 分成 正常 / 可疑（能连上但拿不到数据）/ 失效（报错或超时），可一键删除。

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:venera/components/components.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';

enum HealthStatus { ok, empty, dead }

class SourceHealthResult {
  final String key;
  final String name;
  final HealthStatus status;
  final String detail;

  const SourceHealthResult({
    required this.key,
    required this.name,
    required this.status,
    required this.detail,
  });

  bool get isDead => status == HealthStatus.dead;

  bool get isEmpty => status == HealthStatus.empty;
}

class SourceHealth {
  static const int concurrency = 6;

  static const Duration timeout = Duration(seconds: 20);

  static const List<String> keywords = ["漫画", "海贼王"];

  /// 体检全部已安装源，失效的排最前面
  static Future<List<SourceHealthResult>> checkAll({
    void Function(int done, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final sources = ComicSource.all();
    final total = sources.length;
    final results = <SourceHealthResult>[];
    var index = 0;
    var done = 0;

    Future<void> worker() async {
      while (true) {
        if (isCancelled?.call() ?? false) return;
        if (index >= total) return;
        final source = sources[index++];
        final r = await checkOne(source);
        results.add(r);
        done++;
        onProgress?.call(done, total);
      }
    }

    final n = total == 0 ? 1 : (total < concurrency ? total : concurrency);
    await Future.wait(List.generate(n, (_) => worker()));

    results.sort((a, b) {
      final ra = a.isDead ? 0 : (a.isEmpty ? 1 : 2);
      final rb = b.isDead ? 0 : (b.isEmpty ? 1 : 2);
      if (ra != rb) return ra.compareTo(rb);
      return a.name.compareTo(b.name);
    });
    return results;
  }

  /// 单个源：优先测搜索接口，其次测探索页；都没有就跳过
  static Future<SourceHealthResult> checkOne(ComicSource source) async {
    final search = source.searchPageData;
    if (search?.loadPage != null) {
      return _probeSearch(source, search!);
    }
    for (final page in source.explorePages) {
      if (page.loadPage != null) {
        return _probeExplore(source, page);
      }
    }
    return SourceHealthResult(
      key: source.key,
      name: source.name,
      status: HealthStatus.empty,
      detail: "没有搜索/探索接口，跳过",
    );
  }

  static Future<SourceHealthResult> _probeSearch(
    ComicSource source,
    SearchPageData search,
  ) async {
    final options = search.searchOptions
            ?.map((e) => e.defaultValue)
            .toList(growable: false) ??
        const <String>[];
    String? lastError;
    for (final kw in keywords) {
      try {
        final res = await search
            .loadPage!(kw, 1, List<String>.from(options))
            .timeout(timeout);
        if (!res.success) {
          lastError = res.errorMessage ?? "搜索失败";
          break;
        }
        final count = res.dataOrNull?.length ?? 0;
        if (count > 0) {
          return SourceHealthResult(
            key: source.key,
            name: source.name,
            status: HealthStatus.ok,
            detail: "搜索「$kw」返回 $count 条",
          );
        }
      } on TimeoutException {
        return SourceHealthResult(
          key: source.key,
          name: source.name,
          status: HealthStatus.dead,
          detail: "搜索超时 ${timeout.inSeconds} 秒",
        );
      } catch (e) {
        lastError = e.toString();
        break;
      }
    }
    if (lastError != null) {
      return SourceHealthResult(
        key: source.key,
        name: source.name,
        status: HealthStatus.dead,
        detail: lastError,
      );
    }
    return SourceHealthResult(
      key: source.key,
      name: source.name,
      status: HealthStatus.empty,
      detail: "能连上但搜不到任何结果",
    );
  }

  static Future<SourceHealthResult> _probeExplore(
    ComicSource source,
    ExplorePageData page,
  ) async {
    try {
      final res = await page.loadPage!(1).timeout(timeout);
      if (!res.success) {
        return SourceHealthResult(
          key: source.key,
          name: source.name,
          status: HealthStatus.dead,
          detail: res.errorMessage ?? "探索页失败",
        );
      }
      final count = res.dataOrNull?.length ?? 0;
      if (count > 0) {
        return SourceHealthResult(
          key: source.key,
          name: source.name,
          status: HealthStatus.ok,
          detail: "探索页返回 $count 条",
        );
      }
      return SourceHealthResult(
        key: source.key,
        name: source.name,
        status: HealthStatus.empty,
        detail: "探索页能连上但没有内容",
      );
    } on TimeoutException {
      return SourceHealthResult(
        key: source.key,
        name: source.name,
        status: HealthStatus.dead,
        detail: "探索页超时 ${timeout.inSeconds} 秒",
      );
    } catch (e) {
      return SourceHealthResult(
        key: source.key,
        name: source.name,
        status: HealthStatus.dead,
        detail: e.toString(),
      );
    }
  }

  static Future<void> removeAll(List<String> keys) async {
    for (final key in keys) {
      ComicSourceManager().remove(key);
    }
    await ComicSourceManager().reload();
    App.forceRebuild();
  }
}

class SourceHealthButton extends StatefulWidget {
  const SourceHealthButton({super.key});

  @override
  State<SourceHealthButton> createState() => _SourceHealthButtonState();
}

class _SourceHealthButtonState extends State<SourceHealthButton> {
  bool isLoading = false;

  void check() async {
    final all = ComicSource.all();
    if (all.isEmpty) {
      context.showMessage(message: "还没有安装任何漫画源");
      return;
    }
    setState(() => isLoading = true);
    var cancelled = false;
    final controller = showLoadingDialog(
      App.rootContext,
      message: "批量检查中",
      withProgress: true,
      onCancel: () => cancelled = true,
      barrierDismissible: false,
    );
    List<SourceHealthResult> results = [];
    try {
      results = await SourceHealth.checkAll(
        onProgress: (done, total) => controller.setProgress(done / total),
        isCancelled: () => cancelled,
      );
    } catch (e) {
      controller.close();
      setState(() => isLoading = false);
      App.rootContext.showMessage(message: e.toString());
      return;
    }
    controller.close();
    setState(() => isLoading = false);
    if (cancelled) return;

    final dead = results.where((e) => e.isDead).toList();
    final empty = results.where((e) => e.isEmpty).toList();
    final okCount = results.length - dead.length - empty.length;

    if (dead.isEmpty && empty.isEmpty) {
      App.rootContext.showMessage(message: "全部 ${results.length} 个源都正常");
      return;
    }
    _showResult(dead, empty, okCount, results.length);
  }

  void _showResult(
    List<SourceHealthResult> dead,
    List<SourceHealthResult> empty,
    int okCount,
    int total,
  ) async {
    final buffer = StringBuffer();
    buffer.writeln("共 $total 个源：正常 $okCount、失效 ${dead.length}、可疑 ${empty.length}");
    if (dead.isNotEmpty) {
      buffer.writeln("");
      buffer.writeln("【失效】");
      for (final e in dead) {
        buffer.writeln("· ${e.name}：${e.detail}");
      }
    }
    if (empty.isNotEmpty) {
      buffer.writeln("");
      buffer.writeln("【可疑：能连上但没数据，可能需登录或限流】");
      for (final e in empty) {
        buffer.writeln("· ${e.name}：${e.detail}");
      }
    }
    final text = buffer.toString();

    var action = 0; // 1 = 只删失效, 2 = 全删
    await showDialog(
      context: App.rootContext,
      builder: (context) {
        return ContentDialog(
          title: "批量失效检查结果",
          content: SingleChildScrollView(
            child: Text(text).paddingHorizontal(16),
          ),
          actions: [
            TextButton(
              onPressed: () => context.pop(),
              child: const Text("取消"),
            ),
            if (empty.isNotEmpty)
              TextButton(
                onPressed: () {
                  action = 2;
                  context.pop();
                },
                child: Text("全删 ${dead.length + empty.length}"),
              ),
            if (dead.isNotEmpty)
              FilledButton(
                onPressed: () {
                  action = 1;
                  context.pop();
                },
                child: Text("删失效 ${dead.length}"),
              ),
          ],
        );
      },
    );

    final toRemove = action == 1
        ? dead
        : action == 2
            ? [...dead, ...empty]
            : <SourceHealthResult>[];
    if (toRemove.isEmpty) return;
    await SourceHealth.removeAll(toRemove.map((e) => e.key).toList());
    App.rootContext.showMessage(message: "已删除 ${toRemove.length} 个源");
  }

  @override
  Widget build(BuildContext context) {
    return FilledButton.tonalIcon(
      icon: isLoading
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.network_check),
      label: const Text("批量失效检查"),
      onPressed: check,
    );
  }
}
