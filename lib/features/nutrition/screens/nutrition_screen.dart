import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../config/supabase_config.dart';
import '../../../core/theme/app_theme.dart';
import '../../auth/models/user.dart';
import '../../auth/providers/auth_provider.dart';
import '../../progress/providers/body_measurement_provider.dart';
import '../services/meal_choice_store.dart';
import '../services/meal_log.dart';
import '../services/meal_log_store.dart';
import '../services/meal_scaler.dart';
import '../services/nutrition_calculator.dart';
import '../services/nutrition_prefs.dart';
import '../services/portions.dart';
import '../services/progress_adjust.dart';
import 'meal_history_screen.dart';
import 'nutrition_setup_screen.dart';

const kNutritionDisclaimer =
    'Guía orientativa; no reemplaza a un nutricionista. Si tienes una '
    'condición médica, consulta antes de cambiar tu alimentación.';

/// Perfil para calcular el plan, o null si faltan datos.
NutritionProfile? nutritionProfileFor(User u,
    {double? latestWeight, int trainingDays = 3}) {
  if (needsNutritionSetup(u, latestWeight: latestWeight)) return null;
  return NutritionProfile(
    weightKg: latestWeight ?? u.weightKg!,
    heightCm: u.heightCm!,
    age: u.age!,
    sex: u.sex!,
    goal: goalFromLabel(u.goal),
    activity: ActivityLevel.fromDb(u.activityLevel)!,
    trainingDays: trainingDays,
    mealsPerDay: u.mealsPerDay!,
    avoid: u.foodAvoid.toSet(),
  );
}

/// Días distintos con rutina en el plan semanal; sin datos o sin red, 3.
Future<int> loadTrainingDays(String userId) async {
  try {
    final rows = await SupabaseConfig.client
        .from('user_workout_schedule')
        .select('day_of_week')
        .eq('user_id', userId);
    final days = {for (final r in rows as List) r['day_of_week']};
    return days.isEmpty ? 3 : days.length;
  } catch (_) {
    return 3;
  }
}

/// Tipo de día según la rutina de hoy. null si no hay horario semanal.
DayType? dayTypeFrom({
  required String? category,
  required String? name,
  required bool hasWorkoutToday,
  required bool hasSchedule,
}) {
  if (!hasSchedule) return null;
  if (!hasWorkoutToday) return DayType.rest;
  String norm(String? v) => (v ?? '')
      .toLowerCase()
      .replaceAll('á', 'a')
      .replaceAll('é', 'e')
      .replaceAll('í', 'i')
      .replaceAll('ó', 'o')
      .replaceAll('ú', 'u');
  final isLegs =
      norm(category).contains('pierna') || norm(name).contains('pierna');
  return isLegs ? DayType.legs : DayType.training;
}

/// Rutina asignada hoy (día ISO 1–7). Sin red o sin horario: null.
Future<DayType?> loadTodayDayType(String userId, DateTime now) async {
  try {
    final rows = await SupabaseConfig.client
        .from('user_workout_schedule')
        .select('day_of_week, workouts(name, category)')
        .eq('user_id', userId) as List;
    final today = [
      for (final r in rows)
        if (r['day_of_week'] == now.weekday) r,
    ];
    final w = today.isEmpty ? null : today.first['workouts'] as Map?;
    return dayTypeFrom(
      category: w?['category'] as String?,
      name: w?['name'] as String?,
      hasWorkoutToday: today.isNotEmpty,
      hasSchedule: rows.isNotEmpty,
    );
  } catch (_) {
    return null;
  }
}

/// /comida — carga los datos del socio y muestra su plan.
class NutritionScreen extends StatefulWidget {
  const NutritionScreen({super.key});

  @override
  State<NutritionScreen> createState() => _NutritionScreenState();
}

