-- SMART-POS DB patch 1.1.8
-- Fix: authenticated inserts that invoke trg_auto_codes() need USAGE on party_seq.
-- Keep grants limited to the sequence used to generate customer/supplier codes.

begin;

grant usage, select on sequence public.party_seq to authenticated;

insert into public.settings(key, value)
values ('schema_version', '"1.1.8"'::jsonb)
on conflict (key) do update set value = excluded.value;

notify pgrst, 'reload schema';
commit;
