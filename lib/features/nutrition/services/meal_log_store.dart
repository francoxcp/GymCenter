import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../config/supabase_config.dart';
import '../../../shared/services/offline_sync_queue.dart';
import '../models/nutrition_profile.dart';
import 'meal_log.dart';

/// Dónde viven los registros en el servidor (se reemplaza en pruebas).
abstract class MealLogRemote {
  Future<List<Map<String, dynamic>>> fetch(String userId, DateTime from);
  Future<void> upsert(Map<String, dynamic> row);
  Future<void> delete(String userId, DateTime day, MealSlot slot);
}

class _SupabaseMealLogs implements MealLogRemote {
  @override
  Future<List<Map<String, dynamic>>> fetch(String userId, DateTime from) async {
    final rows = await SupabaseConfig.client
        .from('meal_logs')
        .select()
        .eq('user_id', userId)
        .gte('day', dayKey(from));
    return [for (final r in rows as List) (r as Map).cast<String, dynamic>()];
  }

  // Sin red quedan en la cola y se suben al volver la conexión.
  @override
  Future<void> upsert(Map<String, dynamic> row) => OfflineSyncQueue.instance
      .upsert('meal_logs', row, onConflict: 'user_id,day,slot');

  @override
  Future<void> delete(String userId, DateTime day, MealSlot slot) =>
      OfflineSyncQueue.instance.delete('meal_logs',
          {'user_id': userId, 'day': dayKey(day), 'slot': slot.name});
}

/// Lo elegido y lo comido: en Supabase (solo la propia persona lo ve) con
/// copia en el dispositivo para verlo sin conexión.
class MealLogStore {
  MealLogStore._();

  static MealLogRemote remote = _SupabaseMealLogs();
  static const keepDays = 60;

  static String _key(String u) => 'meal_logs_$u';
  static String _removedKey(String u) => 'meal_logs_removed_$u';

  static Future<List<MealLog>> local(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key(userId));
    if (raw == null) return [];
    try {
      return [
        for (final r in jsonDecode(raw) as List)
          if (MealLog.tryFromRow((r as Map).cast<String, dynamic>())
              case final l?)
            l,
      ];
    } catch (_) {
      return [];
    }
  }

  static Future<Map<String, DateTime>> _removed(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final m =
          (jsonDecode(prefs.getString(_removedKey(userId)) ?? '{}') as Map)
              .cast<String, dynamic>();
      return {for (final e in m.entries) e.key: DateTime.parse('${e.value}')};
    } catch (_) {
      return {};
    }
  }

  static Future<void> _saveLocal(String userId, List<MealLog> logs,
      {DateTime? now}) async {
    final n = now ?? DateTime.now();
    final from = DateTime(n.year, n.month, n.day - keepDays);
    final kept = [
      for (final l in logs)
        if (!l.day.isBefore(from)) l
    ];
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        _key(userId), jsonEncode([for (final l in kept) l.toRow(userId)]));
  }

  /// Últimos 60 días: servidor + dispositivo (gana lo más reciente). Sin red,
  /// lo del dispositivo.
  static Future<List<MealLog>> load(String userId, {DateTime? now}) async {
    final n = now ?? DateTime.now();
    final mine = await local(userId);
    try {
      final rows = await remote.fetch(
          userId, DateTime(n.year, n.month, n.day - keepDays));
      final removed = await _removed(userId);
      final server = [
        for (final r in rows)
          if (MealLog.tryFromRow(r) case final l?)
            if (removed['${dayKey(l.day)}|${l.slot.name}'] case final at
                when at != null && !l.updatedAt.isAfter(at))
              null
            else
              l,
      ].whereType<MealLog>().toList();
      final merged = mergeLogs(mine, server);
      await _saveLocal(userId, merged, now: n);
      return merged;
    } catch (e) {
      debugPrint('meal_logs sin red: $e');
      return mine;
    }
  }

  /// Guarda una elección o el "Lo comí" de una comida.
  static Future<List<MealLog>> save(String userId, MealLog log) async {
    final merged = mergeLogs(await local(userId), [log]);
    await _saveLocal(userId, merged);
    try {
      await remote.upsert(log.toRow(userId));
    } catch (e) {
      debugPrint('meal_logs upsert: $e');
    }
    return merged;
  }

  /// Quita la elección de una comida de un día.
  static Future<List<MealLog>> remove(
      String userId, DateTime day, MealSlot slot) async {
    final logs = [
      for (final l in await local(userId))
        if (!(dayKey(l.day) == dayKey(day) && l.slot == slot)) l,
    ];
    await _saveLocal(userId, logs);
    final removed = await _removed(userId)
      ..['${dayKey(day)}|${slot.name}'] = DateTime.now();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        _removedKey(userId),
        jsonEncode({
          for (final e in removed.entries) e.key: e.value.toIso8601String()
        }));
    try {
      await remote.delete(userId, day, slot);
    } catch (e) {
      debugPrint('meal_logs delete: $e');
    }
    return logs;
  }
}
