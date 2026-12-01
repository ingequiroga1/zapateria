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
