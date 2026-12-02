import 'dart:convert';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:sqflite/sqflite.dart';

import 'domain.dart';

class ApiProvider {
  final String id, name, baseUrl, modelName;
  final bool isActive;

  ApiProvider.fromRow(RowData row)
    : id = row['id'] as String,
      name = row['name'] as String,
      baseUrl = row['base_url'] as String,
      modelName = row['model_name'] as String,
      isActive = row['is_active'] == 1;
}

class ApiProviderUsage {
  final String id, name, modelName;
  final bool deleted;
  final int todayTokens, todayPrompt, todayCompletion, todayRequests;
  final int totalTokens, totalRequests;

  ApiProviderUsage._(ApiProvider? provider, RowData usage)
    : id = provider?.id ?? usage['provider_id'] as String,
      name = provider?.name ?? '已删除的 API',
      modelName = provider?.modelName ?? usage['model_name'] as String,
      deleted = provider == null,
      todayTokens = usage['today_tokens'] as int? ?? 0,
      todayPrompt = usage['today_prompt'] as int? ?? 0,
      todayCompletion = usage['today_completion'] as int? ?? 0,
      todayRequests = usage['today_requests'] as int? ?? 0,
      totalTokens = usage['total_tokens'] as int? ?? 0,
      totalRequests = usage['total_requests'] as int? ?? 0;
}

class ApiStats {
  final List<ApiProviderUsage> providers;
  final Map<String, int> days;
  ApiStats._(this.providers, this.days);

  int get todayTokens => providers.fold(0, (sum, p) => sum + p.todayTokens);
  int get totalTokens => providers.fold(0, (sum, p) => sum + p.totalTokens);
  int get todayRequests => providers.fold(0, (sum, p) => sum + p.todayRequests);
}

class ApiStore {
  final Database db;
  ApiStore(this.db);
  bool _migrated = false;
  static const _vault = FlutterSecureStorage();
  static const migrationPref = 'api_providers_migration_v3';
  static const _order = 'created_at, rowid';

