import 'dart:math' as math;

import 'nutrition_calculator.dart';

/// Ajuste del plan según el progreso real: compara cómo cambia el peso
/// registrado con el ritmo esperado para la meta y mueve las calorías de a
/// poco (100–150 kcal cada 14 días, máximo ±300), como haría una
/// nutricionista en los controles.
class AdjustState {
  final int kcal;

  /// Última evaluación; null si nunca hubo datos suficientes.
  final DateTime? at;

  /// Meta con la que se hizo el ajuste (cambiarla lo reinicia).
  final String? goal;

  const AdjustState({required this.kcal, required this.at, required this.goal});

  static const none = AdjustState(kcal: 0, at: null, goal: null);

  factory AdjustState.fromPrefs(Map<String, dynamic>? m) {
    if (m == null) return none;
    return AdjustState(
      kcal: (m['kcal_adjust'] as num?)?.toInt() ?? 0,
      at: DateTime.tryParse('${m['adjust_at']}'),
      goal: m['adjust_goal'] as String?,
    );
  }

  Map<String, dynamic> toPrefs() => {
        'kcal_adjust': kcal,
        'adjust_at': at?.toIso8601String(),
        'adjust_goal': goal,
      };
}

const _window = Duration(days: 28);
const _minSpanDays = 10;
const _cadence = Duration(days: 14);
const _maxAdjust = 300;

/// Ritmo de cambio del peso en % por semana (regresión lineal de los últimos
/// 28 días). Usa el registro más reciente de cada día y descarta los que se
/// alejan más de 6 % de la mediana (errores de carga). null sin datos suficientes:
/// menos de 2 registros o menos de 10 días entre el primero y el último.
double? weeklyRatePct(List<({DateTime date, double kg})> points, DateTime now) {
  final from = now.subtract(_window);
  final byDay = <String, ({DateTime date, double kg})>{};
  for (final p in points) {
    if (p.date.isBefore(from) || p.date.isAfter(now) || p.kg <= 0) continue;
    final key = '${p.date.year}-${p.date.month}-${p.date.day}';
    final prev = byDay[key];
    if (prev == null || p.date.isAfter(prev.date)) byDay[key] = p;
  }
  final sorted = byDay.values.toList()
    ..sort((a, b) => a.date.compareTo(b.date));

  // Errores de carga: lejos de la mediana de la ventana (más de 6 %, más
  // de lo que cambia el peso en 4 semanas a un ritmo sano).
  if (sorted.isEmpty) return null;
  final kgs = [for (final p in sorted) p.kg]..sort();
  final median = kgs.length.isOdd
      ? kgs[kgs.length ~/ 2]
      : (kgs[kgs.length ~/ 2 - 1] + kgs[kgs.length ~/ 2]) / 2;
  final kept = [
    for (final p in sorted)
      if ((p.kg - median).abs() / median <= 0.06) p,
  ];
  if (kept.length < 2) return null;
  final t0 = kept.first.date;
  final xs = [for (final p in kept) p.date.difference(t0).inHours / 24];
  if (xs.last < _minSpanDays) return null;
  final ys = [for (final p in kept) p.kg];
  final n = xs.length;
  final mx = xs.reduce((a, b) => a + b) / n;
  final my = ys.reduce((a, b) => a + b) / n;
  var num = 0.0, den = 0.0;
  for (var i = 0; i < n; i++) {
    num += (xs[i] - mx) * (ys[i] - my);
    den += (xs[i] - mx) * (xs[i] - mx);
  }
  if (den == 0) return null;
  return num / den / my * 100 * 7;
}

/// Siguiente ajuste: cada 14 días, si el ritmo está fuera del rango de la
/// meta, ±100 kcal (±150 si el desvío es del ancho del rango o más).
/// [delta] es el cambio de hoy (0 si no hubo).
({AdjustState state, int delta, double? rate}) nextAdjust({
  required AdjustState current,
  required NutritionGoal goal,
  required bool isMinor,
  required double? rate,
  required DateTime now,
  int minAdjust = -_maxAdjust,
}) {
  // Meta distinta o cuestionario recién guardado (sin meta): de 0 y se
  // espera 14 días, para no corregir con pesos de la etapa anterior.
  if (current.goal != goal.name) {
    return (
      state: AdjustState(kcal: 0, at: now, goal: goal.name),
      delta: 0,
      rate: rate,
    );
  }
  final keep = AdjustState(kcal: current.kcal, at: current.at, goal: goal.name);
  // minAdjust: cuánto se puede bajar antes del piso (≤ 0).
  if (rate == null) return (state: keep, delta: 0, rate: rate);
  if (current.at != null && now.difference(current.at!) < _cadence) {
    return (state: keep, delta: 0, rate: rate);
  }

  final effective =
      isMinor && goal == NutritionGoal.cut ? NutritionGoal.maintain : goal;
  final range = expectedWeeklyRatePct(effective);
  final band = range.max - range.min;
  var step = 0;
  if (rate < range.min) {
    step = (range.min - rate) >= band ? 150 : 100;
  } else if (rate > range.max) {
    step = (rate - range.max) >= band ? -150 : -100;
  }
  // Bajo el piso de calorías el ajuste no se aplica: no se acumula.
  final lo = isMinor ? 0 : math.max(-_maxAdjust, math.min(0, minAdjust));
  final from = current.kcal.clamp(lo, _maxAdjust);
  final kcal = (from + step).clamp(lo, _maxAdjust);
  return (
    state: AdjustState(kcal: kcal, at: now, goal: goal.name),
    delta: kcal - from,
    rate: rate,
  );
}
