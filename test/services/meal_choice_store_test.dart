import 'package:flutter_test/flutter_test.dart';
import 'package:gymlab/features/nutrition/services/meal_choice_store.dart';
import 'package:gymlab/features/nutrition/services/nutrition_calculator.dart';

void main() {
  group('defaultSlot', () {
    test('3 comidas a las 11:00 → almuerzo', () {
      expect(
          defaultSlot(DateTime(2026, 11, 22, 11), slotsFor(3)), MealSlot.lunch);
    });
    test('5 comidas a las 11:00 → merienda de la mañana', () {
      expect(defaultSlot(DateTime(2026, 11, 22, 11), slotsFor(5)),
          MealSlot.snackAm);
    });
    test('7:00 → desayuno; 21:00 → cena', () {
      expect(defaultSlot(DateTime(2026, 11, 22, 7), slotsFor(4)),
          MealSlot.breakfast);
      expect(defaultSlot(DateTime(2026, 11, 22, 21), slotsFor(4)),
          MealSlot.dinner);
    });
    test('4 comidas a las 16:00 → merienda de la tarde', () {
      expect(defaultSlot(DateTime(2026, 11, 22, 16), slotsFor(4)),
          MealSlot.snackPm);
    });
  });
}
