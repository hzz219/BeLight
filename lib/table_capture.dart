import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel, PlatformException;
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as path;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'ai.dart';
import 'domain.dart';
import 'ledger.dart';

/// Separate from the exportable ledger. Never apply one profile's consent
/// to a different profile, provider, endpoint (including path), or model.
class TablePermission {
  static const _prefix = 'table_photo_consent_v1_';
  // Absent = ask, local = explicit on-device choice, otherwise a single
  // destination binding. Never turn a missing credential into permission.
  static const _local = 'local';
  static String _key(int owner, int session) => '$_prefix$owner:$session';
  static Future<String?> _mode(int owner, int session) async =>
      (await SharedPreferences.getInstance()).getString(_key(owner, session));
  static Future<bool> localOnly(int owner, {int session = 0}) async =>
      await _mode(owner, session) == _local;
  static Future<bool> hasGrant(int owner, {int session = 0}) async {
    final mode = await _mode(owner, session);
    return mode != null && mode != _local;
  }

  static Future<bool> allowed(
    int owner,
    AiDestination destination, {
    int session = 0,
  }) async =>
      (await SharedPreferences.getInstance()).getString(_key(owner, session)) ==
      destination.binding;

  static Future<void> set(
    int owner,
    AiDestination? destination, {
    int session = 0,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final key = _key(owner, session);
    final ok = await prefs.setString(key, destination?.binding ?? _local);
    if (!ok) throw const FormatException('未能保存照片权限，请重试');
  }

  static Future<void> resetAll() async {
    final prefs = await SharedPreferences.getInstance();
    for (final key in prefs.getKeys().where((k) => k.startsWith(_prefix))) {
      if (!await prefs.remove(key)) throw const FormatException('照片权限清除失败');
    }
  }
}

String tableDisclosure(AiDestination? dest) => dest == null
    ? 'AI 接口、模型或密钥未就绪。照片只保存在本机，可稍后在设置中配置。'
    : '允许后拍完自动识别，仅向 ${dest.label} 发送压缩照片和识菜指令，不附带档案、体重、步数或账本。可能产生接口费用。';

typedef _Choice = ({ImageSource? source, bool send});

Future<_Choice?> _choose(
  BuildContext context,
  AiDestination? dest,
  bool allowed, {
  bool retry = false,
}) {
  var send = allowed;
  return showModalBottomSheet<_Choice>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheet) => StatefulBuilder(
      builder: (c, update) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                retry ? '用原图识别' : '拍整桌',
                style: Theme.of(c).textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              if (!retry) const Text('只拍桌上的菜，避开人脸和私人物品。照片先留在本机，拍完就能离开。'),
              Text(tableDisclosure(dest)),
              if (dest != null)
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('允许此角色用这个接口识别整桌照'),
                  subtitle: const Text('记住本次选择，可在设置中关闭。'),
                  value: send,
                  onChanged: (v) => update(() => send = v),
                ),
              if (retry) ...[
                if (send)
                  FilledButton(
                    onPressed: () =>
                        Navigator.pop(sheet, (source: null, send: true)),
                    child: const Text('发送原图识别'),
                  ),
                TextButton(
                  onPressed: () =>
                      Navigator.pop(sheet, (source: null, send: false)),
                  child: const Text('只留本机'),
                ),
              ] else ...[
                FilledButton.icon(
                  icon: const Icon(Icons.photo_camera_outlined),
                  onPressed: () => Navigator.pop(sheet, (
                    source: ImageSource.camera,
                    send: send,
                  )),
                  label: Text(send ? '拍照并识别' : '拍照 · 只留本机'),
                ),
                TextButton.icon(
                  icon: const Icon(Icons.photo_library_outlined),
                  onPressed: () => Navigator.pop(sheet, (
                    source: ImageSource.gallery,
                    send: send,
                  )),
                  label: Text(send ? '从相册选一张并识别' : '从相册选一张 · 只留本机'),
                ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}

const _pending = 'table_capture';
bool _picking = false;
void _message(BuildContext c, String message) {
  if (c.mounted) {
    ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(message)));
  }
}

/// Boundary around the Android picker and native JPEG encoder.
class TableCamera {
  const TableCamera();

  // Injected picker doubles keep the original picker-only contract.
  bool get privateShutter => false;

  Future<XFile?> pick(ImageSource source) =>
      ImagePicker().pickImage(source: source, maxWidth: 1024, maxHeight: 1024);
  Future<XFile?> recover() async {
    final lost = await ImagePicker().retrieveLostData();
    if (lost.exception != null) throw lost.exception!;
    return lost.files?.firstOrNull;
  }

