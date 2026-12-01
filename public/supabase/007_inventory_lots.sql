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
