-- ═══════════════════════════════════════════════════════════════════════════
--  Eintragelisten zu Terminen
--  Im Supabase SQL-Editor einfügen und auf "Run" drücken (einmalig).
--  Gefahrlos mehrfach ausführbar.
-- ═══════════════════════════════════════════════════════════════════════════

-- Tabelle 1: die Listen (z.B. "Aufbau", "Sanitätsdienst") eines Termins.
-- Der Typ von appointment_id wird automatisch passend zu appointments.id gewählt.
do $$
declare t text;
begin
  select format_type(atttypid, atttypmod) into t
  from pg_attribute
  where attrelid = 'public.appointments'::regclass and attname = 'id';

  execute format($f$
    create table if not exists public.appointment_slots (
      id uuid primary key default gen_random_uuid(),
      appointment_id %s not null references public.appointments(id) on delete cascade,
      title text not null,
      max_people int,
      sort_order int default 0,
      created_at timestamptz default now()
    )$f$, t);
end $$;

-- Tabelle 2: wer hat sich in welche Liste eingetragen
create table if not exists public.appointment_signups (
  id uuid primary key default gen_random_uuid(),
  slot_id uuid not null references public.appointment_slots(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  user_name text,
  created_at timestamptz default now(),
  unique (slot_id, user_id)
);

-- Sicherheit (RLS)
alter table public.appointment_slots   enable row level security;
alter table public.appointment_signups enable row level security;

drop policy if exists "slots_select"  on public.appointment_slots;
drop policy if exists "slots_manage"  on public.appointment_slots;
drop policy if exists "signups_select" on public.appointment_signups;
drop policy if exists "signups_insert" on public.appointment_signups;
drop policy if exists "signups_delete" on public.appointment_signups;

-- Lesen: alle angemeldeten außer Sekretariat
create policy "slots_select" on public.appointment_slots
  for select to authenticated
  using (coalesce(my_role(),'') <> 'Sekretariat');

-- Listen anlegen/ändern/löschen: nur Lehrer
create policy "slots_manage" on public.appointment_slots
  for all to authenticated
  using      (coalesce(my_role(),'') = 'Lehrer')
  with check (coalesce(my_role(),'') = 'Lehrer');

create policy "signups_select" on public.appointment_signups
  for select to authenticated
  using (coalesce(my_role(),'') <> 'Sekretariat');

-- Eintragen: nur sich selbst
create policy "signups_insert" on public.appointment_signups
  for insert to authenticated
  with check (user_id = auth.uid() and coalesce(my_role(),'') <> 'Sekretariat');

-- Austragen: sich selbst (Lehrer dürfen auch andere austragen)
create policy "signups_delete" on public.appointment_signups
  for delete to authenticated
  using (user_id = auth.uid() or coalesce(my_role(),'') = 'Lehrer');

-- Plätze begrenzen: wenn eine Liste voll ist, wird das Eintragen abgelehnt
create or replace function public.check_slot_capacity()
returns trigger language plpgsql security definer set search_path = public as $$
declare m int; c int;
begin
  select max_people into m from public.appointment_slots where id = new.slot_id;
  if m is not null then
    select count(*) into c from public.appointment_signups where slot_id = new.slot_id;
    if c >= m then raise exception 'Diese Liste ist voll'; end if;
  end if;
  return new;
end $$;

drop trigger if exists slot_capacity on public.appointment_signups;
create trigger slot_capacity before insert on public.appointment_signups
  for each row execute function public.check_slot_capacity();
