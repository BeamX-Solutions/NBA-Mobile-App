-- A certificate keeps the SCN it was issued with.
--
-- Until now a certificate had no SCN of its own: the certificate screen, the
-- console and the public verification page all read the practitioner's
-- current SCN from their profile. That did not matter while an approved
-- member's SCN could not change. 20261203100000 lets it change, with the
-- branch's approval, and the branch ruled on 4 December 2026 that a change
-- must not reach documents already issued:
--
--   "If the error of SCN is in a document before the correction was made,
--    nothing can be done about the previous one. We can only revoke such
--    document on the application of such lawyer."
--
-- So the SCN is copied onto the certificate when it is issued, and nothing
-- changes it afterwards. A correction approved before issue still reaches
-- the certificate, since the copy is taken at issue, not when the invoice is
-- drawn. A certificate issued with a wrong SCN is revoked, on the lawyer's
-- application, through the revocation that already exists.

alter table public.certificates add column scn text;

comment on column public.certificates.scn is
  'The practitioner''s SCN when the certificate was issued. Set on insert; never changed, even when their profile SCN is later corrected.';

-- Every certificate so far was issued under its practitioner's current SCN:
-- an approved member could not change it until 20261203100000, and only an
-- approved member can hold a certificate.
update public.certificates c
set scn = p.scn
from public.transactions t
join public.profiles p on p.id = t.user_id
where t.id = c.transaction_id;

-- ---------------------------------------------------------------------------
-- Taken at issue, whoever inserts the row
-- ---------------------------------------------------------------------------

create or replace function public.stamp_certificate_scn()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  select p.scn into new.scn
  from public.transactions t
  join public.profiles p on p.id = t.user_id
  where t.id = new.transaction_id;
  return new;
end;
$$;

create trigger stamp_certificate_scn
  before insert on public.certificates
  for each row execute function public.stamp_certificate_scn();

-- ---------------------------------------------------------------------------
-- And kept
-- ---------------------------------------------------------------------------
--
-- Only the server or a direct database role may change it, for a repair made
-- by hand. A super administrator may not: the ruling is that an issued
-- certificate is revoked, not edited.

create or replace function public.keep_certificate_scn()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if new.scn is distinct from old.scn and not public.is_service_actor() then
    raise exception 'A certificate keeps the SCN it was issued with. Revoke it instead.'
      using errcode = '42501';
  end if;
  return new;
end;
$$;

create trigger keep_certificate_scn
  before update of scn on public.certificates
  for each row execute function public.keep_certificate_scn();

-- ---------------------------------------------------------------------------
-- verify_rbin, reproduced from 20261120100000 with the SCN read from the
-- certificate rather than the profile. Same signature, so replaced in place;
-- verify_bain, which wraps it, follows.
-- ---------------------------------------------------------------------------

create or replace function public.verify_rbin(p_rbin text)
returns table (
  found boolean, rbin text, practitioner_name text, scn text, document_type text,
  branch_name text, issued_at timestamptz, certificate_number text,
  revoked boolean, revocation_reason text, is_demo boolean
)
language sql
stable
security definer
set search_path = public
as $$
  select
    true as found,
    t.rbin,
    p.full_name as practitioner_name,
    c.scn,
    t.document_type::text,
    b.name as branch_name,
    c.issued_at,
    c.certificate_number,
    c.revoked_at is not null as revoked,
    c.revocation_reason,
    b.is_demo
  from public.transactions t
  join public.profiles p on p.id = t.user_id
  join public.branches b on b.id = t.branch_id
  join public.certificates c on c.transaction_id = t.id
  where t.rbin = upper(trim(p_rbin))
    and t.status = 'verified';
$$;

grant execute on function public.verify_rbin(text) to anon, authenticated, service_role;
