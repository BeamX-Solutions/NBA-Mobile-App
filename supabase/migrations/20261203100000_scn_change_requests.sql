-- An approved member may ask to change their Supreme Court Number, and their
-- branch decides.
--
-- Until now the SCN was the member's to correct only while their signup was
-- pending or rejected. Once the branch approved them it was fixed, and only a
-- super administrator could change it, with no screen to do so. A member who
-- had mistyped it, and been approved anyway, was stuck with the wrong number
-- on every certificate.
--
-- Asked for by the branch on 3 December 2026, modelled on the NBA Anaocha
-- portal: the member edits it, subject to the branch's approval.
--
--   * A request names the new SCN and why. While it is pending the member's
--     SCN is unchanged; nothing they hold changes until the branch approves.
--   * One pending request at a time. The member may withdraw it.
--   * An administrator of the member's branch, or a super administrator,
--     approves or rejects it. A rejection carries a reason the member sees.
--     Nobody decides their own.
--   * Each request keeps the SCN it replaced, so the history of a member's
--     SCN is the list of their approved requests.
--
-- An approved change does not reach certificates already issued: each keeps
-- the SCN it was issued with (20261203100100_certificate_scn_snapshot), by
-- the branch's ruling of 4 December 2026. A certificate issued with a wrong
-- SCN is revoked on the lawyer's application.

-- ---------------------------------------------------------------------------
-- Table
-- ---------------------------------------------------------------------------

create table public.scn_change_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  -- The member's branch when they asked. Kept on the row so the branch's
  -- queue is a plain filter, and so RLS can scope it without a join.
  branch_id uuid references public.branches (id),
  current_scn text,
  requested_scn text not null check (length(trim(requested_scn)) > 0),
  reason text not null check (length(trim(reason)) > 0),
  status text not null default 'pending'
    check (status in ('pending', 'approved', 'rejected', 'withdrawn')),
  reviewed_by uuid references public.profiles (id),
  reviewed_at timestamptz,
  rejection_reason text,
  created_at timestamptz not null default now()
);

comment on table public.scn_change_requests is
  'A member''s request to change their SCN after approval. Written only through request_scn_change, withdraw_scn_change and review_scn_change.';

create unique index scn_change_requests_one_pending_idx
  on public.scn_change_requests (user_id)
  where status = 'pending';

create index scn_change_requests_branch_pending_idx
  on public.scn_change_requests (branch_id, created_at)
  where status = 'pending';

create index scn_change_requests_user_idx
  on public.scn_change_requests (user_id, created_at desc);

create trigger write_audit
  after insert or update or delete on public.scn_change_requests
  for each row execute function public.write_audit();

-- ---------------------------------------------------------------------------
-- Access: read your own, or your branch's; write only through the functions
-- ---------------------------------------------------------------------------

alter table public.scn_change_requests enable row level security;

create policy "Members read their own SCN change requests"
  on public.scn_change_requests for select
  to authenticated
  using ((select auth.uid()) = user_id);

create policy "Administrators read their branch's SCN change requests"
  on public.scn_change_requests for select
  to authenticated
  using (
    public.current_user_role() = 'super_admin'
    or (public.current_user_role() = 'branch_admin'
        and branch_id = public.current_user_branch())
  );

revoke all on table public.scn_change_requests from public, anon, authenticated;
grant select on table public.scn_change_requests to authenticated;
grant all on table public.scn_change_requests to service_role;

-- ---------------------------------------------------------------------------
-- protect_profile_columns
-- ---------------------------------------------------------------------------
--
-- Reproduced from 20260930100000 with one change: review_scn_change passes on
-- a transaction-local marker, as review_membership does, so that an approved
-- request can set the SCN of an approved member.

