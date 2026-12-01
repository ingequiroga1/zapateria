-- Mi tienda: ejecutar una vez en el editor SQL de Supabase.
-- Modelo: un propietario autenticado por inventario. Sin colaboración entre cuentas.
begin;
create table public.suppliers (
 id uuid primary key default gen_random_uuid(), owner_id uuid not null references auth.users(id),
 name text not null check(length(trim(name)) between 1 and 160), created_at timestamptz not null default now()
);
create table public.products (
 id uuid primary key default gen_random_uuid(), owner_id uuid not null references auth.users(id),
 kind text not null, name text not null, color text not null, size text not null,
 variant_key text generated always as (lower(trim(kind)) || chr(31) || lower(trim(name)) || chr(31) || lower(trim(color)) || chr(31) || lower(trim(size))) stored,
 stock integer not null default 0 check(stock>=0),cost numeric(12,2) not null check(cost>=0),price numeric(12,2) not null check(price>=0),image_path text,
 updated_at timestamptz not null default now(),unique(owner_id,variant_key)
);
create table public.entries (
 id uuid primary key, owner_id uuid not null references auth.users(id), sequence_number bigint generated always as identity,
 folio text generated always as ('ENT-' || lpad(sequence_number::text,8,'0')) stored,
 supplier_id uuid not null references public.suppliers(id),entry_date date not null,
 reference text not null default '',notes text not null default '',total numeric(16,2) not null default 0,
 created_at timestamptz not null default now()
);
create table public.entry_items (
 id uuid primary key default gen_random_uuid(),entry_id uuid not null references public.entries(id),owner_id uuid not null references auth.users(id),
 product_id uuid not null references public.products(id),kind text not null,name text not null,color text not null,size text not null,
 quantity integer not null check(quantity between 1 and 9999),cost numeric(12,2) not null check(cost>=0),price numeric(12,2) not null check(price>=0),image_path text
);
create index suppliers_owner_idx on public.suppliers(owner_id);
create index products_owner_idx on public.products(owner_id);
create index entries_owner_idx on public.entries(owner_id,created_at desc);
create index entry_items_entry_idx on public.entry_items(entry_id);
alter table public.suppliers enable row level security;
alter table public.products enable row level security;
alter table public.entries enable row level security;
alter table public.entry_items enable row level security;
create policy suppliers_select on public.suppliers for select to authenticated using(owner_id=(select auth.uid()));
create policy suppliers_insert on public.suppliers for insert to authenticated with check(owner_id=(select auth.uid()));
create policy products_select on public.products for select to authenticated using(owner_id=(select auth.uid()));
create policy entries_select on public.entries for select to authenticated using(owner_id=(select auth.uid()));
create policy entry_items_select on public.entry_items for select to authenticated using(owner_id=(select auth.uid()));
revoke all on public.suppliers,public.products,public.entries,public.entry_items from anon,authenticated;
grant select,insert on public.suppliers to authenticated;
grant select on public.products,public.entries,public.entry_items to authenticated;

create function public.receive_merchandise(p_id uuid,p_supplier_id uuid,p_date date,p_reference text,p_notes text,p_items jsonb)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare
 v_uid uuid:=auth.uid(); v_item jsonb; v_qty integer; v_cost numeric; v_price numeric; v_product uuid;
 v_kind text;v_name text;v_color text;v_size text;v_path text;v_total numeric:=0; v_result jsonb;
begin
 if v_uid is null then raise exception 'Inicia sesión para registrar mercancía';end if;
 if p_id is null then raise exception 'Identificador de solicitud requerido';end if;
 -- Serializa reintentos del mismo id, incluso desde distintas pestañas.
 perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
 if exists(select 1 from public.entries where id=p_id) then
  if not exists(select 1 from public.entries where id=p_id and owner_id=v_uid) then raise exception 'Solicitud no disponible';end if;
  select to_jsonb(e)||jsonb_build_object('items',(select coalesce(jsonb_agg(to_jsonb(i)),'[]'::jsonb) from public.entry_items i where i.entry_id=e.id)) into v_result from public.entries e where e.id=p_id and e.owner_id=v_uid;
  return v_result;
 end if;
 if p_date is null then raise exception 'La fecha es obligatoria';end if;
 if not exists(select 1 from public.suppliers where id=p_supplier_id and owner_id=v_uid) then raise exception 'Proveedor no válido';end if;
 if p_items is null or jsonb_typeof(p_items)<>'array' then raise exception 'Artículos no válidos';end if;
 if jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Registra entre 1 y 100 variantes';end if;
 if length(coalesce(p_reference,''))>100 or length(coalesce(p_notes,''))>2000 then raise exception 'Referencia u observaciones demasiado largas';end if;
 insert into public.entries(id,owner_id,supplier_id,entry_date,reference,notes) values(p_id,v_uid,p_supplier_id,p_date,coalesce(p_reference,''),coalesce(p_notes,''));
 -- Orden estable de bloqueo por variante para reducir interbloqueos concurrentes.
 for v_item in select value from jsonb_array_elements(p_items) order by lower(value->>'kind'),lower(value->>'name'),lower(value->>'color'),lower(value->>'size') loop
  v_kind:=trim(v_item->>'kind');v_name:=trim(v_item->>'name');v_color:=trim(v_item->>'color');v_size:=trim(v_item->>'size');
  if coalesce(length(v_kind),0) not between 1 and 100 or coalesce(length(v_name),0) not between 1 and 100 or coalesce(length(v_color),0) not between 1 and 100 or coalesce(length(v_size),0) not between 1 and 100 then raise exception 'Completa tipo, nombre, color y tamaño';end if;
  if position(chr(31) in v_kind||v_name||v_color||v_size)>0 then raise exception 'Caracteres no válidos';end if;
  if jsonb_typeof(v_item->'quantity') is distinct from 'number' or jsonb_typeof(v_item->'cost') is distinct from 'number' or jsonb_typeof(v_item->'price') is distinct from 'number' then raise exception 'Cantidad, costo y precio deben ser números';end if;
  if (v_item->>'quantity')::numeric <> trunc((v_item->>'quantity')::numeric) then raise exception 'La cantidad debe ser entera';end if;
  v_qty:=(v_item->>'quantity')::integer;v_cost:=round((v_item->>'cost')::numeric,2);v_price:=round((v_item->>'price')::numeric,2);
  if v_qty not between 1 and 9999 or v_cost not between 0 and 9999999 or v_price not between 0 and 9999999 then raise exception 'Cantidad o precio fuera de rango';end if;
  v_path:=nullif(v_item->>'image_path','');
  if v_path is not null and (split_part(v_path,'/',1)<>v_uid::text or not exists(select 1 from storage.objects where bucket_id='product-images' and name=v_path)) then raise exception 'Imagen no válida para esta cuenta';end if;
  insert into public.products(owner_id,kind,name,color,size,stock,cost,price,image_path) values(v_uid,v_kind,v_name,v_color,v_size,v_qty,v_cost,v_price,v_path)
  on conflict(owner_id,variant_key) do update set stock=products.stock+excluded.stock,cost=excluded.cost,price=excluded.price,image_path=coalesce(excluded.image_path,products.image_path),updated_at=now() returning id into v_product;
  insert into public.entry_items(entry_id,owner_id,product_id,kind,name,color,size,quantity,cost,price,image_path) values(p_id,v_uid,v_product,v_kind,v_name,v_color,v_size,v_qty,v_cost,v_price,v_path);
  v_total:=v_total+v_qty*v_cost;
 end loop;
 update public.entries set total=v_total where id=p_id and owner_id=v_uid;
 select to_jsonb(e)||jsonb_build_object('items',(select jsonb_agg(to_jsonb(i)) from public.entry_items i where i.entry_id=e.id)) into v_result from public.entries e where e.id=p_id and e.owner_id=v_uid;
 return v_result;