  Future<Uint8List> prepare(XFile file, bool camera) =>
      PhotoService.compress(file);
}

class AndroidTableCamera extends TableCamera {
  const AndroidTableCamera();
  @override
  bool get privateShutter => Platform.isAndroid;
}

const _channel = MethodChannel('pure_deficit/table_camera');
const _transport = 'private-v1';
final _validToken = RegExp(r'^[0-9a-f]{32}$');

String _newToken() {
  final secure = Random.secure();
  return List.generate(
    16,
    (_) => secure.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

Future<XFile?> _nativePhoto(String token, {required bool recover}) async {
  if (!_validToken.hasMatch(token)) throw const FormatException('拍照标记已失效');
  final name = await _channel.invokeMethod<String>(
    recover ? 'recover' : 'capture',
    {'captureToken': token},
  );
  if (name == null) return null;
  // Never accept an intent-supplied path. The host resolves the token in cacheDir.
  if (!path.isAbsolute(name) ||
      path.normalize(name) != name ||
      path.basename(path.dirname(name)) != 'table_camera' ||
      path.basename(name) != '$token.jpg') {
    throw const FormatException('照片路径无效');
  }
  return XFile(name);
}

Future<void> _cleanCamera(String? token) async {
  try {
    await _channel.invokeMethod<void>(token == null ? 'sweep' : 'discard', {
      'captureToken': token,
    });
  } catch (_) {
    // Retry orphan cleanup at the next cold start.
  }
}

// Android image_picker copies both camera and content-URI results into the
// app cache. Keep that copy until SQLite commits, never touch album originals.
bool _isPickerCopy(String name) =>
    Platform.isAndroid &&
    path.isWithin(Directory.systemTemp.path, path.normalize(name));

class _Capture {
  final int owner, session;
  final String day, meal, id;
  final bool camera;
  final String? token;
  _Capture(
    this.owner,
    this.day,
    this.meal,
    this.id,
    this.camera,
    this.session, [
    this.token,
  ]);
  String encode([String? localCopy]) => jsonEncode({
    if (localCopy != null) 'copy': localCopy,
    if (token != null) ...{'transport': _transport, 'token': token},
    'owner': owner,
    'session': session,
    'day': day,
    'meal': meal,
    'id': id,
    'camera': camera,
  });
  factory _Capture.decode(String value) {
    final m = jsonDecode(value) as Map;
    final token = m['token'] as String?;
    if (m.containsKey('transport') ||
        m.containsKey('token') ||
        RegExp(r'^camera:[0-9a-f]{32}$').hasMatch(m['id'] as String)) {
      if (m['transport'] != _transport ||
          token == null ||
          !_validToken.hasMatch(token) ||
          m['camera'] != true ||
          m['id'] != 'camera:$token' ||
          m.containsKey('copy')) {
        throw const FormatException('拍照记录已失效');
      }
    }
    return _Capture(
      m['owner'] as int,
      m['day'] as String,
      m['meal'] as String,
      m['id'] as String,
      m['camera'] == true,
      m['session'] as int? ?? 0,
      token,
    );
  }

  Future<bool> stillPending(Ledger l) async {
    final value = await l.store.pref(_pending);
    if (value == null || value.isEmpty) return false;
    final other = _Capture.decode(value);
    return id == other.id &&
        owner == other.owner &&
        session == other.session &&
        meal == other.meal &&
        day == other.day &&
        camera == other.camera &&
        token == other.token;
  }

  Future<bool> save(
    Ledger l,
    XFile file,
    AiDestination? dest,
    TableCamera picker,
  ) async {
    final localCopy = token == null && _isPickerCopy(file.path)
        ? file.path
        : null;
    try {
      if (!await stillPending(l)) return false;
      if (localCopy != null &&
          await l.store.pref(_pending) != encode(localCopy) &&
          !await l.store.attachPickerCopy(encode(), encode(localCopy))) {
        return false;
      }
      final jpeg = await picker.prepare(file, camera);
      if (jpeg.isEmpty || jpeg.length > AiService.maxTableBytes) {
        throw const FormatException('图片过大或损坏');
      }
      if (!await stillPending(l)) return false;
      if (l.profile?.id == owner && l.session != session) return false;
      final pending = dest != null && l.profile?.id == owner;
      final row = await l.saveTable(
        owner: owner,
        day: day,
        meal: meal,
        captureId: id,
        photo: jpeg,
        pending: pending,
      );
      if (row != null && pending) unawaited(_recognize(l, row, jpeg, dest));
      return row != null;
    } finally {
      if (localCopy != null) {
        try {
          await File(localCopy).delete();
        } on FileSystemException {
          // An already-evicted picker copy has no effect on the saved JPEG.
        }
      }
    }
  }
}

Future<void> _recognize(
  Ledger l,
  TableMeal row,
  Uint8List jpeg,
  AiDestination dest,
) async {
  TableReading? reading;
  try {
    reading = await AiService.readTable(
      l.store,
      jpeg,
      destination: dest,
      stillAllowed: () async {
        if (await l.tablePhoto(row) == null) return false;
        final active = await l.store.apis.active();
        return active != null &&
            dest.matches(active) &&
            l.profile?.id == row.owner &&
            await TablePermission.allowed(row.owner, dest, session: l.session);
      },
    );
  } catch (_) {
    // Leave the same local photo for retry. Never surface gateway bodies.
  }
  try {
    await l.finishTable(row, reading);
  } catch (_) {
    // A pending row is recoverable at startup even after a storage failure.
  }
}

// Accessibility can keep an actionable cancellation message on screen indefinitely.
final _cancelNotice = GlobalKey();

void _dismissCancellation() {
  final context = _cancelNotice.currentContext;
  if (context != null) {
    ScaffoldMessenger.maybeOf(context)?.removeCurrentSnackBar();
  }
}

Future<void> captureTable(
  BuildContext context, {
  String? meal,
  bool showOptions = false,
  TableCamera picker = const AndroidTableCamera(),
}) async {
  if (_picking) return;
  final l = context.read<Ledger>();
  final owner = l.profile?.id, session = l.session;
  if (owner == null) return;
  final day = l.date;
  _picking = true;
  _dismissCancellation();
  l.beginLocalCapture();
  try {
    final dest = await AiDestination.current(l.store);
    final allowed =
        dest != null &&
        await TablePermission.allowed(owner, dest, session: session);
    if (!context.mounted || l.profile?.id != owner || l.session != session) {
      return;
    }
    final local = await TablePermission.localOnly(owner, session: session);
    if (!context.mounted || l.profile?.id != owner || l.session != session) {
      return;
    }
    final direct = !showOptions && (allowed || local);
    final _Choice? choice = direct
        ? (source: ImageSource.camera, send: allowed)
        : await _choose(context, dest, allowed);
    if (choice == null || l.profile?.id != owner || l.session != session) {
      return;
    }
    final source = choice.source;
    if (source == null || l.date != day) return;
    final token = source == ImageSource.camera && picker.privateShutter
        ? _newToken()
        : null;
    final intent = _Capture(
      owner,
      l.date,
      meal ?? l.tableSlot,
      token != null
          ? 'camera:$token'
          : 'camera:${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 31)}',
      source == ImageSource.camera,
      session,
      token,
    );
    if (!direct && (allowed != choice.send || (!choice.send && !local))) {
      await TablePermission.set(
        owner,
        choice.send ? dest : null,
        session: session,
      );
    }
    await l.store.setPref(_pending, intent.encode());
    try {
      XFile? file;
      try {
        file = token == null
            ? await picker.pick(source)
            : await _nativePhoto(token, recover: false);
      } on PlatformException catch (e) {
        if (e.code != 'INTERRUPTED' || token == null) rethrow;
        final completed = await _nativePhoto(token, recover: true);
        if (completed == null) {
          throw const FormatException('保存前拍摄中断，请重新拍摄或从相册选择。');
        }
        await intent.save(l, completed, null, picker);
        return;
      }
      if (file == null) {
        if (direct && context.mounted && l.profile?.id == owner) {
          _offerAlternatives(context, l, intent, picker);
        }
        return;
      }
      await intent.save(l, file, choice.send ? dest : null, picker);
    } catch (error) {
      if (!context.mounted || l.profile?.id != owner || l.session != session) {
        return;
      }
      final keep = await showDialog<String>(
        context: context,
        builder: (d) => AlertDialog(
          title: const Text('这次没能保存照片'),
          content: Text(
            error is FormatException ? error.message : '可检查拍照权限、改用相册或稍后重试。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d, 'back'),
              child: const Text('返回'),
            ),
            if (token != null)
              TextButton(
                onPressed: () => Navigator.pop(d, 'album'),
                child: const Text('从相册选一张'),
              ),
          ],
        ),
      );
      if (keep == 'back' &&
          token == null &&
          context.mounted &&
          l.profile?.id == owner) {
        _offerAlternatives(context, l, intent, picker);
      }
      if (keep == 'album' &&
          l.profile?.id == owner &&
          l.session == session &&
          await intent.stillPending(l)) {
        // A new transport needs its own receipt; never reinterpret a native recovery as a picker result.
        final album = _Capture(
          owner,
          intent.day,
          intent.meal,
          'camera:album-${_newToken()}',
          false,
          session,
        );
        if (!await l.store.attachPickerCopy(intent.encode(), album.encode())) {
          return;
        }
        try {
          final selected = await picker.pick(ImageSource.gallery);
          if (selected != null) {
            await album.save(l, selected, choice.send ? dest : null, picker);
          }
        } finally {
          if (await album.stillPending(l)) await l.store.setPref(_pending, '');
        }
      }
    } finally {
      if (token != null) await _cleanCamera(token);
      if (await intent.stillPending(l)) await l.store.setPref(_pending, '');
    }
  } catch (_) {
    if (context.mounted) _message(context, '操作未完成，请查看本机记录后重试');
  } finally {
    l.endLocalCapture();
    _picking = false;
  }
}

void _offerAlternatives(
  BuildContext context,
  Ledger l,
  _Capture intent,
  TableCamera picker,
) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text('未保存照片', key: _cancelNotice),
      action: SnackBarAction(
        label: '相册或仅本机',
        onPressed: () {
          if (context.mounted &&
              l.profile?.id == intent.owner &&
              l.session == intent.session &&
              l.date == intent.day) {
            unawaited(
              captureTable(
                context,
                meal: intent.meal,
                picker: picker,
                showOptions: true,
              ),
            );
          }
        },
      ),
    ),
  );
}