create or replace function public.protect_profile_columns()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if public.is_privileged_actor() then
    return new;
  end if;

  if coalesce(current_setting('app.deciding_membership', true), '') = 'on' then
    return new;
  end if;

  if coalesce(current_setting('app.changing_scn', true), '') = 'on'
     and new.role is not distinct from old.role
     and new.branch_id is not distinct from old.branch_id
     and new.id is not distinct from old.id then
    return new;
  end if;

  if new.role is distinct from old.role
     or new.branch_id is distinct from old.branch_id
     or new.id is distinct from old.id
     or (new.scn is distinct from old.scn and old.membership_status = 'approved') then
    raise exception 'role, branch and SCN can only be changed by an administrator'
      using errcode = '42501';
  end if;

  if new.membership_status is distinct from old.membership_status
     or new.membership_reviewed_by is distinct from old.membership_reviewed_by
     or new.membership_reviewed_at is distinct from old.membership_reviewed_at
     or new.membership_rejection_reason is distinct from old.membership_rejection_reason then
    raise exception 'membership is decided by your branch' using errcode = '42501';
  end if;

  return new;
end;
$$;

-- ---------------------------------------------------------------------------
-- scn_in_use: whether another profile already holds this SCN
-- ---------------------------------------------------------------------------
--
-- Case and surrounding space ignored, so "scn 123 " and "SCN 123" are one
-- number. The unique constraint on profiles.scn is exact, so this is the
-- check that catches the near-duplicate a mistype produces.

create or replace function public.scn_in_use(p_scn text, p_except uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.profiles
    where lower(trim(scn)) = lower(trim(p_scn))
      and id is distinct from p_except
  );
$$;

