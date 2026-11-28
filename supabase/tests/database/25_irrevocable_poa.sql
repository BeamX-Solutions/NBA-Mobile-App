-- The Irrevocable Power of Attorney at Scale 4A, alone and combined with its
-- deed (20261128110000, 20261128110100), while the ordinary Power of Attorney
-- stays outside the scale.

begin;

create extension if not exists pgtap with schema extensions;

select plan(12);

-- Fixtures here hold the subscriptions they need; the free first month
-- (23_free_trial.sql) would add another on approval.
alter table public.profiles disable trigger grant_free_trial;

create function pg_temp.impersonate(uid uuid, jwt_role text default 'authenticated')
returns void
language plpgsql
as $$
begin
  perform set_config('role', 'postgres', true);
  perform set_config('request.jwt.claims', json_build_object('sub', uid, 'role', jwt_role)::text, true);
  perform set_config('role', jwt_role, true);
end;
$$;

-- ---------------------------------------------------------------------------
-- Pricing: exactly a Deed of Assignment's, one fee each
-- ---------------------------------------------------------------------------

select results_eq(
  $$ select d::text, public.professional_fee_for(d, v) = public.professional_fee_for('deed_of_assignment', v)
     from unnest(array['irrevocable_power_of_attorney', 'deed_of_assignment_ipoa',
                       'deed_of_transfer_ipoa', 'deed_of_conveyance_ipoa']::public.document_type[]) d,
          unnest(array[100000000, 5000000000, 6000000000, 15000000000]::bigint[]) v
     where v = 15000000000 $$,
  $$ values ('irrevocable_power_of_attorney'::text, true), ('deed_of_assignment_ipoa', true),
            ('deed_of_transfer_ipoa', true), ('deed_of_conveyance_ipoa', true) $$,
  'each is priced at Scale 4A, as a Deed of Assignment'
);

select is(public.professional_fee_for('irrevocable_power_of_attorney', 6000000000), 550000000::bigint,
  '₦60m is ₦5,000,000 plus 5% of ₦10m, through the 4A bands');

select is(public.professional_fee_for('deed_of_assignment_ipoa', 6000000000), 550000000::bigint,
  'a combined document carries one fee, not a deed''s plus a power''s');

select throws_ok(
  $$ select public.professional_fee_for('power_of_attorney', 100000000) $$,
  '22023', null,
  'the ordinary Power of Attorney still has no scale fee'
);

select results_eq(
  $$ select public.document_type_code(d) from unnest(array['irrevocable_power_of_attorney',
       'deed_of_assignment_ipoa', 'deed_of_transfer_ipoa', 'deed_of_conveyance_ipoa',
       'power_of_attorney']::public.document_type[]) d $$,
  $$ values ('IPA'::text), ('DAI'), ('DTI'), ('DCI'), ('POA') $$,
  'each has its own code for the invoice reference'
);

select results_eq(
  $$ select public.assistant_document_label(d) from unnest(array['deed_of_assignment_ipoa',
       'irrevocable_power_of_attorney', 'power_of_attorney', 'deed_of_assignment']::public.document_type[]) d $$,
  $$ values ('Deed of Assignment/Irrevocable Power of Attorney'::text),
            ('Irrevocable Power of Attorney'), ('Power of Attorney'), ('Deed Of Assignment') $$,
  'the assistant names them as the apps do'
);

-- ---------------------------------------------------------------------------
-- Drawing invoices
-- ---------------------------------------------------------------------------

insert into public.branches
  (id, name, branch_code, state, short_code, account_name, account_number, bank_name,
   activation_status, activated_at) values
  ('1b200000-0000-0000-0000-0000000000aa', 'Irrevocable Branch', 'IRB', 'Anambra', 'IR',
   'IR Account', '0123456789', 'Test Bank', 'active', now());

insert into auth.users (id, email, raw_user_meta_data) values
  ('2b200000-0000-0000-0000-0000000000a1', 'ipoa.member@example.com',
   '{"full_name": "Ipoa Member", "scn": "IRB0001", "branch_code": "IRB"}'::jsonb);

update public.profiles
set membership_status = 'approved', bank_account_name = 'Ipoa Member',
    bank_account_number = '0123456789', bank_name = 'Test Bank'
where id = '2b200000-0000-0000-0000-0000000000a1';

insert into public.subscriptions (user_id, plan, rate_type, amount, starts_at, expires_at, status)
values ('2b200000-0000-0000-0000-0000000000a1', 'yearly', 'standard', 30000000, now(),
        now() + interval '1 year', 'active');

select pg_temp.impersonate('2b200000-0000-0000-0000-0000000000a1');

create function pg_temp.draw(p_type public.document_type, p_amount bigint)
returns text
language sql
as $$
  select invoice_number from public.create_transaction(
    p_type, p_amount, public.professional_fee_for(p_type, p_amount),
    public.branch_fee_for(public.professional_fee_for(p_type, p_amount)),
    'Donor to Donee', '{}'::jsonb, 'Plot 9, Awka');
$$;

select matches(pg_temp.draw('irrevocable_power_of_attorney', 6000000000), '^TXN-IR-\d{5}-IPA$',
  'an Irrevocable Power of Attorney is invoiced at its scale fee');
select matches(pg_temp.draw('deed_of_assignment_ipoa', 6000000000), '^TXN-IR-\d{5}-DAI$',
  'so is a Deed of Assignment/Irrevocable Power of Attorney');
select matches(pg_temp.draw('deed_of_transfer_ipoa', 6000000000), '^TXN-IR-\d{5}-DTI$',
  'and a Deed of Transfer/Irrevocable Power of Attorney');
select matches(pg_temp.draw('deed_of_conveyance_ipoa', 6000000000), '^TXN-IR-\d{5}-DCI$',
  'and a Deed of Conveyance/Irrevocable Power of Attorney');

select is(
  (select count(*)::int from public.transactions
   where user_id = '2b200000-0000-0000-0000-0000000000a1' and amount_payable = 550000000),
  4,
  'each drawn for one 4A fee on the consideration'
);

select throws_ok(
  $$ select * from public.create_transaction('irrevocable_power_of_attorney', 6000000000, 1000,
       public.branch_fee_for(1000), 'Donor to Donee', '{}'::jsonb, 'Plot 9, Awka') $$,
  '23514',
  'The fee does not match Scale 4 for this amount. Recalculate and try again.',
  'and, like any scale document, cannot name its own fee'
);

select * from finish();

rollback;
