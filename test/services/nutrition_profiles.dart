import 'package:gymlab/features/nutrition/models/nutrition_profile.dart';

/// 72 perfiles de la auditoría: 8 cuerpos × 3 metas × 3 actividades.
List<NutritionProfile> auditProfiles({int meals = 4}) => [
      for (final (sex, w, h) in const [
        ('female', 50.0, 155),
        ('female', 62.0, 160),
        ('female', 80.0, 165),
        ('female', 100.0, 165),
        ('male', 65.0, 170),
        ('male', 78.0, 175),
        ('male', 95.0, 180),
        ('male', 120.0, 180),
      ])
        for (final goal in NutritionGoal.values)
          for (final (act, days) in const [
            (ActivityLevel.sedentary, 3),
            (ActivityLevel.standing, 4),
            (ActivityLevel.physical, 5),
          ])
            NutritionProfile(
              weightKg: w,
              heightCm: h,
              age: 30,
              sex: sex,
              goal: goal,
              activity: act,
              trainingDays: days,
              mealsPerDay: meals,
            ),
    ];

String describe(NutritionProfile p) =>
    '${p.sex} ${p.weightKg.round()} kg ${p.goal.name} ${p.activity.name} '
    '${p.mealsPerDay} comidas';
