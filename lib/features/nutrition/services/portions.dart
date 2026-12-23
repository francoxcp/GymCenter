import 'dart:math' as math;

import 'nutrition_calculator.dart';

/// Grupos del sistema de intercambio que usan las nutricionistas.
enum FoodGroup {
  harina('harina', 'harinas', 15, 3, 1, 80),
  proteina('proteína', 'proteínas', 0, 7, 3, 55),
  grasa('grasa', 'grasas', 0, 0, 5, 45),
  fruta('fruta', 'frutas', 15, 0, 0, 60),
  vegetal('vegetal', 'vegetales', 5, 2, 0, 25);

  const FoodGroup(this.singular, this.plural, this.carbG, this.proteinG,
      this.fatG, this.kcal);
  final String singular;
  final String plural;

  // Valor de una porción de intercambio
  final double carbG;
  final double proteinG;
  final double fatG;
  final double kcal;
}

/// Porciones por grupo (en medias porciones).
class Portions {
  final Map<FoodGroup, double> _v;
  const Portions(this._v);

  double operator [](FoodGroup g) => _v[g] ?? 0;

  double get kcal => FoodGroup.values.fold(0.0, (a, g) => a + this[g] * g.kcal);
  double get proteinG =>
      FoodGroup.values.fold(0.0, (a, g) => a + this[g] * g.proteinG);

  bool get isEmpty => FoodGroup.values.every((g) => this[g] == 0);

  /// "2 harinas · 5 proteínas · ½ vegetal · 2 grasas"
  String get label {
    const order = [
      FoodGroup.harina,
      FoodGroup.proteina,
      FoodGroup.vegetal,
      FoodGroup.grasa,
      FoodGroup.fruta,
    ];
    return [
      for (final g in order)
        if (this[g] > 0)
          '${fmtPortion(this[g])} ${this[g] > 1 ? g.plural : g.singular}',
    ].join(' · ');
  }
}

/// 0.5 → "½", 1.5 → "1½", 2 → "2".
String fmtPortion(double v) {
  final whole = v.floor();
  final half = v - whole >= 0.5;
  if (whole == 0) return half ? '½' : '0';
  return half ? '$whole½' : '$whole';
}

/// Tipo de día según la rutina asignada hoy. El plan base es el promedio;
/// descanso resta media harina, entreno la suma y pierna suma una harina y
/// una proteína (más glucógeno y más reparación para el músculo más grande).
enum DayType {
  rest(-0.5, 0),
  training(0.5, 0),
  legs(1, 1);

  const DayType(this.harina, this.proteina);
  final double harina;
  final double proteina;

  int get kcalDelta =>
      (harina * FoodGroup.harina.kcal + proteina * FoodGroup.proteina.kcal)
          .round();
}

/// Porciones máximas de una comida para que el plato sea realista.
/// Crecen un poco en días de muchas calorías (personas grandes que suben).
///
/// Con 3 comidas al día cada plato puede ser un poco más grande
/// ([fewMeals]): no hay meriendas que repartan el día.
Portions mealCap(MealSlot slot, int dayKcal, {bool fewMeals = false}) {
  final tier = dayKcal < 2300 ? 0 : (dayKcal < 3000 ? 1 : 2);
  final extra = fewMeals ? 1.0 : 0.0;
  final isSnack = slot == MealSlot.snackAm || slot == MealSlot.snackPm;
  if (isSnack) {
    return Portions({
      FoodGroup.harina: 1.5 + const <double>[0, .5, 1][tier],
      FoodGroup.proteina: 4 + const <double>[0, .5, 1][tier],
      FoodGroup.grasa: 1,
    });
  }
  final breakfast = slot == MealSlot.breakfast;
  return Portions({
    FoodGroup.harina:
        (breakfast ? 2.0 : 3.0) + const <double>[0, 1, 1.5][tier] + extra / 2,
    FoodGroup.proteina:
        (breakfast ? 5.0 : 6.0) + const <double>[0, 1, 1][tier] + extra,
    FoodGroup.grasa: (tier == 0 ? 2 : 3) + extra,
  });
}

