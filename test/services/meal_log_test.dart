import 'package:flutter_test/flutter_test.dart';
import 'package:gymlab/features/nutrition/models/nutrition_profile.dart';
import 'package:gymlab/features/nutrition/services/meal_log.dart';

final today = DateTime(2026, 12, 23, 20);

MealLog log(int daysAgo, MealSlot slot,
        {bool eaten = true, int kcal = 500, int protein = 30}) =>
    MealLog(
      day: DateTime(2026, 12, 23 - daysAgo),
      slot: slot,
      optionId: 'o_${slot.name}',
      optionName: 'Plato ${slot.name}',
      kcal: kcal,
      proteinG: protein,
      eatenAt: eaten ? DateTime(2026, 12, 23 - daysAgo, 12) : null,
      updatedAt: DateTime(2026, 12, 23 - daysAgo, 12),
    );

const four = [
  MealSlot.breakfast,
  MealSlot.lunch,
  MealSlot.snackPm,
  MealSlot.dinner
];

List<MealLog> fullDay(int daysAgo) => [for (final s in four) log(daysAgo, s)];

void main() {
  group('racha', () {
    test('días completos seguidos hasta ayer si hoy está incompleto', () {
      final logs = [
        log(0, MealSlot.breakfast),
        ...fullDay(1),
        ...fullDay(2),
        ...fullDay(3),
      ];
      expect(mealStreak(logs, 4, today), 3);
    });

    test('hoy completo suma', () {
      expect(mealStreak([...fullDay(0), ...fullDay(1)], 4, today), 2);
    });

    test('un día sin completar corta la racha', () {
      final logs = [...fullDay(1), ...fullDay(3)];
      expect(mealStreak(logs, 4, today), 1);
    });

    test('elegido sin marcar no cuenta; sin registros 0', () {
      final logs = [
        for (final s in four) log(1, s, eaten: s != MealSlot.dinner),
      ];
      expect(mealStreak(logs, 4, today), 0);
      expect(mealStreak(const [], 4, today), 0);
    });

    test('con 3 comidas en el plan alcanza con 3 marcadas', () {
      final logs = [
        log(1, MealSlot.breakfast),
        log(1, MealSlot.lunch),
        log(1, MealSlot.dinner),
      ];
      expect(mealStreak(logs, 3, today), 1);
    });
  });

  group('adherencia', () {
    test('cuenta comidas marcadas de los últimos 14 días', () {
      final logs = [...fullDay(1), ...fullDay(2), log(3, MealSlot.lunch)];
      final a = adherence(logs, 4, today);
      expect(a.eaten, 9);
      expect(a.expected, 16); // desde el primer día marcado (hace 3 días)
      expect(a.used, isTrue);
    });

    test('la ventana es de 14 días', () {
      final logs = [...fullDay(20), ...fullDay(13), log(0, MealSlot.lunch)];
      final a = adherence(logs, 4, today);
      expect(a.eaten, 5);
      expect(a.expected, 56);
    });

    test(
        'registros de hace más de 14 días no cuentan; sin registros used=false',
        () {
      final a = adherence(fullDay(20), 4, today);
      expect(a.eaten, 0);
      expect(a.used, isFalse);
    });

    test('solo elegido (sin marcar) no es usar Lo comí', () {
      final a = adherence([log(1, MealSlot.lunch, eaten: false)], 4, today);
      expect(a.used, isFalse);
    });
  });

  group('historial', () {
    test('días del más reciente al más viejo con sumas de lo comido', () {
      final logs = [
        ...fullDay(2),
        log(0, MealSlot.breakfast, kcal: 400, protein: 20),
        log(0, MealSlot.lunch, eaten: false, kcal: 700),
      ];
      final h = history(logs);
      expect(h.map((d) => d.day.day), [23, 21]);
      expect(h.first.eaten.length, 1);
      expect(h.first.chosen.length, 1);
      expect(h.first.kcal, 400);
      expect(h.first.proteinG, 20);
      expect(h.last.kcal, 2000);
      expect(h.last.eaten.map((l) => l.slot), four);
    });
  });

  test('fila de la tabla ida y vuelta', () {
    final l = log(0, MealSlot.snackPm);
    final row = l.toRow('u1');
    expect(row['user_id'], 'u1');
    expect(row['day'], '2026-12-23');
    expect(row['slot'], 'snackPm');
    expect(row['protein_g'], 30);
    final back = MealLog.fromRow(row);
    expect(back.slot, MealSlot.snackPm);
    expect(back.day, DateTime(2026, 12, 23));
    expect(back.eatenAt, l.eatenAt);
    expect(back.kcal, 500);
  });

  test('merge: por día y comida gana el más reciente', () {
    final old = log(0, MealSlot.lunch, eaten: false);
    final newer = MealLog(
      day: old.day,
      slot: old.slot,
      optionId: 'otro',
      optionName: 'Otro',
      kcal: 1,
      proteinG: 1,
      eatenAt: null,
      updatedAt: old.updatedAt.add(const Duration(minutes: 1)),
    );
    expect(mergeLogs([old], [newer]).single.optionId, 'otro');
    expect(mergeLogs([newer], [old]).single.optionId, 'otro');
  });
}
