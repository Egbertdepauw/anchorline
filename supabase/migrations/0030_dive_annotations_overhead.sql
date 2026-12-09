-- 0030: dive_annotations.overhead (#417). The diver's per-dive "Overhead: exit
-- the way you came in" switch: 1 = on, 0 = off, NULL = never set (the app then
-- takes the value of the most recent earlier dive at the same site). User data
-- on top of the imported dive (principle 1); older builds ignore the column.
ALTER TABLE public.dive_annotations ADD COLUMN IF NOT EXISTS overhead integer;

-- Explicit Data API grant (issue #76), restated for the table this touches.
grant select, insert, update, delete on table public.dive_annotations to authenticated, service_role;

NOTIFY pgrst, 'reload schema';
