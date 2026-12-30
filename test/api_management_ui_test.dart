import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:pure_deficit/api_provider_form.dart';
import 'package:pure_deficit/api_stats_screen.dart';
import 'package:pure_deficit/database.dart';
import 'package:pure_deficit/ledger.dart';
import 'package:pure_deficit/settings.dart';
import 'package:pure_deficit/theme.dart';

class _Store extends Fake implements LocalDb {
  @override
  final _Apis apis = _Apis();
}

class _Apis extends Fake implements ApiStore {
  bool empty = false;
  (String?, String, String, String, String)? saved;
  @override
  Future<void> save({
    String? id,
    required String name,
    required String baseUrl,
    required String modelName,
    required String key,
  }) async {
    saved = (id, name, baseUrl, modelName, key);
  }

  int clears = 0;
  String current = '今日接口';
  @override
  Future<List<ApiProvider>> list() async => [
    if (!empty)
      for (final name in ['今日接口', '历史接口'])
        ApiProvider.fromRow({
          'id': name,
          'name': name,
          'base_url': 'https://private.example/v1/secret-path',
          'model_name': '示例模型',
          'is_active': name == current ? 1 : 0,
        }),
  ];
  @override
  Future<void> activate(String id) async => current = id;
  @override
  Future<String> keyFor(String id, {String? baseUrl}) async => 'test-key';
  @override
  Future<ApiStats> stats({DateTime? now}) async => _Stats(clears > 0);
  @override
  Future<void> clearUsage() async => clears++;
}

class _Stats extends Fake implements ApiStats {
  final bool cleared;
  _Stats(this.cleared);
  @override
  int get todayTokens => cleared ? 0 : 1200;
  @override
  int get totalTokens => cleared ? 0 : 45000;
  @override
  int get todayRequests => cleared ? 0 : 1;
  @override
  List<ApiProviderUsage> get providers => [
    _Usage('今日接口', todayTokens, todayTokens),
    _Usage('历史接口', 0, totalTokens - todayTokens),
  ];
  @override
  Map<String, int> get days => {
    for (var d = 1; d <= 7; d++) '2026-11-0$d': d == 7 ? todayTokens : 0,
  };
}

class _Usage extends Fake implements ApiProviderUsage {
  @override
  final String name;
  @override
  final int todayTokens, totalTokens;
  _Usage(this.name, this.todayTokens, this.totalTokens);
  @override
  String get id => name;
  @override
  String get modelName => 'model';
  @override
  int get todayRequests => todayTokens > 0 ? 1 : 0;
  @override
  int get totalRequests => totalTokens > 0 ? 1 : 0;
  @override
  int get todayPrompt => todayTokens ~/ 2;
  @override
  int get todayCompletion => todayTokens - todayPrompt;
}

