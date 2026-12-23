import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymlab/features/nutrition/screens/nutrition_screen.dart';
import 'package:gymlab/features/nutrition/screens/meal_history_screen.dart';
import 'package:gymlab/features/nutrition/services/meal_log.dart';
import 'package:gymlab/features/nutrition/services/nutrition_calculator.dart';
import 'package:gymlab/features/nutrition/services/portions.dart';

NutritionProfile _p({int age = 29, Set<String> avoid = const {}}) =>
    NutritionProfile(
      weightKg: 78,
      heightCm: 175,
      age: age,
      sex: 'male',
      goal: NutritionGoal.gain,
      activity: ActivityLevel.sedentary,
      trainingDays: 3,
      mealsPerDay: 4,
      avoid: avoid,
    );

final _now = DateTime(2026, 11, 22, 7);

MealLog _log(int daysAgo, MealSlot slot,
        {bool eaten = true, String id = 'x', int kcal = 500}) =>
    MealLog(
      day: DateTime(2026, 11, 22 - daysAgo),
      slot: slot,
      optionId: id,
      optionName: 'Plato $id',
      kcal: kcal,
      proteinG: 30,
      eatenAt: eaten ? DateTime(2026, 11, 22 - daysAgo, 12) : null,
      updatedAt: DateTime(2026, 11, 22 - daysAgo, 12),
    );

const _four = [
  MealSlot.breakfast,
  MealSlot.lunch,
  MealSlot.snackPm,
  MealSlot.dinner
];

Future<void> _pump(WidgetTester tester, NutritionProfile? p,
    {List<MealLog>? logs,
    void Function(MealSlot, MealLog?)? onChange,
    String? pausedNote,
    VoidCallback? onHistory,
    VoidCallback? onAdjust,
    DayType? day,
    int adjustKcal = 0,
    double? weeklyRate}) async {
  await tester.binding.setSurfaceSize(const Size(390, 844));
  await tester.pumpWidget(MaterialApp(
    home: NutritionPlanView(
      profile: p,
      logs: logs ?? const [],
      now: _now,
      onChange: onChange ?? (_, __) {},
      pausedNote: pausedNote,
      onHistory: onHistory,
      onAdjust: onAdjust ?? () {},
      day: day,
      adjustKcal: adjustKcal,
      weeklyRate: weeklyRate,
    ),
  ));
}

