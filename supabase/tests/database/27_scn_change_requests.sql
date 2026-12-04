-- An approved member asks to change their SCN, and their branch decides.
--
-- The member cannot write their SCN or the request's outcome directly; only
-- an administrator of their branch, or a super administrator, can approve it,
-- and an approval is what changes the profile.

begin;

create extension if not exists pgtap with schema extensions;

select plan(23);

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

-- ---------------------------------------------------------------------------
-- Fixtures: two branches; in A an approved member, a pending member, a second
-- approved member and an administrator; an administrator of B; a super admin
-- ---------------------------------------------------------------------------

insert into public.branches
  (id, name, branch_code, state, short_code, account_name, activation_status, activated_at) values
  ('27000000-0000-0000-0000-0000000000aa', 'SCN Branch A', 'SCNA', 'Anambra', 'SA', 'SA Account',
   'active', now()),
  ('27000000-0000-0000-0000-0000000000bb', 'SCN Branch B', 'SCNB', 'Lagos', 'SB', 'SB Account',
   'active', now());

insert into auth.users (id, email, raw_user_meta_data) values
  ('27100000-0000-0000-0000-0000000000a1', 'scn.member@example.com',
   '{"full_name": "Scn Member", "scn": "SCN/TYPO/1", "branch_code": "SCNA"}'::jsonb),
  ('27100000-0000-0000-0000-0000000000a2', 'scn.pending@example.com',
   '{"full_name": "Scn Pending", "scn": "SCN/PEND/1", "branch_code": "SCNA"}'::jsonb),
  ('27100000-0000-0000-0000-0000000000a3', 'scn.other@example.com',
   '{"full_name": "Scn Other", "scn": "SCN/TAKEN/1", "branch_code": "SCNA"}'::jsonb),
  ('27100000-0000-0000-0000-0000000000a9', 'scn.admin.a@example.com',
   '{"full_name": "Scn Admin A", "scn": "SCN/ADMA/1", "branch_code": "SCNA"}'::jsonb),
  ('27100000-0000-0000-0000-0000000000b9', 'scn.admin.b@example.com',
   '{"full_name": "Scn Admin B", "scn": "SCN/ADMB/1", "branch_code": "SCNB"}'::jsonb),
  ('27100000-0000-0000-0000-0000000000c1', 'scn.super@example.com',
   '{"full_name": "Scn Super", "scn": "SCN/SUP/1", "branch_code": "SCNA"}'::jsonb);

update public.profiles set membership_status = 'approved'
where id in ('27100000-0000-0000-0000-0000000000a1',
             '27100000-0000-0000-0000-0000000000a3',
             '27100000-0000-0000-0000-0000000000a9',
             '27100000-0000-0000-0000-0000000000b9');

update public.profiles set role = 'branch_admin'
where id in ('27100000-0000-0000-0000-0000000000a9',
             '27100000-0000-0000-0000-0000000000b9');

update public.profiles set role = 'super_admin'
where id = '27100000-0000-0000-0000-0000000000c1';

-- ---------------------------------------------------------------------------
-- The member asks
-- ---------------------------------------------------------------------------

select pg_temp.impersonate('27100000-0000-0000-0000-0000000000a1');

select throws_ok(
  $$ update public.profiles set scn = 'SCN/FIXED/1'
     where id = '27100000-0000-0000-0000-0000000000a1' $$,
  '42501',
  'role, branch and SCN can only be changed by an administrator',
  'an approved member still cannot write their SCN directly'
);

select throws_ok(
  $$ select public.request_scn_change('SCN/FIXED/1', '   ') $$,
  '23514',
  null,
  'a request needs a reason'
);

select throws_ok(
  $$ select public.request_scn_change(' scn/typo/1 ', 'no change') $$,
  '23514',
  'That is already your SCN',
  'a request must change the SCN'
);

select throws_ok(
  $$ select public.request_scn_change('scn/taken/1', 'mine') $$,
  '23505',
  null,
  'nor take one another account holds, whatever its case'
);

select lives_ok(
  $$ select public.request_scn_change(' SCN/FIXED/1 ', 'Mistyped at registration') $$,
  'an approved member can ask for a change'
);

select results_eq(
  $$ select requested_scn, current_scn, status, branch_id from public.scn_change_requests
     where user_id = '27100000-0000-0000-0000-0000000000a1' $$,
  $$ values ('SCN/FIXED/1'::text, 'SCN/TYPO/1'::text, 'pending'::text,
             '27000000-0000-0000-0000-0000000000aa'::uuid) $$,
  'the request records the new SCN, trimmed, the old one and the branch'
);

