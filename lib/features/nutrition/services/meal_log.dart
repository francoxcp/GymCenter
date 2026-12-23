import '../models/nutrition_profile.dart';

/// Una comida del día: lo elegido y, si se marcó "Lo comí", cuándo.
/// Nombre, kcal y proteína se guardan al elegir para que el historial no
/// cambie si después cambia el plan.
class MealLog {
  final DateTime day;
  final MealSlot slot;
  final String optionId;
  final String optionName;
  final int kcal;
  final int proteinG;
  final DateTime? eatenAt;
  final DateTime updatedAt;

  const MealLog({
    required this.day,
    required this.slot,
    required this.optionId,
    required this.optionName,
    required this.kcal,
    required this.proteinG,
    required this.eatenAt,
    required this.updatedAt,
  });

  bool get eaten => eatenAt != null;

  MealLog copyWith(
          {DateTime? eatenAt, bool clearEaten = false, DateTime? updatedAt}) =>
      MealLog(
        day: day,
        slot: slot,
        optionId: optionId,
        optionName: optionName,
        kcal: kcal,
        proteinG: proteinG,
        eatenAt: clearEaten ? null : (eatenAt ?? this.eatenAt),
        updatedAt: updatedAt ?? this.updatedAt,
      );

  Map<String, dynamic> toRow(String userId) => {
        'user_id': userId,
        'day': dayKey(day),
        'slot': slot.name,
        'option_id': optionId,
        'option_name': optionName,
        'kcal': kcal,
        'protein_g': proteinG,
        'eaten_at': eatenAt?.toUtc().toIso8601String(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
      };

  static MealLog? tryFromRow(Map<String, dynamic> r) {
    try {
      return MealLog.fromRow(r);
    } catch (_) {
      return null;
    }
  }

  factory MealLog.fromRow(Map<String, dynamic> r) {
    final d = DateTime.parse('${r['day']}');
    return MealLog(
      day: DateTime(d.year, d.month, d.day),
      slot: MealSlot.values.byName('${r['slot']}'),
      optionId: '${r['option_id']}',
      optionName: '${r['option_name'] ?? ''}',
      kcal: (r['kcal'] as num?)?.toInt() ?? 0,
      proteinG: (r['protein_g'] as num?)?.toInt() ?? 0,
      eatenAt: r['eaten_at'] == null
          ? null
          : DateTime.parse('${r['eaten_at']}').toLocal(),
      updatedAt: r['updated_at'] == null
          ? DateTime.fromMillisecondsSinceEpoch(0)
          : DateTime.parse('${r['updated_at']}').toLocal(),
    );
  }
}

/// "2026-12-23" (día local).
String dayKey(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

/// Une dos listas: por día y comida gana el registro más reciente.
List<MealLog> mergeLogs(List<MealLog> a, List<MealLog> b) {
  final out = <String, MealLog>{};
  for (final l in [...a, ...b]) {
    final k = '${dayKey(l.day)}|${l.slot.name}';
    final prev = out[k];
    if (prev == null || !l.updatedAt.isBefore(prev.updatedAt)) out[k] = l;
  }
  return out.values.toList();
}

/// Días seguidos con al menos [mealsPerDay] comidas marcadas. Si hoy aún no
/// está completo, la racha cuenta hasta ayer.
int mealStreak(List<MealLog> logs, int mealsPerDay, DateTime today) {
  final eatenByDay = <String, int>{};
  for (final l in logs) {
    if (l.eaten) {
      eatenByDay[dayKey(l.day)] = (eatenByDay[dayKey(l.day)] ?? 0) + 1;
    }
  }
  bool complete(DateTime d) => (eatenByDay[dayKey(d)] ?? 0) >= mealsPerDay;
  var d = _dateOnly(today);
  if (!complete(d)) d = DateTime(d.year, d.month, d.day - 1);
  var n = 0;
  while (complete(d)) {
    n++;
    d = DateTime(d.year, d.month, d.day - 1);
  }
  return n;
}

/// Comidas marcadas en los últimos [days] días (incluido hoy) frente a las
/// esperadas desde el primer día marcado. [used]: si la persona marcó "Lo comí" al menos una vez.
({int eaten, int expected, bool used}) adherence(
    List<MealLog> logs, int mealsPerDay, DateTime now,
    {int days = 14}) {
  final today = _dateOnly(now);
  final from = DateTime(now.year, now.month, now.day - (days - 1));
  final inWindow = [
    for (final l in logs)
      if (l.eaten && !l.day.isBefore(from) && !l.day.isAfter(today)) l,
  ];
  if (inWindow.isEmpty) return (eaten: 0, expected: 0, used: false);
  // Desde el primer "Lo comí" de la ventana: quien empezó hace 3 días no
  // debe 14 días de comidas.
  final first =
      inWindow.map((l) => l.day).reduce((a, b) => a.isBefore(b) ? a : b);
  final span = today.difference(_dateOnly(first)).inDays + 1;
  return (eaten: inWindow.length, expected: span * mealsPerDay, used: true);
}

/// Resumen de un día del historial.
class DaySummary {
  final DateTime day;
  final List<MealLog> eaten;
  final List<MealLog> chosen; // elegido sin marcar
  const DaySummary(this.day, this.eaten, this.chosen);

  int get kcal => eaten.fold(0, (a, l) => a + l.kcal);
  int get proteinG => eaten.fold(0, (a, l) => a + l.proteinG);
}

/// Días con registros, del más reciente al más viejo; comidas en orden.
List<DaySummary> history(List<MealLog> logs) {
  final byDay = <String, List<MealLog>>{};
  for (final l in logs) {
    byDay.putIfAbsent(dayKey(l.day), () => []).add(l);
  }
  final days = byDay.keys.toList()..sort((a, b) => b.compareTo(a));
  return [
    for (final k in days)
      () {
        final list = byDay[k]!
          ..sort((a, b) => a.slot.index.compareTo(b.slot.index));
        return DaySummary(_dateOnly(list.first.day), [
          for (final l in list)
            if (l.eaten) l
        ], [
          for (final l in list)
            if (!l.eaten) l
        ]);
      }(),
  ];
}