class _NutritionScreenState extends State<NutritionScreen> {
  int _trainingDays = 3;
  Map<String, dynamic>? _local;
  double? _planWeight;
  List<MealLog> _logs = const [];
  String? _pausedNote;
  bool _loading = true;
  DayType? _day;
  int _kcalAdjust = 0;
  double? _rate;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final auth = context.read<AuthProvider>();
    final measures = context.read<BodyMeasurementProvider>();
    var user = auth.currentUser;
    if (user == null) return;
    // Cuestionario guardado sin conexión: se aplica y se reintenta subir
    final local = await NutritionPrefs.load(user.id);
    if (local != null &&
        (local['_pending'] == true || needsNutritionSetup(user))) {
      user = applyNutritionPrefs(user, local);
      auth.updateUser(user);
      if (local['_pending'] == true) unawaited(auth.syncPendingNutrition());
    }
    // La lista puede venir de otra cuenta usada antes en este teléfono
    if (measures.measurements.isEmpty ||
        measures.measurements.any((m) => m.userId != user!.id)) {
      await measures.loadMeasurements();
    }
    final days = await loadTrainingDays(user.id);
    final logs = await MealLogStore.load(user.id);
    final now = DateTime.now();
    final dayType = await loadTodayDayType(user.id, now);

    // Ajuste por progreso con los pesos registrados en Progreso
    final rate = weeklyRatePct([
      for (final m in measures.measurements)
        if (m.weight != null && m.userId == user.id)
          (date: m.date, kg: m.weight!),
    ], now);
    final current = AdjustState.fromPrefs(local);
    final latest = measures.measurements
        .where((m) => m.weight != null && m.userId == user!.id)
        .firstOrNull;
    final profile = nutritionProfileFor(user,
        latestWeight: effectiveWeight(
            measuredKg: latest?.weight,
            measuredAt: latest?.date,
            local: local,
            userKg: user.weightKg),
        trainingDays: days);
    // Sin seguir el plan no se ajusta: primero comer lo que dice.
    final meals = profile?.mealsPerDay ?? 4;
    final a = adherence(logs, meals, now);
    final paused = a.used && a.eaten < a.expected * 0.7;
    final next = paused
        ? (state: current, delta: 0, rate: rate)
        : nextAdjust(
            current: current,
            goal: goalFromLabel(user.goal),
            isMinor: (user.age ?? 99) < 18,
            rate: rate,
            now: now,
            minAdjust: profile == null ? -300 : adjustFloor(profile),
          );
    var saved = local;
    if (next.state.kcal != current.kcal ||
        next.state.at != current.at ||
        next.state.goal != current.goal) {
      await NutritionPrefs.saveAdjust(user.id, next.state);
      saved = await NutritionPrefs.load(user.id);
    }
    if (!mounted) return;
    setState(() {
      _local = saved;
      _trainingDays = days;
      _logs = logs;
      _pausedNote = paused
          ? 'Marcaste ${a.eaten} de ${a.expected} comidas desde que empezaste '
              'a registrar. Primero sigamos el plan y luego ajustamos.'
          : null;
      _day = dayType;
      _kcalAdjust = next.state.kcal;
      _rate = rate;
      _loading = false;
    });
  }

  Future<void> _adjust() async {
    final saved = await Navigator.of(context).push<bool>(MaterialPageRoute(
        builder: (_) => NutritionSetupScreen(weightKg: _planWeight)));
    if (saved != true || !mounted) return;
    final uid = context.read<AuthProvider>().currentUser?.id;
    final local = uid == null ? null : await NutritionPrefs.load(uid);
    // Rehacer el cuestionario reinicia el ajuste por progreso
    if (mounted) {
      setState(() {
        _local = local;
        _kcalAdjust = AdjustState.fromPrefs(local).kcal;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = context.watch<AuthProvider>().currentUser;
    final measured = context
        .watch<BodyMeasurementProvider>()
        .measurements
        .where((m) => m.weight != null && m.userId == user?.id)
        .firstOrNull;
    final weight = user == null
        ? null
        : effectiveWeight(
            measuredKg: measured?.weight,
            measuredAt: measured?.date,
            local: _local,
            userKg: user.weightKg);
    _planWeight = weight;
    if (user == null || _loading) {
      return Scaffold(
        backgroundColor: AppColors.background,
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    return NutritionPlanView(
      profile: nutritionProfileFor(user,
              latestWeight: weight, trainingDays: _trainingDays)
          ?.copyWith(kcalAdjust: _kcalAdjust),
      day: _day,
      adjustKcal: _kcalAdjust,
      weeklyRate: _rate,
      logs: _logs,
      pausedNote: _pausedNote,
      now: DateTime.now(),
      onAdjust: _adjust,
      onHistory: () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => MealHistoryScreen(logs: _logs))),
      onChange: (slot, log) async {
        final now = DateTime.now();
        final logs = log == null
            ? await MealLogStore.remove(user.id, now, slot)
            : await MealLogStore.save(user.id, log);
        if (mounted) setState(() => _logs = logs);
      },
    );
  }
}

/// El plan del día. Sin red ni providers: se prueba sola.
class NutritionPlanView extends StatefulWidget {
  const NutritionPlanView({
    super.key,
    required this.profile,
    required this.logs,
    required this.now,
    required this.onChange,
    required this.onAdjust,
    this.onHistory,
    this.pausedNote,
    this.day,
    this.adjustKcal = 0,
    this.weeklyRate,
  });

  final NutritionProfile? profile;

  /// Tipo de día según la rutina de hoy (null: plan base, sin chip).
  final DayType? day;

  /// Ajuste por progreso ya aplicado al perfil (kcal/día).
  final int adjustKcal;

  /// Ritmo de cambio del peso (% por semana); null sin datos suficientes.
  final double? weeklyRate;

  /// Registros de comida (últimos días); los de hoy arman el día.
  final List<MealLog> logs;
  final DateTime now;

  /// Elegir, marcar "Lo comí" o (con null) quitar la elección de una comida.
  final void Function(MealSlot slot, MealLog? log) onChange;
  final VoidCallback onAdjust;
  final VoidCallback? onHistory;

  /// Ajuste en pausa porque no se marcó suficiente del plan.
  final String? pausedNote;

  @override
  State<NutritionPlanView> createState() => _NutritionPlanViewState();
}

class _NutritionPlanViewState extends State<NutritionPlanView> {
  MealSlot? _slot;
  String? _open;
  late List<MealLog> _logs = widget.logs;

  @override
  void didUpdateWidget(NutritionPlanView old) {
    super.didUpdateWidget(old);
    if (old.logs != widget.logs) _logs = widget.logs;
  }

  DateTime get _today =>
      DateTime(widget.now.year, widget.now.month, widget.now.day);

  /// Lo de hoy, por comida (el día empieza vacío).
  Map<MealSlot, MealLog> get _todayLogs => {
        for (final l in _logs)
          if (dayKey(l.day) == dayKey(_today)) l.slot: l,
      };

  void _set(MealSlot slot, MealLog? log) {
    setState(() {
      _logs = [
        for (final l in _logs)
          if (!(dayKey(l.day) == dayKey(_today) && l.slot == slot)) l,
        if (log != null) log,
      ];
    });
    widget.onChange(slot, log);
  }

  void _choose(MealSlot slot, ScaledOption s) {
    final current = _todayLogs[slot];
    if (current?.optionId == s.option.id) return _set(slot, null);
    _set(
        slot,
        MealLog(
          day: _today,
          slot: slot,
          optionId: s.option.id,
          optionName: s.option.name,
          kcal: s.kcal,
          proteinG: s.proteinG,
          eatenAt: null,
          updatedAt: DateTime.now(),
        ));
  }

  void _toggleEaten(MealSlot slot) {
    final l = _todayLogs[slot];
    if (l == null) return;
    _set(
        slot,
        l.eaten
            ? l.copyWith(clearEaten: true, updatedAt: DateTime.now())
            : l.copyWith(eatenAt: DateTime.now(), updatedAt: DateTime.now()));
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.profile;
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(child: p == null ? _empty() : _plan(p)),
    );
  }

  Widget _empty() => Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Tu plan de comida',
                style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 32,
                    fontWeight: FontWeight.w900)),
            const SizedBox(height: 8),
            Text(
                'Tres preguntas y te mostramos qué comer, con porciones a tu medida y comida de aquí.',
                style: TextStyle(
                    color: AppColors.textSecondary, fontSize: 16, height: 1.4)),
            const SizedBox(height: 24),
            SizedBox(
              height: 56,
              width: double.infinity,
              child: FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  foregroundColor: AppColors.onPrimary,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8)),
                  textStyle: const TextStyle(
                      fontSize: 17, fontWeight: FontWeight.w800),
                ),
                onPressed: widget.onAdjust,
                child: const Text('Armar mi plan'),
              ),
            ),
          ],
        ),
      );

  Widget _plan(NutritionProfile p) {
    final t = computeTargets(p);
    final dayType = widget.day;
    // Cada comida con sus porciones (sistema de intercambio)
    final day = dayPortions(p, day: dayType);
    final dayKcal = t.kcal + (dayType?.kcalDelta ?? 0);
    final dayProtein = t.proteinG +
        ((dayType?.proteina ?? 0) * FoodGroup.proteina.proteinG).round();
    final meals = [
      for (final e in day.meals.entries)
        MealTarget(e.key, e.value.kcal.round(), e.value.proteinG.round(),
            portions: e.value),
    ];
    final slots = [for (final m in meals) m.slot];
    final slot =
        slots.contains(_slot) ? _slot! : defaultSlot(widget.now, slots);
    final target = meals.firstWhere((m) => m.slot == slot);
    final options = [
      for (final o in optionsFor(slot, p.avoid, target: target))
        scaleOption(o, target),
    ];
    final goal = p.isMinor && p.goal == NutritionGoal.cut
        ? NutritionGoal.maintain
        : p.goal;

    // Suma del día: lo comido tal como se registró; lo elegido, con las
    // porciones de hoy y solo si el plato sigue permitido.
    final today = _todayLogs;
    var kcal = 0, protein = 0;
    final states = <_MealState>[];
    for (final m in meals) {
      final l = today[m.slot];
      if (l != null && l.eaten) {
        kcal += l.kcal;
        protein += l.proteinG;
        states.add(_MealState.eaten);
        continue;
      }
      final o = l == null
          ? null
          : optionsFor(m.slot, p.avoid)
              .where((o) => o.id == l.optionId)
              .firstOrNull;
      if (o == null) {
        states.add(_MealState.none);
        continue;
      }
      final s = scaleOption(o, m);
      kcal += s.kcal;
      protein += s.proteinG;
      states.add(_MealState.chosen);
    }
    final streak = mealStreak(_logs, slots.length, widget.now);

    return Column(children: [
      Expanded(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                Expanded(
                  child: Text('COMIDA · ${_goalLabel(goal)}',
                      style: TextStyle(
                          color: AppColors.primaryText,
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.6)),
                ),
                if (widget.onHistory != null)
                  IconButton(
                    onPressed: widget.onHistory,
                    tooltip: 'Historial',
                    icon: Icon(Icons.history, color: AppColors.textSecondary),
                  ),
                TextButton(
                    onPressed: widget.onAdjust, child: const Text('Ajustar')),
              ]),
              const SizedBox(height: 4),
              Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Expanded(
                    child: _Big(_thousands(dayKcal),
                        dayType == null ? 'kcal al día' : 'kcal hoy')),
                const SizedBox(width: 24),
                Expanded(child: _Big('$dayProtein g', 'proteína')),
              ]),
              if (dayType != null) ...[
                const SizedBox(height: 12),
                _DayChip(dayType),
              ],
              if (streak > 0) ...[
                const SizedBox(height: 12),
                Text.rich(
                  TextSpan(children: [
                    TextSpan(
                        text: 'Racha: ',
                        style: TextStyle(color: AppColors.textSecondary)),
                    TextSpan(
                        text: streak == 1 ? '1 día' : '$streak días',
                        style: TextStyle(
                            color: AppColors.primaryText,
                            fontWeight: FontWeight.w900)),
                    TextSpan(
                        text: ' cumpliendo el plan',
                        style: TextStyle(color: AppColors.textSecondary)),
                  ]),
                  style: const TextStyle(fontSize: 14),
                ),
              ],
              if (widget.pausedNote != null) ...[
                const SizedBox(height: 16),
                _Note(widget.pausedNote!),
              ] else if (widget.adjustKcal != 0 ||
                  widget.weeklyRate == null) ...[
                const SizedBox(height: 16),
                _Note(
                    _progressText(goal, widget.adjustKcal, widget.weeklyRate)),
              ],
              if (day.suggestMoreMeals) ...[
                const SizedBox(height: 8),
                const _Note('Con 5 comidas al día tu plan queda completo. '
                    'Así los platos no tienen que ser más grandes.'),
              ],
              if (p.isMinor) ...[
                const SizedBox(height: 16),
                const _Note(kMinorNotice),
              ],
              const SizedBox(height: 20),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final s in slots)
                  ChoiceChip(
                    label: Text(s.label),
                    selected: s == slot,
                    showCheckmark: false,
                    visualDensity: VisualDensity.compact,
                    labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                    avatar: today.containsKey(s)
                        ? Icon(
                            today[s]!.eaten ? Icons.check_circle : Icons.check,
                            size: 16,
                            color: s == slot
                                ? AppColors.onPrimary
                                : AppColors.primaryText)
                        : null,
                    selectedColor: AppColors.primary,
                    labelStyle: TextStyle(
                        color: s == slot
                            ? AppColors.onPrimary
                            : AppColors.textPrimary,
                        fontWeight: FontWeight.w700),
                    onSelected: (_) => setState(() {
                      _slot = s;
                      _open = null;
                    }),
                  ),
              ]),
              const SizedBox(height: 16),
              Text('${target.portions!.label} · elige una',
                  style:
                      TextStyle(color: AppColors.textSecondary, fontSize: 14)),
              const SizedBox(height: 8),
              if (options.length < 3)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text('Pocas opciones con tus restricciones',
                      style: TextStyle(
                          color: AppColors.warning,
                          fontWeight: FontWeight.w700)),
                ),
              for (final s in options)
                _OptionTile(
                  option: s,
                  open: _open == s.option.id,
                  chosen: today[slot]?.optionId == s.option.id,
                  eaten: today[slot]?.optionId == s.option.id &&
                      today[slot]!.eaten,
                  onTap: () => setState(
                      () => _open = _open == s.option.id ? null : s.option.id),
                  onChoose: () => _choose(slot, s),
                  onEaten: () => _toggleEaten(slot),
                ),
              const SizedBox(height: 16),
              const _Tips(),
              const SizedBox(height: 16),
              Text(kNutritionDisclaimer,
                  style: TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 12,
                      height: 1.4)),
            ],
          ),
        ),
      ),
      _DayBar(states: states, kcal: kcal, protein: protein, goalKcal: dayKcal),
    ]);
  }
}

