-- SMART-POS 1.2.3: remove the obsolete shift workflow completely.
-- Sales documents, document lines, stock movements and payments are retained.
-- Shift records and shift-only columns are intentionally discarded.
begin;

drop function if exists public.close_shift(uuid, numeric, text);
drop function if exists public.shift_summary(uuid);
drop function if exists public.open_shift(numeric);
alter table if exists public.docs drop column if exists shift_id;
alter table if exists public.payments drop column if exists shift_id;
drop table if exists public.shifts;

insert into public.settings(key, value)
values ('schema_version', '"1.2.3"'::jsonb)
on conflict (key) do update set value = excluded.value;

notify pgrst, 'reload schema';
commit;
