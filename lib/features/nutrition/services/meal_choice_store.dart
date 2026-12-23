import '../models/nutrition_profile.dart';

/// Comida que abre la pantalla según la hora: la siguiente que existe en el
/// plan del socio.
MealSlot defaultSlot(DateTime now, List<MealSlot> slots) {
  final h = now.hour;
  final wanted = h < 10
      ? MealSlot.breakfast
      : h < 12
          ? MealSlot.snackAm
          : h < 15
              ? MealSlot.lunch
              : h < 18
                  ? MealSlot.snackPm
                  : MealSlot.dinner;
  for (final s in slots) {
    if (s.index >= wanted.index) return s;
  }
  return slots.last;
}