/// "Ajustamos tu plan: −100 kcal (≈ 1 harina menos). Bajaste 0,2 % por
/// semana; la meta es bajar 0,5–1 %." o la invitación a registrar el peso.
String _progressText(NutritionGoal goal, int adjust, double? rate) {
  if (rate == null && adjust == 0) {
    return 'Registra tu peso cada semana en Progreso para afinar tu plan.';
  }
  String pct(double v) => v
      .abs()
      .toStringAsFixed(v.abs() < 1 && (v * 100).round() % 10 != 0 ? 2 : 1)
      .replaceAll('.', ',')
      .replaceFirst(RegExp(r',0$'), '');
  final parts = <String>[];
  if (adjust != 0) {
    final n = (adjust.abs() / FoodGroup.harina.kcal).round();
    final sign = adjust > 0 ? '+' : '−';
    parts.add('Ajustamos tu plan: $sign${adjust.abs()} kcal '
        '(≈ $n ${n == 1 ? 'harina' : 'harinas'} ${adjust > 0 ? 'más' : 'menos'}).');
  }
  if (rate != null) {
    final r = expectedWeeklyRatePct(goal);
    final did = rate.abs() < 0.05
        ? 'Tu peso se mantuvo'
        : '${rate < 0 ? 'Bajaste' : 'Subiste'} ${pct(rate)} % por semana';
    final target = switch (goal) {
      NutritionGoal.cut => 'bajar ${pct(r.max)}–${pct(r.min)} %',
      NutritionGoal.gain => 'subir ${pct(r.min)}–${pct(r.max)} %',
      NutritionGoal.maintain => 'mantenerte (±${pct(r.max)} %)',
    };
    parts.add('$did; la meta es $target.');
  }
  return parts.join(' ');
}

