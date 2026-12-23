# Comida adaptativa: platos sensatos, ritmo por meta, ajuste por progreso y día de pierna

## Intención
La pestaña Comida da porciones (sistema de intercambios) y recetas escaladas. Una auditoría de
72 perfiles (50–120 kg, 3 metas, 3 actividades, 4 comidas) mostró platos no sostenibles: el
sobrante calórico cae entero en harinas y no hay tope por comida ni por alimento. Ejemplos de hoy:
1¾ tazas de arroz o 2¼ de pasta en un almuerzo, 7 tortiricas, 3½ paquetitos de galletas,
5 cucharadas de aguacate, 4½ huevos en un desayuno; 95 platos > 1 100 kcal y 121 > 75 g de
proteína. Además la proteína sale del peso total (100 kg → 200 g), el ritmo es fijo (−20 % / +10 %)
y el plan nunca reacciona al peso registrado.

Meta: que cada plato se vea como uno que daría una nutricionista (moderado, repetible), que el
ritmo dependa de la meta y de la persona, que el plan se ajuste solo con el progreso y que el día
de entreno (y en especial el de pierna) coma un poco más.

## Objetivos
1. **Topes**: ningún plato ni alimento pasa de una porción realista (tabla abajo).
2. **Proteína por peso de referencia**: con IMC > 27 se calcula sobre el peso a IMC 27.
3. **Ritmo por meta**: déficit y superávit moderados y escalonados (tabla abajo).
4. **Ajuste por progreso**: cada 14 días compara el ritmo real (registros de peso de Progreso)
   con el esperado y mueve ±100–150 kcal, con aviso visible y explicado.
5. **Tipo de día**: descanso, entreno y pierna, según la rutina asignada hoy.
   Pierna = un poco más de harinas **y** de proteína (pedido explícito del dueño).

## No objetivos
- Sin planes asignados ni editados por el entrenador (decisión previa del dueño).
- Sin precios, sin marcas, sin conteo de calorías por parte del usuario.
- Sin cambios de base de datos (ver "Persistencia").

## Anti-objetivos (fracaso aunque funcione)
- Saltos bruscos: más de 150 kcal por ajuste o más de ±300 kcal acumulados.
- Ajustar con datos pobres (un solo registro, o registros separados por < 10 días).
- Bajar de los pisos actuales (TMB × 1,1; 1 500 / 1 200 kcal) o hacer déficit en menores.
- Que la persona no entienda por qué cambió su plan.

## Reglas

### Ritmo (computeTargets)
| Meta | Regla | Ritmo semanal esperado |
|---|---|---|
| Bajar | IMC < 23: −12 % · 23–27: −16 % · ≥ 27: −20 % | −0,5 a −1 % del peso |
| Mantener | 0 % | ±0,25 % |
| Subir | +6 % (menores +5 %) | +0,15 a +0,35 % del peso |
Base: Helms 2014 (0,5–1 %/sem en definición); Sports Med Open 2023 (superávit > 5 % suma sobre
todo grasa). Menores: bajar sigue convirtiéndose en mantener.

### Proteína
`ref = min(peso, 27 × altura²)`; g/kg sobre `ref`: bajar 2,0 · mantener 1,6 · subir 1,8; tope 220 g.
Por comida ≤ 0,5 g/kg ref y ≤ 6 porciones de proteína (≈ 42 g).

### Topes por comida (porciones de intercambio)
| | Desayuno | Merienda | Almuerzo / Cena |
|---|---|---|---|
| Harinas | 2 | 1½ | 3 |
| Proteína | 5 | 4 | 6 |
| Grasa | 2 | 1 | 2 |
Tabla para días ≤ 2 400 kcal. Días de 2 400–3 200 kcal: +1 harina y +1 proteína en desayuno y
comidas principales (harinas solo +½), +½ proteína en meriendas; > 3 200 kcal: +1 harina / +1 proteína. Así una persona grande que sube
(≈ 3 500 kcal) recibe platos más grandes pero acotados, y se le sugiere pasar a 5 comidas.
Los números finos se ajustan en la implementación hasta cumplir los invariantes de "Pruebas".
**Harina reducida a pedido del dueño** (6 tortiricas era demasiado): las calorías que no caben en
harinas se cubren primero con proteína (hasta su tope), fruta, lácteo y grasas buenas (maní, aguacate).
Lo que no cabe se mueve, en este orden: a la merienda que tenga lugar; si no hay, se agrega
fruta (máx. 3/día) y lácteo/maní en meriendas; si aún sobra, el plan sugiere pasar a 5 comidas
(texto, sin forzarlo) y el día queda corto a lo sumo un 8 % (se informa en el pie).

### Topes por alimento (por plato)
arroz/pinto 1 taza · frijoles ¾ taza · pasta 1 taza · legumbres 1 taza · tortilla 2 ·
tortiricas 4 · galletas 1½ paquetito · pan 2 rebanadas · tortilla de harina 1½ · plátano ½ ·
papa 200 g · camote 180 g · yuca 150 g · avena 6 cdas · granola 40 g · huevos 3 · queso 90 g ·
carnes/pescado 200 g · atún 1½ lata · jamón 4 rebanadas · aguacate 3 cdas · aceite 2 cdtas · maní 2 cdas.
Una receta que no puede llevar el plato sin pasarse se oculta si quedan ≥ 3 opciones en esa comida;
si no, se muestra con el exceso como acompañamiento del mismo grupo ("+ 1 fruta", "+ ½ taza de arroz").