end;
$$;
revoke all on function public.receive_merchandise(uuid,uuid,date,text,text,jsonb) from public,anon;
grant execute on function public.receive_merchandise(uuid,uuid,date,text,text,jsonb) to authenticated;
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types) values('product-images','product-images',false,5242880,array['image/jpeg','image/png']);
create policy product_images_read on storage.objects for select to authenticated using(bucket_id='product-images' and (storage.foldername(name))[1]=(select auth.uid())::text);
create policy product_images_insert on storage.objects for insert to authenticated with check(bucket_id='product-images' and (storage.foldername(name))[1]=(select auth.uid())::text);
commit;
-- Actualización 002: catálogo y relación de productos con varios proveedores.
-- Ejecutar sobre la versión anterior. Conserva productos, existencias e historial.
begin;
create table if not exists public.product_suppliers (
 product_id uuid not null references public.products(id) on delete cascade,
 supplier_id uuid not null references public.suppliers(id),
 owner_id uuid not null references auth.users(id),
 created_at timestamptz not null default now(),
 primary key(product_id,supplier_id)
);
create index if not exists product_suppliers_owner_idx on public.product_suppliers(owner_id);
create index if not exists product_suppliers_supplier_idx on public.product_suppliers(supplier_id);
alter table public.product_suppliers enable row level security;
drop policy if exists product_suppliers_select on public.product_suppliers;
create policy product_suppliers_select on public.product_suppliers for select to authenticated using(owner_id=(select auth.uid()));
revoke all on public.product_suppliers from anon,authenticated;
grant select on public.product_suppliers to authenticated;

-- Recupera asociaciones de entradas existentes sin alterar stock ni snapshots.
insert into public.product_suppliers(product_id,supplier_id,owner_id)
select distinct i.product_id,e.supplier_id,e.owner_id
from public.entry_items i join public.entries e on e.id=i.entry_id
join public.products p on p.id=i.product_id and p.owner_id=e.owner_id
join public.suppliers s on s.id=e.supplier_id and s.owner_id=e.owner_id
where i.owner_id=e.owner_id on conflict do nothing;

create or replace function public.link_received_product_supplier()
returns trigger language plpgsql security definer set search_path=public,pg_temp as $$
declare v_supplier uuid;v_owner uuid;
begin
 select supplier_id,owner_id into v_supplier,v_owner from public.entries where id=new.entry_id;
 if v_owner is null or new.owner_id<>v_owner or not exists(select 1 from public.products where id=new.product_id and owner_id=v_owner)
 or not exists(select 1 from public.suppliers where id=v_supplier and owner_id=v_owner) then raise exception 'Relación de producto y proveedor no válida';end if;
 insert into public.product_suppliers(product_id,supplier_id,owner_id) values(new.product_id,v_supplier,v_owner) on conflict do nothing;
 return new;
end;
$$;
revoke all on function public.link_received_product_supplier() from public,anon,authenticated;
drop trigger if exists entry_items_link_supplier on public.entry_items;
create trigger entry_items_link_supplier after insert on public.entry_items for each row execute function public.link_received_product_supplier();

-- Registrar y editar un producto nunca modifica sus existencias.
create or replace function public.register_product(p_id uuid,p_product jsonb,p_supplier_ids uuid[])
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare
 v_uid uuid:=auth.uid();v_kind text;v_name text;v_color text;v_size text;v_path text;
 v_cost numeric;v_price numeric;v_result jsonb;v_supplier uuid;
begin
 if v_uid is null then raise exception 'Inicia sesión para registrar productos';end if;
 if p_id is null then raise exception 'Identificador de producto requerido';end if;
 if p_product is null or jsonb_typeof(p_product)<>'object' then raise exception 'Producto no válido';end if;
 if p_supplier_ids is null or coalesce(cardinality(p_supplier_ids),0) not between 1 and 100 then raise exception 'Selecciona entre 1 y 100 proveedores';end if;
 if exists(select 1 from unnest(p_supplier_ids) as t(id) where id is null or not exists(select 1 from public.suppliers s where s.id=t.id and s.owner_id=v_uid)) then raise exception 'Uno de los proveedores no pertenece a tu cuenta';end if;
 -- Mismo producto y reintentos se serializan. La fila se bloquea al actualizar.
 perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
 if exists(select 1 from public.products where id=p_id and owner_id<>v_uid) then raise exception 'Producto no disponible';end if;
 v_kind:=trim(p_product->>'kind');v_name:=trim(p_product->>'name');v_color:=trim(p_product->>'color');v_size:=trim(p_product->>'size');
 if coalesce(length(v_kind),0) not between 1 and 100 or coalesce(length(v_name),0) not between 1 and 100 or coalesce(length(v_color),0) not between 1 and 100 or coalesce(length(v_size),0) not between 1 and 100 then raise exception 'Completa tipo, nombre, color y tamaño';end if;
 if position(chr(31) in v_kind||v_name||v_color||v_size)>0 then raise exception 'Caracteres no válidos';end if;
 if jsonb_typeof(p_product->'cost') is distinct from 'number' or jsonb_typeof(p_product->'price') is distinct from 'number' then raise exception 'Costo y precio deben ser números';end if;
 v_cost:=round((p_product->>'cost')::numeric,2);v_price:=round((p_product->>'price')::numeric,2);
 if v_cost not between 0 and 9999999 or v_price not between 0 and 9999999 then raise exception 'Costo o precio fuera de rango';end if;
 v_path:=nullif(p_product->>'image_path','');
 if v_path is not null and (split_part(v_path,'/',1)<>v_uid::text or not exists(select 1 from storage.objects where bucket_id='product-images' and name=v_path)) then raise exception 'Imagen no válida para esta cuenta';end if;
 begin
 insert into public.products(id,owner_id,kind,name,color,size,stock,cost,price,image_path) values(p_id,v_uid,v_kind,v_name,v_color,v_size,0,v_cost,v_price,v_path)
 on conflict(id) do update set kind=excluded.kind,name=excluded.name,color=excluded.color,size=excluded.size,cost=excluded.cost,price=excluded.price,image_path=excluded.image_path,updated_at=now()
 where products.owner_id=v_uid;
 exception when unique_violation then raise exception 'Esta variante ya existe. Edítala para agregar sus proveedores.';
 end;
 delete from public.product_suppliers where product_id=p_id and owner_id=v_uid;
 insert into public.product_suppliers(product_id,supplier_id,owner_id) select p_id,id,v_uid from (select distinct unnest(p_supplier_ids) as id) s;
 select to_jsonb(p)||jsonb_build_object('supplier_ids',to_jsonb(p_supplier_ids)) into v_result from public.products p where id=p_id and owner_id=v_uid;
 return v_result;