// Coalesce taps while the permission sheet and photo lookup are in progress.
// beginTableRetry then atomically invalidates the previous token in SQLite.
final _retrying = <(Ledger, String)>{};

Future<void> retryTable(BuildContext context, TableMeal meal) async {
  _dismissCancellation();
  final l = context.read<Ledger>();
  if (l.profile?.id != meal.owner ||
      !meal.hasPhoto ||
      meal.status == 'pending') {
    return;
  }
  final session = l.session;
  final key = (l, meal.token);
  if (!_retrying.add(key)) return;
  try {
    final dest = await AiDestination.current(l.store);
    final allowed =
        dest != null &&
        await TablePermission.allowed(meal.owner, dest, session: session);
    if (!allowed) {
      if (!context.mounted || l.profile?.id != meal.owner) return;
      final choice = await _choose(context, dest, false, retry: true);
      if (choice?.send != true || dest == null || l.profile?.id != meal.owner) {
        return;
      }
      if (l.session != session) return;
      await TablePermission.set(meal.owner, dest, session: session);
    }
    final jpeg = await l.tablePhoto(meal);
    if (jpeg == null) throw const FormatException('原图已失效');
    if (l.profile?.id != meal.owner) return;
    final next = await l.beginTableRetry(meal);
    if (next != null) unawaited(_recognize(l, next, jpeg, dest));
  } catch (_) {
    if (context.mounted) _message(context, '无法用原图重试，可保留记录或重新拍照');
  } finally {
    _retrying.remove(key);
  }
}

