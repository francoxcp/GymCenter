# Comida adaptativa — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Platos moderados con topes, ritmo por meta, ajuste automático por progreso y porciones según tipo de día (descanso / entreno / pierna).

**Architecture:** Todo el cálculo sigue siendo Dart puro en `lib/features/nutrition/services/` (probado sin red). La pantalla `nutrition_screen.dart` solo carga datos (rutina de hoy, pesos, ajuste guardado) y los pasa a funciones puras. El ajuste se guarda en `NutritionPrefs` (SharedPreferences). Sin cambios en Supabase.

**Tech Stack:** Flutter 3.35.x, provider, supabase_flutter, shared_preferences, flutter_test.

**Spec:** `docs/superpowers/specs/2026-12-22-comida-adaptativa-design.md`

## Global Constraints
- Sin SQL ni cambios de esquema; la rutina de hoy se lee con `user_workout_schedule.select('day_of_week, workouts(name, category)')`; `day_of_week` ISO 1=lunes…7=domingo (`DateTime.weekday`).
- Pisos sin cambio: `max(TMB×1,1, 1500 male / 1200 resto)` redondeado hacia arriba a 50. Menores: bajar → mantener, sin ajuste negativo por progreso.
- Ajuste por progreso: paso 100 kcal (150 si el desvío duplica el límite), cadencia ≥ 14 días, acumulado ∈ [−300, +300].
- Topes por comida (≤ 2 400 kcal/día): harinas D 2 · M 1½ · A/C 3; proteína D 5 · M 4 · A/C 6; grasa D 2 · M 1 · A/C 2. 2 400–3 200: +½ harina y +1 proteína en D/A/C, +½ proteína en M. > 3 200: +1 harina / +1 proteína.
- Proteína por comida además ≤ 0,5 g/kg de peso de referencia.
- Topes por alimento y plato (gramos cocidos/listos): arroz y pinto 1 taza · frijoles ¾ taza · pasta 1 taza · lentejas/garbanzos 1 taza · tortilla 2 · tortiricas 4 · galletas 1½ paquetito · pan 2 rebanadas · tortilla de harina 1½ · plátano ½ · papa 200 g · camote 180 g · yuca 150 g · avena 6 cdas · granola 40 g · huevos 3 · queso 90 g · carnes/pescado 200 g · atún 1½ lata · jamón 4 rebanadas · aguacate 3 cdas · aceite 2 cdtas · maní 2 cdas.
- Copia de UI en español, un solo color de acento (`AppColors` en `lib/core/`), sin emojis, sin precios ni marcas.
- `flutter analyze --no-fatal-infos` sin errores y `flutter test` en verde. Verificación visual Playwright 390×844.

## Review Focus
1. Registros de peso repetidos el mismo día, con `weight == null` o un salto absurdo (> 5 % en una semana): se ignoran duplicados (último del día), nulos y saltos > 5 %/semana; no se ajusta con < 2 puntos útiles. → test en Task 4.
2. Cambiar de meta o rehacer el cuestionario: el ajuste vuelve a 0 (`adjust_goal` distinto o perfil cambiado). → test en Task 4.
3. 3 comidas al día (sin merienda PM): el exceso por topes no tiene merienda a dónde ir; debe ir a fruta/lácteo/grasa y nunca romper topes. → incluido en invariantes de Task 2.
4. Rutina sin categoría, categoría en minúsculas o error de red: día de pierna por nombre "pierna" sin acentos/mayúsculas; error → entreno sin chip. → test en Task 5.
5. Exclusiones (sin lácteos + sin huevo, etc.) junto con topes: cada comida conserva ≥ 3 opciones. → invariante de Task 3.

---

### Task 1: Ritmo por meta y proteína por peso de referencia

**Files:** Modify `lib/features/nutrition/models/nutrition_profile.dart`, `lib/features/nutrition/services/nutrition_calculator.dart` · Test `test/services/nutrition_calculator_test.dart`

**Interfaces:**
- Produces: `NutritionProfile.kcalAdjust` (`int`, default 0, en constructor y `copyWith` si existe); `double referenceWeightKg(NutritionProfile p)` = `min(peso, 27 × (altura/100)²)`; `({double min, double max}) expectedWeeklyRatePct(NutritionGoal goal)`: cut (−1.0, −0.5), maintain (−0.25, 0.25), gain (0.15, 0.35).