end;
$$;
revoke all on function public.register_product(uuid,jsonb,uuid[]) from public,anon;
grant execute on function public.register_product(uuid,jsonb,uuid[]) to authenticated;
commit;
-- Ejecutar después del esquema inicial y la migración 002. Conserva datos.
begin;
create table if not exists public.sales (
 id uuid primary key,owner_id uuid not null references auth.users(id),sequence_number bigint generated always as identity,
 folio text generated always as ('VTA-'||lpad(sequence_number::text,8,'0')) stored,
 sale_date date not null,payment_method text not null check(payment_method in ('Efectivo','Tarjeta','Transferencia','Otro')),
 total numeric(16,2) not null default 0,created_at timestamptz not null default now()
);
create table if not exists public.sale_items (
 id uuid primary key default gen_random_uuid(),sale_id uuid not null references public.sales(id),owner_id uuid not null references auth.users(id),
 product_id uuid not null references public.products(id),kind text not null,name text not null,color text not null,size text not null,
 quantity integer not null check(quantity between 1 and 9999),price numeric(12,2) not null check(price>=0),cost numeric(12,2) not null
);
create index if not exists sales_owner_idx on public.sales(owner_id,created_at desc);
create index if not exists sale_items_sale_idx on public.sale_items(sale_id);
alter table public.sales enable row level security;
alter table public.sale_items enable row level security;
drop policy if exists sales_read on public.sales;
create policy sales_read on public.sales for select to authenticated using(owner_id=(select auth.uid()));
drop policy if exists sale_items_read on public.sale_items;
create policy sale_items_read on public.sale_items for select to authenticated using(owner_id=(select auth.uid()));
revoke all on public.sales,public.sale_items from anon,authenticated;
grant select on public.sales,public.sale_items to authenticated;
create or replace function public.register_sale(p_id uuid,p_date date,p_payment text,p_items jsonb)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare v_uid uuid:=auth.uid();v_item jsonb;v_product public.products%rowtype;v_qty integer;v_price numeric;v_total numeric:=0;v_result jsonb;
begin
 if v_uid is null then raise exception 'Inicia sesión para registrar ventas';end if;
 if p_id is null then raise exception 'Identificador requerido';end if;
 perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
 if exists(select 1 from public.sales where id=p_id) then
  if not exists(select 1 from public.sales where id=p_id and owner_id=v_uid) then raise exception 'Solicitud no disponible';end if;
  select to_jsonb(s)||jsonb_build_object('items',(select jsonb_agg(to_jsonb(i)) from public.sale_items i where i.sale_id=s.id)) into v_result from public.sales s where s.id=p_id and s.owner_id=v_uid;
  return v_result;
 end if;
 if p_date is null or p_payment is null or p_payment not in ('Efectivo','Tarjeta','Transferencia','Otro') then raise exception 'Revisa fecha y forma de pago';end if;
 if p_items is null or jsonb_typeof(p_items)<>'array' then raise exception 'Productos no válidos';end if;
 if jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Registra entre 1 y 100 productos';end if;
 insert into public.sales(id,owner_id,sale_date,payment_method) values(p_id,v_uid,p_date,p_payment);
 -- Bloqueo por producto en orden estable: ventas simultáneas no pueden sobrepasar stock.
 for v_item in select value from jsonb_array_elements(p_items) order by value->>'product_id' loop
  if jsonb_typeof(v_item->'quantity') is distinct from 'number' or jsonb_typeof(v_item->'price') is distinct from 'number' then raise exception 'Cantidad y precio deben ser números';end if;
  if (v_item->>'quantity')::numeric<>trunc((v_item->>'quantity')::numeric) then raise exception 'Cantidad debe ser entera';end if;
  v_qty:=(v_item->>'quantity')::integer;v_price:=round((v_item->>'price')::numeric,2);
  if v_qty not between 1 and 9999 or v_price not between 0 and 9999999 then raise exception 'Cantidad o precio fuera de rango';end if;
  select * into v_product from public.products where id=(v_item->>'product_id')::uuid and owner_id=v_uid for update;
  if not found then raise exception 'Producto no disponible para esta cuenta';end if;
  if v_product.stock<v_qty then raise exception 'Existencias insuficientes: % % % % (% disponibles)',v_product.kind,v_product.name,v_product.size,v_product.color,v_product.stock;end if;
  update public.products set stock=stock-v_qty,updated_at=now() where id=v_product.id and owner_id=v_uid;
  insert into public.sale_items(sale_id,owner_id,product_id,kind,name,color,size,quantity,price,cost)
  values(p_id,v_uid,v_product.id,v_product.kind,v_product.name,v_product.color,v_product.size,v_qty,v_price,v_product.cost);
  v_total:=v_total+v_qty*v_price;
 end loop;
 update public.sales set total=v_total where id=p_id and owner_id=v_uid;
 select to_jsonb(s)||jsonb_build_object('items',(select jsonb_agg(to_jsonb(i)) from public.sale_items i where i.sale_id=s.id)) into v_result from public.sales s where s.id=p_id and s.owner_id=v_uid;
 return v_result;
