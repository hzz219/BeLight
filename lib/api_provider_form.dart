import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import 'database.dart';
import 'model_catalog.dart';
import 'model_picker.dart';

class ApiProviderForm extends StatefulWidget {
  final http.Client Function()? createClient;
  final LocalDb store;
  final ApiProvider? provider;
  final String initialKey;
  final bool firstProvider;
  const ApiProviderForm({
    super.key,
    this.createClient,
    required this.store,
    this.provider,
    this.initialKey = '',
    this.firstProvider = false,
  });

  @override
  State<ApiProviderForm> createState() => _ApiProviderFormState();
}

class _ApiProviderFormState extends State<ApiProviderForm> {
  late final catalog = ModelCatalog(widget.createClient ?? http.Client.new);
  late bool useStored = widget.provider != null && widget.initialKey.isNotEmpty;
  String get key => (useStored ? widget.initialKey : apiKey.text).trim();
  Uri? get endpoint => chatEndpoint(url.text);
  late Uri? bound = chatEndpoint(widget.provider?.baseUrl ?? '');
  bool wasEmpty = true;
  final form = GlobalKey<FormState>();
  late final name = TextEditingController(text: widget.provider?.name);
  late final url = TextEditingController(text: widget.provider?.baseUrl);
  late final apiKey = TextEditingController();
  late final model = TextEditingController(text: widget.provider?.modelName);
  bool visible = false, saving = false;
  String? error;

  @override
  void dispose() {
    catalog.dispose();
    name.dispose();
    url.dispose();
    apiKey.dispose();
    model.dispose();
    super.dispose();
  }

  void applyPreset(String label) {
    final base = presets[label]!;
    protectExistingKey(base);
    if (name.text.trim().isEmpty || presets.containsKey(name.text)) {
      name.text = label;
    }
    url.text = base;
  }

  void protectExistingKey(String base) {
    catalog.reset();
    final next = chatEndpoint(base);
    if (bound != next || next == null) {
      useStored = false;
      apiKey.clear();
      wasEmpty = true;
      visible = false;
      model.clear();
    }
    bound = next;
    setState(() {});
  }

  bool get validKey => key.isNotEmpty && !RegExp(r'[^\x21-\x7e]').hasMatch(key);
  bool get canFetch => endpoint != null && validKey && !saving;
  bool get secure => endpoint?.scheme == 'https';

  void keyChanged(String value) {
    catalog.reset();
    final pasted = wasEmpty && value.trim().length >= 16;
    wasEmpty = value.isEmpty;
    setState(() => useStored = false);
    if (pasted && secure && canFetch && !apiKey.value.composing.isValid) {
      catalog.load(endpoint!, key, debounce: true);
    }
  }

  void fetch() {
    if (canFetch && !catalog.loading) catalog.load(endpoint!, key);
  }

  Future<void> choose() async {
    FocusScope.of(context).unfocus();
    if (secure && catalog.models.isEmpty && catalog.error == null) fetch();
    final selected = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => ModelPicker(
          catalog: catalog,
          preset: presetFor(endpoint),
          current: model.text,
          retry: canFetch ? fetch : null,
          insecure: endpoint?.scheme == 'http',
        ),
      ),
    );
    if (mounted) {
      FocusScope.of(context).unfocus();
      if (selected != null) setState(() => model.text = selected);
    }
  }

  Future<void> save() async {
    if (saving || !form.currentState!.validate()) return;
    catalog.reset();
    setState(() {
      saving = true;
      error = null;
    });
    try {
      await widget.store.apis.save(
        id: widget.provider?.id,
        name: name.text.trim(),
        baseUrl: url.text.trim(),
        key: key,
        modelName: model.text.trim(),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(() {
          error = '保存失败，请检查配置后重试';
          saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope<bool>(
      onPopInvokedWithResult: (popped, _) {
        if (popped) catalog.reset();
      },
      child: Scaffold(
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
                            backgroundColor: presetFor(endpoint) == label
                                ? Theme.of(context).colorScheme.primaryContainer
                                : null,
                            avatar: presetFor(endpoint) == label
                                ? const Icon(Icons.check, size: 16)
                                : null,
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
                        if (chatEndpoint(value ?? '') == null) {
                          return '请输入有效的 API 地址';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: apiKey,
                      enabled: !saving,
                      obscureText: !visible,
                      obscuringCharacter: '●',
                      autocorrect: false,
                      enableSuggestions: false,
                      textInputAction: TextInputAction.done,
                      onChanged: keyChanged,
                      onFieldSubmitted: (_) {
                        if (secure) fetch();
                      },
                      decoration: InputDecoration(
                        floatingLabelBehavior: FloatingLabelBehavior.always,
                        hintText: useStored ? '已保存，输入可更换' : '粘贴完整密钥',

                        labelText: 'API Key',
                        suffixIcon: useStored
                            ? null
                            : IconButton(
                                tooltip: visible ? '隐藏密钥' : '显示密钥',
                                onPressed: () =>
                                    setState(() => visible = !visible),
                                icon: Icon(
                                  visible
                                      ? Icons.visibility_off_outlined
                                      : Icons.visibility_outlined,
                                ),
                              ),
                      ),
                      validator: (_) => validKey ? null : '请填写 API Key',
                    ),
                    const SizedBox(height: 6),
                    Text(
                      endpoint?.scheme == 'http'
                          ? 'HTTP 未加密，获取列表会明文发送密钥'
                          : '粘贴完整密钥或完成输入后获取列表，不发送饮食记录。',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 16),
                    ListenableBuilder(
                      listenable: catalog,
                      builder: (context, _) => Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          TextFormField(
                            controller: model,
                            enabled: !saving,
                            readOnly: true,
                            onTap: choose,
                            showCursor: false,
                            enableInteractiveSelection: false,
                            decoration: InputDecoration(
                              labelText: '模型',
                              hintText: '搜索或选择模型',
                              floatingLabelBehavior:
                                  FloatingLabelBehavior.always,
                              suffixIcon: IconButton(
                                onPressed: saving ? null : choose,
                                tooltip: '选择模型',
                                icon: const Icon(Icons.expand_more),
                              ),
                            ),
                            validator: (v) =>
                                v!.trim().isEmpty ? '请选择模型' : null,
                          ),
                          if (catalog.loading) const LinearProgressIndicator(),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  catalog.loading
                                      ? '正在获取模型…'
                                      : catalog.error ??
                                            (catalog.models.isNotEmpty
                                                ? '已获取 ${catalog.models.length} 个模型'
                                                : '可选常用模型或手动输入'),
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ),
                              if (canFetch && !catalog.loading)
                                TextButton(
                                  onPressed: fetch,
                                  child: Text(
                                    catalog.error != null
                                        ? '重试'
                                        : catalog.models.isEmpty
                                        ? '获取列表'
                                        : '刷新',
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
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
      ),
    );
  }
}