- [ ] **Step 1: Tests que fallan** — `cut factor by BMI` (IMC 21 → kcal ≈ gasto×0,88; 25 → ×0,84; 30 → ×0,80, redondeado a 50); `gain is +6%` (+5 % menores); `protein uses reference weight` (mujer 100 kg 165 cm cut → 2,0 × 27 × 1,65² = 147 g); `kcalAdjust is added and respects floor` (+100 → +100; −300 en perfil que toca el piso → queda en el piso); `minor cut never gets negative adjust`.
- [ ] **Step 2:** `flutter test test/services/nutrition_calculator_test.dart` → FAIL.
- [ ] **Step 3:** Implementar en `computeTargets`: factor de meta por IMC, `+ p.kcalAdjust` antes del piso (en menores `max(adjust, 0)`), proteína `perKg × referenceWeightKg(p)` con tope 220; grasa `max(25 % kcal/9, 0,6 × ref)`.
- [ ] **Step 4:** Tests → PASS (ajustar tests viejos que fijaban −20 %/+10 % y comentarlo en el commit).
- [ ] **Step 5:** Commit `Comida: ritmo por meta y proteína por peso de referencia`.

### Task 2: Tipo de día y topes por comida en `dayPortions`

**Files:** Modify `lib/features/nutrition/services/portions.dart` · Test `test/services/portions_test.dart`

**Interfaces:**
- Consumes: Task 1 (`computeTargets`, `referenceWeightKg`).
- Produces: `enum DayType { rest, training, legs }`; `DayPortions dayPortions(NutritionProfile p, {DayType day = DayType.training})`; `DayPortions` gana `int shortKcal` (kcal que no cupieron, ≥ 0) y `bool suggestMoreMeals`; `Portions mealCap(MealSlot slot, int dayKcal)`.

- [ ] **Step 1: Tests que fallan**
  - `rest removes half harina from dinner`, `training adds half harina to snackPm (lunch if no snackPm)`, `legs adds 1 harina and 1 proteína split lunch/snackPm` (con 3 comidas: almuerzo y cena).
  - `mealCap tiers` con los valores de Global Constraints para 2 000, 2 800 y 3 400 kcal.
  - Invariante `no meal exceeds its cap`: 72 perfiles (sexo m/f × pesos 50,62,80,100 f / 65,78,95,120 m con alturas 155,160,165,165 / 170,175,180,180 × 3 metas × 3 actividades) × `mealsPerDay` 3/4/5 × 3 `DayType`.
  - Invariante `day kcal within −8 % / +5 %` de `computeTargets(p).kcal` (más el delta del tipo de día) y `shortKcal` refleja la diferencia; `suggestMoreMeals == true` cuando `shortKcal > 0` y `mealsPerDay < 5`.
- [ ] **Step 2:** Run → FAIL.
- [ ] **Step 3:** Implementar: calcular totales como hoy; aplicar delta del tipo de día; repartir; recortar cada comida a `mealCap`; mover el sobrante en este orden: (1) misma familia a meriendas con lugar, (2) proteína a comidas con lugar, (3) fruta hasta 3/día total, (4) grasa a meriendas hasta tope; lo restante → `shortKcal`.
- [ ] **Step 4:** Run → PASS.
- [ ] **Step 5:** Commit `Comida: topes por comida y tipo de día (descanso, entreno, pierna)`.

### Task 3: Topes por alimento y filtrado de recetas

**Files:** Modify `lib/features/nutrition/data/foods.dart`, `lib/features/nutrition/data/meal_catalog.dart`, `lib/features/nutrition/services/meal_scaler.dart` · Test `test/services/meal_catalog_test.dart`

**Interfaces:**
- Consumes: Task 2 (`DayPortions`, `MealTarget.portions`).
- Produces: `Food.maxGrams` (`double?`, valores de Global Constraints convertidos con `unitGrams`/`portionGrams` de cada alimento); `bool fitsCaps(MealOption o, MealTarget t)`; `List<MealOption> optionsFor(MealSlot slot, Set<String> avoid, {MealTarget? target})` — con `target`, devuelve solo las que caben si quedan ≥ 3, si no todas; `scaleOption` recorta al tope y agrega el exceso como `ScaledItem` del mismo grupo con otro alimento (harina → fruta en desayuno/merienda, arroz en almuerzo/cena; proteína → huevo o pollo según exclusiones; grasa → maní/aguacate).

- [ ] **Step 1: Tests que fallan** — `no scaled item exceeds maxGrams` y `every slot keeps >= 3 options` para los 72 perfiles × 3 tipos de día × cada `kAvoidOptions` individual y el par `{dairy, egg}`; `tortiricas never above 4` (caso: hombre 78 kg, subir, desayuno `tortiricas_huevo_jamon`); `casado keeps ⅓ taza de arroz for 62 kg cut` (no regresión).
- [ ] **Step 2:** Run → FAIL.
- [ ] **Step 3:** Implementar `maxGrams` en cada alimento con tope, `fitsCaps`, filtrado y exceso; ajustar recetas o agregar nuevas solo si un invariante lo exige.
- [ ] **Step 4:** Run `flutter test test/services/` → PASS.
- [ ] **Step 5:** Commit `Comida: topes por alimento y recetas que caben`.