end;
$$;
revoke all on function public.register_sale(uuid,date,text,jsonb) from public,anon;
grant execute on function public.register_sale(uuid,date,text,jsonb) to authenticated;
commit;
-- Ejecutar después de 003_sales.sql. No elimina ni modifica ventas existentes.
begin;
create table if not exists public.returns (
 id uuid primary key, owner_id uuid not null references auth.users(id),sale_id uuid not null references public.sales(id),
 sequence_number bigint generated always as identity,
 folio text generated always as ('DEV-'||lpad(sequence_number::text,8,'0')) stored,
 return_date date not null,reason text not null,refund_method text not null check(refund_method in ('Efectivo','Tarjeta','Transferencia','Otro')),
 notes text not null default '',total numeric(16,2) not null default 0,created_at timestamptz not null default now()
);
create table if not exists public.return_items (
 id uuid primary key default gen_random_uuid(),return_id uuid not null references public.returns(id),owner_id uuid not null references auth.users(id),
 sale_item_id uuid not null references public.sale_items(id),product_id uuid not null references public.products(id),
 kind text not null,name text not null,color text not null,size text not null,
 quantity integer not null check(quantity between 1 and 9999),price numeric(12,2) not null check(price>=0),restock boolean not null,
 unique(return_id,sale_item_id)
);
create index if not exists returns_owner_date_idx on public.returns(owner_id,return_date);
create index if not exists returns_sale_idx on public.returns(sale_id);
create index if not exists return_items_sale_line_idx on public.return_items(sale_item_id);
create index if not exists return_items_return_idx on public.return_items(return_id);
alter table public.returns enable row level security;
alter table public.return_items enable row level security;
drop policy if exists returns_read on public.returns;
create policy returns_read on public.returns for select to authenticated using(owner_id=(select auth.uid()));
drop policy if exists return_items_read on public.return_items;
create policy return_items_read on public.return_items for select to authenticated using(owner_id=(select auth.uid()));
revoke all on public.returns,public.return_items from anon,authenticated;
grant select on public.returns,public.return_items to authenticated;
create or replace function public.register_return(p_id uuid,p_sale_id uuid,p_date date,p_reason text,p_refund_method text,p_notes text,p_items jsonb)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare v_uid uuid:=auth.uid();v_sale public.sales%rowtype;v_line public.sale_items%rowtype;v_item jsonb;v_qty integer;v_returned integer;v_total numeric:=0;v_restock boolean;v_result jsonb;
begin
 if v_uid is null then raise exception 'Inicia sesión para registrar devoluciones';end if;
 if p_id is null then raise exception 'Identificador requerido';end if;
 perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
 if exists(select 1 from public.returns where id=p_id) then
  if not exists(select 1 from public.returns where id=p_id and owner_id=v_uid and sale_id=p_sale_id) then raise exception 'Solicitud no disponible';end if;
 else
  -- Serializa TODAS las devoluciones de una venta, incluso con ids diferentes.
  select * into v_sale from public.sales where id=p_sale_id and owner_id=v_uid for update;
  if not found then raise exception 'Venta no disponible para esta cuenta';end if;
  if p_date is null or p_date<v_sale.sale_date then raise exception 'La devolución no puede ser anterior a la venta';end if;
  if coalesce(length(trim(p_reason)),0) not between 1 and 200 or length(coalesce(p_notes,''))>2000 then raise exception 'Revisa motivo y observaciones';end if;
  if p_refund_method is null or p_refund_method not in ('Efectivo','Tarjeta','Transferencia','Otro') then raise exception 'Forma de reembolso no válida';end if;
  if p_items is null or jsonb_typeof(p_items)<>'array' then raise exception 'Artículos no válidos';end if;
  if jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Selecciona entre 1 y 100 renglones';end if;
  if (select count(distinct value->>'sale_item_id') from jsonb_array_elements(p_items))<>jsonb_array_length(p_items) then raise exception 'Renglón no válido o repetido';end if;
  insert into public.returns(id,owner_id,sale_id,return_date,reason,refund_method,notes) values(p_id,v_uid,p_sale_id,p_date,trim(p_reason),p_refund_method,coalesce(p_notes,''));
  -- Bloquear productos en el mismo orden usado por ventas para evitar interbloqueos.
  for v_item in select j.value from jsonb_array_elements(p_items) j left join public.sale_items i on i.id=(j.value->>'sale_item_id')::uuid order by i.product_id,i.id loop
   select * into v_line from public.sale_items where id=(v_item->>'sale_item_id')::uuid and sale_id=p_sale_id and owner_id=v_uid;
   if not found then raise exception 'El artículo no pertenece a la venta';end if;
   if jsonb_typeof(v_item->'quantity') is distinct from 'number' or jsonb_typeof(v_item->'restock') is distinct from 'boolean' then raise exception 'Cantidad o estado no válido';end if;
   if (v_item->>'quantity')::numeric<>trunc((v_item->>'quantity')::numeric) then raise exception 'Cantidad debe ser entera';end if;
   v_qty:=(v_item->>'quantity')::integer;v_restock:=(v_item->>'restock')::boolean;
   select coalesce(sum(quantity),0) into v_returned from public.return_items where sale_item_id=v_line.id and owner_id=v_uid;
   if v_qty<1 or v_qty>v_line.quantity-v_returned then raise exception 'La cantidad supera lo pendiente de devolver: % %',v_line.kind,v_line.name;end if;
   if v_restock then
    update public.products set stock=stock+v_qty,updated_at=now() where id=v_line.product_id and owner_id=v_uid;
    if not found then raise exception 'Producto no disponible para reintegrar';end if;
   end if;
   insert into public.return_items(return_id,owner_id,sale_item_id,product_id,kind,name,color,size,quantity,price,restock)
   values(p_id,v_uid,v_line.id,v_line.product_id,v_line.kind,v_line.name,v_line.color,v_line.size,v_qty,v_line.price,v_restock);
   v_total:=v_total+v_qty*v_line.price;
  end loop;
  update public.returns set total=v_total where id=p_id;
 end if;
 select to_jsonb(r)||jsonb_build_object('items',(select jsonb_agg(to_jsonb(i)) from public.return_items i where i.return_id=r.id)) into v_result from public.returns r where r.id=p_id and r.owner_id=v_uid;
 return v_result;
end;
$$;
revoke all on function public.register_return(uuid,uuid,date,text,text,text,jsonb) from public,anon;
grant execute on function public.register_return(uuid,uuid,date,text,text,text,jsonb) to authenticated;
commit;
-- Ejecutar después de 002. Conserva productos e historial.
begin;
create or replace function public.delete_supplier(p_id uuid)
returns void language plpgsql security definer set search_path=public,pg_temp as $$
declare v_uid uuid:=auth.uid();
begin
 if v_uid is null then raise exception 'Inicia sesión para eliminar proveedores';end if;
 if p_id is null then raise exception 'Proveedor requerido';end if;
 -- Bloquea también las nuevas referencias FK mientras se comprueba y elimina.
 perform 1 from public.suppliers where id=p_id and owner_id=v_uid for update;
 if not found then raise exception 'Proveedor no disponible';end if;
 if exists(select 1 from public.entries where supplier_id=p_id) then
  raise exception 'No se puede eliminar: el proveedor tiene entradas registradas.';
 end if;
 if exists(select 1 from public.product_suppliers where supplier_id=p_id) then
  raise exception 'No se puede eliminar: el proveedor tiene productos asociados.';
 end if;
 delete from public.suppliers where id=p_id and owner_id=v_uid;
exception when foreign_key_violation then
 raise exception 'No se puede eliminar: el proveedor tiene registros asociados.';
end;
$$;
revoke all on function public.delete_supplier(uuid) from public,anon;
grant execute on function public.delete_supplier(uuid) to authenticated;
commit;

-- Aplicar después de 005. Conserva historial y no elimina registros.
begin;
alter table public.entries add column if not exists status text not null default 'confirmed' check(status in ('confirmed','cancelled'));
alter table public.entries add column if not exists cancelled_at timestamptz;
alter table public.entries add column if not exists cancel_reason text;
alter table public.entries add column if not exists cancelled_by uuid references auth.users(id);
create index if not exists sale_items_product_idx on public.sale_items(product_id);
create index if not exists return_items_product_idx on public.return_items(product_id);
create or replace function public.cancel_entry(p_id uuid,p_reason text)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare v_uid uuid:=auth.uid();v_entry public.entries%rowtype;v_line record;v_stock integer;v_result jsonb;
begin
 if v_uid is null then raise exception 'Inicia sesión para anular entradas';end if;
 select * into v_entry from public.entries where id=p_id and owner_id=v_uid for update;
 if not found then raise exception 'Entrada no disponible para esta cuenta';end if;
 if v_entry.status<>'cancelled' then
  if coalesce(length(trim(p_reason)),0) not between 1 and 500 then raise exception 'Escribe un motivo de entre 1 y 500 caracteres';end if;
  -- Mismo orden que ventas/devoluciones. La validación y reversión son atómicas.
  for v_line in select product_id,sum(quantity)::bigint as qty from public.entry_items where entry_id=p_id and owner_id=v_uid group by product_id order by product_id loop
   select stock into v_stock from public.products where id=v_line.product_id and owner_id=v_uid for update;
   if not found then raise exception 'Producto no disponible';end if;
   -- No hay trazabilidad por lote: bloquear cualquier venta/devolución de estos productos.
   if exists(select 1 from public.sale_items where product_id=v_line.product_id and owner_id=v_uid)
     or exists(select 1 from public.return_items where product_id=v_line.product_id and owner_id=v_uid) then
    raise exception 'Un producto tiene ventas o devoluciones registradas. Requiere una corrección de inventario revisada';
   end if;
   if v_stock<v_line.qty then raise exception 'Existencias insuficientes para anular esta entrada';end if;
   update public.products set stock=stock-v_line.qty,updated_at=now() where id=v_line.product_id and owner_id=v_uid;
  end loop;
  update public.entries set status='cancelled',cancelled_at=now(),cancel_reason=trim(p_reason),cancelled_by=v_uid where id=p_id and owner_id=v_uid;
 end if;
 select to_jsonb(e)||jsonb_build_object('items',(select coalesce(jsonb_agg(to_jsonb(i)),'[]'::jsonb) from public.entry_items i where i.entry_id=e.id and i.owner_id=v_uid)) into v_result from public.entries e where e.id=p_id and e.owner_id=v_uid;
 return v_result;
