-- 0031: scrubber_sessions.ended_date (#503). When the diver ended the pack, in
-- epoch milliseconds like started_date. NULL = still active, or ended by a
-- build from before this column (total_minutes is then set). The app adds up
-- the pack's dives between the two dates; total_minutes stays as the marker
-- and cached total that older builds read. Older builds ignore the column.
ALTER TABLE public.scrubber_sessions ADD COLUMN IF NOT EXISTS ended_date bigint;

-- Explicit Data API grant (issue #76), restated for the table this touches.
grant select, insert, update, delete on table public.scrubber_sessions to authenticated, service_role;

NOTIFY pgrst, 'reload schema';
