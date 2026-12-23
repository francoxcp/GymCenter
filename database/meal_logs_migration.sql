-- ============================================================
-- Comida: "Lo comí", racha e historial (meal_logs)
-- Idempotente: se puede ejecutar más de una vez.
-- Cada persona (socio, entrenador o dueño) solo ve y edita lo suyo.
-- ============================================================

CREATE TABLE IF NOT EXISTS public.meal_logs (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id      UUID NOT NULL DEFAULT auth.uid()
               REFERENCES auth.users(id) ON DELETE CASCADE,
  day          DATE NOT NULL,
  slot         TEXT NOT NULL
               CHECK (slot IN ('breakfast', 'snackAm', 'lunch', 'snackPm', 'dinner')),
  option_id    TEXT NOT NULL CHECK (char_length(option_id) <= 80),
  option_name  TEXT NOT NULL DEFAULT '' CHECK (char_length(option_name) <= 200),
  kcal         INTEGER NOT NULL DEFAULT 0 CHECK (kcal BETWEEN 0 AND 5000),
  protein_g    INTEGER NOT NULL DEFAULT 0 CHECK (protein_g BETWEEN 0 AND 500),
  eaten_at     TIMESTAMPTZ,
  updated_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT meal_logs_user_day_slot UNIQUE (user_id, day, slot)
);

-- El UNIQUE (user_id, day, slot) ya sirve de índice para leer por usuario y día.
DROP INDEX IF EXISTS public.idx_meal_logs_user_day;

ALTER TABLE public.meal_logs ENABLE ROW LEVEL SECURITY;

-- Solo las filas propias: nadie más (ni entrenador ni dueño) las ve.
DROP POLICY IF EXISTS "meal_logs_own" ON public.meal_logs;
CREATE POLICY "meal_logs_own"
  ON public.meal_logs
  FOR ALL
  TO authenticated
  USING ((SELECT auth.uid()) = user_id)
  WITH CHECK ((SELECT auth.uid()) = user_id);

-- Solo los usuarios con sesión, y solo lo necesario (sin TRUNCATE).
-- service_role tampoco: ninguna función del servidor necesita leer comidas.
REVOKE ALL ON public.meal_logs FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.meal_logs TO authenticated;