end;
$$;
revoke all on function public.cancel_entry(uuid,text) from public,anon;
grant execute on function public.cancel_entry(uuid,text) to authenticated;
commit;
-- Ejecutar después de 006. Respalda la base antes de migrar.
-- Los saldos existentes NO se atribuyen a entradas históricas sin evidencia.
begin;
create table if not exists public.inventory_lots (
 id uuid primary key default gen_random_uuid(),owner_id uuid not null references auth.users(id),
 product_id uuid not null references public.products(id),entry_id uuid references public.entries(id),entry_item_id uuid unique references public.entry_items(id),
 origin text not null check(origin in ('entry','opening','legacy_return')),
 received integer not null check(received>=0),available integer not null check(available>=0 and available<=received),
 received_date date not null,revision integer not null default 0,created_at timestamptz not null default now()
);
create index if not exists inventory_lots_fifo on public.inventory_lots(owner_id,product_id,received_date,id) where available>0;
create table if not exists public.sale_lot_details (
 id uuid primary key default gen_random_uuid(),owner_id uuid not null references auth.users(id),sale_id uuid not null references public.sales(id),
 sale_item_id uuid not null references public.sale_items(id),lot_id uuid not null references public.inventory_lots(id),
 quantity integer not null check(quantity>0),returned integer not null default 0 check(returned>=0 and returned<=quantity),unique(sale_item_id,lot_id)
);
create index if not exists sale_lot_details_lot on public.sale_lot_details(lot_id);
create table if not exists public.inventory_movements (
 id uuid primary key default gen_random_uuid(),owner_id uuid not null references auth.users(id),operation_id uuid not null,
 lot_id uuid not null references public.inventory_lots(id),product_id uuid not null references public.products(id),quantity integer not null,
 type text not null,affected_quantity integer,created_at timestamptz not null default now()
);
create table if not exists public.entry_corrections (
 id uuid primary key,owner_id uuid not null references auth.users(id),lot_id uuid not null references public.inventory_lots(id),entry_id uuid not null references public.entries(id),
 reason text not null,before jsonb not null,after jsonb not null,sales_before jsonb not null,created_at timestamptz not null default now()
);
create table if not exists public.inventory_migrations(version integer primary key,created_at timestamptz not null default now());
revoke all on public.inventory_migrations from public,anon,authenticated;
insert into public.inventory_lots(owner_id,product_id,origin,received,available,received_date)
 select owner_id,id,'opening',stock,stock,date '0001-01-01' from public.products where stock>0 and not exists(select 1 from public.inventory_migrations where version=7);
insert into public.inventory_movements(owner_id,operation_id,lot_id,product_id,quantity,type)
 select owner_id,id,id,product_id,available,'opening' from public.inventory_lots where origin='opening' and not exists(select 1 from public.inventory_migrations where version=7);
insert into public.inventory_migrations(version) values(7) on conflict do nothing;
do $$ declare t text;begin foreach t in array array['inventory_lots','sale_lot_details','inventory_movements','entry_corrections'] loop
 execute format('alter table public.%I enable row level security',t);
 execute format('drop policy if exists owner_read on public.%I',t);
 execute format('create policy owner_read on public.%I for select to authenticated using(owner_id=(select auth.uid()))',t);
 execute format('revoke all on public.%I from public,anon,authenticated',t);
 execute format('grant select on public.%I to authenticated',t);
 end loop;end $$;
-- Una sola cola de mutaciones de inventario por propietario: venta/recepción/devolución/corrección/anulación.
create or replace function public.inventory_lock() returns void language plpgsql security definer set search_path=public,pg_temp as $$
begin if auth.uid() is null then raise exception 'Inicia sesión';end if;perform pg_advisory_xact_lock(hashtextextended('inventory:'||auth.uid()::text,0));end $$;
revoke all on function public.inventory_lock() from public,anon,authenticated;
-- Conservar validaciones originales sin exponer una ruta que omita FIFO.
do $$ begin
 if to_regprocedure('public.receive_merchandise_pre_fifo(uuid,uuid,date,text,text,jsonb)') is null then
 alter function public.receive_merchandise(uuid,uuid,date,text,text,jsonb) rename to receive_merchandise_pre_fifo;
 alter function public.register_sale(uuid,date,text,jsonb) rename to register_sale_pre_fifo;
 alter function public.register_return(uuid,uuid,date,text,text,text,jsonb) rename to register_return_pre_fifo;
 end if;
end $$;
revoke all on function public.receive_merchandise_pre_fifo(uuid,uuid,date,text,text,jsonb),public.register_sale_pre_fifo(uuid,date,text,jsonb),public.register_return_pre_fifo(uuid,uuid,date,text,text,text,jsonb) from public,anon,authenticated;
create or replace function public.receive_merchandise(p_id uuid,p_supplier_id uuid,p_date date,p_reference text,p_notes text,p_items jsonb)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare r jsonb;i record;l uuid;existed boolean;
begin perform public.inventory_lock();select exists(select 1 from public.entries where id=p_id) into existed;
 r:=public.receive_merchandise_pre_fifo(p_id,p_supplier_id,p_date,p_reference,p_notes,p_items);if existed then return r;end if;
 for i in select * from public.entry_items where entry_id=p_id and owner_id=auth.uid() loop
 insert into public.inventory_lots(owner_id,product_id,entry_id,entry_item_id,origin,received,available,received_date) values(auth.uid(),i.product_id,p_id,i.id,'entry',i.quantity,i.quantity,p_date) returning id into l;
 insert into public.inventory_movements(owner_id,operation_id,lot_id,product_id,quantity,type) values(auth.uid(),p_id,l,i.product_id,i.quantity,'receipt');end loop;return r;end $$;
create or replace function public.register_sale(p_id uuid,p_date date,p_payment text,p_items jsonb)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare r jsonb;i record;l record;remaining integer;n integer;existed boolean;
begin perform public.inventory_lock();select exists(select 1 from public.sales where id=p_id) into existed;
 r:=public.register_sale_pre_fifo(p_id,p_date,p_payment,p_items);if existed then return r;end if;
 for i in select * from public.sale_items where sale_id=p_id and owner_id=auth.uid() order by id loop
 remaining:=i.quantity;
 for l in select * from public.inventory_lots where owner_id=auth.uid() and product_id=i.product_id and available>0 order by received_date,id for update loop
 n:=least(remaining,l.available);exit when n=0;
 update public.inventory_lots set available=available-n,revision=revision+1 where id=l.id;
 insert into public.sale_lot_details(owner_id,sale_id,sale_item_id,lot_id,quantity) values(auth.uid(),p_id,i.id,l.id,n);
 insert into public.inventory_movements(owner_id,operation_id,lot_id,product_id,quantity,type) values(auth.uid(),p_id,l.id,i.product_id,-n,'sale');remaining:=remaining-n;
 end loop;
 if remaining>0 then raise exception 'Existencias por lote insuficientes para %. No se registró la venta.',i.name;end if;end loop;
 return r;end $$;