void main() {
  testWidgets('sin perfil invita al cuestionario', (tester) async {
    var adjusted = false;
    await _pump(tester, null, onAdjust: () => adjusted = true);
    await tester.tap(find.text('Armar mi plan'));
    expect(adjusted, isTrue);
  });

  testWidgets('con perfil: kcal y proteína, comidas, precios y aviso',
      (tester) async {
    await _pump(tester, _p());
    expect(find.text('2 400'), findsOneWidget); // sin tipo de día: plan base
    expect(find.text('140 g'), findsOneWidget);
    expect(find.text('COMIDA · SUBIR MASA'), findsOneWidget);
    for (final l in ['Desayuno', 'Almuerzo', 'Merienda', 'Cena']) {
      expect(find.text(l), findsWidgets);
    }
    expect(find.text('Gallo pinto con huevos en salsa ranchera y queso'),
        findsOneWidget);
    // Porciones de la comida y consejos de la nutricionista
    expect(find.textContaining('harina'), findsWidgets);
    expect(find.textContaining('proteínas'), findsWidgets);
    expect(find.textContaining('2 L de agua', skipOffstage: false),
        findsOneWidget);
    expect(find.textContaining('Camina 10–15 minutos', skipOffstage: false),
        findsOneWidget);
    expect(find.textContaining('₡', skipOffstage: false), findsNothing);
    expect(
        find.textContaining('Guía orientativa; no reemplaza a un nutricionista',
            skipOffstage: false),
        findsOneWidget);
    expect(find.textContaining('Precios', skipOffstage: false), findsNothing);
  });

  testWidgets('con todas las exclusiones avisa que hay pocas opciones',
      (tester) async {
    await _pump(
        tester, _p(avoid: {'dairy', 'egg', 'seafood', 'red_meat', 'pork'}));
    expect(find.text('Pocas opciones con tus restricciones'), findsOneWidget);
  });

  testWidgets('menor de 18 ve el aviso', (tester) async {
    await _pump(tester, _p(age: 16));
    expect(
        find.textContaining('consulta con un nutricionista y tu encargado',
            skipOffstage: false),
        findsOneWidget);
  });

  testWidgets('Elegir, Lo comí y el pie suma el día', (tester) async {
    final calls = <MealLog?>[];
    await _pump(tester, _p(), onChange: (s, l) => calls.add(l));
    expect(find.textContaining('elige cada comida'), findsOneWidget);
    await tester
        .tap(find.text('Gallo pinto con huevos en salsa ranchera y queso'));
    await tester.pumpAndSettle();
    expect(find.textContaining('gallo pinto'), findsWidgets);
    await tester.ensureVisible(find.text('Elegir').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Elegir').first);
    await tester.pumpAndSettle();
    final chosen = calls.single!;
    expect(chosen.slot, MealSlot.breakfast);
    expect(chosen.optionId, 'pinto_huevos_rancheros');
    expect(chosen.eaten, isFalse);
    expect(chosen.day, DateTime(2026, 11, 22));
    expect(find.textContaining('Tu día: ${_n(chosen.kcal)} de 2 400 kcal'),
        findsOneWidget);
    expect(find.text('Elegido'), findsOneWidget);
    // Lo comí → Comido
    await tester.ensureVisible(find.text('Lo comí'));
    await tester.tap(find.text('Lo comí'));
    await tester.pumpAndSettle();
    expect(calls.last!.eaten, isTrue);
    expect(find.text('Comido'), findsOneWidget);
    // tocar de nuevo desmarca
    await tester.tap(find.text('Comido'));
    await tester.pumpAndSettle();
    expect(calls.last!.eaten, isFalse);
    // Elegido de nuevo quita la elección
    await tester.tap(find.text('Elegido'));
    await tester.pumpAndSettle();
    expect(calls.last, isNull);
    expect(find.text('Lo comí'), findsNothing);
  });

  testWidgets('todo comido: Día completo con totales de lo registrado',
      (tester) async {
    await _pump(tester, _p(),
        logs: [for (final s in _four) _log(0, s, kcal: 600)]);
    await tester.pumpAndSettle();
    expect(find.text('Día completo · 2 400 kcal · 120 g proteína'),
        findsOneWidget);
  });

  testWidgets('lo de ayer no aparece en el día de hoy', (tester) async {
    await _pump(tester, _p(),
        logs: [_log(1, MealSlot.breakfast, id: 'pinto_huevos_rancheros')]);
    await tester.pumpAndSettle();
    expect(find.textContaining('elige cada comida'), findsOneWidget);
    expect(find.text('Lo comí'), findsNothing);
  });

  testWidgets('elección de un plato hoy excluido no suma', (tester) async {
    await _pump(tester, _p(avoid: {'egg'}), logs: [
      _log(0, MealSlot.breakfast, id: 'pinto_huevos_rancheros', eaten: false)
    ]);
    await tester.pumpAndSettle();
    expect(find.textContaining('elige cada comida'), findsOneWidget);
  });

  testWidgets('racha visible y botón de historial', (tester) async {
    var opened = false;
    await _pump(tester, _p(),
        logs: [
          for (final d in [1, 2, 3])
            for (final s in _four) _log(d, s),
        ],
        onHistory: () => opened = true);
    await tester.pumpAndSettle();
    expect(find.textContaining('3 días'), findsOneWidget);
    await tester.tap(find.byTooltip('Historial'));
    expect(opened, isTrue);
  });

  testWidgets('ajuste en pausa muestra su aviso en lugar del ritmo',
      (tester) async {
    await _pump(tester, _p(),
        pausedNote: 'Marcaste 20 de 56 comidas', weeklyRate: -0.1);
    expect(find.textContaining('Marcaste 20 de 56'), findsOneWidget);
    expect(find.textContaining('la meta es'), findsNothing);
  });

  testWidgets('historial: días con lo comido y lo elegido sin marcar',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    await tester.pumpWidget(MaterialApp(
        home: MealHistoryScreen(logs: [
      _log(0, MealSlot.breakfast, id: 'a', kcal: 1200),
      _log(0, MealSlot.lunch, id: 'b', eaten: false),
      _log(2, MealSlot.dinner, id: 'c'),
    ])));
    expect(find.text('Dom 22 nov'), findsOneWidget);
    expect(find.text('Vie 20 nov'), findsOneWidget);
    expect(find.text('1 200 kcal'), findsOneWidget);
    expect(find.text('Plato a'), findsOneWidget);
    expect(find.text('Plato b (sin marcar)'), findsOneWidget);
    await tester
        .pumpWidget(const MaterialApp(home: MealHistoryScreen(logs: [])));
    expect(find.text('Todavía no hay nada aquí'), findsOneWidget);
  });

  testWidgets('cambiar de comida muestra sus opciones', (tester) async {
    await _pump(tester, _p());
    await tester.tap(find.text('Almuerzo'));
    await tester.pumpAndSettle();
    expect(find.text('Casado medido de pollo a la plancha'), findsOneWidget);
  });

  group('tipo de día', () {
    test('dayTypeFrom', () {
      expect(
          dayTypeFrom(
              category: 'Pierna',
              name: 'A',
              hasWorkoutToday: true,
              hasSchedule: true),
          DayType.legs);
      expect(
          dayTypeFrom(
              category: 'pierna',
              name: null,
              hasWorkoutToday: true,
              hasSchedule: true),
          DayType.legs);
      expect(
          dayTypeFrom(
              category: null,
              name: 'Día de PIERNAS y glúteo',
              hasWorkoutToday: true,
              hasSchedule: true),
          DayType.legs);
      expect(
          dayTypeFrom(
              category: 'Cardio',
              name: 'Correr',
              hasWorkoutToday: true,
              hasSchedule: true),
          DayType.training);
      expect(
          dayTypeFrom(
              category: null,
              name: null,
              hasWorkoutToday: false,
              hasSchedule: true),
          DayType.rest);
      expect(
          dayTypeFrom(
              category: null,
              name: null,
              hasWorkoutToday: false,
              hasSchedule: false),
          isNull);
    });

    testWidgets('chip del día de pierna y kcal del día', (tester) async {
      await _pump(tester, _p(), day: DayType.legs);
      expect(find.textContaining('Hoy: día de pierna', findRichText: true),
          findsOneWidget);
      expect(find.textContaining('+1 harina +1 proteína', findRichText: true),
          findsOneWidget);
      expect(find.text('2 535'), findsOneWidget); // 2 400 + 135
    });

    testWidgets('chips de entreno y descanso; sin datos, sin chip',
        (tester) async {
      await _pump(tester, _p(), day: DayType.training);
      expect(
          find.textContaining('Hoy: día de entreno · +½ harina',
              findRichText: true),
          findsOneWidget);
      await _pump(tester, _p(), day: DayType.rest);
      expect(
          find.textContaining('Hoy: descanso · −½ harina', findRichText: true),
          findsOneWidget);
      await _pump(tester, _p());
      expect(find.textContaining('Hoy:', findRichText: true), findsNothing);
    });

    testWidgets('aviso de ajuste con el ritmo', (tester) async {
      await _pump(
          tester, _p().copyWith(goal: NutritionGoal.cut, kcalAdjust: -100),
          adjustKcal: -100, weeklyRate: -0.2);
      expect(
          find.textContaining('Ajustamos tu plan: −100 kcal',
              findRichText: true, skipOffstage: false),
          findsOneWidget);
      expect(
          find.textContaining(
              'Bajaste 0,2 % por semana; la meta es bajar 0,5–1 %.',
              findRichText: true,
              skipOffstage: false),
          findsOneWidget);
    });

    testWidgets('sin ritmo invita a registrar el peso', (tester) async {
      await _pump(tester, _p());
      expect(
          find.textContaining(
              'Registra tu peso cada semana en Progreso para afinar tu plan.',
              skipOffstage: false),
          findsOneWidget);
    });

    testWidgets('con muchas calorías y pocas comidas sugiere 5',
        (tester) async {
      const big = NutritionProfile(
        weightKg: 120,
        heightCm: 180,
        age: 30,
        sex: 'male',
        goal: NutritionGoal.gain,
        activity: ActivityLevel.physical,
        trainingDays: 5,
        mealsPerDay: 3,
      );
      await _pump(tester, big);
      expect(
          find.textContaining('Con 5 comidas al día tu plan queda completo.',
              skipOffstage: false),
          findsOneWidget);
    });
  });
}

String _n(int v) =>
    v >= 1000 ? '${v ~/ 1000} ${(v % 1000).toString().padLeft(3, '0')}' : '$v';