/// "Hoy: día de pierna · +1 harina +1 proteína" — el cambio en acento.
class _DayChip extends StatelessWidget {
  const _DayChip(this.day);
  final DayType day;

  @override
  Widget build(BuildContext context) {
    final (label, change) = switch (day) {
      DayType.legs => ('día de pierna', '+1 harina +1 proteína'),
      DayType.training => ('día de entreno', '+½ harina'),
      DayType.rest => ('descanso', '−½ harina'),
    };
    return Text.rich(
      TextSpan(
        style: TextStyle(
            color: AppColors.textPrimary,
            fontSize: 14,
            fontWeight: FontWeight.w700),
        children: [
          TextSpan(text: 'Hoy: $label · '),
          TextSpan(
              text: change,
              style: TextStyle(
                  color: AppColors.primaryText, fontWeight: FontWeight.w900)),
        ],
      ),
    );
  }
}

String _goalLabel(NutritionGoal g) => switch (g) {
      NutritionGoal.maintain => 'MANTENER PESO',
      NutritionGoal.gain => 'SUBIR MASA',
      NutritionGoal.cut => 'BAJAR GRASA',
    };

/// 2500 → "2 500"; 900 → "900".
String _thousands(int v) {
  final s = v.toString();
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(' ');
    b.write(s[i]);
  }
  return b.toString();
}