create or replace function public.register_return(p_id uuid,p_sale_id uuid,p_date date,p_reason text,p_refund_method text,p_notes text,p_items jsonb)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare r jsonb;i record;a record;remaining integer;n integer;l uuid;existed boolean;has_links boolean;
begin perform public.inventory_lock();select exists(select 1 from public.returns where id=p_id) into existed;
 r:=public.register_return_pre_fifo(p_id,p_sale_id,p_date,p_reason,p_refund_method,p_notes,p_items);if existed then return r;end if;
 for i in select * from public.return_items where return_id=p_id and owner_id=auth.uid() order by id loop
 remaining:=i.quantity;select exists(select 1 from public.sale_lot_details where sale_item_id=i.sale_item_id) into has_links;
 for a in select * from public.sale_lot_details where sale_item_id=i.sale_item_id and owner_id=auth.uid() order by id for update loop
 n:=least(remaining,a.quantity-a.returned);if n=0 then continue;end if;
 update public.sale_lot_details set returned=returned+n where id=a.id;
 update public.inventory_lots set available=available+case when i.restock then n else 0 end,revision=revision+1 where id=a.lot_id;
 insert into public.inventory_movements(owner_id,operation_id,lot_id,product_id,quantity,type,affected_quantity) values(auth.uid(),p_id,a.lot_id,i.product_id,case when i.restock then n else 0 end,case when i.restock then 'return' else 'damaged_return' end,n);
 remaining:=remaining-n;exit when remaining=0;end loop;
 if remaining>0 then
 if has_links then raise exception 'La devolución excede la asignación a lotes';end if;
 if i.restock then
 insert into public.inventory_lots(owner_id,product_id,origin,received,available,received_date) values(auth.uid(),i.product_id,'legacy_return',remaining,remaining,p_date) returning id into l;
 insert into public.inventory_movements(owner_id,operation_id,lot_id,product_id,quantity,type) values(auth.uid(),p_id,l,i.product_id,remaining,'legacy_return');end if;end if;end loop;return r;end $$;
create or replace function public.correct_inventory_lot(p_id uuid,p_lot_id uuid,p_revision integer,p_product_id uuid,p_quantity integer,p_reason text,p_correct_sales boolean default false)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare l public.inventory_lots%rowtype;e public.entries%rowtype;p public.products%rowtype;a record;si public.sale_items%rowtype;new_line uuid;b jsonb;af jsonb;history jsonb:='[]';delta integer;r jsonb;
begin perform public.inventory_lock();
 if p_id is null then raise exception 'Identificador requerido';end if;
 select to_jsonb(c) into r from public.entry_corrections c where id=p_id and owner_id=auth.uid();if found then return r;end if;
 select * into l from public.inventory_lots where id=p_lot_id and owner_id=auth.uid() for update;
 if not found or l.entry_id is null then raise exception 'Lote no disponible para corrección';end if;
 select * into e from public.entries where id=l.entry_id and owner_id=auth.uid() for update;
 if e.status='cancelled' then raise exception 'La entrada está anulada';end if;
 if p_revision is distinct from l.revision then raise exception 'El lote cambió. Actualiza y revisa las ventas nuevamente.';end if;
 if p_reason is null or length(trim(p_reason)) not between 1 and 500 then raise exception 'Indica un motivo de hasta 500 caracteres';end if;
 if p_quantity is null or p_quantity not between 0 and 9999 then raise exception 'Cantidad corregida: entero entre 0 y 9999';end if;
 select * into p from public.products where id=p_product_id and owner_id=auth.uid() for update;
 if not found or not exists(select 1 from public.product_suppliers where product_id=p.id and supplier_id=e.supplier_id and owner_id=auth.uid()) then raise exception 'Selecciona un producto del mismo proveedor';end if;
 delta:=p_quantity-l.received;if l.available+delta<0 then raise exception 'La cantidad corregida es menor a la mercancía que ya salió del lote';end if;
 if l.product_id=p.id and delta=0 then raise exception 'No hay cambios que guardar';end if;
 b:=to_jsonb(l);
 if l.product_id<>p.id then
 if exists(select 1 from public.sale_lot_details where lot_id=l.id) and p_correct_sales is distinct from true then raise exception 'Confirma la corrección de las ventas relacionadas';end if;
 if exists(select 1 from public.return_items ri join public.sale_lot_details linked on linked.sale_item_id=ri.sale_item_id where linked.lot_id=l.id) then raise exception 'Hay devoluciones relacionadas. Requiere revisión manual antes de cambiar el producto.';end if;
 for a in select * from public.sale_lot_details where lot_id=l.id order by id for update loop
 select * into si from public.sale_items where id=a.sale_item_id for update;
 history:=history||jsonb_build_array(jsonb_build_object('sale_id',a.sale_id,'item',to_jsonb(si),'allocation_id',a.id,'affected_quantity',a.quantity));
 if si.quantity=a.quantity then
 update public.sale_items set product_id=p.id,kind=p.kind,name=p.name,color=p.color,size=p.size where id=si.id;
 else
 update public.sale_items set quantity=quantity-a.quantity where id=si.id;
 insert into public.sale_items(owner_id,sale_id,product_id,kind,name,color,size,quantity,price,cost) values(auth.uid(),si.sale_id,p.id,p.kind,p.name,p.color,p.size,a.quantity,si.price,si.cost) returning id into new_line;
 update public.sale_lot_details set sale_item_id=new_line where id=a.id;
 end if;end loop;end if;
 update public.products set stock=stock-l.available,updated_at=now() where id=l.product_id and owner_id=auth.uid();
 insert into public.inventory_movements(owner_id,operation_id,lot_id,product_id,quantity,type) values(auth.uid(),p_id,l.id,l.product_id,-l.available,'correction_out');
 update public.inventory_lots set product_id=p.id,received=p_quantity,available=available+delta,revision=revision+1 where id=l.id returning to_jsonb(inventory_lots.*) into af;
 update public.products set stock=stock+l.available+delta,updated_at=now() where id=p.id and owner_id=auth.uid();
 insert into public.inventory_movements(owner_id,operation_id,lot_id,product_id,quantity,type) values(auth.uid(),p_id,l.id,p.id,l.available+delta,'correction_in');
 insert into public.entry_corrections(id,owner_id,lot_id,entry_id,reason,before,after,sales_before) values(p_id,auth.uid(),l.id,e.id,trim(p_reason),b,af,history) returning to_jsonb(entry_corrections.*) into r;
 return r;end $$;