### Task 4: Ajuste por progreso

**Files:** Create `lib/features/nutrition/services/progress_adjust.dart` · Modify `lib/features/nutrition/services/nutrition_prefs.dart` · Test `test/services/progress_adjust_test.dart`

**Interfaces:**
- Consumes: Task 1 (`expectedWeeklyRatePct`).
- Produces:
  - `double? weeklyRatePct(List<({DateTime date, double kg})> points, DateTime now)` — últimos 28 días, último registro por día, descarta saltos > 5 %/semana frente al punto anterior, `null` si < 2 puntos o < 10 días de rango; pendiente de regresión lineal / peso medio × 100 × 7.
  - `class AdjustState { final int kcal; final DateTime? at; final String goal; }` con `fromPrefs(Map)` / `toPrefs()` (claves `kcal_adjust`, `adjust_at` ISO, `adjust_goal`).
  - `({AdjustState state, int delta, double? rate}) nextAdjust({required AdjustState current, required NutritionGoal goal, required bool isMinor, required double? rate, required DateTime now})`.
  - `NutritionPrefs.saveAdjust(String userId, AdjustState s)` (fusiona con el mapa existente, no marca `_pending`).

- [ ] **Step 1: Tests que fallan** — `rate null with one point / 9 days span`; `duplicates same day keep last`; `ignores >5%/week jump`; `cut too slow → −100`; `cut far too slow (rate ≥ 0) → −150`; `cut too fast → +100`; `gain too slow → +100`; `maintain drift → ∓100`; `waits 14 days between changes`; `clamps to ±300`; `goal change resets to 0`; `minor never negative`; `in range → delta 0 and at updated`.
- [ ] **Step 2:** Run → FAIL.
- [ ] **Step 3:** Implementar.
- [ ] **Step 4:** Run → PASS.
- [ ] **Step 5:** Commit `Comida: ajuste automático por progreso`.

### Task 5: Pantalla — tipo de día, ajuste y avisos

**Files:** Modify `lib/features/nutrition/screens/nutrition_screen.dart` · Test `test/widgets/nutrition_screen_test.dart`

**Interfaces:**
- Consumes: Tasks 2–4.
- Produces: `Future<DayType> loadTodayDayType(String userId, DateTime now)` (error o sin fila hoy y con otras filas → `rest`; sin ninguna fila → `training`; categoría `Pierna` sin distinguir mayúsculas o nombre con "pierna" sin acentos → `legs`); `DayType dayTypeFrom({String? category, String? name, required bool hasWorkoutToday, required bool hasSchedule})` (puro, lo que realmente se prueba); `NutritionPlanView` gana `DayType day`, `int adjustDelta`, `double? weeklyRate`, `bool hasWeights`.

- [ ] **Step 1: Tests que fallan** — `dayTypeFrom` (Pierna, pierna, "Día de Piernas" sin categoría, Cardio, null sin rutina hoy, sin horario); widget: chip `Hoy: día de pierna · +1 harina +1 proteína`, `Hoy: día de entreno · +½ harina`, `Hoy: descanso · −½ harina`; aviso `Ajustamos tu plan: −100 kcal` con el ritmo y el rango (`Bajaste 0,2 % por semana; la meta es 0,5–1 %.`); sin pesos: `Registra tu peso cada semana en Progreso para afinar tu plan.`; con `shortKcal > 0` y < 5 comidas: `Con 5 comidas al día tu plan queda completo.`
- [ ] **Step 2:** Run → FAIL.
- [ ] **Step 3:** Implementar: `_load` obtiene `DayType`, puntos de peso de `BodyMeasurementProvider.measurements`, `AdjustState` de prefs → `nextAdjust` → guarda si cambió → `profile.copyWith(kcalAdjust:)`; chip y aviso con tokens de `lib/core/` (acento solo en el número del cambio).
- [ ] **Step 4:** Run `flutter test` completo → PASS; `flutter analyze --no-fatal-infos` → 0 errores.
- [ ] **Step 5:** Build web y verificación Playwright 390×844 de la pestaña Comida (chip, aviso, platos); captura revisada.
- [ ] **Step 6:** Commit `Comida: tipo de día y ajuste por progreso en la pantalla`, push, PR contra `main` (sin SQL; explicar que el ajuste vive en el dispositivo).
