-- 0029: dive_bailout_carry.origin (#404). NULL = a row the diver added by hand
-- (every row before this migration). 'mix' = the diver's fill or order edit on
-- a row the app derives from a gas mix linked to a Bailout, Stage or Travel
-- cylinder; its
-- gas_mix is only a copy for older builds.
ALTER TABLE public.dive_bailout_carry ADD COLUMN IF NOT EXISTS origin text;

-- Explicit Data API grant (issue #76), restated for the table this touches.
grant select, insert, update, delete on table public.dive_bailout_carry to authenticated, service_role;

NOTIFY pgrst, 'reload schema';