create or replace function public.cancel_entry(p_id uuid,p_reason text)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare e public.entries%rowtype;l record;r jsonb;
begin perform public.inventory_lock();select * into e from public.entries where id=p_id and owner_id=auth.uid() for update;
 if not found then raise exception 'Entrada no encontrada';end if;
 if e.status<>'cancelled' then
 if p_reason is null or length(trim(p_reason)) not between 1 and 500 then raise exception 'Indica un motivo de hasta 500 caracteres';end if;
 if not exists(select 1 from public.inventory_lots where entry_id=p_id) then raise exception 'Entrada anterior a FIFO: requiere conciliación manual';end if;
 if exists(select 1 from public.sale_lot_details a join public.inventory_lots linked_lot on linked_lot.id=a.lot_id where linked_lot.entry_id=p_id) then raise exception 'La entrada tiene ventas relacionadas. Usa Corregir lote.';end if;
 for l in select * from public.inventory_lots where entry_id=p_id and owner_id=auth.uid() order by id for update loop
 update public.products set stock=stock-l.available,updated_at=now() where id=l.product_id and owner_id=auth.uid();
 insert into public.inventory_movements(owner_id,operation_id,lot_id,product_id,quantity,type) values(auth.uid(),p_id,l.id,l.product_id,-l.available,'cancellation');
 update public.inventory_lots set available=0,revision=revision+1 where id=l.id;end loop;
 update public.entries set status='cancelled',cancel_reason=trim(p_reason),cancelled_at=now(),cancelled_by=auth.uid() where id=p_id;end if;
 select to_jsonb(x)||jsonb_build_object('items',(select jsonb_agg(to_jsonb(i)) from public.entry_items i where entry_id=p_id)) into r from public.entries x where id=p_id;return r;end $$;
-- Instantánea consistente; evita mezclar saldos y asignaciones de distintas consultas.
create or replace function public.inventory_lot_context() returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
begin perform public.inventory_lock();return jsonb_build_object(
 'lots',coalesce((select jsonb_agg(to_jsonb(l)) from public.inventory_lots l where owner_id=auth.uid()),'[]'::jsonb),
 'allocations',coalesce((select jsonb_agg(to_jsonb(a)) from public.sale_lot_details a where owner_id=auth.uid()),'[]'::jsonb),
 'corrections',coalesce((select jsonb_agg(to_jsonb(c) order by created_at) from public.entry_corrections c where owner_id=auth.uid()),'[]'::jsonb),
 'movements',coalesce((select jsonb_agg(to_jsonb(m) order by created_at) from public.inventory_movements m where owner_id=auth.uid()),'[]'::jsonb),
 'entries',coalesce((select jsonb_agg(to_jsonb(e)) from public.entries e where owner_id=auth.uid()),'[]'::jsonb),
 'sales',coalesce((select jsonb_agg(to_jsonb(s)) from public.sales s where owner_id=auth.uid()),'[]'::jsonb),
 'returns',coalesce((select jsonb_agg(jsonb_build_object('id',r.id,'items',(select jsonb_agg(to_jsonb(i)) from public.return_items i where return_id=r.id))) from public.returns r where owner_id=auth.uid()),'[]'::jsonb));end $$;
revoke all on function public.receive_merchandise(uuid,uuid,date,text,text,jsonb),public.register_sale(uuid,date,text,jsonb),public.register_return(uuid,uuid,date,text,text,text,jsonb),public.correct_inventory_lot(uuid,uuid,integer,uuid,integer,text,boolean),public.cancel_entry(uuid,text),public.inventory_lot_context() from public,anon;
grant execute on function public.receive_merchandise(uuid,uuid,date,text,text,jsonb),public.register_sale(uuid,date,text,jsonb),public.register_return(uuid,uuid,date,text,text,text,jsonb),public.correct_inventory_lot(uuid,uuid,integer,uuid,integer,text,boolean),public.cancel_entry(uuid,text),public.inventory_lot_context() to authenticated;
create or replace function public.inventory_lot_status() returns integer language plpgsql security definer set search_path=public,pg_temp as $$
begin if auth.uid() is null then raise exception 'Inicia sesión';end if;return 7;end $$;
revoke all on function public.inventory_lot_status() from public,anon;
grant execute on function public.inventory_lot_status() to authenticated;
commit;

