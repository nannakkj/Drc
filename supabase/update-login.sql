-- ---------------------------------------------------------------
-- Segurança: funções internas fora da API
-- ---------------------------------------------------------------
revoke execute on function public.guard_orders() from public, anon, authenticated;
revoke execute on function public.guard_reviews() from public, anon, authenticated;
revoke execute on function public.guard_profile_role() from public, anon, authenticated;
revoke execute on function public.handle_new_user() from public, anon, authenticated;
revoke execute on function public.touch_doc() from public, anon, authenticated;
alter function public.seg(text,int) set search_path = public;
alter function public.nseg(text) set search_path = public;
alter function public.is_own_doc(text) set search_path = public;
alter function public.touch_doc() set search_path = public;
drop policy if exists profiles_self_read on public.profiles;
create policy profiles_self_read on public.profiles for select using (id = (select auth.uid()) or public.is_admin());
drop policy if exists profiles_self_update on public.profiles;
create policy profiles_self_update on public.profiles for update using (id = (select auth.uid())) with check (id = (select auth.uid()));

-- ---------------------------------------------------------------
-- Celular no perfil e e-mail/celular sempre atualizados
-- (contas criadas por celular, ou que ganham e-mail ou celular depois)
-- ---------------------------------------------------------------
alter table public.profiles add column if not exists phone text;

create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, name, email, phone)
  values (
    new.id,
    coalesce(new.raw_user_meta_data->>'full_name', new.raw_user_meta_data->>'name', split_part(new.email,'@',1)),
    new.email,
    new.phone
  )
  on conflict (id) do nothing;
  return new;
end $$;
revoke execute on function public.handle_new_user() from public, anon, authenticated;

create or replace function public.sync_user_contact()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  update public.profiles set email = new.email, phone = new.phone where id = new.id;
  return new;
end $$;
revoke execute on function public.sync_user_contact() from public, anon, authenticated;

drop trigger if exists on_auth_user_contact on auth.users;
create trigger on_auth_user_contact
  after update of email, phone on auth.users
  for each row when (old.email is distinct from new.email or old.phone is distinct from new.phone)
  execute function public.sync_user_contact();
