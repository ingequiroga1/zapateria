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
