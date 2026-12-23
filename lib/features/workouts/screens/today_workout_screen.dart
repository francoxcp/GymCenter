import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/l10n/app_l10n.dart';
import '../../../shared/widgets/app_snackbar.dart';
import 'dart:async';
import 'dart:convert';
import '../../../core/theme/app_theme.dart';
import '../../auth/providers/auth_provider.dart';
import '../providers/workout_provider.dart';
import '../providers/workout_progress_provider.dart';
import '../models/exercise.dart';
import '../models/workout.dart';
import '../models/workout_progress.dart';
import '../models/superset.dart';
import '../widgets/superset_editor.dart' show kSupersetRailWidth;
import '../../../shared/widgets/primary_button.dart';
import '../../../shared/widgets/exercise_media.dart';
import '../../../shared/widgets/youtube/youtube.dart' show youTubeId;
import 'workout_summary_screen.dart';
import '../services/workout_completion.dart';
import '../../../features/progress/providers/body_measurement_provider.dart';
import '../../../shared/services/unsaved_changes_guard.dart';
import '../../../shared/services/offline_cache_service.dart';
import '../../../shared/services/offline_sync_queue.dart';
import '../services/progression_engine.dart';
import '../../../core/utils/weight_units.dart';
import '../../../shared/widgets/weight_unit_toggle.dart';
import '../widgets/record_celebration.dart';
import '../services/workout_result.dart';

/// Lectura del cronómetro guardado (pública para tests).
class TodayWorkoutTimer {
  TodayWorkoutTimer._();
  static int saved(Object? raw, DateTime now) =>
      _TodayWorkoutScreenState.savedTimerSeconds(raw, now);
  static DateTime? restEnd(Object? raw, DateTime now) =>
      _TodayWorkoutScreenState.savedRestEnd(raw, now);
  static bool recent(Object? raw, DateTime now) =>
      _TodayWorkoutScreenState.savedRecently(raw, now);
  static ({DateTime end, int exercise, int set})? work(Object? raw) =>
      _TodayWorkoutScreenState.savedWork(raw);
}

class TodayWorkoutScreen extends StatefulWidget {
  /// Si se pasa, se ejecuta esta rutina en lugar de la asignada (modo extra).
  final String? extraWorkoutId;

  const TodayWorkoutScreen({super.key, this.extraWorkoutId});

  @override
  State<TodayWorkoutScreen> createState() => _TodayWorkoutScreenState();
}

