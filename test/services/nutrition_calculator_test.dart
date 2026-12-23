import 'package:flutter_test/flutter_test.dart';
import 'package:gymlab/features/nutrition/services/nutrition_calculator.dart';

NutritionProfile p({
  double weight = 70,
  int height = 170,
  int age = 30,
  String sex = 'male',
  NutritionGoal goal = NutritionGoal.maintain,
  ActivityLevel act = ActivityLevel.sedentary,
  int days = 3,
  int meals = 4,
}) =>
    NutritionProfile(
      weightKg: weight,
      heightCm: height,
      age: age,
      sex: sex,
      goal: goal,
      activity: act,
      trainingDays: days,
      mealsPerDay: meals,
    );

void main() {
  test('hombre 78 kg 175 cm 29 a, sentado, 3 días, subir masa, 4 comidas', () {
    final t = computeTargets(p(
        weight: 78,
        height: 175,
        age: 29,
        goal: NutritionGoal.gain,
        days: 3,
        meals: 4));
    // gasto 2262 × 1,06 (superávit moderado)
    expect(t.kcal, 2400);
    expect(t.proteinG, 140);
    expect(t.fatG, 67);
    expect(t.carbG, 309);
    expect(t.meals.map((m) => m.slot), [
      MealSlot.breakfast,
      MealSlot.lunch,
      MealSlot.snackPm,
      MealSlot.dinner,
    ]);
    expect(t.meals.map((m) => m.kcal), [600, 840, 240, 720]);
    expect(t.meals.map((m) => m.proteinG).reduce((a, b) => a + b),
        closeTo(140, 2));
  });

  test('mujer en déficit respeta el piso (reposo × 1,1, redondeo hacia arriba)',
      () {
    final t = computeTargets(p(
        weight: 60,
        height: 160,
        age: 30,
        sex: 'female',
        goal: NutritionGoal.cut,
        days: 0,
        meals: 3));
    expect(t.kcal, 1450);
    expect(t.proteinG, 120);
  });

  test('menor de 18: cut se trata como mantener y gain como ×1,05', () {
    final base = p(
        weight: 60,
        height: 170,
        age: 16,
        act: ActivityLevel.standing,
        days: 3,
        meals: 4);
    final m = computeTargets(base.copyWith(goal: NutritionGoal.maintain)).kcal;
    expect(base.isMinor, isTrue);
    expect(computeTargets(base.copyWith(goal: NutritionGoal.cut)).kcal, m);
    expect(computeTargets(base.copyWith(goal: NutritionGoal.gain)).kcal,
        closeTo(m * 1.05, 50));
  });

  test('sexo other usa el promedio entre hombre y mujer', () {
    final male = computeTargets(p(sex: 'male')).kcal;
    final female = computeTargets(p(sex: 'female')).kcal;
    final other = computeTargets(p(sex: 'other')).kcal;
    expect(other, lessThan(male));
    expect(other, greaterThan(female));
  });

  test('días de entreno máx. 6 y factor tope 1,9', () {
    final six = computeTargets(p(act: ActivityLevel.physical, days: 6)).kcal;
    final seven = computeTargets(p(act: ActivityLevel.physical, days: 7)).kcal;
    expect(seven, six);
    // physical 1,55 + 0,21 = 1,76 < 1,9; con 1,9 de tope no se supera
    const bmr = 10 * 70 + 6.25 * 170 - 5 * 30 + 5;
    expect(six, lessThanOrEqualTo(bmr * 1.9 + 50));
  });

  test('pesos extremos: proteína por peso de referencia y grasa ≥ 0,6 g/kg ref',
      () {
    final heavy =
        computeTargets(p(weight: 150, height: 190, goal: NutritionGoal.cut));
    // referencia = 27 × 1,9² = 97,5 kg → 2,0 g/kg
    expect(heavy.proteinG, 195);
    expect(heavy.fatG, greaterThanOrEqualTo(58));
    final light = computeTargets(
        p(weight: 40, height: 150, sex: 'female', goal: NutritionGoal.cut));
    expect(light.kcal, greaterThanOrEqualTo(1200));
    expect(light.fatG, greaterThanOrEqualTo(24));
    expect(light.carbG, greaterThan(0));
  });

  test('reparto 3/4/5 comidas', () {
    expect(slotsFor(3), [MealSlot.breakfast, MealSlot.lunch, MealSlot.dinner]);
    expect(slotsFor(4), [
      MealSlot.breakfast,
      MealSlot.lunch,
      MealSlot.snackPm,
      MealSlot.dinner
    ]);
    expect(slotsFor(5), MealSlot.values);
    final t = computeTargets(p(meals: 5));
    final total = t.kcal;
    expect(t.meals.map((m) => m.kcal), [
      (total * .25).round(),
      (total * .10).round(),
      (total * .30).round(),
      (total * .10).round(),
      (total * .25).round(),
    ]);
    final t3 = computeTargets(p(meals: 3));
    expect(t3.meals.map((m) => m.kcal), [
      (t3.kcal * .3).round(),
      (t3.kcal * .4).round(),
      (t3.kcal * .3).round()
    ]);
  });

  test('goalFromLabel / goalToLabel conservan Mejorar salud', () {
    expect(goalFromLabel('Perder peso'), NutritionGoal.cut);
    expect(goalFromLabel('Ganar músculo'), NutritionGoal.gain);
    expect(goalFromLabel('Mejorar salud'), NutritionGoal.maintain);
    expect(goalFromLabel(null), NutritionGoal.maintain);
    expect(goalToLabel(NutritionGoal.maintain, current: 'Mejorar salud'),
        'Mejorar salud');
    expect(goalToLabel(NutritionGoal.maintain), 'Mantener peso');
    expect(goalToLabel(NutritionGoal.cut), 'Perder peso');
    expect(goalToLabel(NutritionGoal.gain), 'Ganar músculo');
  });

  test('ActivityLevel ida y vuelta con la BD', () {
    for (final a in ActivityLevel.values) {
      expect(ActivityLevel.fromDb(a.db), a);
    }
    expect(ActivityLevel.fromDb(null), isNull);
    expect(ActivityLevel.fromDb('x'), isNull);
  });

  group('ritmo por meta', () {
    double tdee(NutritionProfile q) {
      final bmr = 10 * q.weightKg + 6.25 * q.heightCm - 5 * q.age + 5;
      return bmr * (1.2 + 0.035 * q.trainingDays);
    }

    int r50(double v) => (v / 50).round() * 50;

    test('déficit según IMC: <23 −12 %, 23–27 −16 %, ≥27 −20 %', () {
      for (final (w, f) in [(64.0, .88), (77.0, .84), (95.0, .80)]) {
        final q = p(weight: w, height: 175, goal: NutritionGoal.cut, days: 6);
        expect(computeTargets(q).kcal, r50(tdee(q) * f), reason: 'peso $w');
      }
    });

    test('superávit +6 % (menores +5 %)', () {
      final q = p(goal: NutritionGoal.gain);
      expect(computeTargets(q).kcal, r50(tdee(q) * 1.06));
      final minor = p(goal: NutritionGoal.gain, age: 16);
      expect(computeTargets(minor).kcal, r50(tdee(minor) * 1.05));
    });

    test('referenceWeightKg topa en IMC 27', () {
      expect(referenceWeightKg(p(weight: 70, height: 170)), 70);
      expect(referenceWeightKg(p(weight: 100, height: 165)),
          closeTo(27 * 1.65 * 1.65, .01));
    });

    test('proteína con peso de referencia (mujer 100 kg 165 cm bajar → 147 g)',
        () {
      final t = computeTargets(
          p(weight: 100, height: 165, sex: 'female', goal: NutritionGoal.cut));
      expect(t.proteinG, 147);
    });

    test('kcalAdjust se suma y respeta el piso', () {
      final base = p(goal: NutritionGoal.maintain);
      expect(computeTargets(base.copyWith(kcalAdjust: 100)).kcal,
          computeTargets(base).kcal + 100);
      final low = p(
          weight: 60,
          height: 160,
          sex: 'female',
          goal: NutritionGoal.cut,
          days: 0,
          meals: 3);
      expect(computeTargets(low.copyWith(kcalAdjust: -300)).kcal, 1450);
    });

    test('adjustFloor: cuánto se puede bajar antes del piso', () {
      final low = p(
          weight: 60,
          height: 160,
          sex: 'female',
          goal: NutritionGoal.cut,
          days: 0,
          meals: 3);
      expect(adjustFloor(low), 0); // ya está en el piso
      final big = p(weight: 90, height: 180, goal: NutritionGoal.maintain);
      expect(adjustFloor(big), lessThan(-300));
    });

    test('menor nunca recibe ajuste negativo', () {
      final minor = p(age: 16, goal: NutritionGoal.cut);
      expect(computeTargets(minor.copyWith(kcalAdjust: -200)).kcal,
          computeTargets(minor).kcal);
      expect(computeTargets(minor.copyWith(kcalAdjust: 100)).kcal,
          computeTargets(minor).kcal + 100);
    });

    test('ritmo semanal esperado por meta', () {
      expect(expectedWeeklyRatePct(NutritionGoal.cut), (min: -1.0, max: -0.5));
      expect(expectedWeeklyRatePct(NutritionGoal.maintain),
          (min: -0.25, max: 0.25));
      expect(expectedWeeklyRatePct(NutritionGoal.gain), (min: 0.15, max: 0.35));
    });
  });
}
