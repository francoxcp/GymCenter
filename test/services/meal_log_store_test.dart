import 'package:flutter_test/flutter_test.dart';
import 'package:gymlab/features/nutrition/models/nutrition_profile.dart';
import 'package:gymlab/features/nutrition/services/meal_log.dart';
import 'package:gymlab/features/nutrition/services/meal_log_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeRemote implements MealLogRemote {
  final rows = <Map<String, dynamic>>[];
  bool offline = false;
  @override
  Future<List<Map<String, dynamic>>> fetch(String userId, DateTime from) async {
    if (offline) throw Exception('sin red');
    return [
      for (final r in rows)
        if (r['user_id'] == userId) r
    ];
  }

  @override
  Future<void> upsert(Map<String, dynamic> row) async {
    rows.removeWhere((r) =>
        r['user_id'] == row['user_id'] &&
        r['day'] == row['day'] &&
        r['slot'] == row['slot']);
    rows.add(row);
  }

  @override
  Future<void> delete(String userId, DateTime day, MealSlot slot) async =>
      rows.removeWhere((r) =>
          r['user_id'] == userId &&
          r['day'] == dayKey(day) &&
          r['slot'] == slot.name);
}

MealLog l(MealSlot s, {bool eaten = false, DateTime? at}) => MealLog(
      day: DateTime.now(),
      slot: s,
      optionId: 'o_${s.name}',
      optionName: 'Plato',
      kcal: 500,
      proteinG: 30,
      eatenAt: eaten ? DateTime.now() : null,
      updatedAt: at ?? DateTime.now(),
    );

void main() {
  late FakeRemote remote;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    remote = FakeRemote();
    MealLogStore.remote = remote;
  });

  test('guardar sube al servidor y queda en el dispositivo', () async {
    await MealLogStore.save('u1', l(MealSlot.lunch, eaten: true));
    expect(remote.rows.single['slot'], 'lunch');
    remote.offline = true;
    final logs = await MealLogStore.load('u1');
    expect(logs.single.eaten, isTrue);
  });

  test('cargar trae lo de otro teléfono y no mezcla cuentas', () async {
    remote.rows.add(l(MealSlot.dinner).toRow('u1'));
    remote.rows.add(l(MealSlot.breakfast).toRow('u2'));
    final logs = await MealLogStore.load('u1');
    expect(logs.map((x) => x.slot), [MealSlot.dinner]);
    expect(await MealLogStore.local('u2'), isEmpty);
  });

  test('quitar una elección no reaparece aunque el servidor aún la tenga',
      () async {
    final old = l(MealSlot.lunch,
        at: DateTime.now().subtract(const Duration(minutes: 5)));
    remote.rows.add(old.toRow('u1'));
    await MealLogStore.load('u1');
    remote.offline = true; // el borrado queda pendiente
    MealLogStore.remote = _Failing(remote);
    await MealLogStore.remove('u1', old.day, MealSlot.lunch);
    MealLogStore.remote = remote;
    remote.offline = false;
    expect(await MealLogStore.load('u1'), isEmpty);
  });
}

class _Failing implements MealLogRemote {
  final FakeRemote inner;
  _Failing(this.inner);
  @override
  Future<List<Map<String, dynamic>>> fetch(String u, DateTime f) =>
      inner.fetch(u, f);
  @override
  Future<void> upsert(Map<String, dynamic> row) async => throw Exception();
  @override
  Future<void> delete(String u, DateTime d, MealSlot s) async =>
      throw Exception();
}