class _Big extends StatelessWidget {
  const _Big(this.value, this.label);
  final String value;
  final String label;
  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(value,
                style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 40,
                    fontWeight: FontWeight.w900,
                    height: 1)),
          ),
          const SizedBox(height: 4),
          Text(label,
              style: TextStyle(color: AppColors.textSecondary, fontSize: 13)),
        ],
      );
}

class _Note extends StatelessWidget {
  const _Note(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        decoration: BoxDecoration(
          color: AppColors.cardBackground,
          borderRadius: BorderRadius.circular(8),
          border: Border(left: BorderSide(color: AppColors.primary, width: 3)),
        ),
        child: Text(text,
            style: TextStyle(color: AppColors.textPrimary, height: 1.4)),
      );
}

/// Opción de comida: precio grande a la derecha (estilo pizarra de soda);
/// al tocarla se ven los ingredientes y el botón Elegir.
class _OptionTile extends StatelessWidget {
  const _OptionTile({
    required this.option,
    required this.open,
    required this.chosen,
    required this.eaten,
    required this.onTap,
    required this.onChoose,
    required this.onEaten,
  });

  final ScaledOption option;
  final bool open;
  final bool chosen;
  final bool eaten;
  final VoidCallback onTap;
  final VoidCallback onChoose;
  final VoidCallback onEaten;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: AppColors.cardBackground,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
            color: chosen ? AppColors.primary : Colors.transparent, width: 2),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(option.option.name,
                          style: TextStyle(
                              color: AppColors.textPrimary,
                              fontSize: 16,
                              fontWeight: FontWeight.w800)),
                      const SizedBox(height: 4),
                      Text(
                          '${option.kcal} kcal'
                          '${option.option.quick ? ' · rápida' : ''}',
                          style: TextStyle(
                              color: AppColors.textSecondary, fontSize: 13)),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Text('${option.proteinG} g',
                      style: TextStyle(
                          color: AppColors.primaryText,
                          fontSize: 20,
                          fontWeight: FontWeight.w900)),
                  Text('proteína',
                      style: TextStyle(
                          color: AppColors.textSecondary, fontSize: 12)),
                ]),
              ]),
              if (chosen) ...[
                const SizedBox(height: 12),
                _EatenButton(eaten: eaten, onPressed: onEaten),
              ],
              AnimatedSize(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOut,
                child: open
                    ? Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (final it in option.items)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 4),
                                child: Text('· ${it.label}',
                                    style: TextStyle(
                                        color: AppColors.textPrimary,
                                        fontSize: 15)),
                              ),
                            const SizedBox(height: 8),
                            SizedBox(
                              width: double.infinity,
                              height: 48,
                              child: AnimatedSwitcher(
                                duration: const Duration(milliseconds: 220),
                                transitionBuilder: (c, a) =>
                                    ScaleTransition(scale: a, child: c),
                                child: chosen
                                    ? OutlinedButton.icon(
                                        key: const ValueKey('chosen'),
                                        onPressed: onChoose,
                                        icon: const Icon(Icons.check),
                                        label: const Text('Elegido'),
                                        style: OutlinedButton.styleFrom(
                                          minimumSize:
                                              const Size.fromHeight(48),
                                          foregroundColor:
                                              AppColors.primaryText,
                                          side: BorderSide(
                                              color: AppColors.primary),
                                        ),
                                      )
                                    : FilledButton(
                                        key: const ValueKey('choose'),
                                        onPressed: onChoose,
                                        style: FilledButton.styleFrom(
                                          minimumSize:
                                              const Size.fromHeight(48),
                                          backgroundColor: AppColors.primary,
                                          foregroundColor: AppColors.onPrimary,
                                        ),
                                        child: const Text('Elegir'),
                                      ),
                              ),
                            ),
                          ],
                        ),
                      )
                    : const SizedBox(width: double.infinity),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Hábitos que acompañan el plan (los de un plan de nutricionista).
