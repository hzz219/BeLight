import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const _channel = MethodChannel('pure_deficit/step_capture');
bool _busy = false;

/// Returns a suggestion only. The caller keeps the existing input on null.
Future<int?> pickStepCount(BuildContext context) async {
  if (_busy || !context.mounted) return null;
  _busy = true;
  try {
    final count = await _channel.invokeMethod<int>('pickStepCount');
    if (count == null || !context.mounted) return null;
    if (count > 0 && count <= 100000) return count;
  } on PlatformException catch (error) {
    if (error.code == 'CANCELLED' || error.code == 'BUSY') return null;
  } on MissingPluginException {
    // A build without the native bridge still supports manual entry.
  } finally {
    _busy = false;
  }
  if (context.mounted) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(content: Text('未能识别今日步数，请换张截图或手动填写')),
    );
  }
  return null;
}