-- Ejecutar después de 007. No cambia asignaciones de ventas ya registradas.
begin;
alter table public.inventory_lots add column if not exists fifo_registered_at timestamptz;
update public.inventory_lots l set fifo_registered_at=coalesce((select e.created_at from public.entries e where e.id=l.entry_id),l.created_at) where l.fifo_registered_at is null;
alter table public.inventory_lots alter column fifo_registered_at set default clock_timestamp();
alter table public.inventory_lots alter column fifo_registered_at set not null;
drop index if exists public.inventory_lots_fifo;
create index inventory_lots_fifo on public.inventory_lots(owner_id,product_id,received_date,fifo_registered_at,id) where available>0;
create table if not exists public.sale_lot_corrections(
 id uuid primary key,owner_id uuid not null references auth.users(id),sale_id uuid not null references public.sales(id),
 allocation_id uuid not null references public.sale_lot_details(id),source_lot_id uuid not null references public.inventory_lots(id),target_lot_id uuid not null references public.inventory_lots(id),
 quantity integer not null check(quantity>0),reason text not null check(length(trim(reason)) between 1 and 500),before jsonb not null,after jsonb not null,created_at timestamptz not null default clock_timestamp()
);
alter table public.sale_lot_corrections enable row level security;
drop policy if exists owner_read on public.sale_lot_corrections;
create policy owner_read on public.sale_lot_corrections for select to authenticated using(owner_id=(select auth.uid()));
revoke all on public.sale_lot_corrections from public,anon,authenticated;
grant select on public.sale_lot_corrections to authenticated;
create or replace function public.reassign_sale_lot(p_id uuid,p_allocation_id uuid,p_source_lot_id uuid,p_target_lot_id uuid,p_source_revision integer,p_target_revision integer,p_reason text,p_confirmed boolean)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare a public.sale_lot_details%rowtype;src public.inventory_lots%rowtype;dst public.inventory_lots%rowtype;s public.sales%rowtype;si public.sale_items%rowtype;p public.products%rowtype;new_line uuid;b jsonb;af jsonb;r jsonb;at_sale bigint;
begin
 perform public.inventory_lock();
 if p_id is null then raise exception 'Identificador requerido';end if;
 select to_jsonb(c) into r from public.sale_lot_corrections c where id=p_id and owner_id=auth.uid();if found then return r;end if;
 if p_confirmed is distinct from true then raise exception 'Confirma el producto y lote realmente entregados';end if;
 if p_reason is null or length(trim(p_reason)) not between 1 and 500 then raise exception 'Indica un motivo de hasta 500 caracteres';end if;
 select * into a from public.sale_lot_details where id=p_allocation_id and owner_id=auth.uid() for update;
 if not found then raise exception 'Asignación no disponible';end if;
 select * into src from public.inventory_lots where id=a.lot_id and owner_id=auth.uid() for update;
 select * into dst from public.inventory_lots where id=p_target_lot_id and owner_id=auth.uid() for update;
 if not found then raise exception 'Lote de destino no disponible';end if;
 if src.id=dst.id then raise exception 'Selecciona un lote distinto al actual';end if;
 if src.id is distinct from p_source_lot_id or src.revision is distinct from p_source_revision or dst.revision is distinct from p_target_revision then raise exception 'Los lotes cambiaron. Actualiza y revisa nuevamente.';end if;
 select * into s from public.sales where id=a.sale_id and owner_id=auth.uid() for update;
 select * into si from public.sale_items where id=a.sale_item_id and owner_id=auth.uid() for update;
 if si.product_id<>src.product_id then raise exception 'La partida no coincide con el lote. Requiere revisión.';end if;
 if a.returned>0 or exists(select 1 from public.return_items where sale_item_id=si.id) then raise exception 'Esta partida tiene devoluciones. Requiere conciliación manual.';end if;
 if exists(select 1 from public.entries where id in(src.entry_id,dst.entry_id) and status='cancelled') then raise exception 'No se pueden usar entradas anuladas';end if;
 if dst.available<a.quantity then raise exception 'El lote de destino no tiene suficientes existencias';end if;
 if src.available+a.quantity>src.received then raise exception 'El reintegro excedería lo recibido en el lote de origen';end if;
 if dst.received_date>s.sale_date or dst.fifo_registered_at>s.created_at then raise exception 'El lote de destino es posterior a la venta';end if;
 if exists(select 1 from public.entry_corrections c where c.lot_id=dst.id and c.before->>'product_id'<>c.after->>'product_id' and c.created_at>s.created_at) then raise exception 'El producto del lote de destino cambió después de la venta. Requiere conciliación manual.';end if;
 select coalesce(sum(quantity),0) into at_sale from public.inventory_movements where lot_id=dst.id and created_at<=s.created_at;
 if at_sale<a.quantity then raise exception 'No se acredita saldo suficiente en el destino al registrar la venta';end if;
 select * into p from public.products where id=dst.product_id and owner_id=auth.uid() for update;
 if not found then raise exception 'Producto de destino no disponible';end if;
 b:=jsonb_build_object('allocation',to_jsonb(a),'item',to_jsonb(si),'source',to_jsonb(src),'target',to_jsonb(dst));
 -- Dividir la partida mantiene las otras asignaciones y evita mezclar productos.
 if si.quantity=a.quantity then
 update public.sale_items set product_id=p.id,kind=p.kind,name=p.name,color=p.color,size=p.size where id=si.id;
 new_line:=si.id;
 else
 update public.sale_items set quantity=quantity-a.quantity where id=si.id;
 insert into public.sale_items(owner_id,sale_id,product_id,kind,name,color,size,quantity,price,cost) values(auth.uid(),si.sale_id,p.id,p.kind,p.name,p.color,p.size,a.quantity,si.price,si.cost) returning id into new_line;
 end if;
 update public.inventory_lots set available=available+a.quantity,revision=revision+1 where id=src.id;
 update public.inventory_lots set available=available-a.quantity,revision=revision+1 where id=dst.id;
 update public.products set stock=stock+a.quantity,updated_at=now() where id=src.product_id and owner_id=auth.uid();
 update public.products set stock=stock-a.quantity,updated_at=now() where id=dst.product_id and owner_id=auth.uid();
 insert into public.inventory_movements(owner_id,operation_id,lot_id,product_id,quantity,type) values
 (auth.uid(),p_id,src.id,src.product_id,a.quantity,'sale_reassignment_in'),(auth.uid(),p_id,dst.id,dst.product_id,-a.quantity,'sale_reassignment_out');
 update public.sale_lot_details set lot_id=dst.id,sale_item_id=new_line where id=a.id;
 af:=jsonb_build_object('allocation',(select to_jsonb(x) from public.sale_lot_details x where id=a.id),'item',(select to_jsonb(x) from public.sale_items x where id=new_line),'source',(select to_jsonb(x) from public.inventory_lots x where id=src.id),'target',(select to_jsonb(x) from public.inventory_lots x where id=dst.id));
 insert into public.sale_lot_corrections(id,owner_id,sale_id,allocation_id,source_lot_id,target_lot_id,quantity,reason,before,after) values(p_id,auth.uid(),s.id,a.id,src.id,dst.id,a.quantity,trim(p_reason),b,af) returning to_jsonb(sale_lot_corrections.*) into r;
 return r;
end $$;
revoke all on function public.reassign_sale_lot(uuid,uuid,uuid,uuid,integer,integer,text,boolean) from public,anon;
grant execute on function public.reassign_sale_lot(uuid,uuid,uuid,uuid,integer,integer,text,boolean) to authenticated;
create or replace function public.register_sale(p_id uuid,p_date date,p_payment text,p_items jsonb)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare r jsonb;i record;l record;remaining integer;n integer;existed boolean;
begin perform public.inventory_lock();select exists(select 1 from public.sales where id=p_id) into existed;
 r:=public.register_sale_pre_fifo(p_id,p_date,p_payment,p_items);if existed then return r;end if;
 for i in select * from public.sale_items where sale_id=p_id and owner_id=auth.uid() order by id loop
 remaining:=i.quantity;
 for l in select * from public.inventory_lots where owner_id=auth.uid() and product_id=i.product_id and available>0 order by received_date,fifo_registered_at,id for update loop
 n:=least(remaining,l.available);exit when n=0;
 update public.inventory_lots set available=available-n,revision=revision+1 where id=l.id;
 insert into public.sale_lot_details(owner_id,sale_id,sale_item_id,lot_id,quantity) values(auth.uid(),p_id,i.id,l.id,n);
 insert into public.inventory_movements(owner_id,operation_id,lot_id,product_id,quantity,type) values(auth.uid(),p_id,l.id,i.product_id,-n,'sale');remaining:=remaining-n;
 end loop;
 if remaining>0 then raise exception 'Existencias por lote insuficientes para %. No se registró la venta.',i.name;end if;end loop;
 return r;end $$;
create or replace function public.inventory_lot_context() returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
begin perform public.inventory_lock();return jsonb_build_object(
 'lots',coalesce((select jsonb_agg(to_jsonb(l)) from public.inventory_lots l where owner_id=auth.uid()),'[]'::jsonb),
 'allocations',coalesce((select jsonb_agg(to_jsonb(a)) from public.sale_lot_details a where owner_id=auth.uid()),'[]'::jsonb),
 'corrections',coalesce((select jsonb_agg(to_jsonb(c) order by created_at) from public.entry_corrections c where owner_id=auth.uid()),'[]'::jsonb),
 'movements',coalesce((select jsonb_agg(to_jsonb(m) order by created_at) from public.inventory_movements m where owner_id=auth.uid()),'[]'::jsonb),
 'entries',coalesce((select jsonb_agg(to_jsonb(e)) from public.entries e where owner_id=auth.uid()),'[]'::jsonb),
 'sale_corrections',coalesce((select jsonb_agg(to_jsonb(c) order by created_at) from public.sale_lot_corrections c where owner_id=auth.uid()),'[]'::jsonb),
 'sales',coalesce((select jsonb_agg(to_jsonb(s)||jsonb_build_object('items',(select jsonb_agg(to_jsonb(i)) from public.sale_items i where sale_id=s.id))) from public.sales s where owner_id=auth.uid()),'[]'::jsonb),
 'returns',coalesce((select jsonb_agg(jsonb_build_object('id',r.id,'items',(select jsonb_agg(to_jsonb(i)) from public.return_items i where return_id=r.id))) from public.returns r where owner_id=auth.uid()),'[]'::jsonb));end $$;
create or replace function public.inventory_lot_status() returns integer language plpgsql security definer set search_path=public,pg_temp as $$
begin if auth.uid() is null then raise exception 'Inicia sesión';end if;return 8;end $$;
revoke all on function public.inventory_lot_status() from public,anon;
grant execute on function public.inventory_lot_status() to authenticated;
commit;
