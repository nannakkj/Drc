-- =====================================================================
-- DRC · estrutura do banco no Supabase
-- Rode este arquivo inteiro uma vez em: Supabase > SQL Editor > New query
-- Pode ser rodado de novo sem apagar dados.
-- =====================================================================

-- ---------------------------------------------------------------
-- 1. Perfis de usuário (um por conta) e papéis
--    papel: 'cliente' (padrão), 'admin' ou 'owner' (proprietário)
-- ---------------------------------------------------------------
create table if not exists public.profiles (
  id         uuid primary key references auth.users(id) on delete cascade,
  name       text,
  email      text,
  role       text not null default 'cliente' check (role in ('cliente','admin','owner')),
  created_at timestamptz not null default now()
);
alter table public.profiles enable row level security;

-- Cria o perfil automaticamente quando alguém se cadastra (e-mail ou Google)
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, name, email)
  values (
    new.id,
    coalesce(new.raw_user_meta_data->>'full_name', new.raw_user_meta_data->>'name', split_part(new.email,'@',1)),
    new.email
  )
  on conflict (id) do nothing;
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- Verdadeiro quando quem está logado é admin ou proprietário
create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles where id = auth.uid() and role in ('admin','owner'));
$$;

-- Cada pessoa lê e edita o próprio perfil; admins leem todos
drop policy if exists profiles_self_read on public.profiles;
create policy profiles_self_read on public.profiles for select using (id = auth.uid() or public.is_admin());
drop policy if exists profiles_self_update on public.profiles;
create policy profiles_self_update on public.profiles for update using (id = auth.uid()) with check (id = auth.uid());

-- O cliente não pode se promover a admin: só o proprietário muda papéis
create or replace function public.guard_profile_role()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.role is distinct from old.role
     and not exists (select 1 from public.profiles where id = auth.uid() and role = 'owner')
     and auth.uid() is not null then
    raise exception 'Apenas o proprietário pode alterar papéis.';
  end if;
  return new;
end $$;
drop trigger if exists profiles_role_guard on public.profiles;
create trigger profiles_role_guard before update on public.profiles
  for each row execute function public.guard_profile_role();

-- Nomes públicos (primeiro nome + inicial) para exibir em avaliações
create or replace function public.public_names(ids uuid[])
returns table (id uuid, name text) language sql stable security definer set search_path = public as $$
  select p.id,
         trim(split_part(coalesce(p.name,''),' ',1) || ' ' ||
              coalesce(nullif(left(split_part(coalesce(p.name,''),' ',2),1),'') || '.', ''))
  from public.profiles p where p.id = any(ids);
$$;
grant execute on function public.public_names(uuid[]) to anon, authenticated;

-- ---------------------------------------------------------------
-- 2. Documentos da loja
--    Mesma organização da versão no Claude, com caminhos como:
--    products/p1 · store/settings · orders/<id do cliente> · data/users/<id>/fav
-- ---------------------------------------------------------------
create table if not exists public.docs (
  path       text primary key check (path ~ '^[A-Za-z0-9_.~:@+-]+(/[A-Za-z0-9_.~:@+-]+)+$'),
  col        text generated always as (regexp_replace(path, '/[^/]+$', '')) stored,
  data       jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  updated_by uuid default auth.uid()
);
create index if not exists docs_col_idx on public.docs (col);
alter table public.docs enable row level security;
alter table public.docs replica identity full;

create or replace function public.touch_doc()
returns trigger language plpgsql as $$
begin new.updated_at := now(); new.updated_by := auth.uid(); return new; end $$;
drop trigger if exists docs_touch on public.docs;
create trigger docs_touch before insert or update on public.docs
  for each row execute function public.touch_doc();

-- Ajudantes de caminho
create or replace function public.seg(p text, n int) returns text
language sql immutable as $$ select split_part(p, '/', n) $$;
create or replace function public.nseg(p text) returns int
language sql immutable as $$ select array_length(string_to_array(p, '/'), 1) $$;

-- Documento pessoal: orders/<uid>, carts/<uid>, reviews/<uid>, inbox/<uid>, data/users/<uid>/...
create or replace function public.is_own_doc(p text) returns boolean
language sql stable as $$
  select auth.uid() is not null and (
    (public.seg(p,1) in ('orders','carts','reviews','inbox') and public.nseg(p) = 2 and public.seg(p,2) = auth.uid()::text)
    or (public.seg(p,1) = 'data' and public.seg(p,2) = 'users' and public.seg(p,3) = auth.uid()::text and public.nseg(p) >= 4)
  );
$$;

-- Leitura
drop policy if exists docs_read_public on public.docs;
create policy docs_read_public on public.docs for select
  using (public.seg(path,1) in ('products','store','reviews'));          -- catálogo, configurações e avaliações: todos leem
drop policy if exists docs_read_own on public.docs;
create policy docs_read_own on public.docs for select
  using (public.is_own_doc(path));                                       -- cada cliente lê os próprios documentos
drop policy if exists docs_read_admin on public.docs;
create policy docs_read_admin on public.docs for select
  using (public.is_admin() and public.seg(path,1) <> 'data');            -- admin lê pedidos, carrinhos, mensagens (não os dados privados)

-- Escrita
drop policy if exists docs_write_admin on public.docs;
create policy docs_write_admin on public.docs for all
  using (public.is_admin() and public.seg(path,1) <> 'data')
  with check (public.is_admin() and public.seg(path,1) <> 'data');