/// Porciones del día y su reparto por comida.
class DayPortions {
  final Portions total;
  final Map<MealSlot, Portions> meals;

  /// Calorías que no cupieron sin pasar los topes de cada plato.
  final int shortKcal;

  /// Con menos de 5 comidas y calorías sin cubrir, conviene sumar una.
  final bool suggestMoreMeals;

  const DayPortions(this.total, this.meals,
      {this.shortKcal = 0, this.suggestMoreMeals = false});
}

double _half(double v) => (v * 2).round() / 2;
double _floorHalf(double v) => (v * 2).floor() / 2;

/// Calcula las porciones del día a partir de calorías y macros
/// ([computeTargets]) y las reparte con el patrón de un plan de nutricionista:
/// desayuno harina + proteína + grasa (+ fruta); merienda AM fruta;
/// almuerzo y cena harinas + proteína + vegetal + grasa; merienda PM harina +
/// proteína + fruta. Ninguna comida pasa de [mealCap]: lo que no cabe se
/// mueve a otra comida, a fruta, proteína o grasa, y si aún sobra se informa
/// en [DayPortions.shortKcal].
///
/// Sin [day] (no se sabe qué rutina toca hoy) se usa el plan base.
DayPortions dayPortions(NutritionProfile p, {DayType? day}) {
  final t = computeTargets(p);
  final ref = referenceWeightKg(p);
  final goal = p.isMinor && p.goal == NutritionGoal.cut
      ? NutritionGoal.maintain
      : p.goal;

  final veg = goal == NutritionGoal.gain ? 3.0 : 2.0;
  const fruit = 2.0;
  const vegF = FoodGroup.vegetal, harF = FoodGroup.harina;
  const proF = FoodGroup.proteina, graF = FoodGroup.grasa;

  // Se resuelve junto: la proteína del día sale de carnes/huevo/lácteos más
  // la que traen harinas y vegetales; la grasa, de las carnes más la añadida;
  // las harinas completan las calorías.
  final slots = slotsFor(p.mealsPerDay);
  final hasPm = slots.contains(MealSlot.snackPm);
  final hasAm = slots.contains(MealSlot.snackAm);
  // Topes y calorías se calculan sobre el plan base; el tipo de día se suma
  // al final, por encima de los topes (es poco: ½–1 porción).
  final dayKcal = t.kcal;
  final few = slots.length == 3;
  // Harinas que caben en el día sin pasar los topes de cada plato
  final harinaRoom =
      slots.fold(0.0, (a, s) => a + mealCap(s, dayKcal, fewMeals: few)[harF]);

  var harina = math.min(
      harinaRoom, math.max(3.0, (t.carbG - 15 * fruit - 5 * veg) / 15));
  var proteina = 4.0, grasa = 3.0;
  for (var i = 0; i < 4; i++) {
    proteina = math.max(
        4.0, (t.proteinG - harF.proteinG * harina - vegF.proteinG * veg) / 7);
    grasa = math.max(3.0, (t.fatG - 3 * proteina - harina) / 5);
    harina = math.min(
        harinaRoom,
        math.max(
            3.0,
            (t.kcal -
                    proF.kcal * proteina -
                    graF.kcal * grasa -
                    FoodGroup.fruta.kcal * fruit -
                    vegF.kcal * veg) /
                harF.kcal));
  }

  // Partes de cada grupo por comida (patrón de referencia con 4 comidas)
  final shares = <FoodGroup, Map<MealSlot, double>>{
    harF: {
      MealSlot.breakfast: 1,
      MealSlot.lunch: 2,
      if (hasPm) MealSlot.snackPm: 1,
      MealSlot.dinner: 1,
    },
    proF: {
      MealSlot.breakfast: 3,
      MealSlot.lunch: 5,
      if (hasPm) MealSlot.snackPm: 3,
      MealSlot.dinner: 5,
    },
    graF: {
      MealSlot.breakfast: 1,
      MealSlot.lunch: 1,
      MealSlot.dinner: 1,
    },
    vegF: {MealSlot.lunch: 1, MealSlot.dinner: 1},
  };
  final totals = {
    harF: _half(harina),
    proF: _half(proteina),
    graF: _half(grasa),
    vegF: veg,
  };

  final out = {for (final s in slots) s: <FoodGroup, double>{}};
  shares.forEach(
      (group, parts) => _distribute(totals[group]!, parts, group, out));

  double get(MealSlot s, FoodGroup g) => out[s]![g] ?? 0;
  void add(MealSlot s, FoodGroup g, double v) => out[s]![g] = get(s, g) + v;

  // Frutas: una con el desayuno (o en la merienda AM) y otra por la tarde
  // (merienda PM; con 3 comidas, en el almuerzo).
  final fruitAm = hasAm ? MealSlot.snackAm : MealSlot.breakfast;
  out[fruitAm]![FoodGroup.fruta] = 1;
  out[hasPm ? MealSlot.snackPm : MealSlot.lunch]![FoodGroup.fruta] = 1;

  // Topes: proteína por comida ≤ 0,5 g/kg de referencia (≈ 0,25–0,4 g/kg es
  // lo que se aprovecha por comida).
  final protPerMeal = _floorHalf(0.5 * ref / proF.proteinG + .5);
  double cap(MealSlot s, FoodGroup g) {
    final c = mealCap(s, dayKcal, fewMeals: few)[g];
    return g == proF ? math.min(c, protPerMeal) : c;
  }

  // Dónde puede ir lo que no cupo: harinas primero a las meriendas;
  // proteína primero al desayuno; grasa a las comidas principales y, al
  // final, a la merienda PM (maní o aguacate).
  List<MealSlot> targets(FoodGroup g) => switch (g) {
        FoodGroup.harina => [
            if (hasPm) MealSlot.snackPm,
            if (hasAm) MealSlot.snackAm,
            MealSlot.lunch,
            MealSlot.dinner,
            MealSlot.breakfast,
          ],
        FoodGroup.proteina => [
            MealSlot.breakfast,
            MealSlot.lunch,
            MealSlot.dinner,
            if (hasPm) MealSlot.snackPm,
            if (hasAm) MealSlot.snackAm,
          ],
        _ => [
            MealSlot.lunch,
            MealSlot.dinner,
            MealSlot.breakfast,
            if (hasPm) MealSlot.snackPm,
          ],
      };

  for (final g in [harF, proF, graF]) {
    var left = 0.0;
    for (final s in slots) {
      final over = get(s, g) - cap(s, g);
      if (over > 0) {
        add(s, g, -over);
        left += over;
      }
    }
    for (final s in targets(g)) {
      final room = cap(s, g) - get(s, g);
      if (left <= 0 || room <= 0) continue;
      final put = math.min(room, left);
      add(s, g, put);
      left -= put;
    }
  }

  // Calorías que faltan para el objetivo del día (harinas topadas o lo que
  // no cupo en otra comida).
  double kcalNow() => slots.fold(
      0.0,
      (a, s) =>
          a + FoodGroup.values.fold(0.0, (b, g) => b + get(s, g) * g.kcal));
  var pool = dayKcal - kcalNow();

  // Lo que no cupo: primero una fruta más (máx. 3 al día), luego harinas en
  // la merienda AM (con 5 comidas), grasas buenas (sin pasar del 35 % de las
  // calorías) y proteína (sin pasar de 2,2 g/kg de referencia).
  // La fruta extra va donde haya menos (máx. 2 por comida).
  final fruitSlots = [
    if (hasAm) MealSlot.snackAm,
    MealSlot.breakfast,
    if (hasPm) MealSlot.snackPm,
    if (!hasPm) MealSlot.lunch,
  ];
  void moreFruit(int upTo) {
    while (pool >= FoodGroup.fruta.kcal * .75 &&
        slots.fold(0.0, (a, s) => a + get(s, FoodGroup.fruta)) < upTo) {
      final s = fruitSlots.reduce(
          (a, b) => get(b, FoodGroup.fruta) < get(a, FoodGroup.fruta) ? b : a);
      if (get(s, FoodGroup.fruta) >= 2) break;
      add(s, FoodGroup.fruta, 1);
      pool -= FoodGroup.fruta.kcal;
    }
  }

  moreFruit(3);
  double protG() => slots.fold(
      0.0,
      (a, s) =>
          a +
          get(s, proF) * proF.proteinG +
          get(s, harF) * harF.proteinG +
          get(s, vegF) * vegF.proteinG);
  double fatG() => slots.fold(
      0.0,
      (a, s) =>
          a +
          get(s, graF) * graF.fatG +
          get(s, proF) * proF.fatG +
          get(s, harF) * harF.fatG);
  bool fits(FoodGroup g) => switch (g) {
        FoodGroup.proteina =>
          protG() + 3.5 <= 2.2 * ref && fatG() + 1.5 <= 0.35 * dayKcal / 9,
        FoodGroup.grasa => fatG() + 2.5 <= 0.35 * dayKcal / 9,
        _ => true,
      };
  for (final g in [harF, graF, proF]) {
    final where = g == harF ? [if (hasAm) MealSlot.snackAm] : targets(g);
    for (final s in where) {
      while (pool >= g.kcal * .25 && cap(s, g) - get(s, g) >= .5 && fits(g)) {
        add(s, g, .5);
        pool -= g.kcal / 2;
      }
    }
  }

  // Días de muchas calorías: una fruta más antes que agrandar platos.
  if (dayKcal >= 2300) moreFruit(4);

  // Tipo de día
  final afternoon = hasPm ? MealSlot.snackPm : MealSlot.dinner;
  switch (day) {
    case null:
      break;
    case DayType.rest:
      final s =
          get(MealSlot.dinner, harF) >= .5 ? MealSlot.dinner : MealSlot.lunch;
      add(s, harF, -.5);
    case DayType.training:
      add(hasPm ? MealSlot.snackPm : MealSlot.lunch, harF, .5);
    case DayType.legs:
      for (final s in [MealSlot.lunch, afternoon]) {
        add(s, harF, .5);
        add(s, proF, .5);
      }
  }

  final meals = {for (final s in slots) s: Portions(Map.of(out[s]!))};
  final total = Portions({
    for (final g in FoodGroup.values)
      g: meals.values.fold(0.0, (a, m) => a + m[g]),
  });
  final short = math.max(0, pool).round();
  return DayPortions(total, meals,
      shortKcal: short, suggestMoreMeals: short >= 80 && slots.length < 5);
}

/// Reparte [amount] en medias porciones según [parts], sin perder ni sobrar
/// (método del mayor residuo).
void _distribute(double amount, Map<MealSlot, double> parts, FoodGroup group,
    Map<MealSlot, Map<FoodGroup, double>> out) {
  final sum = parts.values.fold(0.0, (a, b) => a + b);
  final halves = (amount * 2).round();
  final exact = {
    for (final e in parts.entries) e.key: halves * e.value / sum,
  };
  final floor = {for (final e in exact.entries) e.key: e.value.floor()};
  var left = halves - floor.values.fold(0, (a, b) => a + b);
  final byRemainder = exact.keys.toList()
    ..sort((a, b) => (exact[b]! - floor[b]!).compareTo(exact[a]! - floor[a]!));
  for (final s in byRemainder) {
    if (left <= 0) break;
    floor[s] = floor[s]! + 1;
    left--;
  }
  for (final e in floor.entries) {
    out[e.key]![group] = e.value / 2;
  }
}