  static Future<void> createTables(DatabaseExecutor tx) async {
    await tx.execute('''
      CREATE TABLE IF NOT EXISTS api_providers(
        id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL,
        base_url TEXT NOT NULL, model_name TEXT NOT NULL,
        is_active INTEGER NOT NULL CHECK(is_active IN (0,1)),
        created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)
    ''');
    await tx.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS api_one_active
      ON api_providers(is_active) WHERE is_active=1
    ''');
    // Usage survives provider deletion, including requests still in flight.
    await tx.execute('''
      CREATE TABLE IF NOT EXISTS api_usage_logs(
        id INTEGER PRIMARY KEY AUTOINCREMENT, provider_id TEXT NOT NULL,
        logical_date TEXT NOT NULL, request_type TEXT NOT NULL
          CHECK(request_type IN ('consult','log','refresh_advice','test')),
        model_name TEXT NOT NULL, prompt_tokens INTEGER NOT NULL CHECK(prompt_tokens>=0),
        completion_tokens INTEGER NOT NULL CHECK(completion_tokens>=0),
        total_tokens INTEGER NOT NULL CHECK(total_tokens>=0),
        is_estimated INTEGER NOT NULL CHECK(is_estimated IN (0,1)),
        latency_ms INTEGER NOT NULL CHECK(latency_ms>=0),
        is_success INTEGER NOT NULL CHECK(is_success IN (0,1)),
        created_at INTEGER NOT NULL)
    ''');
    await tx.execute(
      'CREATE INDEX IF NOT EXISTS api_usage_date ON api_usage_logs(logical_date)',
    );
    await tx.execute(
      'CREATE INDEX IF NOT EXISTS api_usage_provider ON api_usage_logs(provider_id, id)',
    );
  }

  Future<void> migrateLegacy() async {
    final cleanup = await db.transaction((tx) async {
      final marker = (await tx.query(
        'prefs',
        where: 'key=?',
        whereArgs: [migrationPref],
      )).firstOrNull?['value'];
      if (marker != null) return marker == 'cleanup';
      bool migratedKey = false;
      if ((await tx.query(
        'api_providers',
        columns: ['id'],
        limit: 1,
      )).isEmpty) {
        final raw = await _vault.read(key: 'api_key');
        Map<String, dynamic>? legacy;
        if (raw != null) {
          try {
            final decoded = jsonDecode(raw);
            if (decoded is Map<String, dynamic>) legacy = decoded;
          } on FormatException {
            // Keep an unreadable legacy value intact in its original vault slot.
          }
        }
        final prefs = {
          for (final r in await tx.query(
            'prefs',
            where: "key IN ('url','model')",
          ))
            r['key']: r['value'] as String,
        };
        final savedBase = legacy?['base'];
        final savedKey = legacy?['key'];
        final hasCredential =
            savedBase is String &&
            savedBase.isNotEmpty &&
            savedKey is String &&
            savedKey.isNotEmpty;
        if (prefs.isNotEmpty || hasCredential) {
          final base =
              prefs['url'] ??
              (savedBase is String ? savedBase : 'https://api.openai.com/v1');
          final now = DateTime.now().millisecondsSinceEpoch;
          const id = 'legacy-default';
          await tx.insert('api_providers', {
            'id': id,
            'name': '默认 API',
            'base_url': base,
            'model_name': prefs['model'] ?? 'gpt-4o-mini',
            'is_active': 1,
            'created_at': now,
            'updated_at': now,
          });
          if (hasCredential && base == savedBase) {
            await _vault.write(
              key: 'api_key_$id',
              value: jsonEncode({base: savedKey}),
            );
            migratedKey = true;
          }
        }
      }
      await tx.insert('prefs', {
        'key': migrationPref,
        'value': migratedKey ? 'cleanup' : 'done',
      });
      return migratedKey;
    });
    // The original credential remains available until the SQLite commit succeeds.
    if (cleanup) {
      await _vault.delete(key: 'api_key');
      await db.update(
        'prefs',
        {'value': 'done'},
        where: 'key=?',
        whereArgs: [migrationPref],
      );
    }
    _migrated = true;
  }

  Future<List<ApiProvider>> list() async {
    if (!_migrated) await migrateLegacy();
    return (await db.query(
      'api_providers',
      orderBy: _order,
    )).map(ApiProvider.fromRow).toList();
  }

  Future<ApiProvider?> active() async {
    if (!_migrated) await migrateLegacy();
    return (await db.query(
      'api_providers',
      where: 'is_active=1',
      limit: 1,
    )).map(ApiProvider.fromRow).firstOrNull;
  }

  Future<ApiProvider?> find(String id) async => (await db.query(
    'api_providers',
    where: 'id=?',
    whereArgs: [id],
  )).map(ApiProvider.fromRow).firstOrNull;

  static Future<Map<String, String>> _credentials(String id) async {
    final raw = await _vault.read(key: 'api_key_$id');
    return raw == null ? {} : Map<String, String>.from(jsonDecode(raw) as Map);
  }

  Future<String> keyFor(String id, {String? baseUrl}) async {
    final base = baseUrl ?? (await find(id))?.baseUrl;
    return base == null ? '' : (await _credentials(id))[base] ?? '';
  }

  Future<void> save({
    String? id,
    required String name,
    required String baseUrl,
    required String modelName,
    required String key,
  }) async {
    if (!_migrated) await migrateLegacy();
    final base = baseUrl.trim(), uri = Uri.tryParse(base);
    if (name.trim().isEmpty || modelName.trim().isEmpty) {
      throw const FormatException('请填写名称和模型');
    }
    if (uri == null ||
        !{'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw const FormatException('请输入有效的 API 地址');
    }
    final random = Random.secure();
    final providerId =
        id ?? base64UrlEncode(List.generate(16, (_) => random.nextInt(256)));
    await db.transaction((tx) async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final fields = {
        'name': name.trim(),
        'base_url': base,
        'model_name': modelName.trim(),
        'updated_at': now,
      };
      final credentials = <String, String>{};
      if (id == null) {
        final first = (await tx.query(
          'api_providers',
          columns: ['id'],
          limit: 1,
        )).isEmpty;
        await tx.insert('api_providers', {
          ...fields,
          'id': providerId,
          'is_active': first ? 1 : 0,
          'created_at': now,
        });
      } else {
        final old = (await tx.query(
          'api_providers',
          where: 'id=?',
          whereArgs: [id],
        )).firstOrNull;
        if (old == null) throw const FormatException('接口已删除');
        final oldBase = old['base_url'] as String;
        // Preserve the previous host's key if the process ends before commit.
        if (oldBase != base) {
          final oldKey = (await _credentials(id))[oldBase];
          if (oldKey != null) credentials[oldBase] = oldKey;
        }
        await tx.update(
          'api_providers',
          fields,
          where: 'id=?',
          whereArgs: [id],
        );
      }
      credentials[base] = key.trim();
      await _vault.write(
        key: 'api_key_$providerId',
        value: jsonEncode(credentials),
      );
    });
  }

  Future<void> activate(String id) => db.transaction((tx) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await tx.update(
      'api_providers',
      {'is_active': 0, 'updated_at': now},
      where: 'is_active=1 AND id<>?',
      whereArgs: [id],
    );
    final changed = await tx.update(
      'api_providers',
      {'is_active': 1, 'updated_at': now},
      where: 'id=?',
      whereArgs: [id],
    );
    if (changed != 1) throw const FormatException('接口已删除');
  });

  Future<void> remove(String id) async {
    await db.transaction((tx) async {
      final removed = await tx.delete(
        'api_providers',
        where: 'id=?',
        whereArgs: [id],
      );
      if (removed == 0) return;
      await tx.rawUpdate(
        '''
        UPDATE api_providers SET is_active=1, updated_at=?
        WHERE id=(SELECT id FROM api_providers ORDER BY $_order LIMIT 1)
        AND NOT EXISTS(SELECT 1 FROM api_providers WHERE is_active=1)
      ''',
        [DateTime.now().millisecondsSinceEpoch],
      );
    });
    await _vault.delete(key: 'api_key_$id');
  }

  Future<ApiStats> stats({DateTime? now}) async {
    final today = logicalDate(now);
    final end = DateTime.parse('${today}T00:00:00Z');
    final days = {
      for (var i = 6; i >= 0; i--) dayKey(end.subtract(Duration(days: i))): 0,
    };
    return db.transaction((tx) async {
      final configs = (await tx.query(
        'api_providers',
        orderBy: _order,
      )).map(ApiProvider.fromRow);
      final rows = await tx.rawQuery(
        '''
        SELECT provider_id, (SELECT u.model_name FROM api_usage_logs u
          WHERE u.provider_id=l.provider_id ORDER BY u.id DESC LIMIT 1) AS model_name,
          SUM(total_tokens) AS total_tokens, COUNT(*) AS total_requests,
          SUM(CASE WHEN logical_date=?1 THEN total_tokens ELSE 0 END) AS today_tokens,
          SUM(CASE WHEN logical_date=?1 THEN prompt_tokens ELSE 0 END) AS today_prompt,
          SUM(CASE WHEN logical_date=?1 THEN completion_tokens ELSE 0 END) AS today_completion,
          SUM(CASE WHEN logical_date=?1 THEN 1 ELSE 0 END) AS today_requests
        FROM api_usage_logs l GROUP BY provider_id
      ''',
        [today],
      );
      final usage = {for (final row in rows) row['provider_id'] as String: row};
      final providers = [
        for (final p in configs)
          ApiProviderUsage._(p, usage.remove(p.id) ?? {}),
        for (final row in usage.values) ApiProviderUsage._(null, row),
      ];
      final week = await tx.rawQuery(
        '''
        SELECT logical_date, SUM(total_tokens) AS tokens FROM api_usage_logs
        WHERE logical_date BETWEEN ? AND ? GROUP BY logical_date
      ''',
        [days.keys.first, today],
      );
      for (final row in week) {
        days[row['logical_date'] as String] = row['tokens'] as int;
      }
      return ApiStats._(providers, days);
    });
  }

  Future<void> clearUsage() => db.delete('api_usage_logs');
}
