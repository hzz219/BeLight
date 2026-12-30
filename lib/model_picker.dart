import 'package:flutter/material.dart';

import 'model_catalog.dart';

class ModelPicker extends StatefulWidget {
  const ModelPicker({
    super.key,
    required this.catalog,
    required this.preset,
    required this.current,
    required this.retry,
    required this.insecure,
  });
  final ModelCatalog catalog;
  final String? preset;
  final String current;
  final VoidCallback? retry;
  final bool insecure;
  @override
  State<ModelPicker> createState() => _ModelPickerState();
}

class _ModelPickerState extends State<ModelPicker> {
  String filter = '';
  final search = TextEditingController();
  final scroll = ScrollController();

  @override
  void dispose() {
    search.dispose();
    scroll.dispose();
    super.dispose();
  }

  Future<void> manual() async {
    final form = GlobalKey<FormState>();
    var value = widget.current;
    final result = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        scrollable: true,
        title: const Text('手动输入模型'),
        content: Form(
          key: form,
          child: TextFormField(
            initialValue: value,
            autofocus: true,
            autocorrect: false,
            decoration: const InputDecoration(labelText: '模型 ID'),
            validator: (text) => text!.trim().isEmpty ? '请填写模型 ID' : null,
            onChanged: (text) => value = text.trim(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) Navigator.pop(dialog, value);
            },
            child: const Text('确定'),
          ),
        ],
      ),
    );
    if (mounted && result != null) Navigator.pop(context, result);
  }

  ModelInput inputFor(String id) => widget.catalog.models[id] ?? modelInput(id);

  int rank(String id) {
    if (id == widget.current) return -2;
    if (id == 'glm-5.3-flash') return -1;
    return inputFor(id).index;
  }

  @override
  Widget build(BuildContext context) {
    final catalog = widget.catalog;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('选择模型'),
        actions: [TextButton(onPressed: manual, child: const Text('手动输入'))],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: TextField(
                    autocorrect: false,
                    controller: search,
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search),
                      hintText: '搜索模型',
                      suffixIcon: search.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: '清空搜索',
                              icon: const Icon(Icons.clear),
                              onPressed: () {
                                search.clear();
                                scroll.jumpTo(0);
                                setState(() => filter = '');
                              },
                            ),
                    ),
                    onChanged: (v) {
                      scroll.jumpTo(0);
                      setState(() => filter = searchKey(v));
                    },
                  ),
                ),
                Expanded(
                  child: ListenableBuilder(
                    listenable: catalog,
                    builder: (context, _) {
                      final live = catalog.models.keys.toSet();
                      final common =
                          commonModels[widget.preset] ?? const <String>[];
                      final current = widget.current;
                      bool matches(String id) => searchKey(id).contains(filter);
                      final sections = <String, List<String>>{
                        if (current.isNotEmpty &&
                            !live.contains(current) &&
                            !common.contains(current))
                          '当前配置': [current],
                        '模型列表': live.toList(),
                        '常用备选 · 未验证权限': common
                            .where((id) => !live.contains(id))
                            .toList(),
                      };
                      final rows = <({String label, bool heading})>[];
                      for (final section in sections.entries) {
                        final ids = section.value.where(matches).toList()
                          ..sort((a, b) {
                            final order = rank(a).compareTo(rank(b));
                            return order == 0 ? a.compareTo(b) : order;
                          });
                        if (ids.isEmpty) continue;
                        rows.add((label: section.key, heading: true));
                        rows.addAll(
                          ids.map((id) => (label: id, heading: false)),
                        );
                      }
                      return ListView.builder(
                        controller: scroll,
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        itemCount: rows.length + 2,
                        itemBuilder: (context, index) {
                          if (index == 0) {
                            if (catalog.loading) {
                              return const Column(
                                children: [
                                  LinearProgressIndicator(),
                                  Text('正在获取模型…'),
                                ],
                              );
                            }
                            if (live.isNotEmpty) return const SizedBox.shrink();
                            return Wrap(
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  catalog.error ??
                                      (widget.insecure
                                          ? 'HTTP 将明文发送密钥'
                                          : '请先填写地址和密钥'),
                                ),
                                if (widget.retry != null)
                                  TextButton(
                                    onPressed: widget.retry,
                                    child: Text(
                                      catalog.error == null ? '获取列表' : '重试',
                                    ),
                                  ),
                              ],
                            );
                          }
                          if (index > rows.length) {
                            return rows.isEmpty && !catalog.loading
                                ? const Text('未找到匹配模型')
                                : const SizedBox.shrink();
                          }
                          final row = rows[index - 1];
                          final id = row.label;
                          if (row.heading) {
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              child: Text(
                                id,
                                style: theme.textTheme.labelLarge?.copyWith(
                                  color: theme.colorScheme.primary,
                                ),
                              ),
                            );
                          }
                          final selected = current == id;
                          final input = inputFor(id);
                          return ListTile(
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                            selected: selected,
                            selectedTileColor:
                                theme.colorScheme.primaryContainer,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                            ),
                            title: Text(id),
                            subtitle: Text(input.label),
                            trailing: selected
                                ? const Icon(
                                    Icons.check_circle,
                                    semanticLabel: '已选择',
                                  )
                                : null,
                            onTap: () => Navigator.pop(context, id),
                          );
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
