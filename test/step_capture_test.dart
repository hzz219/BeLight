import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pure_deficit/step_capture.dart';

void main() {
  const channel = MethodChannel('pure_deficit/step_capture');
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<BuildContext> mount(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('旧值'))));
    return tester.element(find.text('旧值'));
  }

  testWidgets('取消保持旧值且不提示', (tester) async {
    final context = await mount(tester);
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    expect(await pickStepCount(context), isNull);
    await tester.pump();
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text('旧值'), findsOneWidget);
  });

  testWidgets('无读取权限只提示一次且不展示平台原文', (tester) async {
    final context = await mount(tester);
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'READ', message: 'private');
    });
    expect(await pickStepCount(context), isNull);
    await tester.pump();
    expect(find.byType(SnackBar), findsOneWidget);
    expect(find.textContaining('private'), findsNothing);
    expect(find.text('旧值'), findsOneWidget);
  });

  testWidgets('并发点击只启动一次且仅返回候选', (tester) async {
    final context = await mount(tester);
    final reply = Completer<int>();
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) {
      expect(call.method, 'pickStepCount');
      calls++;
      return reply.future;
    });
    final first = pickStepCount(context);
    expect(await pickStepCount(context), isNull);
    reply.complete(4321);
    expect(await first, 4321);
    expect(calls, 1);
    expect(find.text('旧值'), findsOneWidget);
  });

  testWidgets('离开页面后丢弃迟到的候选', (tester) async {
    final context = await mount(tester);
    final reply = Completer<int>();
    messenger.setMockMethodCallHandler(channel, (_) => reply.future);
    final first = pickStepCount(context);
    await tester.pumpWidget(const SizedBox());
    reply.complete(4321);
    expect(await first, isNull);
  });
}
