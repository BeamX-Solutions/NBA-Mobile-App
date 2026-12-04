-- A certificate keeps the SCN it was issued with.
--
-- Branch ruling, 4 December 2026: correcting a member's SCN does not reach
-- documents already issued. It does reach a transaction still in progress,
-- since the SCN is copied when the certificate is issued.

begin;

create extension if not exists pgtap with schema extensions;

select plan(7);

alter table public.profiles disable trigger grant_free_trial;

create function pg_temp.impersonate(uid uuid, jwt_role text default 'authenticated')
returns void
language plpgsql
as $$
begin
  perform set_config('role', 'postgres', true);
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', uid, 'role', jwt_role)::text,
    true
  );
  perform set_config('role', jwt_role, true);
end;
$$;

create function pg_temp.as_service()
returns void
language plpgsql
as $$
begin
  perform set_config('role', 'postgres', true);
  perform set_config('request.jwt.claims', '', true);
end;
$$;

-- ---------------------------------------------------------------------------
-- Fixtures: a branch, a practitioner, an administrator, a super administrator
-- ---------------------------------------------------------------------------

insert into public.branches
  (id, name, branch_code, state, short_code, account_name, activation_status, activated_at) values
  ('28000000-0000-0000-0000-00000000aaaa', 'Snapshot Branch', 'SNAP', 'Anambra', 'SN', 'SN Account',
   'active', now());

update public.branches set account_number = '0123456789', bank_name = 'Test Bank'
where id = '28000000-0000-0000-0000-00000000aaaa';

insert into auth.users (id, email, raw_user_meta_data) values
  ('28100000-0000-0000-0000-0000000000a1', 'snap.member@example.com',
   '{"full_name": "Snap Member", "scn": "SNAP/OLD/1", "branch_code": "SNAP"}'::jsonb),
  ('28100000-0000-0000-0000-0000000000a2', 'snap.admin@example.com',
   '{"full_name": "Snap Admin", "scn": "SNAP/ADM/1", "branch_code": "SNAP"}'::jsonb),
  ('28100000-0000-0000-0000-0000000000c1', 'snap.super@example.com',
   '{"full_name": "Snap Super", "scn": "SNAP/SUP/1", "branch_code": "SNAP"}'::jsonb);

update public.profiles
set membership_status = 'approved',
    bank_account_name = full_name, bank_account_number = '0123456789', bank_name = 'Test Bank'
where id::text like '28100000-%';

update public.profiles set role = 'branch_admin'
where id = '28100000-0000-0000-0000-0000000000a2';

update public.profiles set role = 'super_admin'
where id = '28100000-0000-0000-0000-0000000000c1';

insert into public.subscriptions (user_id, plan, rate_type, amount, starts_at, expires_at, status)
values ('28100000-0000-0000-0000-0000000000a1', 'yearly', 'standard',
        1400000, now(), now() + interval '1 year', 'active');

-- Two transactions, both submitted under the old SCN.
select pg_temp.impersonate('28100000-0000-0000-0000-0000000000a1');

create temporary table snap_first as
select * from public.create_transaction(
  'deed_of_assignment'::public.document_type, 2500000000, 250000000, 5000000,
  'Snap First A to Snap First B');

create temporary table snap_second as
select * from public.create_transaction(
  'deed_of_assignment'::public.document_type, 2500000000, 250000000, 5000000,
  'Snap Second A to Snap Second B');

update public.transactions
set proof_url = '28100000-0000-0000-0000-0000000000a1/' || id || '.pdf',
    status = 'pending_verification'
where id in ((select transaction_id from pg_temp.snap_first),
             (select transaction_id from pg_temp.snap_second));

-- The first is certified under the old SCN.
select pg_temp.impersonate('28100000-0000-0000-0000-0000000000a2');

create temporary table snap_first_issued as
select * from public.issue_rbin((select transaction_id from pg_temp.snap_first));

select is(
  (select scn from public.certificates
   where transaction_id = (select transaction_id from pg_temp.snap_first)),
  'SNAP/OLD/1',
  'a certificate is issued with the practitioner''s SCN'
);

-- The SCN is corrected, with the branch's approval.
select pg_temp.impersonate('28100000-0000-0000-0000-0000000000a1');
select public.request_scn_change('SNAP/NEW/1', 'Mistyped at registration');

select pg_temp.impersonate('28100000-0000-0000-0000-0000000000a2');
select public.review_scn_change(
  (select id from public.scn_change_requests
   where user_id = '28100000-0000-0000-0000-0000000000a1'), true);

-- ---------------------------------------------------------------------------
-- What was issued is unchanged; what is issued next carries the correction
-- ---------------------------------------------------------------------------

select is(
  (select scn from public.certificates
   where transaction_id = (select transaction_id from pg_temp.snap_first)),
  'SNAP/OLD/1',
  'the certificate already issued keeps the old SCN'
);

select is(
  (select scn from public.verify_rbin((select rbin from pg_temp.snap_first_issued))),
  'SNAP/OLD/1',
  'and so does its public verification'
);

create temporary table snap_second_issued as
select * from public.issue_rbin((select transaction_id from pg_temp.snap_second));

select is(
  (select scn from public.certificates
   where transaction_id = (select transaction_id from pg_temp.snap_second)),
  'SNAP/NEW/1',
  'a transaction in progress is certified with the corrected SCN'
);

select is(
  (select scn from public.verify_rbin((select rbin from pg_temp.snap_second_issued))),
  'SNAP/NEW/1',
  'and verifies with it'
);

-- ---------------------------------------------------------------------------
-- Nobody edits it afterwards, short of a repair by the server
-- ---------------------------------------------------------------------------

-- A super administrator's session, with the table privileges of the owner, so
-- that only the trigger stands in the way.
select set_config('role', 'postgres', true);
select set_config(
  'request.jwt.claims',
  json_build_object('sub', '28100000-0000-0000-0000-0000000000c1', 'role', 'authenticated')::text,
  true
);

select throws_ok(
  $$ update public.certificates set scn = 'SNAP/NEW/1'
     where transaction_id = (select transaction_id from pg_temp.snap_first) $$,
  '42501',
  'A certificate keeps the SCN it was issued with. Revoke it instead.',
  'a super administrator cannot change an issued certificate''s SCN'
);

select pg_temp.as_service();

select lives_ok(
  $$ update public.certificates set scn = 'SNAP/OLD/1'
     where transaction_id = (select transaction_id from pg_temp.snap_first) $$,
  'the server can, for a repair made by hand'
);

select * from finish();

rollback;