-- A fixed id, so later assertions can name the request as somebody who
-- cannot see it.
select set_config('role', 'postgres', true);
update public.scn_change_requests set id = '27200000-0000-0000-0000-000000000001'
where user_id = '27100000-0000-0000-0000-0000000000a1';
select pg_temp.impersonate('27100000-0000-0000-0000-0000000000a1');

select is(
  (select scn from public.profiles where id = '27100000-0000-0000-0000-0000000000a1'),
  'SCN/TYPO/1',
  'and the SCN is unchanged while it waits'
);

select throws_ok(
  $$ select public.request_scn_change('SCN/OTHER/1', 'again') $$,
  'P0001',
  null,
  'one pending request at a time'
);

select throws_ok(
  $$ insert into public.scn_change_requests (user_id, requested_scn, reason)
     values ('27100000-0000-0000-0000-0000000000a1', 'X', 'y') $$,
  '42501',
  null,
  'nobody writes a request directly'
);

select throws_ok(
  $$ select public.review_scn_change(
       (select id from public.scn_change_requests
        where user_id = '27100000-0000-0000-0000-0000000000a1'), true) $$,
  '42501',
  null,
  'the member cannot approve their own'
);

-- A pending member corrects their SCN directly instead.
select pg_temp.impersonate('27100000-0000-0000-0000-0000000000a2');

select throws_ok(
  $$ select public.request_scn_change('SCN/PEND/2', 'typo') $$,
  'P0001',
  null,
  'a member not yet approved is sent to correct it on their profile'
);

-- ---------------------------------------------------------------------------
-- Visibility
-- ---------------------------------------------------------------------------

select pg_temp.impersonate('27100000-0000-0000-0000-0000000000a3');

select is(
  (select count(*)::int from public.scn_change_requests),
  0,
  'another member of the branch cannot see the request'
);

select pg_temp.impersonate('27100000-0000-0000-0000-0000000000b9');

select is(
  (select count(*)::int from public.scn_change_requests),
  0,
  'nor can another branch''s administrator'
);

select throws_ok(
  $$ select public.review_scn_change('27200000-0000-0000-0000-000000000001', true) $$,
  '42501',
  null,
  'who cannot decide it either'
);

-- ---------------------------------------------------------------------------
-- The branch decides
-- ---------------------------------------------------------------------------

select pg_temp.impersonate('27100000-0000-0000-0000-0000000000a9');

select is(
  (select count(*)::int from public.scn_change_requests where status = 'pending'),
  1,
  'the branch''s administrator sees it'
);

select throws_ok(
  $$ select public.review_scn_change(
       (select id from public.scn_change_requests
        where user_id = '27100000-0000-0000-0000-0000000000a1'), false, ' ') $$,
  '23514',
  null,
  'a rejection needs a reason'
);

select lives_ok(
  $$ select public.review_scn_change(
       (select id from public.scn_change_requests
        where user_id = '27100000-0000-0000-0000-0000000000a1'), false,
       'Our roll shows SCN/FIXED/2') $$,
  'the administrator can reject it'
);

select pg_temp.impersonate('27100000-0000-0000-0000-0000000000a1');

select results_eq(
  $$ select kind, body from public.notifications
     where user_id = '27100000-0000-0000-0000-0000000000a1' and kind like 'scn_change_%' $$,
  $$ values ('scn_change_rejected'::text, 'Our roll shows SCN/FIXED/2'::text) $$,
  'the member is told why'
);

-- Asks again, then withdraws, then asks a third time.
select lives_ok(
  $$ select public.request_scn_change('SCN/WRONG/2', 'try again') $$,
  'after a rejection the member can ask again'
);

select lives_ok(
  $$ select public.withdraw_scn_change() $$,
  'and withdraw it'
);

select public.request_scn_change('SCN/FIXED/2', 'Matches the branch roll');

select pg_temp.impersonate('27100000-0000-0000-0000-0000000000a9');

select lives_ok(
  $$ select public.review_scn_change(
       (select id from public.scn_change_requests
        where user_id = '27100000-0000-0000-0000-0000000000a1' and status = 'pending'), true) $$,
  'the administrator approves the new request'
);

select pg_temp.impersonate('27100000-0000-0000-0000-0000000000a1');

select is(
  (select scn from public.profiles where id = '27100000-0000-0000-0000-0000000000a1'),
  'SCN/FIXED/2',
  'and the approval changes the member''s SCN'
);

select results_eq(
  $$ select status from public.scn_change_requests
     where user_id = '27100000-0000-0000-0000-0000000000a1' order by created_at, status $$,
  $$ values ('approved'::text), ('rejected'::text), ('withdrawn'::text) $$,
  'with the history of every request kept'
);

select * from finish();

rollback;