/// Consume Android's lost result only for the intent that launched the picker.
/// Recovery deliberately never initiates an upload.
Future<bool> recoverTable(
  BuildContext context, {
  TableCamera picker = const AndroidTableCamera(),
}) async {
  final l = context.read<Ledger>();
  final pending = await l.store.pref(_pending);
  if (pending == null || pending.isEmpty) {
    if (picker.privateShutter && !_picking) await _cleanCamera(null);
    return false;
  }
  if (_picking) return true;
  _picking = true;
  l.beginLocalCapture();
  _Capture? intent;
  try {
    intent = _Capture.decode(pending);
    if (!await intent.stillPending(l)) return true;
    final copy = (jsonDecode(pending) as Map)['copy'];
    final file = intent.token != null
        ? await _nativePhoto(intent.token!, recover: true)
        : copy is String && _isPickerCopy(copy) && await File(copy).exists()
        ? XFile(copy)
        : await picker.recover();
    if (file != null &&
        await intent.save(l, file, null, picker) &&
        context.mounted &&
        l.profile?.id == intent.owner) {
      _message(context, '已恢复整桌照，仅保留在本机');
    }
  } catch (_) {
    if (context.mounted) _message(context, '整桌照恢复失败，请重新拍照或从相册选择');
  } finally {
    try {
      if (intent?.token != null) {
        await _cleanCamera(intent!.token);
      } else if (intent == null &&
          picker.privateShutter &&
          await l.store.pref(_pending) == pending) {
        await _cleanCamera(null);
      }
      if (intent == null
          ? await l.store.pref(_pending) == pending
          : await intent.stillPending(l)) {
        await l.store.setPref(_pending, '');
      }
    } finally {
      l.endLocalCapture();
      _picking = false;
    }
  }
  return true;
}