### Tipo de día
Rutina asignada hoy (`user_workout_schedule`, día ISO 1–7) → `Workout.category`:
- sin rutina → **descanso**: −½ harina (de la cena).
- con rutina → **entreno**: +½ harina (comida antes del entreno: merienda PM, si no almuerzo).
- categoría "Pierna" (sin distinguir mayúsculas; si no hay categoría, nombre que contenga "pierna")
  → **pierna**: +1 harina y +1 proteína (≈ +135 kcal, +7 g), repartidas almuerzo / merienda PM.
Chip visible arriba: "Hoy: día de pierna · +1 harina +1 proteína". Sin datos de rutina → se
asume entreno sin chip.

### Ajuste por progreso
- Datos: registros de peso de Progreso de los últimos 28 días; se necesitan ≥ 2 registros que
  abarquen ≥ 10 días. Ritmo = pendiente de regresión lineal (%/semana).
- Cada 14 días desde el último ajuste (o desde que hay datos suficientes):
  - Bajar: ritmo más lento que −0,5 % → −100 kcal; más rápido que −1 % → +100 kcal.
  - Subir: < +0,15 % → +100; > +0,35 % → −100.
  - Mantener: fuera de ±0,25 % → ∓100.
  - Desvío doble del límite → 150 en vez de 100.
- Acumulado limitado a ±300 kcal; nunca bajo los pisos. Cambiar de meta o de datos del
  cuestionario reinicia el ajuste a 0.
- El ajuste se aplica a harinas (y grasas si harinas llegan a tope) vía el cálculo de porciones.
- Aviso en la pantalla: "Ajustamos tu plan: −100 kcal (≈ 1 harina menos). Bajaste 0,2 % por
  semana; la meta es 0,5–1 %." Sin registros: "Registra tu peso cada semana en Progreso para
  afinar tu plan."

### Persistencia
Ajuste guardado en el dispositivo (`NutritionPrefs`, claves `kcal_adjust`, `adjust_at`,
`adjust_goal`). Elegido para no tocar la base; consecuencia aceptada: en otro dispositivo
empieza en 0 y se recalcula a los 14 días. Si luego se quiere sincronizar, será otro PR con SQL.

## Enfoques considerados
- **A — Solo platos sensatos** (topes, proteína de referencia, ritmo por meta). Rápido, pero el
  plan sigue fijo.
- **B — A + ajuste por progreso + tipo de día** (**elegido por el dueño**, más el extra de pierna):
  es lo único que adapta el plan a la persona real.
- C — Rediseño del recetario por plantillas de plato: más trabajo sin resolver el ajuste; descartado.

## Pruebas (invariantes en los 72 perfiles × 3 tipos de día)
Ningún plato supera topes por comida y por alimento; kcal del día dentro de −8 %/+5 % del objetivo
(o informado); cada comida conserva ≥ 3 opciones con cualquier exclusión; proteína dentro de
1,4–2,2 g/kg ref. Unitarias: ritmo por IMC, peso de referencia, regresión, reglas de ajuste
(límites, cadencia, reinicio, pisos, menores), tipo de día (pierna/entreno/descanso/sin datos).
Widget: chip de tipo de día y aviso de ajuste.

## Queda al constructor
Reparto exacto del exceso entre meriendas, textos finales de chips/avisos (respetando el diseño
GYMLAB: un acento, sin emojis), y retoques de recetas para cumplir los invariantes.

## Ajustes durante la implementación (calibrados con los 72 perfiles)
- Tramos de topes: < 2 300 kcal base; 2 300–3 000: +1 harina D/A/C y +½ en meriendas,
  +1 proteína, grasa 3; ≥ 3 000: +1½ harina D/A/C y +1 en meriendas. Con 3 comidas,
  cada plato admite +½ harina, +1 proteína y +1 grasa.
- Lo que no cabe se cubre con fruta (máx. 3; 4 desde 2 300 kcal; máx. 2 por comida),
  harina en la merienda AM (5 comidas), grasa (hasta 35 % de las kcal) y proteína
  (hasta 2,2 g/kg de referencia). Lo restante se informa y, con < 5 comidas, se sugiere sumar.
- Con 5 comidas y < 3 200 kcal el día siempre se completa (≥ 92 %). Con 3 comidas y
  muchas calorías puede quedar hasta 30 % corto: la pantalla sugiere 5 comidas.
- Tipo de día sobre el plan base: descanso −½ harina (−40 kcal), entreno +½ (+40),
  pierna +1 harina +1 proteína (+135); se suma por encima de los topes. Sin horario semanal:
  plan base sin chip.
- Merienda AM con harina o proteína usa los platos de merienda; la grasa de una merienda es maní.
