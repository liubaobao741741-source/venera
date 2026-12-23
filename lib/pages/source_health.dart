// 放到 lib/pages/source_health.dart
// 给 Venera 增加「检查失效源」按钮：逐个体检已安装的漫画源，列出打不开的，可一键删掉。

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:venera/components/components.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/utils/translations.dart';

/// 单个源的体检结果
class SourceHealthResult {
  final String key;
  final String name;
  final bool ok;
  final String detail;

  const SourceHealthResult({
    required this.key,
    required this.name,
    required this.ok,
    required this.detail,
  });
}

class SourceHealth {
  /// 并发数，太大会被站点限流，6 个比较稳
  static const int concurrency = 6;

  /// 体检全部已安装源，返回结果（失效的排在前面）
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
        results.add(await checkOne(source));
        done++;
        onProgress?.call(done, total);
      }
    }

    final n = total == 0 ? 1 : (total < concurrency ? total : concurrency);
    await Future.wait(List.generate(n, (_) => worker()));
    results.sort((a, b) {
      if (a.ok == b.ok) return a.name.compareTo(b.name);
      return a.ok ? 1 : -1;
    });
    return results;
  }

  /// 用源自己的搜索接口发一次真实请求：能返回数据 = 活着；报错/超时 = 失效
  static Future<SourceHealthResult> checkOne(ComicSource source) async {
    final search = source.searchPageData;
    if (search?.loadPage == null) {
      return SourceHealthResult(
        key: source.key,
        name: source.name,
        ok: true,
        detail: "无搜索接口，跳过",
      );
    }
    try {
      final res = await search!
          .loadPage!("漫画", 1, const <String>[])
          .timeout(const Duration(seconds: 25));
      if (res.success) {
        final count = res.dataOrNull?.length ?? 0;
        return SourceHealthResult(
          key: source.key,
          name: source.name,
          ok: true,
          detail: "搜索返回 $count 条",
        );
      }
      return SourceHealthResult(
        key: source.key,
        name: source.name,
        ok: false,
        detail: res.errorMessage ?? "搜索失败",
      );
    } on TimeoutException {
      return SourceHealthResult(
        key: source.key,
        name: source.name,
        ok: false,
        detail: "超时 25s",
      );
    } catch (e) {
      return SourceHealthResult(
        key: source.key,
        name: source.name,
        ok: false,
        detail: e.toString(),
      );
    }
  }

  /// 批量删除
  static Future<void> removeAll(List<String> keys) async {
    for (final key in keys) {
      ComicSourceManager().remove(key);
    }
    await ComicSourceManager().reload();
    App.forceRebuild();
  }
}

/// 放在漫画源页面操作栏里的按钮
class SourceHealthButton extends StatefulWidget {
  const SourceHealthButton({super.key});

  @override
  State<SourceHealthButton> createState() => _SourceHealthButtonState();
}

class _SourceHealthButtonState extends State<SourceHealthButton> {
  bool isLoading = false;

  void check() async {
    if (ComicSource.all().isEmpty) {
      context.showMessage(message: "No comic source".tl);
      return;
    }
    setState(() => isLoading = true);
    var cancelled = false;
    final controller = showLoadingDialog(
      App.rootContext,
      message: "Checking".tl,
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
    final dead = results.where((e) => !e.ok).toList();
    if (dead.isEmpty) {
      App.rootContext.showMessage(message: "All sources work".tl);
      return;
    }
    _showResult(dead, results.length);
  }

  void _showResult(List<SourceHealthResult> dead, int total) async {
    final text = dead.map((e) => "${e.name}: ${e.detail}").join("\n");
    var doDelete = false;
    await showDialog(
      context: App.rootContext,
      builder: (context) {
        return ContentDialog(
          title: "Dead sources (${dead.length}/$total)".tl,
          content: SingleChildScrollView(
            child: Text(text).paddingHorizontal(16),
          ),
          actions: [
            TextButton(
              onPressed: () => context.pop(),
              child: Text("Cancel".tl),
            ),
            FilledButton(
              onPressed: () {
                doDelete = true;
                context.pop();
              },
              child: Text("Delete all".tl),
            ),
          ],
        );
      },
    );
    if (doDelete) {
      await SourceHealth.removeAll(dead.map((e) => e.key).toList());
      App.rootContext.showMessage(message: "Deleted ${dead.length} sources");
    }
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
      label: const Text("Check dead sources"),
      onPressed: check,
    );
  }
}
