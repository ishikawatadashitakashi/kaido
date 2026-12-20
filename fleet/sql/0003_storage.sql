-- Kaidō Fleet: private photo storage (face photos at checks, odometer, receipts).
-- Files live under <company_id>/<folder>/<file>.jpg; only that company's members can read or write.
insert into storage.buckets (id, name, public) values ('fleet-photos', 'fleet-photos', false)
on conflict (id) do nothing;

create policy "fleet photos: company upload" on storage.objects for insert to authenticated
with check (bucket_id = 'fleet-photos' and (storage.foldername(name))[1] = public.my_company()::text);

create policy "fleet photos: company read" on storage.objects for select to authenticated
using (bucket_id = 'fleet-photos' and (storage.foldername(name))[1] = public.my_company()::text
       and (public.is_manager() or owner = auth.uid()));

-- Daily due-date alerts at 6:00 JST (21:00 UTC). Enable the pg_cron extension in the dashboard first.
-- select cron.schedule('fleet-due-dates', '0 21 * * *', $$select public.raise_due_date_alerts()$$);
