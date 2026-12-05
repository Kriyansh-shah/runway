-- Hardening from the pre-launch audit (2026-12-04).
--
-- 1. Profiles only hold values the app can show: a name with something
--    visible in it and no control or text-direction characters, an emoji
--    with no letters or digits, and a flat list of no-delivery days.
--    Before, a squadmate could save a value that broke loading for the
--    whole squad.
-- 2. Removing someone from a squad also cancels the squad's invite codes,
--    so a removed member can't hand them out.
-- 3. A squad split can't put two people who blocked each other together.
-- 4. People in a split see it through an index lookup instead of a check
--    on every split in the database.
-- 5. You can report a squad you were removed from, and its owner.
-- 6. Blocking an account that doesn't exist does nothing, instead of an
--    error that shows whether it exists.
-- 7. Functions added to the private schema later aren't callable by
--    default.

alter table public.profiles
  add constraint profiles_first_name_visible check (
    first_name ~ '\S'
    and first_name !~ '[\x01-\x1F\x7F\u200B-\u200F\u202A-\u202E\u2066-\u2069]'
  ),
  add constraint profiles_emoji_not_text check (
    emoji !~ '[A-Za-z0-9[:space:][:cntrl:]]'
  ),
  add constraint profiles_no_delivery_days_flat check (
    case
      when cardinality(no_delivery_days) = 0 then true
      when array_ndims(no_delivery_days) = 1
        then array_position(no_delivery_days, null) is null
      else false
    end
  );

create or replace function public.remove_squad_member(squad uuid, person uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  me uuid := (select auth.uid());
begin
  if me is null then raise exception 'not_signed_in'; end if;
  if private.squad_owner(squad) is distinct from me then
    raise exception 'not_owner';
  end if;
  if person = me then raise exception 'bad_person'; end if;
  delete from public.squad_members m where m.squad_id = squad and m.user_id = person;
  if not found then raise exception 'not_in_squad'; end if;
  insert into public.squad_removals (squad_id, user_id, removed_by)
    values (squad, person, me)
    on conflict (squad_id, user_id) do update set removed_by = me, created_at = now();
  -- Codes they may have saved stop working; the app makes a new one.
  update public.squad_invites set revoked = true
    where squad_id = squad and not revoked;
end;
$$;

create or replace function public.block_user(person uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  me uuid := (select auth.uid());
begin
  if me is null then raise exception 'not_signed_in'; end if;
  if person is null or person = me then raise exception 'bad_person'; end if;
  if (select count(*) from public.blocks where blocker = me) >= 500 then
    raise exception 'too_many_blocks';
  end if;
  insert into public.blocks (blocker, blocked)
    select me, person
    where exists (select 1 from public.profiles where id = person)
    on conflict do nothing;
  delete from public.friendships
    where user_a = least(me, person) and user_b = greatest(me, person);
end;
$$;

create or replace function public.report(
  person uuid,
  squad uuid,
  reason text,
  details text
)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  me uuid := (select auth.uid());
begin
  if me is null then raise exception 'not_signed_in'; end if;
  if person is null and squad is null then raise exception 'bad_report'; end if;
  if person = me then raise exception 'bad_person'; end if;
  -- A squad you're in, or one you were removed from.
  if squad is not null and not private.is_squad_member(squad)
     and not exists (select 1 from public.squad_removals r
                     where r.squad_id = squad and r.user_id = me) then
    raise exception 'not_a_member';
  end if;
  -- Only people you know: a squadmate, friend, someone you've split
  -- with, someone you've blocked, or whoever removed you from a squad.
  if person is not null and not (
    private.are_friends(me, person)
    or private.shares_expense_with(person)
    or exists (select 1 from public.blocks b where b.blocker = me and b.blocked = person)
    or exists (select 1 from public.squad_removals r
               where r.user_id = me and r.removed_by = person)
  ) then
    raise exception 'bad_person';
  end if;
  if (select count(*) from public.reports r
      where r.reporter = me and r.created_at > now() - interval '1 day') >= 20 then
    raise exception 'too_many_reports';
  end if;
  insert into public.reports (reporter, reported, squad_id, reason, details)
    values (me, person, squad, reason, nullif(trim(coalesce(details, '')), ''));
end;
$$;

create or replace function public.add_shared_expense(
  squad uuid,
  description text,
  category text,
  total_cents int,
  paid_by uuid,
  split_kind text,
  shares jsonb
)
returns uuid
language plpgsql security definer set search_path = ''
as $$
#variable_conflict use_variable
declare
  me uuid := (select auth.uid());
  share jsonb;
  person uuid;
  amount int;
  people uuid[] := '{}';
  sum_cents bigint := 0;
  new_id uuid;
begin
  if me is null then raise exception 'not_signed_in'; end if;
  if (select count(*) from public.shared_expenses e
      where e.created_by = me and e.created_at > now() - interval '1 hour') >= 60 then
    raise exception 'too_many_splits';
  end if;
  if jsonb_typeof(shares) <> 'array' or jsonb_array_length(shares) < 2
     or jsonb_array_length(shares) > 20 then
    raise exception 'bad_shares';
  end if;
  for share in select * from jsonb_array_elements(shares) loop
    person := (share ->> 'user_id')::uuid;
    amount := (share ->> 'share_cents')::int;
    if person is null or amount is null or amount < 0 then
      raise exception 'bad_shares';
    end if;
    if person = any (people) then raise exception 'bad_shares'; end if;
    if person <> me and not private.are_friends(me, person) then
      raise exception 'not_friends';
    end if;
    if squad is not null and not exists (
      select 1 from public.squad_members m
      where m.squad_id = squad and m.user_id = person
    ) then
      raise exception 'not_in_squad';
    end if;
    -- Outside a squad, everyone already in the list must be friends with
    -- this person too (inside one, they all share the squad).
    if squad is null and exists (
      select 1 from unnest(people) other
      where other <> me and not private.are_friends(other, person)
    ) then
      raise exception 'not_all_friends';
    end if;
    -- Never put two people who blocked each other in one split.
    if exists (
      select 1 from unnest(people) other
      where private.blocked_between(other, person)
    ) then
      raise exception 'not_all_friends';
    end if;
    people := people || person;
    sum_cents := sum_cents + amount;
  end loop;
  if sum_cents <> total_cents then raise exception 'shares_dont_add_up'; end if;
  if not (paid_by = any (people)) then raise exception 'payer_not_in_split'; end if;
  if not (me = any (people)) then raise exception 'not_in_split'; end if;

  insert into public.shared_expenses
    (squad_id, created_by, paid_by, description, category, split_kind, total_cents)
    values (squad, me, paid_by, trim(description), coalesce(category, 'other'),
            split_kind, total_cents)
    returning id into new_id;
  insert into public.expense_shares (expense_id, user_id, share_cents)
    select new_id, (s ->> 'user_id')::uuid, (s ->> 'share_cents')::int
    from jsonb_array_elements(shares) s;
  return new_id;
end;
$$;

-- Same rule as private.in_expense, written so Postgres can use the indexes
-- on paid_by and expense_shares(user_id) instead of checking every split.
drop policy "people in a split see it" on public.shared_expenses;
create policy "people in a split see it" on public.shared_expenses
  for select to authenticated
  using (
    paid_by = (select auth.uid())
    or id in (
      select s.expense_id from public.expense_shares s
      where s.user_id = (select auth.uid())
    )
  );

alter default privileges for role postgres in schema private
  revoke execute on functions from public, anon, authenticated;
