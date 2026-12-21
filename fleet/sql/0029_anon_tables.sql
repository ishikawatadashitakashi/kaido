-- Round 31: the public (anon) key gets no table rights at all. Supabase grants them by default;
-- row security already kept anon out, this removes the door too. The customer page (eta.html)
-- only calls job_eta and rate_by_token, which stay open. Safe to run more than once.
revoke all on all tables in schema public from anon;
revoke all on all sequences in schema public from anon;
alter default privileges in schema public revoke all on tables from anon;
alter default privileges in schema public revoke all on sequences from anon;
-- PostGIS owns spatial_ref_sys; give it back read-only (public reference data, no rows of ours).
grant select on spatial_ref_sys to anon;