class _TodayWorkoutScreenState extends State<TodayWorkoutScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  int _currentExerciseIndex = 0;
  List<List<bool>> _completedSets = [];
  bool _isResting = false;
  int _remainingSeconds = 0;
  /// Hora en que termina el descanso: así sigue corriendo aunque la app
  /// esté en segundo plano (el navegador congela los timers).
  DateTime? _restEndsAt;

  // -- Trabajo por tiempo (p. ej. 40 s en un funcional) ----------------------
  // Con hora de fin real: sigue fuera de la app y se retoma al recargar.
  DateTime? _workEndsAt;
  int? _workExercise;
  int? _workSet;
  int _workRemaining = 0;
  Timer? _workTimer;
  Timer? _timer;
  bool _isPaused = false;
  int _accumulatedSeconds = 0; // segundos activos acumulados
  DateTime? _resumeTime; // inicio del segmento activo actual

  late PageController _pageController;
  late AnimationController _celebrationController;

  int _lastCompletedSet = -1;
  Timer? _saveDebouncer;
  bool _hasCheckedProgress = false;

  // Estado de resumen al completar rutina
  bool _workoutCompleted = false;
  Workout? _summaryWorkout;
  WorkoutResult? _summaryResult;

  // -- Historial de peso por ejercicio ---------------------------------------
  // [exerciseIndex][setIndex] → peso en kg (null = no ingresado)
  Map<int, Map<int, double?>> _setWeights = {};
  // Pesos de la última sesión cargados desde DB (no se modifican durante la sesión)
  Map<int, Map<int, double?>> _lastSessionWeights = {};
  bool _hasLoadedWeights = false;

  // PR histórico por ejercicio (max weight ever logged)
  Map<int, double> _exercisePRs = {};
  /// Unidad elegida por el socio para un ejercicio (por id), si la cambió
  /// en el registro de peso. Se recuerda en el dispositivo.
  final Map<String, WeightUnit> _unitChoice = {};
  bool _unitChoiceLoaded = false;
  // Repeticiones REALES por serie: [exerciseIndex][setIndex] → reps
  final Map<int, Map<int, int>> _setReps = {};
  // Historial completo por ejercicio (para la progresión inteligente)
  Map<int, List<SetLog>> _historyByExercise = {};
  // Sugerencias ya aplicadas en esta sesión (oculta la tarjeta)
  final Set<int> _appliedSuggestions = {};
  // Ejercicios que superaron su PR en esta sesión
  final Set<int> _newPRsThisSession = {};
  // Encabezado de las series de cada página: el flujo guiado lo deja a la vista
  final Map<int, GlobalKey> _setsKeys = {};
  final Map<int, GlobalKey> _stripKeys = {};
  // Pre-caché de videos: solo se lanza una vez por sesión
  bool _videosCacheStarted = false;

  @override
  void initState() {
    super.initState();
    _pageController = PageController();
    _celebrationController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 800),
    );

    // Registrar el inicio del segmento activo
    _resumeTime = DateTime.now();
    WidgetsBinding.instance.addObserver(this);

    // Guard de navegación: interceptar taps en la barra inferior durante la rutina
    UnsavedChangesGuard.register(() async {
      if (_workoutCompleted) return true;
      if (!mounted) return true;
      final choice = await _showExitWorkoutDialog();
      await _handleExitChoice(choice);
      return false; // siempre bloqueamos; la navegación la manejamos nosotros
    });

    // Verificar progreso pendiente después de que se construya el widget
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Ensure exercises are loaded before the workout begins
      final authProvider = context.read<AuthProvider>();
      final workoutProvider = context.read<WorkoutProvider>();
      final effectiveId =
          widget.extraWorkoutId ?? authProvider.currentUser?.assignedWorkoutId;
      if (effectiveId != null) {
        _loadWorkoutIfNeeded(workoutProvider, authProvider, effectiveId);
      }
      _checkPendingProgress();
    });
  }

  /// Si se abre la pantalla directo (p. ej. el iPhone recargó la app en
  /// medio del entreno), la lista de rutinas aún no está en memoria: se
  /// carga antes de mostrar "Error al cargar la rutina".
  bool _loadingWorkout = false;

  Future<void> _loadWorkoutIfNeeded(WorkoutProvider workoutProvider,
      AuthProvider authProvider, String workoutId) async {
    if (workoutProvider.getWorkoutById(workoutId) == null) {
      setState(() => _loadingWorkout = true);
      try {
        await workoutProvider.loadWorkouts(
          userId: authProvider.currentUser?.id,
          isAdmin: authProvider.isAdmin,
        );
      } catch (_) {}
    }
    try {
      await workoutProvider.ensureExercisesLoaded(workoutId);
    } finally {
      if (mounted && _loadingWorkout) setState(() => _loadingWorkout = false);
    }
  }

  @override
  void dispose() {
    UnsavedChangesGuard.unregister();
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _workTimer?.cancel();
    _saveDebouncer?.cancel();
    _pageController.dispose();
    _celebrationController.dispose();
    super.dispose();
  }

  // -- Ciclo de vida de la app ----------------------------------------------
  // Antes se pausaba solo al ir a segundo plano y nunca se reanudaba: el
  // tiempo quedaba en 00:00, las calorías en 0 y el descanso se cortaba.
  // Ahora el cronómetro y el descanso siguen con la hora real; solo se
  // guarda el estado por si el sistema cierra la app.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_workoutCompleted) return;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      // Guardar ya (sin esperar): el sistema puede cerrar la app
      unawaited(_saveTimerLocally());
      unawaited(_saveSetsLocally());
      _saveProgressDebounced();
    } else if (state == AppLifecycleState.resumed) {
      _tickRest();
      _tickWork();
      if (mounted) setState(() {});
    }
  }

  // -- Cronómetro activo ------------------------------------------------------
  int _getActiveDurationSeconds() {
    if (_isPaused || _resumeTime == null) return _accumulatedSeconds;
    return _accumulatedSeconds +
        DateTime.now().difference(_resumeTime!).inSeconds;
  }

  void _pauseWorkout({bool auto = false}) {
    if (_isPaused) return;
    _timer?.cancel();
    _workTimer?.cancel();
    _workEndsAt = null;
    _workExercise = null;
    _workSet = null;
    setState(() {
      _accumulatedSeconds = _getActiveDurationSeconds();
      _isPaused = true;
      _isResting = false;
    });
    unawaited(_saveTimerLocally());
    _saveProgressDebounced();
    if (!auto) HapticFeedback.mediumImpact();
  }

  void _resumeWorkout() {
    if (!_isPaused) return;
    setState(() {
      _resumeTime = DateTime.now();
      _isPaused = false;
    });
    HapticFeedback.mediumImpact();
  }

  String _timerKey() {
    final authProvider = context.read<AuthProvider>();
    final userId = authProvider.currentUser?.id ?? '';
    final workoutId = widget.extraWorkoutId ??
        authProvider.currentUser?.assignedWorkoutId ??
        '';
    return 'workout_timer_${userId}_$workoutId';
  }

  /// Máximo que se suma por tiempo fuera de la app si el sistema la cerró
  /// con el cronómetro corriendo (evita entrenos de 10 horas).
  static const _maxAwaySeconds = 3 * 3600;

  Future<void> _saveTimerLocally() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        _timerKey(),
        jsonEncode({
          'acc': _getActiveDurationSeconds(),
          'at': DateTime.now().millisecondsSinceEpoch,
          'running': !_isPaused,
          // Fin del descanso en curso: si el sistema recarga la app al
          // volver (pasa en el iPhone), el descanso sigue donde iba
          if (_isResting && _restEndsAt != null)
            'restEnd': _restEndsAt!.millisecondsSinceEpoch,
          if (_workEndsAt != null) ...{
            'workEnd': _workEndsAt!.millisecondsSinceEpoch,
            'workEx': _workExercise,
            'workSet': _workSet,
          },
        }));
  }

  /// El cronómetro se guardó hace menos de 3 h (si no, es una sesión vieja).
  static bool savedRecently(Object? raw, DateTime now) {
    if (raw is! String) return false;
    try {
      final at = ((jsonDecode(raw) as Map<String, dynamic>)['at'] as num?)?.toInt();
      if (at == null) return false;
      return now.difference(DateTime.fromMillisecondsSinceEpoch(at)).inSeconds <
          _maxAwaySeconds;
    } catch (_) {
      return false;
    }
  }

  /// Trabajo por tiempo guardado (ejercicio, serie y hora de fin).
  static ({DateTime end, int exercise, int set})? savedWork(Object? raw) {
    if (raw is! String) return null;
    try {
      final j = jsonDecode(raw) as Map<String, dynamic>;
      final end = (j['workEnd'] as num?)?.toInt();
      final ex = (j['workEx'] as num?)?.toInt();
      final st = (j['workSet'] as num?)?.toInt();
      if (end == null || ex == null || st == null) return null;
      return (end: DateTime.fromMillisecondsSinceEpoch(end), exercise: ex, set: st);
    } catch (_) {
      return null;
    }
  }

  /// Fin del descanso guardado, si todavía no terminó.
  static DateTime? savedRestEnd(Object? raw, DateTime now) {
    if (raw is! String) return null;
    try {
      final ms = ((jsonDecode(raw) as Map<String, dynamic>)['restEnd'] as num?)?.toInt();
      if (ms == null) return null;
      final end = DateTime.fromMillisecondsSinceEpoch(ms);
      return end.isAfter(now) ? end : null;
    } catch (_) {
      return null;
    }
  }

  /// Segundos guardados; si el cronómetro seguía corriendo, suma el tiempo
  /// transcurrido desde que se guardó.
  static int savedTimerSeconds(Object? raw, DateTime now) {
    if (raw is int) return raw; // formato anterior
    if (raw is! String) return 0;
    try {
      final j = jsonDecode(raw) as Map<String, dynamic>;
      final acc = (j['acc'] as num?)?.toInt() ?? 0;
      if (j['running'] != true) return acc;
      final at = DateTime.fromMillisecondsSinceEpoch((j['at'] as num).toInt());
      final away = now.difference(at).inSeconds.clamp(0, _maxAwaySeconds);
      return acc + away;
    } catch (_) {
      return 0;
    }
  }

  Future<void> _loadTimerLocally() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.get(_timerKey());
    final now = DateTime.now();
    final restEnd = savedRestEnd(raw, now);
    if (restEnd != null && mounted && !_isResting) {
      // Retomar el descanso con lo que le falta de verdad
      _startRestTimer((restEnd.difference(now).inMilliseconds / 1000).ceil(),
          until: restEnd);
    }
    // Trabajo por tiempo en curso: seguir, o marcarlo si terminó afuera
    final work = savedWork(raw);
    if (work != null && mounted && _workEndsAt == null) {
      if (work.end.isAfter(now)) {
        _startWork(work.exercise, work.set, until: work.end);
      } else {
        WidgetsBinding.instance.addPostFrameCallback(
            (_) => _finishWork(work.exercise, work.set));
      }
    }
    final saved = savedTimerSeconds(raw, now);
    // Solo aplicar si supera el acumulado actual (evita retroceder el timer
    // cuando se restaura progreso desde BD con un valor mayor).
    if (saved > _accumulatedSeconds) {
      setState(() => _accumulatedSeconds = saved);
    }
  }

  Future<void> _clearTimerLocally() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_timerKey());
    await prefs.remove(_setsKey());
  }

  // ── Pesos y repeticiones de la sesión en curso (para retomar) ──────────
  String _setsKey() => _timerKey().replaceFirst('workout_timer_', 'workout_sets_');

  /// Valores de esta sesión recuperados al retomar; se aplican encima de los
  /// pesos de la sesión anterior aunque esos lleguen después.
  Map<int, Map<int, double?>> _resumedWeights = {};
  Map<int, Map<int, int>> _resumedReps = {};

  Future<void> _saveSetsLocally() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        _setsKey(),
        jsonEncode({
          'day': DateTime.now().toIso8601String().substring(0, 10),
          'w': {
            for (final e in _setWeights.entries)
              '${e.key}': {for (final x in e.value.entries) '${x.key}': x.value}
          },
          'r': {
            for (final e in _setReps.entries)
              '${e.key}': {for (final x in e.value.entries) '${x.key}': x.value}
          },
          // Series marcadas y ejercicio en pantalla (para retomar si la app
          // se recarga, también en rutinas propias del entrenador)
          'c': _completedSets,
          'i': _currentExerciseIndex,
        }));
  }

  List<List<bool>>? _resumedCompleted;
  int? _resumedIndex;

  Future<void> _loadSetsLocally() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_setsKey());
    if (raw == null) return;
    try {
      final j = jsonDecode(raw) as Map<String, dynamic>;
      if (j['day'] != DateTime.now().toIso8601String().substring(0, 10)) return;
      _resumedWeights = {
        for (final e in (j['w'] as Map).entries)
          int.parse(e.key as String): {
            for (final x in (e.value as Map).entries)
              int.parse(x.key as String): (x.value as num?)?.toDouble()
          }
      };
      _resumedReps = {
        for (final e in (j['r'] as Map).entries)
          int.parse(e.key as String): {
            for (final x in (e.value as Map).entries)
              int.parse(x.key as String): (x.value as num).toInt()
          }
      };
      final c = j['c'];
      if (c is List) {
        _resumedCompleted = [
          for (final row in c) [for (final v in row as List) v == true]
        ];
      }
      _resumedIndex = (j['i'] as num?)?.toInt();
      if (mounted) setState(_applyResumedSets);
    } catch (_) {}
  }

  void _applyResumedSets() {
    final c = _resumedCompleted;
    if (c != null && c.isNotEmpty && c.any((row) => row.contains(true)) &&
        !_completedSets.any((row) => row.contains(true))) {
      _completedSets = c;
      final i = _resumedIndex;
      if (i != null && i >= 0 && i < c.length) {
        _currentExerciseIndex = i;
        _jumpWhenReady(i);
      }
    }
    for (final e in _resumedWeights.entries) {
      _setWeights[e.key] ??= {};
      _setWeights[e.key]!.addAll(e.value);
    }
    for (final e in _resumedReps.entries) {
      _setReps[e.key] ??= {};
      _setReps[e.key]!.addAll(e.value);
    }
  }

  /// Pre-descarga todos los videos de la rutina en background.
  /// No bloquea — se ejecuta una sola vez por sesión.
  void _preCacheVideos(List<Exercise> exercises) {
    if (kIsWeb) return; // En web el navegador gestiona la caché de video
    final cache = DefaultCacheManager();
    for (final ex in exercises) {
      final url = ex.videoUrl;
      // Los de YouTube no se descargan: se reproducen en línea
      if (url != null && url.isNotEmpty && youTubeId(url) == null) {
        cache.getFileFromCache(url).then((info) {
          if (info == null) {
            // No está en caché ? descargar en background silenciosamente
            cache.downloadFile(url).ignore();
          }
        }).ignore();
      }
    }
  }

  Future<void> _checkPendingProgress() async {
    if (_hasCheckedProgress) return;
    _hasCheckedProgress = true;

    final authProvider = context.read<AuthProvider>();
    final progressProvider = context.read<WorkoutProgressProvider>();
    final workoutProvider = context.read<WorkoutProvider>();

    // Cargar Últimos pesos usados para este workout
    final effectiveId =
        widget.extraWorkoutId ?? authProvider.currentUser?.assignedWorkoutId;
    final userId = authProvider.currentUser?.id;
    if (effectiveId != null && userId != null) {
      unawaited(_loadLastWeights(workoutId: effectiveId, userId: userId));
      unawaited(_loadUnitChoices());
    }

    // Rutina extra (p. ej. la propia del entrenador): no hay progreso en la
    // BD, pero sí lo guardado en el teléfono hoy. Si la app se recargó
    // (pasa en el iPhone al volver), se retoma: series, pesos, tiempo y
    // descanso.
    if (widget.extraWorkoutId != null) {
      await _loadSetsLocally();
      final prefs = await SharedPreferences.getInstance();
      if (savedRecently(prefs.get(_timerKey()), DateTime.now())) {
        await _loadTimerLocally();
        if (mounted) setState(() => _resumeTime = DateTime.now());
      }
      return;
    }

    if (authProvider.currentUser?.assignedWorkoutId == null) return;

    await progressProvider.loadProgress(authProvider.currentUser!.id);

    if (progressProvider.hasProgress) {
      final progress = progressProvider.currentProgress!;
      final workout = workoutProvider
          .getWorkoutById(authProvider.currentUser!.assignedWorkoutId!);

      if (workout != null && progress.workoutId == workout.id) {
        // Verificar si el progreso es del mismo día
        final progressDate = DateTime(
          progress.updatedAt.year,
          progress.updatedAt.month,
          progress.updatedAt.day,
        );
        final today = DateTime(
          DateTime.now().year,
          DateTime.now().month,
          DateTime.now().day,
        );

        if (progressDate.isBefore(today)) {
          // El progreso es de un día anterior, eliminarlo automáticamente
          debugPrint('??? Progreso del día anterior detectado, eliminando...');
          await progressProvider.deleteProgress();
          debugPrint('? Progreso anterior eliminado');
        } else if (progress.timeSinceUpdate.inHours < 3) {
          // Lo dejó hace poco: seguir directo donde quedó, sin preguntar
          _restoreProgress(progress);
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(
                  'Sigues en el ejercicio ${progress.exerciseIndex + 1} de ${workout.exercises.length}'),
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 5),
              action: SnackBarAction(
                label: 'Empezar de cero',
                textColor: AppColors.primary,
                onPressed: _startOver,
              ),
            ));
          }
        } else {
          // Del mismo día pero hace horas: preguntar
          _showRestoreDialog(progress, workout.name);
        }
      } else {
        // Si el progreso es de otra rutina, eliminarlo
        await progressProvider.deleteProgress();
      }
    }
  }

  void _showRestoreDialog(WorkoutProgress progress, String workoutName) {
    final progressPercent = progress.progressPercentage.toInt();
    final timeAgo = _getTimeAgoText(progress.timeSinceUpdate);

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: Text(
          AppL10n.of(context).incompleteWorkoutFound,
          style: TextStyle(
            color: AppColors.textPrimary,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              workoutName,
              style: TextStyle(
                color: AppColors.primaryText,
                fontSize: 18,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              AppL10n.of(context).startedLabel(timeAgo),
              style: TextStyle(
                color: AppColors.textSecondary,
                fontSize: 14,
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Icon(
                  Icons.fitness_center,
                  color: AppColors.primaryText,
                  size: 20,
                ),
                const SizedBox(width: 8),
                Text(
                  AppL10n.of(context).progressLabel(progressPercent),
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: progressPercent / 100,
              backgroundColor: AppColors.background,
              valueColor:
                  AlwaysStoppedAnimation<Color>(AppColors.primary),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              // Empezar de cero
              context.read<WorkoutProgressProvider>().deleteProgress();
            },
            child: Text(
              AppL10n.of(context).startFromScratch,
              style: TextStyle(color: AppColors.textSecondary),
            ),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              // Restaurar progreso
              _restoreProgress(progress);
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              foregroundColor: Colors.black,
            ),
            child: Text(AppL10n.of(context).continueAction),
          ),
        ],
      ),
    );
  }

  void _startOver() {
    context.read<WorkoutProgressProvider>().deleteProgress();
    _clearTimerLocally();
    _resumedWeights = {};
    _resumedReps = {};
    setState(() {
      _completedSets = [
        for (final row in _completedSets) List<bool>.filled(row.length, false)
      ];
      _setReps.clear();
      _currentExerciseIndex = 0;
      _accumulatedSeconds = 0;
      _resumeTime = DateTime.now();
    });
    if (_pageController.hasClients) _pageController.jumpToPage(0);
  }

  void _restoreProgress(progress) {
    setState(() {
      _completedSets = progress.completedSets;
      // Clamp index to valid bounds in case exercises were modified after saving
      _currentExerciseIndex = _completedSets.isNotEmpty
          ? progress.exerciseIndex.clamp(0, _completedSets.length - 1)
          : 0;
      // Restaurar segundos acumulados guardados (si existen en BD)
      if (progress.accumulatedSeconds > 0) {
        _accumulatedSeconds = progress.accumulatedSeconds;
      }
      _resumeTime = DateTime.now();
      _isPaused = false;
    });
    // Pesos y repeticiones que ya había anotado hoy
    _loadSetsLocally();
    // También cargar timer local (SharedPrefs) en paralelo
    _loadTimerLocally().then((_) {
      // Si SharedPrefs tiene un valor mayor, usarlo
      setState(() => _resumeTime = DateTime.now());
    });

    _jumpWhenReady(_currentExerciseIndex);

    HapticFeedback.mediumImpact();
  }

  String _getTimeAgoText(Duration duration) {
    if (duration.inMinutes < 60) {
      return AppL10n.of(context).minutesAgoLabel(duration.inMinutes);
    } else if (duration.inHours < 24) {
      return AppL10n.of(context).hoursAgoLabel(duration.inHours);
    } else {
      return AppL10n.of(context).daysAgoLowerLabel(duration.inDays);
    }
  }

  void _startRestTimer(int seconds, {DateTime? until}) {
    HapticFeedback.mediumImpact();
    _restEndsAt = until ?? DateTime.now().add(Duration(seconds: seconds));
    // Guardar ya: si el usuario sale y el sistema cierra la app, al volver
    // el descanso continúa
    unawaited(_saveTimerLocally());
    setState(() {
      _isResting = true;
      _remainingSeconds = seconds;
    });

    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tickRest());
  }

  /// Recalcula lo que queda de descanso con la hora real (también al volver
  /// a la app: si el descanso ya terminó afuera, se cierra al entrar).
  void _tickRest() {
    final end = _restEndsAt;
    if (!_isResting || end == null || !mounted) return;
    final left = (end.difference(DateTime.now()).inMilliseconds / 1000).ceil();
    if (left > 0) {
      if (left <= 3 && left != _remainingSeconds) HapticFeedback.selectionClick();
      setState(() => _remainingSeconds = left);
    } else {
      _timer?.cancel();
      _restEndsAt = null;
      HapticFeedback.heavyImpact();
      setState(() {
        _remainingSeconds = 0;
        _isResting = false;
      });
      // Funcional por tiempo: al terminar el descanso arranca solo el
      // siguiente ejercicio (el circuito fluye sin tocar el teléfono)
      final i = _currentExerciseIndex;
      final ex = _exerciseAt(i);
      if (ex != null && ex.isFunctional && ex.isTimed && _workEndsAt == null &&
          i < _completedSets.length) {
        final next = _completedSets[i].indexWhere((d) => !d);
        if (next != -1) _startWork(i, next);
      }
    }
  }

  /// Empieza el trabajo por tiempo de la serie [setIndex] (cancela el
  /// descanso si estaba corriendo).
  void _startWork(int exerciseIndex, int setIndex, {DateTime? until}) {
    final ex = _exerciseAt(exerciseIndex);
    final secs = ex?.durationSeconds ?? 0;
    if (until == null && secs <= 0) return;
    HapticFeedback.mediumImpact();
    _timer?.cancel();
    _restEndsAt = null;
    _workEndsAt = until ?? DateTime.now().add(Duration(seconds: secs));
    setState(() {
      _isResting = false;
      _workExercise = exerciseIndex;
      _workSet = setIndex;
      _workRemaining =
          (_workEndsAt!.difference(DateTime.now()).inMilliseconds / 1000).ceil();
    });
    unawaited(_saveTimerLocally());
    _workTimer?.cancel();
    _workTimer = Timer.periodic(const Duration(seconds: 1), (_) => _tickWork());
  }

  void _tickWork() {
    final end = _workEndsAt;
    if (end == null || !mounted) return;
    final left = (end.difference(DateTime.now()).inMilliseconds / 1000).ceil();
    if (left > 0) {
      if (left <= 3 && left != _workRemaining) HapticFeedback.selectionClick();
      setState(() => _workRemaining = left);
    } else {
      final ex = _workExercise, st = _workSet;
      if (ex != null && st != null) _finishWork(ex, st);
    }
  }

  /// Termina el trabajo: marca la serie (sigue el flujo del grupo).
  void _finishWork(int exerciseIndex, int setIndex) {
    _workTimer?.cancel();
    _workEndsAt = null;
    if (!mounted) return;
    setState(() {
      _workExercise = null;
      _workSet = null;
      _workRemaining = 0;
    });
    if (exerciseIndex < _completedSets.length &&
        setIndex < _completedSets[exerciseIndex].length &&
        !_completedSets[exerciseIndex][setIndex]) {
      _toggleSet(exerciseIndex, setIndex);
    } else {
      unawaited(_saveTimerLocally());
    }
  }

  void _cancelWork() {
    _workTimer?.cancel();
    _workEndsAt = null;
    setState(() {
      _workExercise = null;
      _workSet = null;
    });
    unawaited(_saveTimerLocally());
  }

  Exercise? _exerciseAt(int i) {
    final effectiveId = widget.extraWorkoutId ??
        context.read<AuthProvider>().currentUser?.assignedWorkoutId;
    final w = effectiveId == null
        ? null
        : context.read<WorkoutProvider>().getWorkoutById(effectiveId);
    if (w == null || i < 0 || i >= w.exercises.length) return null;
    return w.exercises[i];
  }

  /// Panel de trabajo por tiempo: botón para empezar la próxima serie o
  /// cuenta regresiva grande mientras corre.
  Widget _buildWorkPanel(Exercise exercise, int exerciseIndex) {
    if (!exercise.isTimed) return const SizedBox.shrink();
    final done = exerciseIndex < _completedSets.length
        ? _completedSets[exerciseIndex]
        : const <bool>[];
    final next = done.indexWhere((d) => !d);
    final running = _workExercise == exerciseIndex && _workEndsAt != null;
    if (!running && next == -1) return const SizedBox.shrink();
    final label = exercise.inSuperset ? 'Ronda' : 'Serie';
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.cardBackground,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
              color: running ? AppColors.primaryText : Colors.transparent,
              width: 2),
        ),
        child: running
            ? Column(children: [
                Text('TRABAJA · $label ${(_workSet ?? 0) + 1}',
                    style: TextStyle(
                        color: AppColors.primaryText,
                        fontSize: 13,
                        letterSpacing: 1.5,
                        fontWeight: FontWeight.w800)),
                Text('$_workRemaining',
                    style: TextStyle(
                        color: AppColors.primaryText,
                        fontSize: 72,
                        height: 1.05,
                        fontWeight: FontWeight.w900,
                        fontFeatures: const [FontFeature.tabularFigures()])),
                Text('segundos',
                    style: TextStyle(color: AppColors.textSecondary)),
                const SizedBox(height: 8),
                Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  TextButton(
                      onPressed: _cancelWork, child: const Text('Cancelar')),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: () => _finishWork(exerciseIndex, _workSet ?? 0),
                    child: const Text('Terminé',
                        style: TextStyle(fontWeight: FontWeight.w800)),
                  ),
                ]),
              ])
            : SizedBox(
                height: 52,
                child: ElevatedButton.icon(
                  onPressed: () => _startWork(exerciseIndex, next),
                  icon: const Icon(Icons.play_arrow),
                  label: Text(
                      'Empezar ${exercise.durationSeconds} s · $label ${next + 1}',
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w800)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: AppColors.onPrimary,
                    minimumSize: const Size.fromHeight(52),
                  ),
                ),
              ),
      ),
    );
  }

  void _toggleSet(int exerciseIndex, int setIndex) {
    final isCompleted = _completedSets[exerciseIndex][setIndex];

    // Registro en un toque: si la serie se marca como hecha sin peso
    // anotado, usar el sugerido por la progresión, el de la serie anterior
    // o el que indicó el entrenador. Así la progresión siempre aprende.
    double? autoWeight;
    if (!isCompleted && _setWeights[exerciseIndex]?[setIndex] == null) {
      autoWeight = _autoWeightFor(exerciseIndex, setIndex);
    }

    setState(() {
      _completedSets[exerciseIndex][setIndex] = !isCompleted;
      if (!isCompleted) {
        _lastCompletedSet = setIndex;
        if (autoWeight != null) {
          _setWeights[exerciseIndex] ??= {};
          _setWeights[exerciseIndex]![setIndex] = autoWeight;
        }
      }
    });

    // Auto-guardar progreso (con debounce de 2 segundos)
    _saveProgressDebounced();

    // Récord con el peso sugerido (la progresión subió el peso)
    final prevPr = _exercisePRs[exerciseIndex];
    if (!isCompleted &&
        autoWeight != null &&
        autoWeight > 0 &&
        prevPr != null &&
        autoWeight > prevPr) {
      final alreadyCelebrated = _newPRsThisSession.contains(exerciseIndex);
      _exercisePRs[exerciseIndex] = autoWeight;
      _newPRsThisSession.add(exerciseIndex);
      final name = _exerciseNameAt(exerciseIndex);
      if (!alreadyCelebrated && name != null) {
        showRecordCelebration(
          context,
          exerciseName: name,
          weightLabel: _fmtWeight(autoWeight, exerciseIndex),
          previousLabel: _fmtWeight(prevPr, exerciseIndex),
        );
      }
    }

    if (!isCompleted) {
      HapticFeedback.heavyImpact();
      _celebrationController.forward(from: 0);

      // Iniciar descanso al completar cualquier serie,
      // excepto cuando es la Última serie del Último ejercicio
      final totalSets = _completedSets[exerciseIndex].length;
      final isLastExercise = exerciseIndex == _completedSets.length - 1;
      final isLastSet = setIndex == totalSets - 1;

      final effectiveId = widget.extraWorkoutId ??
          context.read<AuthProvider>().currentUser?.assignedWorkoutId;
      final workout = effectiveId != null
          ? context.read<WorkoutProvider>().getWorkoutById(effectiveId)
          : null;
      final restSeconds = workout?.exercises[exerciseIndex].restSeconds ?? 60;

      // Superserie: A → B → (C) sin pausa; descanso al cerrar la ronda
      final step = workout == null
          ? null
          : supersetStepAfterSet(workout.exercises, exerciseIndex, setIndex);
      if (step != null) {
        // Funcional: descanso corto entre ejercicios; si no, el de la ronda
        if (step.rest) _startRestTimer(step.restSeconds ?? restSeconds);
        if (step.goTo != null) _guideTo(step.goTo!, from: exerciseIndex);
      } else if (!(isLastExercise && isLastSet)) {
        _startRestTimer(restSeconds);
      }
    } else {
      HapticFeedback.lightImpact();
    }
  }

  /// Lleva al socio al siguiente ejercicio de la superserie, con una pausa
  /// corta para que vea marcada la serie. No lo mueve si ya cambió de página.
  void _guideTo(int index, {required int from}) {
    Future.delayed(const Duration(milliseconds: 450), () {
      if (!mounted || _currentExerciseIndex != from) return;
      if (index < 0 || index >= _completedSets.length) return;
      setState(() => _currentExerciseIndex = index);
      if (!_pageController.hasClients) return;
      _pageController
          .animateToPage(
            index,
            duration: const Duration(milliseconds: 400),
            curve: Curves.easeOutCubic,
          )
          .then((_) {
        // Deja arriba la franja de la superserie (ejercicio y ronda); debajo
        // quedan el nombre y las rondas, sin tener que desplazarse
        final ctx = (_stripKeys[index] ?? _setsKeys[index])?.currentContext;
        if (ctx != null && ctx.mounted) {
          Scrollable.ensureVisible(ctx,
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeOutCubic,
              alignment: 0.0);
        }
      });
    });
  }

  /// Ir a un ejercicio aunque la vista todavía no exista (al retomar, la
  /// rutina puede seguir cargando): se aplica en cuanto se dibuja.
  int? _pendingJump;
  void _jumpWhenReady(int index) {
    if (_pageController.hasClients) {
      _pageController.jumpToPage(index);
    } else {
      _pendingJump = index;
    }
  }

  void _saveProgressDebounced() {
    _saveDebouncer?.cancel();
    _saveDebouncer = Timer(const Duration(seconds: 2), () {
      _saveProgressToDatabase();
      _saveSetsLocally();
    });
  }

  Future<void> _onManualPause() async {
    _pauseWorkout();
    final choice = await _showExitWorkoutDialog();
    if (choice == 'stay' || choice == null) {
      _resumeWorkout();
    } else {
      await _handleExitChoice(choice);
    }
  }

  // -- Diálogo de salida ----------------------------------------------------
  Future<String?> _showExitWorkoutDialog() async {
    return showDialog<String>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.75),
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: EdgeInsets.zero,
        child: SizedBox.expand(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.pause_circle_outline_rounded,
                color: AppColors.primaryText,
                size: 80,
              ),
              const SizedBox(height: 16),
              Text(
                AppL10n.of(context).routineInCourseTitle,
                style: TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 2,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                AppL10n.of(context).whatDoYouWantToDo,
                style: TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 14,
                ),
              ),
              const SizedBox(height: 32),
              ElevatedButton.icon(
                onPressed: () => Navigator.pop(ctx, 'stay'),
                icon: Icon(Icons.arrow_back_rounded, color: Colors.black),
                label: Text(
                  AppL10n.of(context).continueRoutine,
                  style: TextStyle(
                    color: Colors.black,
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 32, vertical: 14),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(30)),
                ),
              ),
              const SizedBox(height: 16),
              TextButton.icon(
                onPressed: () => Navigator.pop(ctx, 'save_later'),
                icon: Icon(
                  Icons.exit_to_app_rounded,
                  color: AppColors.textSecondary,
                  size: 20,
                ),
                label: Text(
                  AppL10n.of(context).continueLater,
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Divider(
                color: AppColors.textPrimary.withValues(alpha: 0.12),
                indent: 48,
                endIndent: 48,
                height: 1,
              ),
              const SizedBox(height: 12),
              TextButton.icon(
                onPressed: () => Navigator.pop(ctx, 'terminate'),
                icon: Icon(
                  Icons.stop_circle_outlined,
                  color: Colors.redAccent,
                  size: 20,
                ),
                label: Text(
                  AppL10n.of(context).endRoutine,
                  style: TextStyle(
                    color: Colors.redAccent,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _handleExitChoice(String? choice) async {
    if (!mounted) return;
    if (choice == 'save_later') {
      // Al dejarlo para después, el tiempo fuera no cuenta
      _pauseWorkout(auto: true);
      await _saveProgressToDatabase();
      await _savePartialWeights(); // guardar pesos ingresados hasta ahora
      if (mounted) context.go('/workouts');
    } else if (choice == 'terminate') {
      // Leer el workout antes del await para no cruzar un async gap con context
      final effectiveId = widget.extraWorkoutId ??
          context.read<AuthProvider>().currentUser?.assignedWorkoutId;
      final partialWorkout = effectiveId != null
          ? context.read<WorkoutProvider>().getWorkoutById(effectiveId)
          : null;

      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: AppColors.surface,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(
            AppL10n.of(context).endRoutineTitle,
            style: TextStyle(
                color: AppColors.textPrimary, fontWeight: FontWeight.bold),
          ),
          content: Text(
            AppL10n.of(context).endRoutineConfirm,
            style: TextStyle(color: AppColors.textSecondary),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(AppL10n.of(context).cancel),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.redAccent,
                foregroundColor: AppColors.textPrimary,
              ),
              child: Text(AppL10n.of(context).endAction),
            ),
          ],
        ),
      );
      if (confirmed == true && mounted) {
        // Solo se cierra si está todo registrado; si no, se muestra qué falta.
        if (partialWorkout != null) {
          await _tryFinish(partialWorkout, fromExitMenu: true);
        } else {
          // Fallback: sin workout cargado, salir directamente
          final progressProvider = context.read<WorkoutProgressProvider>();
          await _savePartialWeights();
          await progressProvider.deleteProgress();
          if (mounted) context.go('/workouts');
        }
      }
    }
    // 'stay' o null → no hace nada
  }

  /// Guarda los pesos ingresados en esta sesión en exercise_set_logs,
  /// independientemente de si la rutina se completó o se abandonó.
  Future<void> _savePartialWeights() async {
    if (_setWeights.isEmpty) return;
    if (!mounted) return;
    final authProvider = context.read<AuthProvider>();
    final userId = authProvider.currentUser?.id;
    final effectiveId =
        widget.extraWorkoutId ?? authProvider.currentUser?.assignedWorkoutId;
    if (userId == null || effectiveId == null) return;
    final workout = context.read<WorkoutProvider>().getWorkoutById(effectiveId);
    if (workout == null) return;
    await _saveSetWeights(
        workoutId: effectiveId, userId: userId, workout: workout);
  }

  Future<void> _saveProgressToDatabase() async {
    final authProvider = context.read<AuthProvider>();
    final progressProvider = context.read<WorkoutProgressProvider>();

    final effectiveSaveId =
        widget.extraWorkoutId ?? authProvider.currentUser?.assignedWorkoutId;
    if (effectiveSaveId == null) return;
    if (_completedSets.isEmpty) return;

    try {
      await progressProvider.saveProgress(
        userId: authProvider.currentUser!.id,
        workoutId: effectiveSaveId,
        exerciseIndex: _currentExerciseIndex,
        completedSets: _completedSets,
        accumulatedSeconds: _getActiveDurationSeconds(),
      );
    } catch (e) {
      if (mounted) {
        AppSnackbar.error(context, AppL10n.of(context).couldNotSaveProgress);
      }
    }
  }

  void _nextExercise(Exercise currentExercise, Workout workout) {
    debugPrint(
        '?? _nextExercise: currentIndex=$_currentExerciseIndex, total=${_completedSets.length}');

    if (_currentExerciseIndex < _completedSets.length - 1) {
      debugPrint('Avanzando al siguiente ejercicio');
      HapticFeedback.mediumImpact();
      setState(() {
        _currentExerciseIndex++;
      });
      _pageController.animateToPage(
        _currentExerciseIndex,
        duration: const Duration(milliseconds: 400),
        curve: Curves.easeOutCubic,
      );
    } else {
      _tryFinish(workout);
    }
  }

  List<PendingExercise> _pendingFor(Workout workout) =>
      WorkoutCompletion.pending(
        names: workout.exercises.map((e) => e.name).toList(),
        completed: _completedSets,
        weights: _setWeights,
        // Ejercicios por tiempo (plancha, funcionales) no piden peso
        weightRequired: workout.exercises
            .map((e) => !_isCardioExercise(e) && !e.isTimed)
            .toList(),
      );

  /// Solo deja terminar con todas las series hechas y sus pesos anotados.
  Future<void> _tryFinish(Workout workout, {bool fromExitMenu = false}) async {
    final pending = _pendingFor(workout);
    if (pending.isEmpty) {
      _showWorkoutSummary(workout);
      return;
    }
    HapticFeedback.mediumImpact();
    final en = AppL10n.of(context).isEn;
    final total = WorkoutCompletion.totalMissing(pending);
    final plural = total == 1 ? '' : 's';
    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppColors.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints:
              BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.75),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Row(children: [
                    Icon(Icons.playlist_add_check,
                        color: Colors.orangeAccent, size: 28),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        en
                            ? '$total set$plural left to log'
                            : 'Te falta${total == 1 ? '' : 'n'} $total serie$plural por registrar',
                        style: TextStyle(
                            color: AppColors.textPrimary,
                            fontSize: 18,
                            fontWeight: FontWeight.bold),
                      ),
                    ),
                  ]),
                ),
                const SizedBox(height: 6),
                Text(
                  en
                      ? 'To finish, mark every set as done and log the weight you used.'
                      : 'Para terminar, marca cada serie como hecha y anota el peso que usaste.',
                  style: TextStyle(color: AppColors.textSecondary),
                ),
                const SizedBox(height: 12),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final p in pending)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          minVerticalPadding: 10,
                          title: Text(p.name,
                              style: TextStyle(
                                  color: AppColors.textPrimary,
                                  fontWeight: FontWeight.w600)),
                          subtitle: Text(
                            [
                              if (p.unfinishedSets.isNotEmpty)
                                '${en ? 'Not done' : 'Sin hacer'}: ${p.unfinishedSets.join(', ')}',
                              if (p.setsWithoutWeight.isNotEmpty)
                                '${en ? 'No weight' : 'Sin peso'}: ${p.setsWithoutWeight.join(', ')}',
                            ].join(' · '),
                            style: TextStyle(color: Colors.orangeAccent),
                          ),
                          trailing: TextButton(
                            onPressed: () =>
                                Navigator.pop(ctx, 'go:${p.index}'),
                            child: Text(en ? 'Go' : 'Ir'),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: () =>
                        Navigator.pop(ctx, 'go:${pending.first.index}'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      foregroundColor: Colors.black,
                      minimumSize: const Size.fromHeight(52),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    child: Text(
                      en ? 'Complete pending sets' : 'Completar lo pendiente',
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                  ),
                ),
                if (fromExitMenu) ...[
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: TextButton(
                      onPressed: () => Navigator.pop(ctx, 'save_later'),
                      style: TextButton.styleFrom(
                          minimumSize: const Size.fromHeight(48)),
                      child: Text(en
                          ? 'Save and continue later'
                          : 'Guardar y continuar después'),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    if (!mounted) return;
    if (choice == 'save_later') {
      await _handleExitChoice('save_later');
      return;
    }
    if (fromExitMenu) _resumeWorkout();
    if (choice != null && choice.startsWith('go:')) {
      final idx = int.tryParse(choice.substring(3)) ?? 0;
      setState(() => _currentExerciseIndex = idx);
      if (_pageController.hasClients) {
        _pageController.animateToPage(idx,
            duration: const Duration(milliseconds: 400),
            curve: Curves.easeOutCubic);
      }
    }
  }


  void _previousExercise() {
    if (_currentExerciseIndex > 0) {
      HapticFeedback.mediumImpact();
      setState(() {
        _currentExerciseIndex--;
      });
      _pageController.animateToPage(
        _currentExerciseIndex,
        duration: const Duration(milliseconds: 400),
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _showWorkoutSummary(Workout workout) {
    HapticFeedback.heavyImpact();

    // Tiempo activo real (excluye pausas), en segundos
    final durationSeconds = _getActiveDurationSeconds();
    _clearTimerLocally(); // limpiar timer guardado

    // Guardar pesos por serie en segundo plano
    final authProvider = context.read<AuthProvider>();
    final userId = authProvider.currentUser?.id;
    final workoutId =
        widget.extraWorkoutId ?? authProvider.currentUser?.assignedWorkoutId;
    if (userId != null && workoutId != null) {
      unawaited(_saveSetWeights(
          workoutId: workoutId, userId: userId, workout: workout));
    }

    // Peso corporal: última medida → perfil → 70 kg
    final measurementProvider = context.read<BodyMeasurementProvider>();
    final authUser = authProvider.currentUser;
    final userWeightKg = measurementProvider.latestMeasurement?.weight ??
        authUser?.weightKg ??
        70.0;

    // Resultado con lo que se hizo de verdad: reps y pesos anotados,
    // ritmo (series por minuto), superseries y cardio para las calorías
    final result = WorkoutResult.compute(
      exercises: workout.exercises,
      completed: _completedSets,
      weightsKg: _setWeights,
      reps: _setReps,
      durationSeconds: durationSeconds,
      isCardio: _isCardioExercise,
      bodyWeightKg: userWeightKg,
      heightCm: authUser?.heightCm?.toDouble(),
      age: authUser?.age,
      sex: authUser?.sex,
    );

    setState(() {
      _workoutCompleted = true;
      _summaryWorkout = workout;
      _summaryResult = result;
    });
  }

  /// Detecta si un ejercicio es cardiovascular usando múltiples señales:
  /// 1. Campo muscleGroup == 'Cardio' (señal primaria, más fiable)
  /// 2. Nombre del ejercicio contra lista de palabras clave (ES + EN)
  bool _isCardioExercise(Exercise exercise) {
    // Señal primaria: grupo muscular clasificado como Cardio en la DB
    if (exercise.muscleGroup.toLowerCase() == 'cardio') return true;

    // Señal secundaria: keywords en el nombre
    final name = exercise.name.toLowerCase();
    const keywords = [
      // Español
      'burpee', 'salto', 'saltar', 'carrera', 'correr', 'trote',
      'trotar', 'bicicleta', 'cuerda', 'comba', 'cardio', 'hiit',
      'sprint', 'escalador', 'escaladora', 'aeróbico', 'aerobico',
      'elíptica', 'eliptica', 'remo', 'nadar', 'natación', 'natacion',
      'step', 'zumba', 'baile', 'bailar', 'patinar',
      // English
      'jump', 'jumping', 'run', 'running', 'jog', 'jogging',
      'bike', 'cycling', 'rope', 'mountain climber', 'box jump',
      'star jump', 'skipping', 'aerobic', 'elliptical', 'row',
      'rowing', 'swim', 'swimming', 'dance', 'skate',
      'high knee', 'butt kick', 'sprint', 'treadmill',
    ];
    return keywords.any((k) => name.contains(k));
  }

  // -- Peso por serie ----------------------------------------------------------------

  Future<void> _loadLastWeights({
    required String workoutId,
    required String userId,
  }) async {
    if (_hasLoadedWeights) return;
    _hasLoadedWeights = true;
    try {
      List<dynamic> logs;
      try {
        final supabase = Supabase.instance.client;
        logs = await supabase
            .from('exercise_set_logs')
            .select('*')
            .eq('user_id', userId)
            .eq('workout_id', workoutId)
            .order('logged_at', ascending: false)
            .limit(600);
        unawaited(OfflineCacheService().saveSetLogs(workoutId, logs));
      } catch (e) {
        // Sin conexión: usar el historial guardado en el dispositivo
        logs = await OfflineCacheService().loadSetLogs(workoutId) ?? [];
      }

      final Map<int, Map<int, double?>> weights = {};
      final Map<int, double> prs = {};
      final Map<int, List<SetLog>> history = {};
      // La respuesta está ordenada desc ? la primera entrada de cada combo es la más reciente
      for (final log in logs) {
        final exIdx = log['exercise_index'] as int;
        final setIdx = log['set_index'] as int;
        final weightKg = (log['weight_kg'] as num?)?.toDouble();
        history
            .putIfAbsent(exIdx, () => [])
            .add(SetLog.fromJson((log as Map).cast<String, dynamic>()));
        if (!(weights.containsKey(exIdx) &&
            weights[exIdx]!.containsKey(setIdx))) {
          weights[exIdx] ??= {};
          weights[exIdx]![setIdx] = weightKg;
        }
        // PR = máximo histórico por ejercicio
        if (weightKg != null) {
          if (!prs.containsKey(exIdx) || weightKg > prs[exIdx]!) {
            prs[exIdx] = weightKg;
          }
        }
      }
      if (mounted) {
        // Copia profunda para conservar los valores de la última sesión sin mutarlos
        final lastSession = <int, Map<int, double?>>{};
        for (final e in weights.entries) {
          lastSession[e.key] = Map<int, double?>.from(e.value);
        }
        setState(() {
          _setWeights = weights;
          _applyResumedSets();
          _lastSessionWeights = lastSession;
          _exercisePRs = prs;
          _historyByExercise = history;
        });
      }
    } catch (e) {
      debugPrint('Error cargando Últimos pesos: $e');
    }
  }

  Future<void> _saveSetWeights({
    required String workoutId,
    required String userId,
    required Workout workout,
  }) async {
    try {
      if (_setWeights.isEmpty) return;
      final logs = <Map<String, dynamic>>[];
      final now = DateTime.now().toIso8601String();
      for (final exEntry in _setWeights.entries) {
        final exIdx = exEntry.key;
        final exercise =
            exIdx < workout.exercises.length ? workout.exercises[exIdx] : null;
        for (final setEntry in exEntry.value.entries) {
          if (setEntry.value != null) {
            final setIdx = setEntry.key;
            final completed = exIdx < _completedSets.length &&
                setIdx < _completedSets[exIdx].length &&
                _completedSets[exIdx][setIdx];
            logs.add({
              'user_id': userId,
              'workout_id': workoutId,
              'exercise_index': exIdx,
              'set_index': setIdx,
              'exercise_name': exercise?.name ?? '',
              'weight_kg': setEntry.value,
              // Reps reales (si el usuario las ajustó) o las planificadas
              'reps': _setReps[exIdx]?[setIdx] ?? exercise?.reps,
              'target_reps': exercise?.reps,
              'completed': completed,
              'logged_at': now,
            });
          }
        }
      }
      if (logs.isNotEmpty) {
        // Se encola automáticamente si no hay conexión
        await OfflineSyncQueue.instance.insert('exercise_set_logs', logs);
        // Mantener el historial local al día para las sugerencias offline
        final cached =
            await OfflineCacheService().loadSetLogs(workoutId) ?? <dynamic>[];
        unawaited(OfflineCacheService()
            .saveSetLogs(workoutId, [...logs, ...cached].take(600).toList()));
        debugPrint('Pesos guardados: ${logs.length} registros');
      }
    } catch (e) {
      debugPrint('Error guardando pesos: $e');
      if (mounted) {
        AppSnackbar.error(context, AppL10n.of(context).couldNotSaveWeights);
      }
    }
  }

  // Internamente los pesos se almacenan en kg; la UI los muestra en la
  // unidad del ejercicio (lbs o kg).
  static const _unitPrefPrefix = 'weight_unit_';

  /// Unidad con la que se muestra y anota el peso de un ejercicio.
  WeightUnit _unitAt(int exerciseIndex) {
    final e = _exerciseAt(exerciseIndex);
    if (e == null) return WeightUnit.lbs;
    return _unitChoice[e.id] ?? e.weightUnit;
  }

  Future<void> _loadUnitChoices() async {
    if (_unitChoiceLoaded) return;
    _unitChoiceLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final found = <String, WeightUnit>{};
      for (final k in prefs.getKeys()) {
        if (!k.startsWith(_unitPrefPrefix)) continue;
        found[k.substring(_unitPrefPrefix.length)] =
            WeightUnit.parse(prefs.getString(k));
      }
      if (found.isNotEmpty && mounted) {
        setState(() => _unitChoice.addAll(found));
      }
    } catch (_) {}
  }

  Future<void> _setUnitChoice(Exercise e, WeightUnit unit) async {
    if (e.id.isEmpty) return;
    setState(() => _unitChoice[e.id] = unit);
    try {
      final prefs = await SharedPreferences.getInstance();
      if (unit == e.weightUnit) {
        await prefs.remove('$_unitPrefPrefix${e.id}');
      } else {
        await prefs.setString('$_unitPrefPrefix${e.id}', unit.name);
      }
    } catch (_) {}
  }

  String _fmtWeight(double kg, int exerciseIndex) =>
      _unitAt(exerciseIndex).formatKg(kg);

  static String _numText(double v) {
    final r = (v * 10).round() / 10;
    return r == r.roundToDouble() ? r.toInt().toString() : r.toStringAsFixed(1);
  }

  void _showWeightDialog(int exerciseIndex, int setIndex, Exercise exercise) {
    // Peso de la sesión anterior para ESTA serie específica (puede diferir
    // de otras series del mismo ejercicio)
    final lastSessionWeight = _lastSessionWeights[exerciseIndex]?[setIndex];
    final currentWeight = _setWeights[exerciseIndex]?[setIndex];
    final pr = _exercisePRs[exerciseIndex];
    final adminWeightKg = exercise.weight > 0 ? exercise.weightKg : null;

    // Pre-rellenar: peso ya ingresado en esta sesión > último de esta serie > vacío
    final suggestion = currentWeight ??
        lastSessionWeight ??
        _autoWeightFor(exerciseIndex, setIndex);
    // Unidad del ejercicio; el socio la puede cambiar en el registro
    var unit = _unitAt(exerciseIndex);
    final suggestionText =
        suggestion != null ? _numText(unit.fromKg(suggestion)) : '';

    final controller = TextEditingController(text: suggestionText);
    // Repeticiones reales de esta serie (por defecto, las planificadas)
    var repsValue = _setReps[exerciseIndex]?[setIndex] ?? exercise.reps;

    void saveWeight(String rawText, void Function() closeSheet,
        {bool bodyweight = false}) {
      if (bodyweight) rawText = '';
      final input = double.tryParse(rawText.replaceAll(',', '.'));
      if (rawText.trim().isNotEmpty && input == null) {
        AppSnackbar.error(context, AppL10n.of(context).enterValidNumber);
        return;
      }
      if (input != null && input <= 0) {
        AppSnackbar.error(context, AppL10n.of(context).weightMustBePositive);
        return;
      }
      // 0 = peso corporal (cuenta como registrado, no como récord)
      final double? weight =
          bodyweight ? 0.0 : (input != null ? unit.toKg(input) : null);
      final isNewPR =
          weight != null && weight > 0 && (pr == null || weight > pr);
      final alreadyCelebrated = _newPRsThisSession.contains(exerciseIndex);
      setState(() {
        _setWeights[exerciseIndex] ??= {};
        _setWeights[exerciseIndex]![setIndex] = weight;
        _setReps[exerciseIndex] ??= {};
        _setReps[exerciseIndex]![setIndex] = repsValue;
        if (isNewPR) {
          _exercisePRs[exerciseIndex] = weight;
          _newPRsThisSession.add(exerciseIndex);
        }
      });
      closeSheet();
      // Se celebra solo si supera una marca anterior (la primera vez que
      // registra un ejercicio no es "récord") y una vez por ejercicio.
      if (isNewPR && pr != null && !alreadyCelebrated) {
        showRecordCelebration(
          context,
          exerciseName: exercise.name,
          weightLabel: _fmtWeight(weight, exerciseIndex),
          previousLabel: _fmtWeight(pr, exerciseIndex),
        );
      }
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true, // se redimensiona al subir el teclado
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return Padding(
          // sube el sheet cuando el teclado aparece
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(ctx).viewInsets.bottom,
          ),
          // Toda la hoja cuenta como "dentro" del campo de peso: tocar +/−
          // de las reps o lbs/kg no cierra el teclado. Si se cerrara en el
          // mismo toque, la hoja bajaría de golpe y el toque caería en otro
          // botón.
          child: TextFieldTapRegion(
          child: Container(
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Handle
                const SizedBox(height: 10),
                Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.textSecondary.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(height: 16),

                // Título: "Serie 2 — Peso usado"
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Row(
                    children: [
                      Text(
                        AppL10n.of(context).weightSetTitle(setIndex + 1),
                        style: TextStyle(
                          color: AppColors.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const Spacer(),
                      // Referencias compactas (última sesión de ESTA serie, PR)
                      if (lastSessionWeight != null)
                        _CompactRef(
                          icon: Icons.history,
                          value: _fmtWeight(lastSessionWeight, exerciseIndex),
                          color: AppColors.primaryText,
                        ),
                      if (pr != null && pr != lastSessionWeight) ...[
                        const SizedBox(width: 8),
                        _CompactRef(
                          icon: Icons.emoji_events,
                          value: _fmtWeight(pr, exerciseIndex),
                          color: Colors.amber,
                        ),
                      ],
                      if (adminWeightKg != null &&
                          lastSessionWeight == null &&
                          pr == null) ...[
                        const SizedBox(width: 8),
                        _CompactRef(
                          icon: Icons.fitness_center,
                          value: _fmtWeight(adminWeightKg, exerciseIndex),
                          color: AppColors.textSecondary,
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 20),

                // Campo principal — grande, centrado, texto pre-seleccionado.
                // Debajo, la unidad (lbs/kg) según el equipo que se usa.
                StatefulBuilder(
                  builder: (ctxUnit, setUnitState) => Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: TextField(
                    controller: controller,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    autofocus: true,
                    textAlign: TextAlign.center,
                    onTap: () {
                      // Seleccionar todo el texto al abrir para facilitar reemplazo
                      controller.selection = TextSelection(
                        baseOffset: 0,
                        extentOffset: controller.text.length,
                      );
                    },
                    onSubmitted: (val) =>
                        saveWeight(val, () => Navigator.pop(ctx)),
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 40,
                      fontWeight: FontWeight.bold,
                      letterSpacing: -1,
                    ),
                    decoration: InputDecoration(
                      hintText: '0',
                      hintStyle: TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 40,
                        fontWeight: FontWeight.bold,
                      ),
                      suffixText: unit.label,
                      suffixStyle: TextStyle(
                        color: AppColors.primaryText,
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                      border: InputBorder.none,
                      enabledBorder: UnderlineInputBorder(
                        borderSide:
                            BorderSide(color: AppColors.primaryText, width: 2),
                      ),
                      focusedBorder: UnderlineInputBorder(
                        borderSide:
                            BorderSide(color: AppColors.primaryText, width: 2),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                WeightUnitToggle(
                  unit: unit,
                  onChanged: (u) {
                    if (u == unit) return;
                    // Mismo peso, expresado en la otra unidad
                    final v = double.tryParse(
                        controller.text.replaceAll(',', '.'));
                    setUnitState(() {
                      if (v != null && v > 0) {
                        controller.text = _numText(u.fromKg(unit.toKg(v)));
                      }
                      unit = u;
                    });
                    _setUnitChoice(exercise, u);
                  },
                ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),

                // Repeticiones realizadas (para la progresión inteligente)
                StatefulBuilder(
                  builder: (ctx2, setSheetState) => Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: Row(
                      children: [
                        Text(
                          AppL10n.of(context).isEn
                              ? 'Reps done'
                              : 'Reps hechas',
                          style: TextStyle(
                            color: AppColors.textSecondary,
                            fontSize: 14,
                          ),
                        ),
                        const Spacer(),
                        IconButton(
 tooltip: 'Restar',
                          onPressed: repsValue > 0
                              ? () => setSheetState(() => repsValue--)
                              : null,
                          icon: const Icon(Icons.remove_circle_outline),
                          color: AppColors.textSecondary,
                        ),
                        SizedBox(
                          width: 44,
                          child: Text(
                            '$repsValue',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: repsValue < exercise.reps
                                  ? Colors.orangeAccent
                                  : AppColors.textPrimary,
                              fontSize: 22,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        IconButton(
 tooltip: 'Sumar',
                          onPressed: () => setSheetState(() => repsValue++),
                          icon: const Icon(Icons.add_circle_outline),
                          color: AppColors.primaryText,
                        ),
                        Text(
                          '/ ${exercise.reps}',
                          style: TextStyle(
                            color: AppColors.textSecondary,
                            fontSize: 14,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),

                // Peso corporal (flexiones, dominadas, abdominales…)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: () => saveWeight('', () => Navigator.pop(ctx),
                          bodyweight: true),
                      icon: const Icon(Icons.accessibility_new, size: 20),
                      label: Text(AppL10n.of(context).isEn
                          ? 'Bodyweight (no extra load)'
                          : 'Peso corporal (sin carga)'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.textSecondary,
                        minimumSize: const Size.fromHeight(48),
                        side: BorderSide(
                            color: AppColors.textSecondary
                                .withValues(alpha: 0.4)),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),

                // Botón Listo
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: () =>
                          saveWeight(controller.text, () => Navigator.pop(ctx)),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                      child: Text(
                        AppL10n.of(context).save,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 24),
              ],
            ),
          ),
          ),
        );
      },
    ).whenComplete(() => controller.dispose());
  }

  /// Peso (kg) para una serie marcada sin peso anotado, o null si no hay
  /// ninguna referencia (ejercicio nuevo sin peso del entrenador).
  String? _exerciseNameAt(int exerciseIndex) {
    final id = widget.extraWorkoutId ??
        context.read<AuthProvider>().currentUser?.assignedWorkoutId;
    final w = id != null ? context.read<WorkoutProvider>().getWorkoutById(id) : null;
    if (w == null || exerciseIndex >= w.exercises.length) return null;
    return w.exercises[exerciseIndex].name;
  }

  double? _autoWeightFor(int exerciseIndex, int setIndex) {
    // 1. Serie anterior de este ejercicio en la sesión actual
    for (var i = setIndex - 1; i >= 0; i--) {
      final w = _setWeights[exerciseIndex]?[i];
      if (w != null) return w;
    }
    // 2. Sugerencia de progresión (o última sesión)
    final history = _historyByExercise[exerciseIndex];
    final effectiveId = widget.extraWorkoutId ??
        context.read<AuthProvider>().currentUser?.assignedWorkoutId;
    final workout = effectiveId != null
        ? context.read<WorkoutProvider>().getWorkoutById(effectiveId)
        : null;
    if (workout == null || exerciseIndex >= workout.exercises.length) {
      return null;
    }
    final exercise = workout.exercises[exerciseIndex];
    if (history != null && history.isNotEmpty) {
      final s = ProgressionEngine.suggest(
        logs: history,
        targetSets: exercise.sets,
        targetReps: exercise.reps,
        lowerBody:
            ProgressionEngine.isLowerBody(exercise.muscleGroup, exercise.name),
        unit: _unitAt(exerciseIndex),
      );
      if (s != null) return s.suggestedWeightKg;
    }
    // 3. Peso indicado por el entrenador
    if (exercise.weight > 0) return exercise.weightKg;
    return null;
  }

  // -- Progresión inteligente ------------------------------------------------

  Widget _buildProgressionCard(Exercise exercise, int exerciseIndex) {
    if (_appliedSuggestions.contains(exerciseIndex)) {
      return const SizedBox.shrink();
    }
    final history = _historyByExercise[exerciseIndex];
    if (history == null || history.isEmpty) return const SizedBox.shrink();
    final suggestion = ProgressionEngine.suggest(
      logs: history,
      targetSets: exercise.sets,
      targetReps: exercise.reps,
      lowerBody: ProgressionEngine.isLowerBody(
          exercise.muscleGroup, exercise.name),
      unit: _unitAt(exerciseIndex),
    );
    if (suggestion == null) return const SizedBox.shrink();

    final isEn = AppL10n.of(context).isEn;
    final next = _fmtWeight(suggestion.suggestedWeightKg, exerciseIndex);
    final last = _fmtWeight(suggestion.lastWeightKg, exerciseIndex);
    final done =
        '${suggestion.lastCompletedSets}/${suggestion.lastTargetSets}';

    late final IconData icon;
    late final Color color;
    late final String title;
    late final String detail;
    switch (suggestion.action) {
      case ProgressionAction.increase:
        icon = Icons.trending_up;
        color = AppColors.success;
        title = isEn ? 'Go up to $next today' : 'Hoy sube a $next';
        detail = isEn
            ? 'Last time you completed every set of ${suggestion.targetReps} reps with $last.'
            : 'La última vez completaste todas las series de ${suggestion.targetReps} reps con $last.';
        break;
      case ProgressionAction.maintain:
        icon = Icons.trending_flat;
        color = AppColors.primary;
        title = isEn ? 'Stay at $last' : 'Mantén $last';
        detail = isEn
            ? 'Last time $done sets reached ${suggestion.targetReps} reps. Complete them all to move up.'
            : 'La última vez lograste $done series de ${suggestion.targetReps} reps. Complétalas todas para subir.';
        break;
      case ProgressionAction.deload:
        icon = Icons.trending_down;
        color = Colors.orangeAccent;
        title = isEn ? 'Deload: use $next' : 'Descarga: usa $next';
        detail = isEn
            ? 'Two sessions in a row without completing $last. Go lighter today, focus on form and build back up.'
            : 'Dos sesiones seguidas sin completar $last. Baja hoy, cuida la técnica y vuelve a subir.';
        break;
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          Icon(icon, color: color, size: 26),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: color,
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  detail,
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
          if (suggestion.action != ProgressionAction.maintain)
            TextButton(
              onPressed: () => _applySuggestion(
                  exerciseIndex, exercise.sets, suggestion.suggestedWeightKg),
              child: Text(
                isEn ? 'Apply' : 'Aplicar',
                style: TextStyle(color: color, fontWeight: FontWeight.bold),
              ),
            ),
        ],
      ),
    );
  }

  /// Pone el peso sugerido en todas las series aún no completadas.
  void _applySuggestion(int exerciseIndex, int sets, double weightKg) {
    HapticFeedback.mediumImpact();
    setState(() {
      _setWeights[exerciseIndex] ??= {};
      for (var i = 0; i < sets; i++) {
        final done = exerciseIndex < _completedSets.length &&
            i < _completedSets[exerciseIndex].length &&
            _completedSets[exerciseIndex][i];
        if (!done) _setWeights[exerciseIndex]![i] = weightKg;
      }
      _appliedSuggestions.add(exerciseIndex);
    });
  }

  /// Bottom sheet con historial de las Últimas sesiones del ejercicio.
  Future<void> _showExerciseHistory(
      int exerciseIndex, String exerciseName) async {
    final userId =
        Provider.of<AuthProvider>(context, listen: false).currentUser?.id;
    final workoutId = widget.extraWorkoutId ??
        Provider.of<AuthProvider>(context, listen: false)
            .currentUser
            ?.assignedWorkoutId;
    if (userId == null || workoutId == null) return;

    final supabase = Supabase.instance.client;
    List logs = [];
    try {
      logs = await supabase
          .from('exercise_set_logs')
          .select('set_index, weight_kg, reps, logged_at')
          .eq('user_id', userId)
          .eq('workout_id', workoutId)
          .eq('exercise_index', exerciseIndex)
          .order('logged_at', ascending: false)
          .limit(30);
    } catch (e) {
      debugPrint('Error loading set history: $e');
    }

    if (!mounted) return;

    // Agrupar por fecha (día)
    final Map<String, List<Map>> byDate = {};
    for (final log in logs) {
      final dt = DateTime.tryParse(log['logged_at'] as String? ?? '');
      if (dt == null) continue;
      final key =
          '${dt.toLocal().day}/${dt.toLocal().month}/${dt.toLocal().year}';
      byDate[key] ??= [];
      byDate[key]!.add(Map.from(log));
    }
    final sessions = byDate.entries.toList();

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => DraggableScrollableSheet(
        initialChildSize: 0.55,
        minChildSize: 0.35,
        maxChildSize: 0.85,
        expand: false,
        builder: (_, scroll) => Container(
          decoration: BoxDecoration(
            color: AppColors.cardBackground,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: Column(
            children: [
              // Handle
              const SizedBox(height: 12),
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: AppColors.textSecondary.withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 16),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        exerciseName,
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                    // PR badge
                    if (_exercisePRs.containsKey(exerciseIndex))
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: Colors.amber.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                              color: Colors.amber.withValues(alpha: 0.5)),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.emoji_events, color: Color(0xFFFFB800), size: 16),
                            const SizedBox(width: 4),
                            Text(
                              _fmtWeight(_exercisePRs[exerciseIndex]!, exerciseIndex),
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: Colors.amber,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              Divider(height: 24, color: AppColors.surface),
              Expanded(
                child: sessions.isEmpty
                    ? Center(
                        child: Text(
                          AppL10n.of(context).noPreviousHistory,
                          style: TextStyle(
                              color: AppColors.textSecondary, fontSize: 14),
                        ),
                      )
                    : ListView.builder(
                        controller: scroll,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        itemCount: sessions.length,
                        itemBuilder: (_, i) {
                          final date = sessions[i].key;
                          final sets = sessions[i].value;
                          final maxW = sets
                              .map((s) =>
                                  (s['weight_kg'] as num?)?.toDouble() ?? 0.0)
                              .fold(0.0, (a, b) => a > b ? a : b);
                          return Container(
                            margin: const EdgeInsets.only(bottom: 10),
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: AppColors.surface,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        date,
                                        style: TextStyle(
                                          fontSize: 13,
                                          color: AppColors.textSecondary,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Wrap(
                                        spacing: 6,
                                        runSpacing: 4,
                                        children: sets.map((s) {
                                          final w = (s['weight_kg'] as num?)
                                              ?.toDouble();
                                          final r = s['reps'] as int?;
                                          return Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 8, vertical: 3),
                                            decoration: BoxDecoration(
                                              color: AppColors.cardBackground,
                                              borderRadius:
                                                  BorderRadius.circular(6),
                                            ),
                                            child: Text(
                                              w != null
                                                  ? '${_fmtWeight(w, exerciseIndex)}${r != null ? ' × $r' : ''}'
                                                  : '–',
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: AppColors.textPrimary.withValues(alpha: 0.7),
                                              ),
                                            ),
                                          );
                                        }).toList(),
                                      ),
                                    ],
                                  ),
                                ),
                                if (maxW > 0)
                                  Text(
                                    _fmtWeight(maxW, exerciseIndex),
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.bold,
                                      color: AppColors.primaryText,
                                    ),
                                  ),
                              ],
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Si la rutina fue completada, mostrar la pantalla de resumen directamente
    if (_workoutCompleted && _summaryWorkout != null) {
      return WorkoutSummaryScreen(
        workout: _summaryWorkout!,
        durationMinutes: _summaryResult!.durationMinutes,
        caloriesBurned: _summaryResult!.calories,
        totalVolume: _summaryResult!.volumeKg,
        result: _summaryResult,
        completedSets: _completedSets,
        newRecords: _newPRsThisSession.length,
      );
    }

    final authProvider = Provider.of<AuthProvider>(context);
    final workoutProvider = Provider.of<WorkoutProvider>(context);
    final currentUser = authProvider.currentUser;

    final effectiveWorkoutId =
        widget.extraWorkoutId ?? currentUser?.assignedWorkoutId;

    if (effectiveWorkoutId == null) {
      return Scaffold(
        appBar: AppBar(
          title: Text(AppL10n.of(context).myTodayWorkout),
        ),
        body: Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.fitness_center_outlined,
                size: 80,
                color: AppColors.textSecondary,
              ),
              const SizedBox(height: 24),
              Text(
                AppL10n.of(context).noAssignedWorkout,
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                  color: AppColors.textPrimary,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              Text(
                AppL10n.of(context).contactTrainer,
                style: TextStyle(
                  fontSize: 14,
                  color: AppColors.textSecondary,
                ),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }

    final workout = workoutProvider.getWorkoutById(effectiveWorkoutId);

    if (workout == null || workout.exercises.isEmpty) {
      return Scaffold(
        appBar: AppBar(
          title: Text(AppL10n.of(context).myTodayWorkout),
        ),
        body: Center(
          child: _loadingWorkout || workoutProvider.isLoading
              ? const CircularProgressIndicator()
              : Text(
            AppL10n.of(context).loadingWorkoutError,
            style: TextStyle(color: AppColors.textPrimary),
          ),
        ),
      );
    }

    // Inicializar sets completados (o rehacer si lo retomado no coincide
    // con la rutina, p. ej. si el entrenador la editó)
    if (_completedSets.isEmpty ||
        _completedSets.length != workout.exercises.length) {
      _completedSets = workout.exercises
          .map((e) => List.generate(e.sets, (_) => false))
          .toList();
    }

    final jump = _pendingJump;
    if (jump != null) {
      _pendingJump = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_pageController.hasClients) {
          _pageController.jumpToPage(jump);
        } else {
          _pendingJump = jump;
        }
      });
    }

    // Pre-descargar todos los videos en background una sola vez
    if (!_videosCacheStarted) {
      _videosCacheStarted = true;
      _preCacheVideos(workout.exercises);
    }

    final currentExercise = workout.exercises[_currentExerciseIndex];

    // Calcular sets totales completados
    int totalCompletedSets = 0;
    int totalSets = 0;
    for (var sets in _completedSets) {
      totalCompletedSets += sets.where((s) => s).length;
      totalSets += sets.length;
    }
    // La barra avanza con las series hechas (antes, con el ejercicio en
    // pantalla: marcaba 33 % sin haber hecho nada)
    final progress = totalSets == 0 ? 0.0 : totalCompletedSets / totalSets;

    return PopScope(
      canPop: _workoutCompleted,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final choice = await _showExitWorkoutDialog();
        await _handleExitChoice(choice);
      },
      child: Stack(
        children: [
          Scaffold(
            backgroundColor: AppColors.background,
            appBar: AppBar(
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    AppL10n.of(context).myWorkoutHeader,
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      color: AppColors.primaryText,
                      letterSpacing: 1.5,
                    ),
                  ),
                  Text(
                    workout.name,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ],
              ),
              actions: [
                // Botón pausa / reanudar
                IconButton(
                  onPressed: _isPaused ? _resumeWorkout : _onManualPause,
                  icon: Icon(
                    _isPaused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                    color:
                        _isPaused ? AppColors.primaryText : AppColors.textSecondary,
                  ),
                  tooltip: _isPaused
                      ? AppL10n.of(context).resumeTooltip
                      : AppL10n.of(context).pauseTooltip,
                ),
                // Contador de sets totales
                Padding(
                  padding: const EdgeInsets.only(right: 16),
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(
                        color: AppColors.primary.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: AppColors.primaryText),
                      ),
                      child: Text(
                        '$totalCompletedSets/$totalSets',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: AppColors.primaryText,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            body: Column(
              children: [
                // Progress Bar Animado
                TweenAnimationBuilder<double>(
                  duration: const Duration(milliseconds: 600),
                  curve: Curves.easeOutCubic,
                  tween: Tween<double>(begin: 0, end: progress),
                  builder: (context, value, _) => LinearProgressIndicator(
                    value: value,
                    backgroundColor: AppColors.surface,
                    valueColor:
                        AlwaysStoppedAnimation<Color>(AppColors.primary),
                    minHeight: 6,
                  ),
                ),

                // Navigation Arrows + PageView
                Expanded(
                  child: Stack(
                    children: [
                      // PageView con swipe
                      PageView.builder(
                        controller: _pageController,
                        itemCount: workout.exercises.length,
                        onPageChanged: (index) {
                          HapticFeedback.selectionClick();
                          setState(() {
                            _currentExerciseIndex = index;
                          });
                        },
                        itemBuilder: (context, index) {
                          final exercise = workout.exercises[index];
                          return _buildExerciseContent(
                              exercise, index, workout);
                        },
                      ),

                      // Botones de navegación lateral
                      if (_currentExerciseIndex > 0)
                        Positioned(
                          left: 8,
                          top: 0,
                          bottom: 0,
                          child: Center(
                            child: IconButton(
 tooltip: 'Anterior',
                              icon: Container(
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color:
                                      AppColors.surface.withValues(alpha: 0.9),
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(Icons.chevron_left,
                                    color: AppColors.primaryText),
                              ),
                              onPressed: _previousExercise,
                            ),
                          ),
                        ),
                      if (_currentExerciseIndex < workout.exercises.length - 1)
                        Positioned(
                          right: 8,
                          top: 0,
                          bottom: 0,
                          child: Center(
                            child: IconButton(
 tooltip: 'Siguiente',
                              icon: Container(
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color:
                                      AppColors.surface.withValues(alpha: 0.9),
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(Icons.chevron_right,
                                    color: AppColors.primaryText),
                              ),
                              onPressed: () =>
                                  _nextExercise(currentExercise, workout),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          // - Overlay de PAUSA eliminado: el botón pause ahora usa _onManualPause
        ],
      ), // Stack
    ); // PopScope
  }

  /// Franja "SUPERSERIE · B de 3 · RONDA 2/4" con lo que sigue.
  Widget _buildSupersetStrip(List<Exercise> exercises, int exerciseIndex) {
    final span = supersetSpanAt(exercises, exerciseIndex);
    if (span == null) return const SizedBox.shrink();
    final done = _completedSets[exerciseIndex];
    final rounds = done.length;
    final pending = done.indexWhere((s) => !s);
    final round = pending == -1 ? rounds : pending + 1;
    final isLastOfGroup = exerciseIndex == span.end;
    final next = isLastOfGroup
        ? (pending == -1 || pending == rounds - 1
            ? 'Al terminar: descanso y sigue la rutina'
            : 'Luego: descanso ${exercises[exerciseIndex].restSeconds}s y vuelve a ${exercises[span.start].name}')
        : (exercises[span.start].isFunctional &&
                exercises[span.start].groupRestSeconds > 0
            ? 'Descanso ${exercises[span.start].groupRestSeconds}s y sigue: ${exercises[exerciseIndex + 1].name}'
            : 'Sin descanso, sigue: ${exercises[exerciseIndex + 1].name}');
    final kind = groupTitle(groupKindAt(exercises, exerciseIndex), span.size);

    return Padding(
      key: _stripKeys.putIfAbsent(exerciseIndex, GlobalKey.new),
      padding: const EdgeInsets.only(top: AppSpacing.md),
      child: Container(
        padding: const EdgeInsets.fromLTRB(
            AppSpacing.md, AppSpacing.sm, AppSpacing.md, AppSpacing.sm),
        decoration: BoxDecoration(
          border: Border(
            left: BorderSide(
                color: AppColors.primary, width: kSupersetRailWidth),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  '$kind · ${span.labelFor(exerciseIndex)} DE ${span.size}',
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.5,
                  ),
                ),
                const Spacer(),
                Text(
                  'RONDA ',
                  style: TextStyle(
                    color: AppColors.primaryText,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.5,
                  ),
                ),
                Text(
                  '$round',
                  style: TextStyle(
                    color: AppColors.primaryText,
                    fontSize: 24,
                    height: 1,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                Text(
                  '/$rounds',
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              next,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildExerciseContent(Exercise exercise, int exerciseIndex, workout) {
    final completedSets = _completedSets[exerciseIndex];
    final allSetsCompleted = completedSets.every((s) => s);

    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Exercise Counter con animación
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              TweenAnimationBuilder<int>(
                duration: const Duration(milliseconds: 400),
                tween: IntTween(begin: 0, end: exerciseIndex + 1),
                builder: (context, value, child) => Text(
                  AppL10n.of(context)
                      .exerciseProgress(value, workout.exercises.length),
                  style: TextStyle(
                    fontSize: 14,
                    color: AppColors.textSecondary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (allSetsCompleted)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: AppColors.primaryText),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.check_circle,
                          size: 16, color: AppColors.primaryText),
                      const SizedBox(width: 4),
                      Text(
                        AppL10n.of(context).completedLabel.toUpperCase(),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: AppColors.primaryText,
                          letterSpacing: 1,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),

          _buildSupersetStrip(workout.exercises as List<Exercise>, exerciseIndex),

          const SizedBox(height: 16),

          // Exercise Name con animación
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 300),
            child: Text(
              exercise.name,
              key: ValueKey(exercise.name),
              style: TextStyle(
                fontSize: 28,
                fontWeight: FontWeight.bold,
                color: AppColors.textPrimary,
              ),
            ),
          ),

          const SizedBox(height: 8),

          // Muscle Group Tag
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: AppColors.primaryText),
            ),
            child: Text(
              exercise.muscleGroup.toUpperCase(),
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.bold,
                color: AppColors.primaryText,
                letterSpacing: 1,
              ),
            ),
          ),

          const SizedBox(height: 12),

          // Notas del ejercicio (visible antes del video)
          if (exercise.description != null)
            Builder(builder: (context) {
              final filtered = exercise.description!
                  .split('\n')
                  .where((line) => !RegExp(
                        r'^\s*(equipo|equipment)\s*:',
                        caseSensitive: false,
                      ).hasMatch(line))
                  .join('\n')
                  .trim();
              if (filtered.isEmpty) return const SizedBox.shrink();
              return Container(
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 16),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: AppColors.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: AppColors.primaryText.withValues(alpha: 0.4),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.info_outline,
                        size: 16, color: AppColors.primaryText),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        filtered,
                        style: TextStyle(
                          fontSize: 13,
                          color: AppColors.textPrimary,
                          height: 1.5,
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }),

          // Video del ejercicio
          if (exercise.videoUrl != null && exercise.videoUrl!.isNotEmpty)
            Container(
              // Corto y en bucle, sin sonido: se ve la técnica sin tocar
              // nada. "Ver en grande" lo abre a pantalla completa.
              constraints: const BoxConstraints(maxHeight: 260),
              // Video subido o GIF de la biblioteca de ejercicios
              child: ExerciseMedia(
                url: exercise.videoUrl!,
                // Solo se reproduce el del ejercicio en pantalla
                autoPlay: exerciseIndex == _currentExerciseIndex,
                exerciseName: exercise.name,
                thumbnailUrl: exercise.thumbnailUrl,
              ),
            ),

          // Sin video no se reserva espacio: las series quedan a la vista
          if (exercise.videoUrl != null && exercise.videoUrl!.isNotEmpty)
            const SizedBox(height: 24),

          // Sets Info
          Row(
            children: [
              _InfoCard(
                icon: Icons.fitness_center,
                label: exercise.inSuperset
                    ? AppL10n.of(context).roundsLabel
                    : AppL10n.of(context).setsLabel,
                value: exercise.sets.toString(),
              ),
              const SizedBox(width: 12),
              _InfoCard(
                icon: Icons.repeat,
                label: exercise.isTimed
                    ? 'Tiempo'
                    : AppL10n.of(context).repsLabel,
                value: exercise.isTimed
                    ? '${exercise.durationSeconds}s'
                    : exercise.reps.toString(),
              ),
              const SizedBox(width: 12),
              _InfoCard(
                icon: Icons.timer,
                label: exercise.inSuperset
                    ? AppL10n.of(context).restPerRoundLabel
                    : AppL10n.of(context).restLabel,
                value: '${exercise.restSeconds}s',
              ),
            ],
          ),

          const SizedBox(height: 16),

          // Rest Timer Circular Mejorado
          if (_isResting && exerciseIndex == _currentExerciseIndex) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: AppColors.primary.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppColors.primaryText, width: 2),
              ),
              child: Column(
                children: [
                  Text(
                    AppL10n.of(context).restingTitle,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: AppColors.primaryText,
                      letterSpacing: 1.5,
                    ),
                  ),
                  const SizedBox(height: 24),

                  // Tiempo restante
                  Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        _remainingSeconds.toString(),
                        style: TextStyle(
                          fontSize: 80,
                          fontWeight: FontWeight.bold,
                          color: _remainingSeconds <= 3
                              ? Colors.red
                              : AppColors.primaryText,
                        ),
                      ),
                      Text(
                        AppL10n.of(context).secondsLabel,
                        style: TextStyle(
                          fontSize: 14,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),

                  const SizedBox(height: 24),

                  // Botón para saltar descanso
                  TextButton(
                    onPressed: () {
                      _timer?.cancel();
                      _restEndsAt = null;
                      setState(() {
                        _isResting = false;
                        _remainingSeconds = 0;
                      });
                      HapticFeedback.lightImpact();
                    },
                    child: Text(
                      AppL10n.of(context).skipRest,
                      style: TextStyle(
                        color: AppColors.primaryText,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
          ],

          // -- Progresión inteligente: peso sugerido para hoy --
          _buildProgressionCard(exercise, exerciseIndex),

          // -- Barra de referencia (PR + sugerencia admin + historial) --
          _ExerciseReferenceBar(
            onHistoryTap: () =>
                _showExerciseHistory(exerciseIndex, exercise.name),
          ),
          const SizedBox(height: 16),

          // Trabajo por tiempo (si el ejercicio va por segundos)
          _buildWorkPanel(exercise, exerciseIndex),

          // Sets Checklist con animaciones
          Text(
            key: _setsKeys.putIfAbsent(exerciseIndex, GlobalKey.new),
            exercise.inSuperset
                ? AppL10n.of(context).markCompletedRounds
                : AppL10n.of(context).markCompletedSets,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 12),

          ...List.generate(exercise.sets, (setIndex) {
            final isCompleted = completedSets[setIndex];
            final isLastCompleted = setIndex == _lastCompletedSet;

            return Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: ScaleTransition(
                scale: isLastCompleted && isCompleted
                    ? _celebrationController
                    : const AlwaysStoppedAnimation(1.0),
                child: Semantics(
                  button: true,
                  checked: isCompleted,
                  label: '${exercise.inSuperset ? 'Ronda' : 'Serie'} ${setIndex + 1}, '
                      '${isCompleted ? 'hecha' : 'pendiente'}'
                      '${_setWeights[exerciseIndex]?[setIndex] == null ? ', sin peso' : _setWeights[exerciseIndex]![setIndex] == 0 ? ', peso corporal' : ', ${_fmtWeight(_setWeights[exerciseIndex]![setIndex]!, exerciseIndex)}'}',
                  onTapHint: isCompleted ? 'desmarcar' : 'marcar como hecha',
                  child: InkWell(
                  onTap: () => _toggleSet(exerciseIndex, setIndex),
                  borderRadius: BorderRadius.circular(12),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 300),
                    curve: Curves.easeOutCubic,
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: isCompleted
                          ? AppColors.primary.withValues(alpha: 0.2)
                          : AppColors.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color:
                            isCompleted ? AppColors.primaryText : AppColors.surface,
                        width: 2,
                      ),
                      boxShadow: isCompleted
                          ? [
                              BoxShadow(
                                color: AppColors.primary.withValues(alpha: 0.3),
                                blurRadius: 12,
                                offset: const Offset(0, 4),
                              ),
                            ]
                          : null,
                    ),
                    child: Row(
                      children: [
                        AnimatedSwitcher(
                          duration: const Duration(milliseconds: 300),
                          transitionBuilder: (child, animation) {
                            return ScaleTransition(
                              scale: animation,
                              child: child,
                            );
                          },
                          child: Icon(
                            isCompleted
                                ? Icons.check_circle
                                : Icons.circle_outlined,
                            key: ValueKey(isCompleted),
                            color: isCompleted
                                ? AppColors.primaryText
                                : AppColors.textSecondary,
                            size: 28,
                          ),
                        ),
                        const SizedBox(width: 16),
                        Text(
                          exercise.inSuperset
                              ? AppL10n.of(context).roundNumber(setIndex + 1)
                              : AppL10n.of(context).setNumber(setIndex + 1),
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color:
                                isCompleted ? AppColors.primaryText : AppColors.textPrimary,
                          ),
                        ),
                        const Spacer(),
                        _WeightChip(
                          unit: _unitAt(exerciseIndex),
                          weight: _setWeights[exerciseIndex]?[setIndex],
                          suggested: isCompleted ||
                                  _isCardioExercise(exercise) ||
                                  exercise.isTimed ||
                                  _setWeights[exerciseIndex]?[setIndex] != null
                              ? null
                              : _autoWeightFor(exerciseIndex, setIndex),
                          reps: _setReps[exerciseIndex]?[setIndex] ??
                              exercise.reps,
                          seconds: exercise.durationSeconds,
                          belowTarget: (_setReps[exerciseIndex]?[setIndex] ??
                                  exercise.reps) <
                              exercise.reps,
                          isNewPR: _newPRsThisSession.contains(exerciseIndex) &&
                              _setWeights[exerciseIndex]?[setIndex] ==
                                  _exercisePRs[exerciseIndex],
                          missing: isCompleted &&
                              !_isCardioExercise(exercise) &&
                              !exercise.isTimed &&
                              _setWeights[exerciseIndex]?[setIndex] == null,
                          onTap: () => _showWeightDialog(
                              exerciseIndex, setIndex, exercise),
                        ),
                      ],
                    ),
                  ),
                )),
              ),
            );
          }),

          const SizedBox(height: 32),

          // Next Exercise Button
          PrimaryButton(
            text: exerciseIndex < workout.exercises.length - 1
                ? AppL10n.of(context).nextExercise
                : AppL10n.of(context).finishRoutine,
            onPressed: () => _nextExercise(exercise, workout),
            icon: exerciseIndex < workout.exercises.length - 1
                ? Icons.arrow_forward
                : Icons.check,
          ),

          const SizedBox(height: 16),
        ],
      ),
    );
  }
}

class _InfoCard extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;

  const _InfoCard({
    required this.icon,
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.cardBackground,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          children: [
            Icon(icon, color: AppColors.primaryText, size: 24),
            const SizedBox(height: 8),
            Text(
              value,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Muestra las reps del ejercicio y un chip para ingresar el peso usado.
// -- Barra de referencia PR / sugerencia admin -------------------------------
class _ExerciseReferenceBar extends StatelessWidget {
  final VoidCallback onHistoryTap;

  const _ExerciseReferenceBar({
    required this.onHistoryTap,
  });

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerRight,
      child: _HistoryButton(onTap: onHistoryTap),
    );
  }
}

class _HistoryButton extends StatelessWidget {
  final VoidCallback onTap;
  const _HistoryButton({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: AppColors.cardBackground,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.bar_chart_rounded,
                size: 15, color: AppColors.textSecondary),
            SizedBox(width: 4),
            Text(
              'Historial',
              style: TextStyle(
                fontSize: 11,
                color: AppColors.textSecondary,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Referencia compacta (ícono + valor) para la barra superior del weight sheet.
class _CompactRef extends StatelessWidget {
  final IconData icon;
  final String value;
  final Color color;

  const _CompactRef({
    required this.icon,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 13, color: color),
        const SizedBox(width: 3),
        Text(
          value,
          style: TextStyle(
            fontSize: 12,
            color: color,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

class _WeightChip extends StatelessWidget {
  final WeightUnit unit;
  final double? weight;
  /// Peso sugerido (kg) que se usará al marcar la serie con un toque.
  final double? suggested;
  final int reps;
  /// > 0 si la serie va por tiempo (se muestra "40 s" en vez de reps).
  final int seconds;
  final bool isNewPR;
  final bool belowTarget;
  final bool missing;
  final VoidCallback onTap;

  const _WeightChip({
    required this.unit,
    required this.weight,
    this.suggested,
    required this.reps,
    this.seconds = 0,
    required this.onTap,
    this.isNewPR = false,
    this.belowTarget = false,
    this.missing = false,
  });

  @override
  Widget build(BuildContext context) {
    final hasWeight = weight != null;
    final shown = weight ?? suggested;
    // weight está en kg internamente; se muestra en la unidad del ejercicio
    final weightLabel = shown == 0
        ? 'corporal'
        : shown != null
            ? unit.formatKg(shown)
            : '+ peso';

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          seconds > 0 ? '$seconds s' : '$reps reps',
          style: TextStyle(
            fontSize: 14,
            color: belowTarget && seconds == 0
                ? Colors.orangeAccent
                : AppColors.textSecondary,
            fontWeight: belowTarget ? FontWeight.w600 : FontWeight.normal,
          ),
        ),
        const SizedBox(width: 8),
        GestureDetector(
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: isNewPR
                  ? Colors.amber.withValues(alpha: 0.18)
                  : hasWeight
                      ? AppColors.primary.withValues(alpha: 0.15)
                      : AppColors.surface,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: isNewPR
                    ? Colors.amber
                    : hasWeight
                        ? AppColors.primaryText
                        : missing
                            ? Colors.orangeAccent
                            : AppColors.textSecondary.withValues(alpha: 0.4),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isNewPR) ...[
                  const Icon(Icons.emoji_events, color: Color(0xFFFFB800), size: 14),
                  const SizedBox(width: 4),
                ],
                Text(
                  weightLabel,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: isNewPR
                        ? Colors.amber
                        : hasWeight
                            ? AppColors.primaryText
                            : missing
                                ? Colors.orangeAccent
                                : AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