class _Tips extends StatelessWidget {
  const _Tips();

  static const _items = [
    'Toma 2 L de agua al día.',
    'Camina 10–15 minutos después de comer: ayuda a usar mejor el azúcar.',
    'Pesa la proteína ya cocinada.',
    'Cocina a la plancha, al horno, al vapor o en freidora de aire; poca grasa.',
    'La fruta de la tarde sirve como pre-entreno.',
  ];

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        decoration: BoxDecoration(
          color: AppColors.cardBackground,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('HÁBITOS',
                style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.2)),
            const SizedBox(height: 8),
            for (final t in _items)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text('· $t',
                    style: TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 14,
                        height: 1.35)),
              ),
          ],
        ),
      );
}

enum _MealState { none, chosen, eaten }

/// "Lo comí" en la comida elegida; ya marcada, "Comido" (tocar desmarca).
class _EatenButton extends StatelessWidget {
  const _EatenButton({required this.eaten, required this.onPressed});
  final bool eaten;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: double.infinity,
        height: 48,
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 220),
          transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c),
          child: eaten
              ? OutlinedButton.icon(
                  key: const ValueKey('eaten'),
                  onPressed: onPressed,
                  icon: const Icon(Icons.check_circle),
                  label: const Text('Comido'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                    foregroundColor: AppColors.primaryText,
                    side: BorderSide(color: AppColors.primary),
                  ),
                )
              : FilledButton(
                  key: const ValueKey('eat'),
                  onPressed: onPressed,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                    backgroundColor: AppColors.primary,
                    foregroundColor: AppColors.onPrimary,
                    textStyle: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w800),
                  ),
                  child: const Text('Lo comí'),
                ),
        ),
      );
}

