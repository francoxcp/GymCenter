import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:gymlab/features/nutrition/services/nutrition_calculator.dart';
import 'package:gymlab/features/nutrition/services/portions.dart';

import 'nutrition_profiles.dart';

NutritionProfile p({
  double weight = 78,
  int height = 175,
  int age = 29,
  String sex = 'male',
  NutritionGoal goal = NutritionGoal.cut,
  int meals = 4,
}) =>
    NutritionProfile(
      weightKg: weight,
      heightCm: height,
      age: age,
      sex: sex,
      goal: goal,
      activity: ActivityLevel.sedentary,
      trainingDays: 5,
      mealsPerDay: meals,
    );

double _sum(Iterable<double> v) => v.fold(0.0, (a, b) => a + b);

void main() {
  test('las porciones por comida suman las del día, en medias porciones', () {
    for (final meals in [3, 4, 5]) {
      for (final g in NutritionGoal.values) {
        final day = dayPortions(p(goal: g, meals: meals));
        for (final grp in FoodGroup.values) {
          expect(_sum(day.meals.values.map((m) => m[grp])), day.total[grp],
              reason: '$meals comidas, $g, $grp');
          for (final m in day.meals.values) {
            expect((m[grp] * 2) % 1, 0, reason: '$grp medias porciones');
          }
        }
      }
    }
  });

  test('calorías y proteína cerca del objetivo', () {
    for (final g in NutritionGoal.values) {
      for (final prof in [
        p(goal: g),
        p(goal: g, weight: 60, height: 160, sex: 'female'),
        p(goal: g, weight: 110, height: 185),
      ]) {
        final t = computeTargets(prof);
        final day = dayPortions(prof);
        expect(day.total.kcal + day.shortKcal, closeTo(t.kcal, t.kcal * 0.08),
            reason: '$g kcal');
        expect(
            day.total.proteinG,
            inInclusiveRange(
                t.proteinG * .88, 2.2 * referenceWeightKg(prof) + 4),
            reason: '$g proteína');
      }
    }
  });

  test('bajar grasa: más proteína y menos harina que subir masa', () {
    final cut = dayPortions(p(goal: NutritionGoal.cut)).total;
    final gain = dayPortions(p(goal: NutritionGoal.gain)).total;
    expect(gain[FoodGroup.harina], greaterThan(cut[FoodGroup.harina]));
    expect(cut.proteinG / cut.kcal, greaterThan(gain.proteinG / gain.kcal));
  });

  test('patrón de 4 comidas como el plan de referencia', () {
    final day = dayPortions(p(meals: 4));
    final b = day.meals[MealSlot.breakfast]!;
    final l = day.meals[MealSlot.lunch]!;
    final s = day.meals[MealSlot.snackPm]!;
    final d = day.meals[MealSlot.dinner]!;
    expect(b[FoodGroup.fruta], 1);
    expect(s[FoodGroup.fruta], 1);
    expect(s[FoodGroup.grasa], 0);
    expect(s[FoodGroup.harina], greaterThan(0));
    expect(s[FoodGroup.proteina], greaterThan(0));
    expect(l[FoodGroup.vegetal], greaterThan(0));
    expect(d[FoodGroup.vegetal], greaterThan(0));
    expect(l[FoodGroup.proteina], greaterThan(b[FoodGroup.proteina]));
    expect(day.meals.keys, slotsFor(4));
  });

  test('5 comidas: la merienda AM es fruta (y harina solo si faltan kcal)', () {
    final day = dayPortions(p(meals: 5));
    final am = day.meals[MealSlot.snackAm]!;
    expect(am[FoodGroup.fruta], greaterThanOrEqualTo(1));
    expect(am[FoodGroup.grasa], 0);
    final small =
        dayPortions(p(meals: 5, weight: 62, height: 160, sex: 'female'))
            .meals[MealSlot.snackAm]!;
    expect(small[FoodGroup.harina], lessThanOrEqualTo(1.5));
    expect(day.meals[MealSlot.breakfast]![FoodGroup.fruta], 0);
  });

  test('3 comidas: sin meriendas, todo repartido en las principales', () {
    final day = dayPortions(p(meals: 3));
    expect(
        day.meals.keys, [MealSlot.breakfast, MealSlot.lunch, MealSlot.dinner]);
  });

  test('etiqueta legible de porciones', () {
    const pz = Portions({
      FoodGroup.harina: 2,
      FoodGroup.proteina: 5,
      FoodGroup.vegetal: 0.5,
      FoodGroup.grasa: 2,
    });
    expect(pz.label, '2 harinas · 5 proteínas · ½ vegetal · 2 grasas');
    const one = Portions({FoodGroup.fruta: 1, FoodGroup.harina: 1.5});
    expect(one.label, '1½ harinas · 1 fruta');
  });

  group('tipo de día', () {
    final base =
        p(goal: NutritionGoal.maintain, weight: 62, height: 160, sex: 'female');

    double total(DayType d, FoodGroup g) => dayPortions(base, day: d).total[g];

    test('descanso: −½ harina; entreno: +½; pierna: +1 harina y +1 proteína',
        () {
      final h = total(DayType.training, FoodGroup.harina);
      final pr = total(DayType.training, FoodGroup.proteina);
      expect(total(DayType.rest, FoodGroup.harina), h - 1);
      expect(total(DayType.legs, FoodGroup.harina), h + .5);
      expect(total(DayType.legs, FoodGroup.proteina), pr + 1);
      expect(total(DayType.rest, FoodGroup.proteina), pr);
    });

    test('el extra de pierna va al almuerzo y la merienda de la tarde', () {
      final t = dayPortions(base, day: DayType.training).meals;
      final l = dayPortions(base, day: DayType.legs).meals;
      double sum(Map<MealSlot, Portions> m, FoodGroup g) =>
          m[MealSlot.lunch]![g] + m[MealSlot.snackPm]![g];
      expect(sum(l, FoodGroup.harina) - sum(t, FoodGroup.harina), .5);
      expect(sum(l, FoodGroup.proteina) - sum(t, FoodGroup.proteina), 1);
    });

    test('kcal del tipo de día', () {
      expect(DayType.rest.kcalDelta, -40);
      expect(DayType.training.kcalDelta, 40);
      expect(DayType.legs.kcalDelta, 135);
    });
  });

  test('topes por comida según calorías del día', () {
    final small = mealCap(MealSlot.lunch, 2000);
    expect(small[FoodGroup.harina], 3);
    expect(small[FoodGroup.proteina], 6);
    expect(small[FoodGroup.grasa], 2);
    expect(mealCap(MealSlot.breakfast, 2000)[FoodGroup.harina], 2);
    expect(mealCap(MealSlot.snackPm, 2000)[FoodGroup.harina], 1.5);
    expect(mealCap(MealSlot.snackPm, 2000)[FoodGroup.grasa], 1);
    final mid = mealCap(MealSlot.lunch, 2800);
    expect(mid[FoodGroup.harina], 4);
    expect(mid[FoodGroup.proteina], 7);
    expect(mealCap(MealSlot.snackPm, 2800)[FoodGroup.proteina], 4.5);
    final big = mealCap(MealSlot.dinner, 3400);
    expect(big[FoodGroup.harina], 4.5);
    expect(big[FoodGroup.proteina], 7);
  });

  test('invariantes en 72 perfiles × 3/4/5 comidas × 3 tipos de día', () {
    for (final meals in [3, 4, 5]) {
      for (final prof in auditProfiles(meals: meals)) {
        final t = computeTargets(prof);
        final ref = referenceWeightKg(prof);
        for (final d in DayType.values) {
          final day = dayPortions(prof, day: d);
          final why = '${describe(prof)} ${d.name}';
          final goal = t.kcal + d.kcalDelta;
          day.meals.forEach((slot, m) {
            final cap = mealCap(slot, t.kcal, fewMeals: meals == 3);
            // El extra del tipo de día (½ porción) va sobre el tope.
            double extra(FoodGroup g) => switch (d) {
                  DayType.legs => g == FoodGroup.grasa ? 0 : .5,
                  DayType.training => g == FoodGroup.harina ? .5 : 0,
                  DayType.rest => 0,
                };
            for (final g in [
              FoodGroup.harina,
              FoodGroup.proteina,
              FoodGroup.grasa
            ]) {
              expect(m[g], lessThanOrEqualTo(cap[g] + extra(g)),
                  reason: '$why $slot $g');
            }
            expect(m[FoodGroup.proteina] * 7, lessThanOrEqualTo(0.5 * ref + 7),
                reason: '$why $slot proteína por comida');
          });
          // Si falta más de un 8 %, se informa (y con < 5 comidas se sugiere
          // otra); con muchas calorías y pocas comidas puede faltar hasta un 25–30 %.
          if (day.total.kcal < goal * .92) {
            expect(day.shortKcal, greaterThan(0), reason: why);
          }
          expect(day.total.kcal,
              greaterThanOrEqualTo(goal * (meals == 3 ? .70 : .75)),
              reason: why);
          // Con 5 comidas y < 3 200 kcal el día siempre se completa.
          if (meals == 5 && t.kcal < 3200) {
            expect(day.total.kcal, greaterThanOrEqualTo(goal * .92),
                reason: why);
          }
          expect(day.total.kcal, lessThanOrEqualTo(goal * 1.05), reason: why);
          final fat = day.meals.values.fold(
              0.0,
              (a, m) =>
                  a + FoodGroup.values.fold(0.0, (b, g) => b + m[g] * g.fatG));
          // ≤ 40 % de las kcal (en déficit con mucha proteína, ≤ 1,1 g/kg)
          expect(
              fat, lessThanOrEqualTo(math.max(t.kcal * .40 / 9, 1.1 * ref) + 2),
              reason: '$why grasa');
          expect(day.total.kcal + day.shortKcal, closeTo(goal, goal * .05),
              reason: '$why shortKcal');
          expect(day.suggestMoreMeals, day.shortKcal >= 80 && meals < 5,
              reason: why);
          expect(day.total[FoodGroup.fruta],
              lessThanOrEqualTo(t.kcal >= 2300 ? 4 : 3),
              reason: why);
          final gkg = day.total.proteinG / ref;
          expect(gkg, inInclusiveRange(1.4, 2.4), reason: '$why g/kg');
        }
      }
    }
  });
}
