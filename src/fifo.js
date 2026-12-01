// Una fecha de recepción puede ser compartida por varias entradas.
export const compareLots=(a,b)=>a.received_date.localeCompare(b.received_date)||(Date.parse(a.fifo_registered_at||a.created_at)||0)-(Date.parse(b.fifo_registered_at||b.created_at)||0)||a.id.localeCompare(b.id);
export function allocationHasReturns(context,allocation){return allocation.returned>0||(context.returns||[]).some(r=>r.items?.some(i=>i.sale_item_id===allocation.sale_item_id))}
export function reassignmentProblem(context,allocation,target){
 const source=context.lots.find(l=>l.id===allocation?.lot_id),sale=context.sales.find(s=>s.id===allocation?.sale_id);
 if(!source||!sale||!target) return 'Selecciona un lote de destino.';
 if(source.id===target.id)return 'Selecciona un lote distinto al actual.';
 if(context.entries.some(e=>(e.id===source.entry_id||e.id===target.entry_id)&&e.status==='cancelled'))return 'No se pueden usar entradas anuladas.';
 if(allocationHasReturns(context,allocation))return 'Esta partida tiene devoluciones. Requiere conciliación manual.';
 if(target.available<allocation.quantity)return 'El lote de destino no tiene suficientes existencias.';
 if(source.available+allocation.quantity>source.received)return 'El reintegro excedería lo recibido en el lote de origen.';
 if(target.received_date>sale.sale_date)return 'El lote de destino tiene fecha posterior a la venta.';
 const registered=target.fifo_registered_at||target.created_at;
 if(!sale.created_at||!registered)return 'No hay hora de registro verificable para esta venta o lote. Requiere conciliación manual.';
 if(Date.parse(registered)>Date.parse(sale.created_at))return 'El lote de destino se registró después de la venta.';
 // Evita atribuir a una venta stock que llegó después o cambió de producto después.
 if((context.corrections||[]).some(c=>c.lot_id===target.id&&c.before.product_id!==c.after.product_id&&Date.parse(c.created_at)>Date.parse(sale.created_at)))return 'El producto del lote de destino cambió después de la venta. Requiere conciliación manual.';
 const atSale=context.movements.filter(m=>m.lot_id===target.id&&Date.parse(m.created_at)<=Date.parse(sale.created_at)).reduce((n,m)=>n+m.quantity,0);
 if(atSale<allocation.quantity)return 'No se acredita saldo suficiente en el destino al registrar la venta.';
 return '';
}
