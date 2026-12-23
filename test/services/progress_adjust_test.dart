import 'package:flutter_test/flutter_test.dart';
import 'package:gymlab/features/nutrition/models/nutrition_profile.dart';
import 'package:gymlab/features/nutrition/services/nutrition_prefs.dart';
import 'package:gymlab/features/nutrition/services/progress_adjust.dart';
import 'package:shared_preferences/shared_preferences.dart';

final now = DateTime(2026, 12, 23, 9);

/// Pesos con ritmo constante: [pct] %/semana desde [start] kg durante [days].
List<({DateTime date, double kg})> trend(double pct,
        {double start = 80, int days = 21, int every = 7}) =>
    [
      for (var d = days; d >= 0; d -= every)
        (
          date: now.subtract(Duration(days: d)),
          kg: start * (1 + pct / 100 * (days - d) / 7),
        ),
    ];

AdjustState st(int kcal, {int daysAgo = 15, String goal = 'cut'}) =>
    AdjustState(
        kcal: kcal, at: now.subtract(Duration(days: daysAgo)), goal: goal);

void main() {
  group('weeklyRatePct', () {
    test('ritmo constante', () {
      expect(weeklyRatePct(trend(-0.6), now), closeTo(-0.6, .03));
      expect(weeklyRatePct(trend(0.3), now), closeTo(0.3, .03));
    });

    test('sin datos suficientes: un punto o menos de 10 días', () {
      expect(weeklyRatePct(trend(-0.6, days: 0), now), isNull);
      expect(weeklyRatePct(trend(-0.6, days: 9, every: 9), now), isNull);
      expect(weeklyRatePct(const [], now), isNull);
    });

    test('solo cuenta los últimos 28 días', () {
      final old = [
        (date: now.subtract(const Duration(days: 60)), kg: 95.0),
        ...trend(-0.6),
      ];
      expect(weeklyRatePct(old, now), closeTo(-0.6, .03));
    });

    test('mismo día: vale el último registro', () {
      final pts = [
        ...trend(-0.6),
        (date: now.subtract(const Duration(hours: 1)), kg: 120.0),
      ];
      // hoy hay dos registros: vale el de las 09:00 (el más reciente)
      final later = [
        (date: now.subtract(const Duration(hours: 1)), kg: 120.0),
        ...trend(-0.6),
      ];
      expect(weeklyRatePct(pts, now), weeklyRatePct(later, now));
      expect(weeklyRatePct(pts, now), closeTo(-0.6, .03));
    });

    test('un primer registro mal cargado no anula el resto', () {
      final pts = [
        (date: now.subtract(const Duration(days: 22)), kg: 8.2),
        ...trend(-0.6),
      ];
      expect(weeklyRatePct(pts, now), closeTo(-0.6, .03));
    });

    test('ignora saltos de más de 5 % por semana', () {
      final pts = [
        ...trend(-0.6, days: 21),
        (date: now.add(const Duration(minutes: 1)), kg: 70.0),
      ];
      expect(weeklyRatePct(pts, now.add(const Duration(minutes: 2))),
          closeTo(-0.6, .03));
    });
  });

  group('nextAdjust', () {
    ({AdjustState state, int delta, double? rate}) run(
            AdjustState s, double? rate,
            {NutritionGoal goal = NutritionGoal.cut, bool minor = false}) =>
        nextAdjust(
            current: s, goal: goal, isMinor: minor, rate: rate, now: now);

    test('bajar demasiado lento → −100; muy lento (≥ 0 %) → −150', () {
      expect(run(st(0), -0.2).delta, -100);
      expect(run(st(0), 0.1).delta, -150);
    });

    test('bajar demasiado rápido → +100', () {
      expect(run(st(0), -1.3).delta, 100);
    });

    test('subir lento → +100; rápido → −100', () {
      expect(
          run(st(0, goal: 'gain'), 0.05, goal: NutritionGoal.gain).delta, 100);
      expect(
          run(st(0, goal: 'gain'), 0.5, goal: NutritionGoal.gain).delta, -100);
    });

    test('mantener fuera de ±0,25 % → ∓100', () {
      final m = st(0, goal: 'maintain');
      expect(run(m, 0.4, goal: NutritionGoal.maintain).delta, -100);
      expect(run(m, -0.4, goal: NutritionGoal.maintain).delta, 100);
      expect(run(m, 0.1, goal: NutritionGoal.maintain).delta, 0);
    });

    test('en rango: sin cambio y se reinicia la cuenta de 14 días', () {
      final r = run(st(-100), -0.7);
      expect(r.delta, 0);
      expect(r.state.kcal, -100);
      expect(r.state.at, now);
    });

    test('espera 14 días entre cambios', () {
      final r = run(st(-100, daysAgo: 10), -0.1);
      expect(r.delta, 0);
      expect(r.state.at, now.subtract(const Duration(days: 10)));
    });

    test('sin ritmo no cambia nada', () {
      final r = run(st(-100), null);
      expect(r.delta, 0);
      expect(r.state.kcal, -100);
    });

    test('acumulado limitado a ±300', () {
      expect(run(st(-250), 0.2).state.kcal, -300);
      expect(run(st(-300), 0.2).delta, 0);
      expect(
          run(st(280, goal: 'gain'), -0.2, goal: NutritionGoal.gain).state.kcal,
          300);
    });

    test('cambiar de meta reinicia a 0 y espera 14 días', () {
      final r = run(st(-200, goal: 'cut'), 0.1, goal: NutritionGoal.gain);
      expect(r.state.kcal, 0);
      expect(r.state.goal, 'gain');
      expect(r.state.at, now);
      expect(r.delta, 0);
    });

    test('menor: nunca ajuste negativo (bajar se trata como mantener)', () {
      final r = run(st(0, goal: 'cut'), 0.5, minor: true);
      expect(r.state.kcal, 0);
      expect(run(st(0, goal: 'cut'), -0.5, minor: true).delta, 100);
    });

    test('primera vez con meta conocida evalúa en cuanto hay datos', () {
      const s = AdjustState(kcal: 0, at: null, goal: 'cut');
      expect(run(s, -0.1).delta, -100);
    });

    test('recién guardado el cuestionario (sin meta): espera 14 días', () {
      final r = run(AdjustState.none, 0.1);
      expect(r.delta, 0);
      expect(r.state.at, now);
      expect(r.state.goal, 'cut');
    });

    test('no acumula por debajo del piso de calorías', () {
      // el plan ya está 100 kcal sobre el piso: solo se puede bajar 100
      final r = nextAdjust(
          current: st(0),
          goal: NutritionGoal.cut,
          isMinor: false,
          rate: 0.1,
          now: now,
          minAdjust: -100);
      expect(r.state.kcal, -100);
      expect(r.delta, -100);
      final again = nextAdjust(
          current: st(-100),
          goal: NutritionGoal.cut,
          isMinor: false,
          rate: 0.1,
          now: now,
          minAdjust: -100);
      expect(again.delta, 0);
      // un acumulado viejo bajo el piso se recorta antes de subir
      final up = nextAdjust(
          current: st(-300),
          goal: NutritionGoal.cut,
          isMinor: false,
          rate: -1.5,
          now: now,
          minAdjust: 0);
      expect(up.state.kcal, 150); // desde 0, desvío del ancho del rango
    });
  });

  group('persistencia', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('ida y vuelta por prefs sin tocar el resto ni _pending', () async {
      await NutritionPrefs.save('u1', {'meals_per_day': 4}, pending: true);
      await NutritionPrefs.saveAdjust(
          'u1', AdjustState(kcal: -100, at: now, goal: 'cut'));
      final m = await NutritionPrefs.load('u1');
      expect(m!['meals_per_day'], 4);
      expect(m['_pending'], isTrue);
      final s = AdjustState.fromPrefs(m);
      expect(s.kcal, -100);
      expect(s.at, now);
      expect(s.goal, 'cut');
    });

    test('rehacer el cuestionario borra el ajuste', () async {
      await NutritionPrefs.saveAdjust(
          'u1', AdjustState(kcal: -100, at: now, goal: 'cut'));
      await NutritionPrefs.save('u1', {'meals_per_day': 4});
      expect(AdjustState.fromPrefs(await NutritionPrefs.load('u1')).kcal, 0);
    });

    test('sin prefs: ajuste 0 sin fecha', () {
      final s = AdjustState.fromPrefs(null);
      expect(s.kcal, 0);
      expect(s.at, isNull);
      expect(s.goal, isNull);
    });
  });
}
