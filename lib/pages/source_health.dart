// 放到 lib/pages/source_health.dart
// Venera「批量失效检查」：逐个用源自己的接口发真实请求，
// 分 正常 / 失效 / 可疑，结果页可逐项勾选后删除。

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
      final ra = a.isDead ? 0 : (a.isEmpty ? 1 : 2);
      final rb = b.isDead ? 0 : (b.isEmpty ? 1 : 2);
      if (ra != rb) return ra.compareTo(rb);
      return a.name.compareTo(b.name);
    });
    return results;
  }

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
    if (ComicSource.all().isEmpty) {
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

    final selected = await showDialog<List<String>>(
      context: App.rootContext,
      builder: (ctx) => _HealthResultDialog(
        dead: dead,
        empty: empty,
        okCount: okCount,
        total: results.length,
      ),
    );
    if (selected == null || selected.isEmpty) return;
    await SourceHealth.removeAll(selected);
    App.rootContext.showMessage(message: "已删除 ${selected.length} 个源");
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

/// 检查结果面板：统计胶囊 + 可勾选列表
class _HealthResultDialog extends StatefulWidget {
  const _HealthResultDialog({
    required this.dead,
    required this.empty,
    required this.okCount,
    required this.total,
  });

  final List<SourceHealthResult> dead;
  final List<SourceHealthResult> empty;
  final int okCount;
  final int total;

  @override
  State<_HealthResultDialog> createState() => _HealthResultDialogState();
}

class _HealthResultDialogState extends State<_HealthResultDialog> {
  late Set<String> selected;

  List<SourceHealthResult> get items => [...widget.dead, ...widget.empty];

  @override
  void initState() {
    super.initState();
    // 默认只勾失效的，可疑的要人工确认
    selected = widget.dead.map((e) => e.key).toSet();
  }

  void _toggle(String key) {
    setState(() {
      if (!selected.remove(key)) {
        selected.add(key);
      }
    });
  }

  Color _color(HealthStatus s) {
    switch (s) {
      case HealthStatus.dead:
        return Colors.red;
      case HealthStatus.empty:
        return Colors.orange;
      case HealthStatus.ok:
        return Colors.green;
    }
  }

  IconData _icon(HealthStatus s) {
    switch (s) {
      case HealthStatus.dead:
        return Icons.error_outline;
      case HealthStatus.empty:
        return Icons.help_outline;
      case HealthStatus.ok:
        return Icons.check_circle_outline;
    }
  }

  String _label(HealthStatus s) {
    switch (s) {
      case HealthStatus.dead:
        return "失效";
      case HealthStatus.empty:
        return "可疑";
      case HealthStatus.ok:
        return "正常";
    }
  }

  Widget _chip(String text, int count, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        "$text $count",
        style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final allSelected = selected.length == items.length && items.isNotEmpty;

    return ContentDialog(
      title: "批量失效检查",
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _chip("正常", widget.okCount, Colors.green),
                _chip("失效", widget.dead.length, Colors.red),
                _chip("可疑", widget.empty.length, Colors.orange),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: [
                TextButton(
                  onPressed: () {
                    setState(() {
                      if (allSelected) {
                        selected.clear();
                      } else {
                        selected = items.map((e) => e.key).toSet();
                      }
                    });
                  },
                  child: Text(allSelected ? "取消全选" : "全选"),
                ),
                TextButton(
                  onPressed: () {
                    setState(() {
                      selected = widget.dead.map((e) => e.key).toSet();
                    });
                  },
                  child: const Text("只选失效"),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          SizedBox(
            height: 340,
            child: items.isEmpty
                ? const Center(child: Text("没有失效源"))
                : ListView.separated(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    itemCount: items.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, i) {
                      final e = items[i];
                      final on = selected.contains(e.key);
                      return InkWell(
                        onTap: () => _toggle(e.key),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(8, 6, 16, 6),
                          child: Row(
                            children: [
                              Checkbox(
                                value: on,
                                visualDensity: VisualDensity.compact,
                                onChanged: (_) => _toggle(e.key),
                              ),
                              Icon(_icon(e.status),
                                  size: 18, color: _color(e.status)),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Flexible(
                                          child: Text(
                                            e.name,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: theme.textTheme.bodyMedium
                                                ?.copyWith(
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        Text(
                                          _label(e.status),
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: _color(e.status),
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      e.detail,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.bodySmall?.copyWith(
                                        color: theme
                                            .colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text("取消"),
        ),
        FilledButton(
          onPressed: selected.isEmpty
              ? null
              : () => Navigator.of(context).pop(selected.toList()),
          child: Text("删除 ${selected.length} 个"),
        ),
      ],
    );
  }
}
