# Comida: "Lo comí", barra del día, racha e historial

## Intención
Elegir no es comer. El socio (y también entrenador y dueño, que tienen la pestaña Comida)
marca lo que de verdad comió; la barra del día se llena con eso, se lleva una racha de días
cumplidos y un historial, y el ajuste por progreso no quita calorías a quien no sigue el plan.

## Decisiones del dueño
- Barra que se completa y totales que suben hasta el número final; **sin confeti**.
- Botón **"Lo comí"** por comida; racha de días cumplidos; el ajuste por progreso lo considera.
- Lo usan los 3 roles; **cada persona ve solo lo suyo** (nadie más: ni entrenador ni dueño).
- Queda un **historial** de lo comido.

## Diseño
**Tabla `meal_logs`** (script `database/meal_logs_migration.sql`, idempotente):
`id uuid pk`, `user_id uuid not null default auth.uid() → auth.users on delete cascade`,
`day date`, `slot text` (breakfast|snackAm|lunch|snackPm|dinner), `option_id text`,
`option_name text`, `kcal int`, `protein_g int`, `eaten_at timestamptz null`,
`updated_at timestamptz default now()`, `unique(user_id, day, slot)`, índice `(user_id, day desc)`.
RLS: una política `FOR ALL` con `(select auth.uid()) = user_id` en USING y WITH CHECK.
Nombre, kcal y proteína se guardan al elegir: el historial no cambia si cambia el plan.

**App**
- `MealLogStore` reemplaza `MealChoiceStore` (sin perder `defaultSlot`): lee los últimos 60 días de
  Supabase con copia en el dispositivo; escribe con `OfflineSyncQueue.upsert/delete` (sin red
  queda en cola). Elegir = upsert sin `eaten_at`; "Lo comí" = upsert con `eaten_at = now`;
  desmarcar = upsert con `eaten_at = null`; quitar elección = delete.
- Barra del pie: un tramo por comida; comido = acento lleno, elegido = acento tenue, falta = vacío.
  Texto "Tu día: 1 730 de 2 440 kcal · 78 g proteína" (kcal de lo comido + elegido); todo comido:
  "Día completo · 2 410 kcal · 129 g proteína". Los números animan hasta el valor nuevo (≈400 ms).
- Tarjeta elegida: botón "Lo comí" (pasa a "Comido" con check; tocar de nuevo desmarca).
- **Racha**: días seguidos con todas las comidas del plan marcadas; si hoy no está completo,
  cuenta hasta ayer. Se muestra en el encabezado de Comida ("RACHA · 5 días") — decisión mía:
  entrenador y dueño no tienen pestaña Progreso.
- **Historial** (botón en el encabezado de Comida): días con registros, del más reciente al más
  viejo: "Lun 21 dic · 3 de 4 comidas · 1 980 kcal · 120 g", y debajo lo comido; lo elegido sin
  marcar se ve atenuado.
- **Ajuste por progreso**: si en los últimos 14 días la persona usó "Lo comí" al menos una vez y
  marcó < 70 % de las comidas esperadas (14 × comidas del plan), no se ajusta y se avisa:
  "Marcaste 20 de 56 comidas en 2 semanas; primero sigamos el plan y luego ajustamos."
  Sin ningún registro, el ajuste funciona como antes.
- Corrige: el pie ya no cuenta elecciones que hoy no aplican (excluidas); el día empieza vacío.

## Enfoques
- **Tabla en Supabase con RLS propia (elegido)**: racha e historial en cualquier dispositivo.
- Solo en el dispositivo: se pierde al cambiar de teléfono y no sirve para el ajuste. Descartado.

## No objetivos
Sin vista para entrenador/dueño de lo que come otro; sin lista de compras ni "repetir mañana".
