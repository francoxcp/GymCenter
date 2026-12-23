import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymlab/features/nutrition/screens/nutrition_screen.dart';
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

Future<void> _pump(WidgetTester tester, NutritionProfile? p,
    {Map<MealSlot, String>? choices,
    void Function(MealSlot, String?)? onChoose,
    VoidCallback? onAdjust,
    DayType? day,
    int adjustKcal = 0,
    double? weeklyRate}) async {
  await tester.binding.setSurfaceSize(const Size(390, 844));
  await tester.pumpWidget(MaterialApp(
    home: NutritionPlanView(
      profile: p,
      choices: choices ?? const {},
      now: DateTime(2026, 11, 22, 7),
      onChoose: onChoose ?? (_, __) {},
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

  testWidgets('Elegir marca la opción y el pie suma el día', (tester) async {
    MealSlot? slot;
    String? id;
    await _pump(tester, _p(), onChoose: (s, i) {
      slot = s;
      id = i;
    });
    expect(
        find.textContaining('Tu día: 0 de 4 comidas elegidas'), findsOneWidget);
    await tester
        .tap(find.text('Gallo pinto con huevos en salsa ranchera y queso'));
    await tester.pumpAndSettle();
    expect(find.textContaining('gallo pinto'), findsWidgets);
    await tester.ensureVisible(find.text('Elegir').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Elegir').first);
    await tester.pumpAndSettle();
    expect(slot, MealSlot.breakfast);
    expect(id, 'pinto_huevos_rancheros');
    expect(
        find.textContaining('Tu día: 1 de 4 comidas elegidas'), findsOneWidget);
    expect(find.textContaining('₡'), findsNothing);
    expect(find.text('Elegido'), findsOneWidget);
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