drop policy if exists docs_insert_own on public.docs;
create policy docs_insert_own on public.docs for insert with check (public.is_own_doc(path));
drop policy if exists docs_update_own on public.docs;
create policy docs_update_own on public.docs for update using (public.is_own_doc(path)) with check (public.is_own_doc(path));
drop policy if exists docs_delete_own on public.docs;
create policy docs_delete_own on public.docs for delete
  using (public.is_own_doc(path) and public.seg(path,1) in ('carts','data'));

-- ---------------------------------------------------------------
-- 3. Travas no servidor
-- ---------------------------------------------------------------
-- Pedidos: o cliente só pode ACRESCENTAR pedidos novos, com status "aguardando".
-- Não pode alterar nem apagar pedidos existentes (status, valores, rastreio...).
create or replace function public.guard_orders()
returns trigger language plpgsql security definer set search_path = public as $$
declare o jsonb;
begin
  if public.seg(new.path,1) <> 'orders' or public.is_admin() then return new; end if;
  if jsonb_typeof(new.data->'list') is distinct from 'array' then
    raise exception 'Formato de pedido inválido.';
  end if;
  if tg_op = 'UPDATE' then
    for o in select value from jsonb_array_elements(coalesce(old.data->'list','[]'::jsonb)) loop
      if not (new.data->'list') @> jsonb_build_array(o) then
        raise exception 'Pedidos existentes só podem ser alterados pela loja.';
      end if;
    end loop;
  end if;
  for o in select value from jsonb_array_elements(new.data->'list') loop
    if (tg_op = 'INSERT' or not coalesce(old.data->'list','[]'::jsonb) @> jsonb_build_array(o)) then
      if coalesce(o->>'status','') <> 'aguardando'
         or coalesce((o->>'stockApplied')::boolean,false)
         or coalesce(o#>>'{pay,status}','pendente') <> 'pendente' then
        raise exception 'Pedido novo precisa estar aguardando pagamento.';
      end if;
    end if;
  end loop;
  return new;
end $$;
drop trigger if exists docs_guard_orders on public.docs;
create trigger docs_guard_orders before insert or update on public.docs
  for each row execute function public.guard_orders();

-- Avaliações: só de quem tem pedido ENTREGUE com aquele produto (compra verificada).
-- O cliente não pode marcar a própria avaliação como oculta/visível.
create or replace function public.guard_reviews()
returns trigger language plpgsql security definer set search_path = public as $$
declare r jsonb; ok boolean;
begin
  if public.seg(new.path,1) <> 'reviews' or public.is_admin() then return new; end if;
  for r in select value from jsonb_array_elements(coalesce(new.data->'list','[]'::jsonb)) loop
    if tg_op = 'UPDATE' and coalesce(old.data->'list','[]'::jsonb) @> jsonb_build_array(r) then continue; end if;
    if r ? 'hidden' then raise exception 'Campo não permitido.'; end if;
    if tg_op = 'UPDATE' and exists (select 1 from jsonb_array_elements(coalesce(old.data->'list','[]'::jsonb)) x
                                    where x.value->>'pid' = r->>'pid' and coalesce((x.value->>'hidden')::boolean,false)) then
      raise exception 'Esta avaliação foi moderada pela loja.';
    end if;
    select exists (
      select 1 from public.docs d, jsonb_array_elements(d.data->'list') ord, jsonb_array_elements(ord->'items') it
      where d.path = 'orders/' || public.seg(new.path,2)
        and ord->>'code' = r->>'code'
        and ord->>'status' = 'entregue'
        and it->>'pid' = r->>'pid'
    ) into ok;
    if not ok then raise exception 'Só é possível avaliar produtos de pedidos entregues.'; end if;
  end loop;
  return new;
end $$;
drop trigger if exists docs_guard_reviews on public.docs;
create trigger docs_guard_reviews before insert or update on public.docs
  for each row execute function public.guard_reviews();

-- ---------------------------------------------------------------
-- 4. Tempo real (a loja atualiza sozinha quando algo muda)
-- ---------------------------------------------------------------
do $$ begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and tablename='docs') then
    alter publication supabase_realtime add table public.docs;
  end if;
end $$;

-- ---------------------------------------------------------------
-- 5. Fotos dos produtos (Storage)
-- ---------------------------------------------------------------
insert into storage.buckets (id, name, public)
values ('fotos', 'fotos', true)
on conflict (id) do update set public = true;

drop policy if exists fotos_read on storage.objects;
create policy fotos_read on storage.objects for select using (bucket_id = 'fotos');
drop policy if exists fotos_admin_insert on storage.objects;
create policy fotos_admin_insert on storage.objects for insert with check (bucket_id = 'fotos' and public.is_admin());
drop policy if exists fotos_admin_update on storage.objects;
create policy fotos_admin_update on storage.objects for update using (bucket_id = 'fotos' and public.is_admin());
drop policy if exists fotos_admin_delete on storage.objects;
create policy fotos_admin_delete on storage.objects for delete using (bucket_id = 'fotos' and public.is_admin());

-- ---------------------------------------------------------------
-- 6. Permissões básicas das tabelas
-- ---------------------------------------------------------------
grant usage on schema public to anon, authenticated;
grant select on public.docs to anon, authenticated;
grant insert, update, delete on public.docs to authenticated;
grant select, update on public.profiles to authenticated;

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