/// Pie del día: un tramo por comida (comido lleno, elegido tenue) y los
/// totales, que suben hasta el número nuevo.
class _DayBar extends StatelessWidget {
  const _DayBar({
    required this.states,
    required this.kcal,
    required this.protein,
    required this.goalKcal,
  });
  final List<_MealState> states;
  final int kcal;
  final int protein;
  final int goalKcal;

  @override
  Widget build(BuildContext context) {
    final complete = states.every((s) => s == _MealState.eaten);
    final empty = states.every((s) => s == _MealState.none);
    const anim = Duration(milliseconds: 400);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border(top: BorderSide(color: AppColors.cardBackground)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            for (var i = 0; i < states.length; i++) ...[
              if (i > 0) const SizedBox(width: 4),
              Expanded(
                child: AnimatedContainer(
                  duration: anim,
                  curve: Curves.easeOut,
                  height: 6,
                  decoration: BoxDecoration(
                    color: switch (states[i]) {
                      _MealState.eaten => AppColors.primary,
                      _MealState.chosen =>
                        AppColors.primary.withValues(alpha: 0.35),
                      _MealState.none => AppColors.cardBackground,
                    },
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ],
          ]),
          const SizedBox(height: 8),
          TweenAnimationBuilder<double>(
            tween: Tween(end: kcal.toDouble()),
            duration: anim,
            curve: Curves.easeOut,
            builder: (context, v, _) {
              final k = _thousands(v.round());
              final text = empty
                  ? 'Tu día: elige cada comida y marca lo que comes'
                  : complete
                      ? 'Día completo · $k kcal · $protein g proteína'
                      : 'Tu día: $k de ${_thousands(goalKcal)} kcal · '
                          '$protein g proteína';
              return Text(text,
                  key: const ValueKey('day-total'),
                  style: TextStyle(
                      color: complete
                          ? AppColors.primaryText
                          : AppColors.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w800));
            },
          ),
        ],
      ),
    );
  }
}
