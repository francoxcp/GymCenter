# Comida "Lo comí" — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:executing-plans. Steps use `- [ ]`.

**Goal:** Registrar lo comido, barra del día animada, racha, historial y pausa del ajuste sin adherencia.
**Architecture:** Lógica pura en `services/meal_log.dart` (modelo, racha, adherencia, historial), almacenamiento en `services/meal_log_store.dart` (Supabase + copia local + cola offline), UI en `nutrition_screen.dart` y `screens/meal_history_screen.dart`.
**Spec:** `docs/superpowers/specs/2026-12-23-comida-lo-comi-design.md`

## Global Constraints
- RLS solo propia; script idempotente; guía en el PR. Textos en español; un acento; sin emojis.
- `flutter analyze` 0 errores, `flutter test` verde, Playwright 390×844.

## Review Focus
1. Sin red al marcar: queda en cola y la UI refleja el cambio al instante.
2. Cambio de día con la app abierta: lo de ayer no aparece como de hoy.
3. Cambiar de 4 a 3 comidas: la racha cuenta con las comidas actuales del plan.
4. Elección cuyo plato hoy está excluido: no suma en el pie.
5. Dos registros del mismo día/comida (dos teléfonos): gana el más reciente (`updated_at`).

### Task 1: Modelo y lógica pura — `services/meal_log.dart`
- `class MealLog {DateTime day; MealSlot slot; String optionId, optionName; int kcal, proteinG; DateTime? eatenAt; DateTime updatedAt; toRow(); fromRow()}`
- `int mealStreak(List<MealLog> logs, int mealsPerDay, DateTime today)`
- `({int eaten, int expected, bool used}) adherence(List<MealLog>, int mealsPerDay, DateTime now, {int days = 14})`
- `List<DaySummary> history(List<MealLog>)` (`DaySummary {day, eaten, chosen, kcal, proteinG}`; kcal/proteína solo de lo comido)
- Tests: racha (hoy incompleto cuenta hasta ayer, hueco corta, 0), adherencia (sin registros used=false), historial ordenado y sumas, ida y vuelta toRow/fromRow, duplicado gana updatedAt.

### Task 2: SQL + `MealLogStore`
- `database/meal_logs_migration.sql` (spec). Revisión con agente supabase-reviewer.
- `MealLogStore.load(userId, now)` → `List<MealLog>` (remoto 60 días, mezcla con local por updatedAt; error → local); `today(...)`; `choose(userId, slot, ScaledOption?)`; `markEaten(userId, slot, bool)`. Local: SharedPreferences `meal_logs_$userId`.
- Tests con SharedPreferences mock (sin red: usa local).

### Task 3: Pantalla
- `NutritionPlanView` recibe `List<MealLog> todayLogs`, `int streak`, `onEaten(slot, bool)`, `onHistory`, `adherence`. Barra `_DayBar` con `TweenAnimationBuilder<int>`.
- Ajuste pausado por adherencia en `_load`; nota con el texto del spec.
- `MealHistoryScreen(logs, mealsPerDay)`.
- Tests de widget: "Lo comí" → "Comido" y la barra; "Día completo"; racha visible; historial; nota de pausa; elección excluida no suma.