void main() {
  testWidgets('粘贴防抖、搜索原始 ID、保存、重新编辑不回显密钥', (t) async {
    final store = _Store();
    const secret = 'offline-test-credential';
    const id = 'GLM-5.3-Next';
    var calls = 0;
    http.Client createClient() => MockClient((request) async {
      calls++;
      expect(request.headers['Authorization'], 'Bearer $secret');
      return http.Response('{"data":[{"id":"GLM-5.3-Next"}]}', 200);
    });
    Future<void> open([ApiProvider? provider]) async {
      await t.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          home: ApiProviderForm(
            store: store,
            createClient: createClient,
            provider: provider,
            initialKey: provider == null ? '' : store.apis.saved!.$5,
          ),
        ),
      );
      await t.pumpAndSettle();
    }

    Future<void> tap(Finder finder) async {
      await t.ensureVisible(finder);
      await t.pumpAndSettle();
      await t.tap(finder);
      await t.pumpAndSettle();
    }

    final fields = find.byType(TextFormField);
    await open();
    await tap(find.text('智谱'));
    await t.enterText(fields.at(2), 'partial');
    await t.pump(const Duration(seconds: 1));
    await t.enterText(fields.at(2), '');
    await t.enterText(fields.at(2), secret);
    await t.pump(const Duration(milliseconds: 500));
    expect(calls, 0);
    await t.pump(const Duration(milliseconds: 300));
    await t.pumpAndSettle();
    expect(calls, 1);
    expect(t.widget<TextFormField>(fields.at(3)).controller!.text, isEmpty);
    await tap(find.byTooltip('选择模型'));
    await t.enterText(find.byType(TextField).last, 'glm53n');
    await t.pumpAndSettle();
    expect(find.text(id), findsOneWidget);
    expect(find.text('glm-5.3-flash'), findsNothing);
    await tap(find.byTooltip('清空搜索'));
    expect(find.text('常用备选 · 未验证权限'), findsOneWidget);
    await tap(find.text(id));
    await tap(find.text('保存配置'));
    final saved = store.apis.saved!;
    expect(saved.$4, id);
    await open(
      ApiProvider.fromRow({
        'id': 'saved',
        'name': saved.$2,
        'base_url': saved.$3,
        'model_name': saved.$4,
        'is_active': 1,
      }),
    );
    expect(calls, 1);
    expect(t.widget<TextFormField>(fields.at(2)).controller!.text, isEmpty);
    await tap(find.byTooltip('选择模型'));
    expect(calls, 2);
    expect(
      t.widget<ListTile>(find.widgetWithText(ListTile, id)).selected,
      isTrue,
    );
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await tap(find.text('保存配置'));
    expect(store.apis.saved, ('saved', saved.$2, saved.$3, id, secret));
  });

  testWidgets('窄屏大字深色，换源取消防抖，失败只显示备选，页内可重试', (t) async {
    t.view.physicalSize = const Size(320, 680);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetViewInsets);
    var calls = 0;
    await t.pumpWidget(
      MaterialApp(
        theme: Style.calm.darkTheme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(1.4)),
          child: child!,
        ),
        home: ApiProviderForm(
          store: _Store(),
          createClient: () => MockClient((r) async {
            calls++;
            return calls == 1
                ? http.Response('sensitive-error', 403)
                : http.Response('{"data":[{"id":"new-model"}]}', 200);
          }),
        ),
      ),
    );
    await t.pumpAndSettle();
    final field = find.byType(TextFormField).at(2);
    await t.tap(find.text('OpenAI'));
    await t.pump();
    await t.enterText(field, 'old-credential-synthetic');
    await t.tap(find.text('智谱'));
    await t.pump(const Duration(seconds: 1));
    expect(calls, 0);
    expect(t.widget<TextFormField>(field).controller!.text, isEmpty);
    await t.enterText(field, 'new-credential-synthetic');
    await t.pump(const Duration(seconds: 1));
    await t.pumpAndSettle();
    final picker = find.byTooltip('选择模型');
    await t.ensureVisible(picker);
    await t.pumpAndSettle();
    await t.tap(picker);
    await t.pumpAndSettle();
    expect(find.textContaining('sensitive-error'), findsNothing);
    expect(find.text('glm-5.3-flash'), findsOneWidget);
    await t.tap(find.text('重试'));
    await t.pumpAndSettle();
    expect(calls, 2);
    t.view.viewInsets = const FakeViewPadding(bottom: 300);
    await t.enterText(find.byType(TextField).last, 'newmodel');
    await t.pumpAndSettle();
    expect(find.text('new-model'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('320 宽首用智谱，空密钥拦截，换源隔离，可改模型并保存', (t) async {
    t.view.physicalSize = const Size(320, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final store = _Store();
    store.apis.empty = true;
    await t.pumpWidget(
      ChangeNotifierProvider<Ledger>.value(
        value: Ledger(store),
        child: MaterialApp(theme: Style.calm.theme, home: const SettingsPage()),
      ),
    );
    await t.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap(find.text('添加 API'));
    final chip = find.widgetWithText(ActionChip, '智谱');
    final fields = find.byType(TextFormField);
    String value(int i) =>
        t.widget<TextFormField>(fields.at(i)).controller!.text;
    await t.enterText(fields.at(2), 'synthetic');
    await tap(chip);
    expect(value(2), isEmpty);
    expect(value(0), '智谱');
    expect(value(1), 'https://open.bigmodel.cn/api/paas/v4');
    expect(value(3), isEmpty);
    expect(store.apis.saved, isNull);
    await tap(find.text('OpenAI'));
    expect(value(2), isEmpty);
    await tap(chip);
    final save = find.text('保存并启用');
    await tap(save);
    expect(find.text('请填写 API Key'), findsOneWidget);
    await t.enterText(fields.at(2), 'synthetic');
    await t.enterText(fields.at(1), 'https://open.bigmodel.cn/other');
    expect(value(2), isEmpty);
    await tap(chip);
    await t.enterText(fields.at(2), 'synthetic');
    await tap(find.byTooltip('选择模型'));
    await tap(find.text('手动输入'));
    await t.enterText(find.byType(TextFormField).last, 'custom-vision');
    await tap(find.text('确定'));
    await tap(save);
    expect(store.apis.saved, (
      null,
      '智谱',
      'https://open.bigmodel.cn/api/paas/v4',
      'custom-vision',
      'synthetic',
    ));
    expect(find.text('添加 API'), findsOneWidget);
  });

  testWidgets('编辑智谱同地址不丢密钥，保存不切换已有账号', (t) async {
    final store = _Store();
    final p = ApiProvider.fromRow({
      'id': 'edited',
      'name': '自定义名称',
      'base_url': 'https://open.bigmodel.cn/api/paas/v4/chat/completions/',
      'model_name': 'old',
      'is_active': 0,
    });
    await t.pumpWidget(
      MaterialApp(
        home: ApiProviderForm(
          store: store,
          provider: p,
          initialKey: 'synthetic',
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(ActionChip, '智谱'));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('保存配置'));
    await t.tap(find.text('保存配置'));
    await t.pumpAndSettle();
    expect(store.apis.saved, (
      'edited',
      '自定义名称',
      'https://open.bigmodel.cn/api/paas/v4',
      'old',
      'synthetic',
    ));
    expect(store.apis.current, '今日接口');
  });

  testWidgets('窄屏设置卡片隐藏地址细节；可独立编辑、启用其他接口', (t) async {
    t.view.physicalSize = const Size(320, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final store = _Store(), ledger = Ledger(store);
    await t.pumpWidget(
      ChangeNotifierProvider<Ledger>.value(
        value: ledger,
        child: MaterialApp(theme: Style.calm.theme, home: const SettingsPage()),
      ),
    );
    await t.pumpAndSettle();
    expect(find.textContaining('secret-path'), findsNothing);
    expect(find.textContaining('全平台今日消耗 1.2k'), findsOneWidget);
    final card = find.byKey(const ValueKey('历史接口'));
    final edit = find.descendant(of: card, matching: find.text('编辑'));
    await t.ensureVisible(edit);
    await t.tap(edit);
    await t.pumpAndSettle();
    expect(find.text('编辑 API'), findsOneWidget);
    expect(store.apis.current, '今日接口');
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await t.tap(find.descendant(of: card, matching: find.text('启用')));
    await t.pumpAndSettle();
    expect(
      find.descendant(of: card, matching: find.text('当前启用')),
      findsOneWidget,
    );
    expect(store.apis.current, '历史接口');
  });

  testWidgets('7 日柱图可查精确值，排序随维度切换，清空需要确认', (t) async {
    final store = _Store();
    t.view.physicalSize = const Size(320, 1200);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      MaterialApp(
        theme: Style.fire.theme,
        home: ApiStatsScreen(store: store),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('2026-11-07 · 1,200 tokens'), findsOneWidget);
    await t.tap(find.text('11/03'));
    await t.pumpAndSettle();
    expect(find.text('2026-11-03 · 0 tokens'), findsOneWidget);
    double y(String name) => t.getTopLeft(find.text(name)).dy;
    expect(y('今日接口'), lessThan(y('历史接口')));
    await t.tap(find.text('累计'));
    await t.pumpAndSettle();
    expect(y('历史接口'), lessThan(y('今日接口')));
    await t.ensureVisible(find.text('清空统计记录'));
    await t.tap(find.text('清空统计记录'));
    await t.pumpAndSettle();
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    expect(store.apis.clears, 0);
    await t.tap(find.text('清空统计记录'));
    await t.pumpAndSettle();
    await t.tap(find.text('清空记录'));
    await t.pumpAndSettle();
    expect(store.apis.clears, 1);
    expect(find.text('历史累计 0 tokens'), findsOneWidget);
    expect(find.text('今日接口'), findsOneWidget);
  });

  testWidgets('切换到另一主机预设时清空旧密钥，可显隐新密钥', (t) async {
    final p = ApiProvider.fromRow({
      'id': 'sample',
      'name': '我的接口',
      'base_url': 'https://old.example/v1',
      'model_name': 'sample',
      'is_active': 1,
    });
    await t.pumpWidget(
      MaterialApp(
        theme: Style.light.theme,
        home: ApiProviderForm(
          store: _Store(),
          provider: p,
          initialKey: 'test-secret',
        ),
      ),
    );
    final keyField = find.byType(TextFormField).at(2);
    EditableText state() => t.widget<EditableText>(
      find.descendant(of: keyField, matching: find.byType(EditableText)),
    );
    expect(state().obscureText, true);
    expect(state().controller.text, isEmpty);
    expect(find.byTooltip('显示密钥'), findsNothing);
    await t.tap(find.text('DeepSeek'));
    await t.pump();
    expect(state().controller.text, '');
    expect(find.text('我的接口'), findsOneWidget);
    await t.enterText(keyField, 'replacement');
    await t.tap(find.byTooltip('显示密钥'));
    await t.pump();
    expect(state().obscureText, false);
  });

  test('设置卡片缩写 Token 用量', () {
    expect(compactTokens(999), '999');
    expect(compactTokens(1200), '1.2k');
    expect(compactTokens(1000000), '1M');
    expect(compactTokens(1200000), '1.2M');
  });
}
