import 'dart:math' as math;

import '../data/foods.dart';
import '../data/meal_catalog.dart';
import '../models/nutrition_profile.dart';
import 'portions.dart';

export '../data/meal_catalog.dart';

/// Un alimento con su cantidad y cómo decirla en casa.
class ScaledItem {
  final Food food;
  final double grams;
  final String label;
  const ScaledItem(this.food, this.grams, this.label);
}

/// Un plato con las cantidades de esta persona en esta comida.
class ScaledOption {
  final MealOption option;
  final List<ScaledItem> items;
  final int kcal;
  final int proteinG;
  final int priceCrc;
  const ScaledOption(
      this.option, this.items, this.kcal, this.proteinG, this.priceCrc);
}

bool _isSnack(MealSlot s) => s == MealSlot.snackAm || s == MealSlot.snackPm;

/// Platos de un tiempo de comida sin lo que el socio no come.
///
/// Con [target], la merienda AM que lleva harina o proteína usa las meriendas
/// de la tarde (la fruta sola no alcanza), y se ocultan los platos que no
/// caben en los topes por alimento mientras queden al menos 3.
List<MealOption> optionsFor(MealSlot slot, Set<String> avoid,
    {MealTarget? target}) {
  final pz = target?.portions;
  final asSnack = slot == MealSlot.snackAm &&
      pz != null &&
      pz[FoodGroup.harina] + pz[FoodGroup.proteina] > 0;
  final from = asSnack ? MealSlot.snackPm : slot;
  final all = [
    for (final o in kMealCatalog)
      if (o.slots.contains(from) && o.tags.intersection(avoid).isEmpty) o,
  ];
  if (target == null) return all;
  final fit = all.where((o) => fitsCaps(o, target)).toList();
  return fit.length >= 3 ? fit : all;
}

/// Alimento que se agrega si la comida pide un grupo que el plato no trae.
String? _defaultFood(FoodGroup g, MealSlot slot) => switch (g) {
      FoodGroup.grasa => _isSnack(slot) ? 'mani' : 'aceite',
      FoodGroup.vegetal => 'ensalada',
      FoodGroup.fruta => 'fruta',
      _ => null,
    };

/// Acompañamiento para lo que pasa del tope de un alimento (sin etiquetas de
/// exclusión, para no romper lo que el socio evita).
const _sides = <FoodGroup, Map<bool, List<String>>>{
  FoodGroup.harina: {
    true: ['arroz', 'papa', 'tortilla'], // almuerzo y cena
    false: ['pan', 'tortilla', 'galletas'], // desayuno y meriendas
  },
  FoodGroup.proteina: {
    true: ['pollo', 'jamon'],
    false: ['jamon', 'pollo'],
  },
  FoodGroup.grasa: {
    true: ['aguacate', 'aceite'],
    false: ['aguacate', 'mani'],
  },
};

List<(Food, double)> _parts(MealOption o, MealTarget t) {
  final pz = t.portions ?? const Portions({});
  final present = {for (final c in o.components) c.group};
  return [
    for (final c in o.components) (kFoods[c.foodId]!, pz[c.group] * c.share),
    for (final g in FoodGroup.values)
      if (!present.contains(g) && pz[g] > 0 && _defaultFood(g, t.slot) != null)
        (kFoods[_defaultFood(g, t.slot)]!, pz[g]),
  ];
}

/// ¿Cabe el plato [o] en las porciones de [t] sin pasar ningún tope?
bool fitsCaps(MealOption o, MealTarget t) {
  for (final (food, portions) in _parts(o, t)) {
    final max = food.maxGrams;
    if (max == null || portions <= 0) continue;
    if (_round(food, portions * food.portionGrams) > max + 1e-6) return false;
  }
  return true;
}

/// Cantidades del plato [o] para las porciones de [t]: cada alimento recibe
/// porciones del grupo × su parte × gramos por porción, en medidas caseras.
/// Ningún alimento pasa su tope: el resto va como acompañamiento.
ScaledOption scaleOption(MealOption o, MealTarget t) {
  final items = <ScaledItem>[];
  final excess = <FoodGroup, double>{};
  for (final (food, portions) in _parts(o, t)) {
    if (portions <= 0) continue;
    var g = _round(food, portions * food.portionGrams);
    final max = food.maxGrams;
    if (max != null && g > max + 1e-6) {
      excess[food.group] =
          (excess[food.group] ?? 0) + portions - max / food.portionGrams;
      g = max;
    }
    items.add(ScaledItem(food, g, _label(food, g)));
  }
  final main = t.slot == MealSlot.lunch || t.slot == MealSlot.dinner;
  excess.forEach((group, portions) {
    final used = {for (final it in items) it.food.id};
    final id = _sides[group]?[main]
        ?.firstWhere((id) => !used.contains(id), orElse: () => '');
    if (id == null || id.isEmpty || portions < .5) return;
    final side = kFoods[id]!;
    final g = math.min(_round(side, portions * side.portionGrams),
        side.maxGrams ?? double.infinity);
    items.add(ScaledItem(side, g, _label(side, g)));
  });
  double sum(double Function(Food) per100) =>
      items.fold(0.0, (a, it) => a + per100(it.food) * it.grams / 100);
  return ScaledOption(
    o,
    items,
    sum((f) => f.kcal100).round(),
    sum((f) => f.protein100).round(),
    items
        .fold<double>(0, (a, it) => a + it.grams / 1000 * it.food.priceCrcPerKg)
        .round(),
  );
}

/// Fracciones de taza admitidas (en doceavos): ¼ ⅓ ½ ⅔ ¾.
bool _niceTwelfth(int k) => k % 3 == 0 || k % 4 == 0;

/// ¿[grams] es una medida casera válida para [f]? Tercios y cuartos en
/// medidas grandes (taza, plátano), medias unidades en las pequeñas
/// (huevo, tortilla) y gramos de 10 sin medida.
bool isHouseholdMeasure(Food f, double grams) {
  final unit = f.unitGrams;
  if (unit == null) return grams > 0 && (grams % 10).abs() < 1e-6;
  final units = grams / unit;
  if (unit >= 100) {
    final k = units * 12;
    return (k - k.round()).abs() < 1e-6 &&
        k.round() > 0 &&
        _niceTwelfth(k.round());
  }
  final h = units * 2;
  return (h - h.round()).abs() < 1e-6 && h.round() > 0;
}

/// Lleva [grams] a la medida casera más cercana.
double _round(Food f, double grams) {
  final unit = f.unitGrams;
  if (unit == null) return math.max(10, (grams / 10).round() * 10).toDouble();
  final units = grams / unit;
  if (unit >= 100) {
    var best = 3; // ¼ como mínimo
    for (var k = 3; k <= 12 * 20; k++) {
      if (!_niceTwelfth(k)) continue;
      if ((k / 12 - units).abs() < (best / 12 - units).abs()) best = k;
    }
    return best / 12 * unit;
  }
  return math.max(1, (units * 2).round()) / 2 * unit;
}

String _label(Food f, double grams) {
  final unit = f.unitGrams;
  if (unit == null) return '${grams.round()} g de ${f.name}';
  final units = grams / unit;
  final whole = units.floor();
  final frac = switch (((units - whole) * 12).round()) {
    3 => '¼',
    4 => '⅓',
    6 => '½',
    8 => '⅔',
    9 => '¾',
    _ => '',
  };
  final qty = whole == 0 ? frac : '$whole$frac';
  return '$qty ${units > 1 ? f.unitPlural : f.unit}';
}
