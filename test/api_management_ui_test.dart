import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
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
  int clears = 0;
  String current = '今日接口';
  @override
  Future<List<ApiProvider>> list() async => [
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
    expect(state().controller.text, 'test-secret');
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
