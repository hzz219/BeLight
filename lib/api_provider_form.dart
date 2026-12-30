import 'package:flutter/material.dart';

import 'ai.dart';
import 'database.dart';
import 'entry_sheet.dart' show friendly;

class ApiProviderForm extends StatefulWidget {
  final LocalDb store;
  final ApiProvider? provider;
  final String initialKey;
  final bool firstProvider;
  const ApiProviderForm({
    super.key,
    required this.store,
    this.provider,
    this.initialKey = '',
    this.firstProvider = false,
  });

  @override
  State<ApiProviderForm> createState() => _ApiProviderFormState();
}

class _ApiProviderFormState extends State<ApiProviderForm> {
  static const presets = {
    'OpenAI': ('https://api.openai.com/v1', 'gpt-4o-mini'),
    'DeepSeek': ('https://api.deepseek.com/v1', 'deepseek-flash'),
    '智谱': (ApiConfig.bigModelBase, ApiConfig.bigModelVision),
    '通义千问': ('https://dashscope.aliyuncs.com/compatible-mode/v1', 'qwen-plus'),
    'Gemini': (
      'https://generativelanguage.googleapis.com/v1beta/openai',
      'gemini-4-hydrogen',
    ),
  };
  final form = GlobalKey<FormState>();
  late final name = TextEditingController(text: widget.provider?.name);
  late final url = TextEditingController(text: widget.provider?.baseUrl);
  late final apiKey = TextEditingController(text: widget.initialKey);
  late final model = TextEditingController(text: widget.provider?.modelName);
  bool visible = false, saving = false;
  String? error;

  @override
  void dispose() {
    name.dispose();
    url.dispose();
    apiKey.dispose();
    model.dispose();
    super.dispose();
  }

  void applyPreset(String label) {
    final (base, modelName) = presets[label]!;
    protectExistingKey(base);
    if (name.text.trim().isEmpty || presets.containsKey(name.text)) {
      name.text = label;
    }
    url.text = base;
    model.text = modelName;
  }

  late String keyBase = widget.provider?.baseUrl ?? '';

  void protectExistingKey(String base) {
    final previous = keyBase;
    keyBase = base.trim();
    if (apiKey.text.isEmpty || previous.isEmpty) return;
    try {
      if (ApiConfig(previous, '', '').endpoint ==
          ApiConfig(base, '', '').endpoint) {
        return;
      }
    } on FormatException {
      // An incomplete edited address cannot be trusted with the previous key.
    }
    apiKey.clear();
    setState(() => visible = false);
  }

  Future<void> save() async {
    if (saving || !form.currentState!.validate()) return;
    setState(() {
      saving = true;
      error = null;
    });
    try {
      await widget.store.apis.save(
        id: widget.provider?.id,
        name: name.text.trim(),
        baseUrl: url.text.trim(),
        key: apiKey.text.trim(),
        modelName: model.text.trim(),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          error = friendly(e);
          saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.provider == null ? '添加 API' : '编辑 API'),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Form(
              key: form,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Text('快捷填充', style: Theme.of(context).textTheme.titleSmall),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final label in presets.keys)
                        ActionChip(
                          label: Text(label),
                          onPressed: saving ? null : () => applyPreset(label),
                        ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  TextFormField(
                    controller: name,
                    enabled: !saving,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                      labelText: '名称',
                      hintText: '例如：日常记账',
                    ),
                    validator: (v) => v!.trim().isEmpty ? '请填写名称' : null,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: url,
                    enabled: !saving,
                    onChanged: protectExistingKey,
                    autocorrect: false,
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(labelText: 'Base URL'),
                    validator: (value) {
                      try {
                        ApiConfig(value ?? '', '', '').endpoint;
                        return null;
                      } on FormatException catch (e) {
                        return e.message;
                      }
                    },
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: apiKey,
                    enabled: !saving,
                    obscureText: !visible,
                    autocorrect: false,
                    enableSuggestions: false,
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(
                      labelText: 'API Key',
                      suffixIcon: IconButton(
                        tooltip: visible ? '隐藏密钥' : '显示密钥',
                        onPressed: () => setState(() => visible = !visible),
                        icon: Icon(
                          visible
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                        ),
                      ),
                    ),
                    validator: (v) => v!.trim().isEmpty ? '请填写 API Key' : null,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: model,
                    enabled: !saving,
                    autocorrect: false,
                    decoration: const InputDecoration(labelText: '模型名称'),
                    validator: (v) => v!.trim().isEmpty ? '请填写模型名称' : null,
                  ),
                  if (error != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ],
                  const SizedBox(height: 20),
                  FilledButton(
                    onPressed: saving ? null : save,
                    child: Text(
                      saving
                          ? '正在保存…'
                          : widget.firstProvider
                          ? '保存并启用'
                          : '保存配置',
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