revoke execute on function public.scn_in_use(text, uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- request_scn_change
-- ---------------------------------------------------------------------------

create or replace function public.request_scn_change(p_scn text, p_reason text)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_actor uuid := auth.uid();
  v_profile public.profiles%rowtype;
  v_scn text := nullif(trim(p_scn), '');
  v_reason text := nullif(trim(p_reason), '');
  v_id uuid;
begin
  if v_actor is null then
    raise exception 'You must be signed in' using errcode = '42501';
  end if;

  select * into v_profile from public.profiles where id = v_actor for update;
  if not found then
    raise exception 'Profile not found' using errcode = 'P0002';
  end if;

  -- A member still awaiting approval, or turned down, corrects their SCN on
  -- their profile directly and resubmits; the branch sees it then.
  if v_profile.membership_status <> 'approved' then
    raise exception 'Correct your SCN on your profile and resubmit your membership request instead.'
      using errcode = 'P0001';
  end if;

  if v_profile.branch_id is null then
    raise exception 'You are not affiliated with a branch, so there is nobody to approve the change.'
      using errcode = 'P0001';
  end if;

  if v_scn is null then
    raise exception 'Enter the new SCN' using errcode = '23514';
  end if;

  if v_reason is null then
    raise exception 'Say why the SCN should change, so your branch can check it' using errcode = '23514';
  end if;

  if lower(v_scn) = lower(coalesce(trim(v_profile.scn), '')) then
    raise exception 'That is already your SCN' using errcode = '23514';
  end if;

  if public.scn_in_use(v_scn, v_actor) then
    raise exception 'That SCN is already registered to another account. Contact your branch.'
      using errcode = '23505';
  end if;

  if exists (
    select 1 from public.scn_change_requests
    where user_id = v_actor and status = 'pending'
  ) then
    raise exception 'You already have an SCN change awaiting your branch. Withdraw it first to make a different one.'
      using errcode = 'P0001';
  end if;

  insert into public.scn_change_requests (user_id, branch_id, current_scn, requested_scn, reason)
  values (v_actor, v_profile.branch_id, v_profile.scn, v_scn, v_reason)
  returning id into v_id;

  return v_id;
end;
$$;

revoke execute on function public.request_scn_change(text, text) from public, anon;
grant execute on function public.request_scn_change(text, text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- withdraw_scn_change
-- ---------------------------------------------------------------------------

create or replace function public.withdraw_scn_change()
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_actor uuid := auth.uid();
begin
  if v_actor is null then
    raise exception 'You must be signed in' using errcode = '42501';
  end if;

  update public.scn_change_requests
  set status = 'withdrawn'
  where user_id = v_actor and status = 'pending';

  if not found then
    raise exception 'You have no SCN change awaiting your branch' using errcode = 'P0002';
  end if;
end;
$$;

revoke execute on function public.withdraw_scn_change() from public, anon;
grant execute on function public.withdraw_scn_change() to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- review_scn_change
-- ---------------------------------------------------------------------------

create or replace function public.review_scn_change(
  p_request_id uuid,
  p_approve boolean,
  p_reason text default null
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_actor uuid := auth.uid();
  v_role public.user_role := public.current_user_role();
  v_request public.scn_change_requests%rowtype;
  v_member public.profiles%rowtype;
begin
  if v_actor is null then
    raise exception 'You must be signed in' using errcode = '42501';
  end if;

  select * into v_request from public.scn_change_requests where id = p_request_id for update;
  if not found then
    raise exception 'That request could not be found' using errcode = 'P0002';
  end if;

  select * into v_member from public.profiles where id = v_request.user_id for update;

  -- The member's branch now, not when they asked: a member who has since
  -- moved branch is the new branch's to decide.
  if not (v_role = 'super_admin'
          or (v_role = 'branch_admin' and v_member.branch_id = public.current_user_branch())) then
    raise exception 'Only an administrator of their branch can decide this' using errcode = '42501';
  end if;

  if v_request.user_id = v_actor then
    raise exception 'You cannot decide your own SCN change' using errcode = '42501';
  end if;

  if v_request.status <> 'pending' then
    raise exception 'This request has already been decided or withdrawn' using errcode = 'P0001';
  end if;

  if not p_approve and nullif(trim(p_reason), '') is null then
    raise exception 'A reason is required when rejecting, so they know why'
      using errcode = '23514';
  end if;

  if p_approve then
    -- Checked again: somebody may have registered with this SCN since.
    if public.scn_in_use(v_request.requested_scn, v_request.user_id) then
      raise exception 'That SCN is now registered to another account, so it cannot be given to this one.'
        using errcode = '23505';
    end if;

    perform set_config('app.changing_scn', 'on', true);
    update public.profiles set scn = v_request.requested_scn where id = v_request.user_id;
    perform set_config('app.changing_scn', 'off', true);
  end if;

  update public.scn_change_requests
  set status = case when p_approve then 'approved' else 'rejected' end,
      reviewed_by = v_actor,
      reviewed_at = now(),
      rejection_reason = case when p_approve then null else trim(p_reason) end
  where id = p_request_id;
end;
$$;

revoke execute on function public.review_scn_change(uuid, boolean, text) from public, anon;
grant execute on function public.review_scn_change(uuid, boolean, text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Notifications: the member is told the decision
-- ---------------------------------------------------------------------------

alter table public.notifications drop constraint notifications_kind_check;
alter table public.notifications add constraint notifications_kind_check check (kind in (
  'membership_approved',
  'membership_rejected',
  'payment_rejected',
  'certificate_issued',
  'share_paid',
  'certificate_revoked',
  'certificate_restored',
  'free_trial_started',
  'free_trial_ending',
  'free_trial_last_day',
  'scn_change_approved',
  'scn_change_rejected'
));

create or replace function public.notify_scn_change_decided()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if new.status = 'approved' then
    perform public.notify(
      new.user_id,
      'scn_change_approved',
      'SCN updated',
      'Your branch approved the change. Your Supreme Court Number is now ' || new.requested_scn || '.',
      '/profile/edit'
    );
  elsif new.status = 'rejected' then
    perform public.notify(
      new.user_id,
      'scn_change_rejected',
      'SCN change not approved',
      coalesce(nullif(trim(new.rejection_reason), ''), 'Your branch did not approve the change.'),
      '/profile/edit'
    );
  end if;
  return new;
end;
$$;

create trigger notify_scn_change_decided
  after update of status on public.scn_change_requests
  for each row
  when (old.status is distinct from new.status)
  execute function public.notify_scn_change_decided();
