import {compareLots,reassignmentProblem} from './fifo.js';
import {applyDemoEntry,applyDemoSale} from './domain.js';
import {applyDemoReturn,demoSaleLines} from './returnDomain.js';
const uid=()=>crypto.randomUUID();
const now=()=>new Date().toISOString();
export function migrateLots(state){
 state={...state,sales:(state.sales??[]).map(s=>({...s,created_at:s.created_at||(state.movements||[]).find(m=>m.type==='sale'&&m.operation_id===s.id)?.created_at||null})),returns:state.returns??[],sale_corrections:state.sale_corrections??[]};
 if(state.lot_version===1)state={...state,lots:state.lots.map(l=>({...l,fifo_registered_at:l.fifo_registered_at||l.created_at||state.entries.find(e=>e.id===l.entry_id)?.created_at||state.movements.find(m=>m.lot_id===l.id&&['receipt','opening','legacy_return'].includes(m.type))?.created_at||null}))};
 if(state.lot_version===1)return state;
 const lots=state.products.filter(p=>p.stock>0).map(p=>({id:uid(),product_id:p.id,entry_id:null,origin:'opening',fifo_registered_at:now(),received:p.stock,available:p.stock,received_date:'0001-01-01',revision:0}));
 return {...state,lot_version:1,lots,allocations:[],corrections:[],movements:lots.map(l=>({id:uid(),operation_id:l.id,lot_id:l.id,product_id:l.product_id,quantity:l.available,type:'opening',created_at:now()}))};
}
function move(s,op,l,qty,type,affected_quantity=null){s.movements.push({id:uid(),operation_id:op,lot_id:l.id,product_id:l.product_id,quantity:qty,type,affected_quantity,created_at:now()})}
function copy(s){return structuredClone(migrateLots(s))}
export function receiveLots(state,payload){
 const s=copy(state);if(s.entries.some(e=>e.id===payload.id))return {state,entry:s.entries.find(e=>e.id===payload.id)};
 const r=applyDemoEntry(s,payload);r.entry.items.forEach(i=>{i.id=uid();const l={id:uid(),product_id:i.product_id,entry_id:payload.id,entry_item_id:i.id,origin:'entry',fifo_registered_at:r.entry.created_at,received:Number(i.quantity),available:Number(i.quantity),received_date:payload.entry_date,revision:0};r.state.lots.push(l);move(r.state,payload.id,l,l.available,'receipt')});return r;
}
export function sellLots(state,payload){
 const s=copy(state);if((s.sales||[]).some(e=>e.id===payload.id))return {state,sale:s.sales.find(e=>e.id===payload.id)};
 const r=applyDemoSale(s,payload);r.sale.created_at=now();r.sale.items.forEach(i=>{i.id=uid();let left=i.quantity;
 for(const l of r.state.lots.filter(l=>l.product_id===i.product_id&&l.available>0).sort(compareLots)){const n=Math.min(left,l.available);if(!n)break;l.available-=n;l.revision++;left-=n;r.state.allocations.push({id:uid(),sale_id:payload.id,sale_item_id:i.id,lot_id:l.id,quantity:n,returned:0});move(r.state,payload.id,l,-n,'sale')}
 if(left)throw Error('Existencias por lote insuficientes. No se registró la venta.');});return r;
}
export function returnLots(state,payload){
 const s=copy(state);if((s.returns||[]).some(e=>e.id===payload.id))return {state,returned:s.returns.find(e=>e.id===payload.id)};
 const r=applyDemoReturn(s,payload);
 for(const i of r.returned.items){let left=i.quantity;const allocations=r.state.allocations.filter(a=>a.sale_item_id===i.sale_item_id).sort((a,b)=>a.id.localeCompare(b.id));
 for(const a of allocations){const n=Math.min(left,a.quantity-a.returned);if(!n)continue;a.returned+=n;left-=n;const l=r.state.lots.find(l=>l.id===a.lot_id);l.revision++;if(i.restock)l.available+=n;move(r.state,payload.id,l,i.restock?n:0,i.restock?'return':'damaged_return',n);if(!left)break}
 if(left){if(allocations.length)throw Error('La devolución excede la asignación a lotes.');if(i.restock){const l={id:uid(),product_id:i.product_id,entry_id:null,origin:'legacy_return',fifo_registered_at:now(),received:left,available:left,received_date:payload.return_date,revision:0};r.state.lots.push(l);move(r.state,payload.id,l,left,'legacy_return')}}
 }return r;
}
export function correctLot(state,p){
 const s=copy(state),previous=s.corrections.find(c=>c.id===p.id);if(previous)return {state,correction:previous};
 const l=s.lots.find(l=>l.id===p.lot_id),e=l&&s.entries.find(e=>e.id===l.entry_id),target=s.products.find(x=>x.id===p.product_id);
 if(!l||!e||e.status==='cancelled')throw Error('El lote no está disponible para corrección.');
 if(l.revision!==p.revision)throw Error('El lote cambió. Actualiza y revisa las ventas nuevamente.');
 if(!p.reason?.trim()||p.reason.length>500)throw Error('Indica un motivo de hasta 500 caracteres.');
 if(!target||!target.supplier_ids?.includes(e.supplier_id))throw Error('Selecciona un producto del mismo proveedor.');
 if(!Number.isInteger(p.quantity)||p.quantity<0||p.quantity>9999)throw Error('Cantidad corregida: entero entre 0 y 9999.');
 const links=s.allocations.filter(a=>a.lot_id===l.id),changed=l.product_id!==target.id,delta=p.quantity-l.received;
 if(l.available+delta<0)throw Error('La cantidad corregida es menor a la mercancía que ya salió del lote.');
 if(changed&&links.length){if(!p.correct_sales)throw Error('Confirma la corrección de las ventas relacionadas.');if(links.some(a=>s.returns?.some(r=>r.items.some(i=>i.sale_item_id===a.sale_item_id))))throw Error('Hay devoluciones relacionadas. Requiere revisión manual antes de cambiar el producto.');}
 if(!changed&&!delta)throw Error('No hay cambios que guardar.');
 const before=structuredClone(l),salesBefore=[];
 if(changed)for(const a of links){const sale=s.sales.find(v=>v.id===a.sale_id),line=sale.items.find(i=>i.id===a.sale_item_id);salesBefore.push({sale_id:sale.id,item:structuredClone(line),allocation_id:a.id,affected_quantity:a.quantity});const replacement={...line,product_id:target.id,kind:target.kind,name:target.name,color:target.color,size:target.size,quantity:a.quantity};if(line.quantity===a.quantity)Object.assign(line,replacement);else{line.quantity-=a.quantity;replacement.id=uid();sale.items.push(replacement);a.sale_item_id=replacement.id;}}
 s.products.find(x=>x.id===l.product_id).stock-=l.available;move(s,p.id,l,-l.available,'correction_out');l.product_id=target.id;l.received=p.quantity;l.available+=delta;l.revision++;target.stock+=l.available;move(s,p.id,l,l.available,'correction_in');
 if(s.products.some(x=>x.stock<0))throw Error('La corrección produciría inventario negativo.');
 const correction={id:p.id,lot_id:l.id,entry_id:e.id,reason:p.reason.trim(),before,after:structuredClone(l),sales_before:salesBefore,created_at:now(),owner_id:'demo'};s.corrections.push(correction);return {state:s,correction};
}
export function cancelLots(state,id,reason){const s=copy(state),e=s.entries.find(e=>e.id===id);if(!e)throw Error('Entrada no encontrada.');if(e.status==='cancelled')return {state,entry:e};if(!reason?.trim()||reason.length>500)throw Error('Indica un motivo de hasta 500 caracteres.');const lots=s.lots.filter(l=>l.entry_id===id);if(!lots.length)throw Error('Entrada anterior a FIFO: requiere conciliación manual.');if(s.allocations.some(a=>lots.some(l=>l.id===a.lot_id)))throw Error('La entrada tiene ventas relacionadas. Usa Corregir lote.');for(const l of lots){s.products.find(p=>p.id===l.product_id).stock-=l.available;move(s,id,l,-l.available,'cancellation');l.available=0;l.revision++;}if(s.products.some(p=>p.stock<0))throw Error('Existencias insuficientes.');Object.assign(e,{status:'cancelled',cancel_reason:reason.trim(),cancelled_at:now()});return {state:s,entry:e}}

export function reassignSaleLot(state,p){
 const s=copy(state),previous=s.sale_corrections.find(c=>c.id===p.id);if(previous)return {state,correction:previous};
 if(!p.id||!p.reason?.trim()||p.reason.length>500)throw Error('Indica un motivo de hasta 500 caracteres.');
 if(p.confirmed!==true)throw Error('Confirma el producto y lote realmente entregados.');
 const a=s.allocations.find(a=>a.id===p.allocation_id),source=s.lots.find(l=>l.id===a?.lot_id),target=s.lots.find(l=>l.id===p.target_lot_id);
 if(!a||!source||!target)throw Error('Asignación o lote no disponible.');
 if(source.id!==p.source_lot_id||source.revision!==p.source_revision||target.revision!==p.target_revision)throw Error('Los lotes cambiaron. Actualiza y revisa nuevamente.');
 const problem=reassignmentProblem(s,a,target);if(problem)throw Error(problem);
 const sale=s.sales.find(v=>v.id===a.sale_id),line=sale.items.find(i=>i.id===a.sale_item_id),product=s.products.find(x=>x.id===target.product_id);
 if(!line||!product||line.product_id!==source.product_id)throw Error('La partida no coincide con el lote. Requiere revisión.');
 const before={allocation:structuredClone(a),item:structuredClone(line),source:structuredClone(source),target:structuredClone(target)};
 const replacement={...line,product_id:product.id,kind:product.kind,name:product.name,color:product.color,size:product.size,quantity:a.quantity};
 if(line.quantity===a.quantity)Object.assign(line,replacement);else{line.quantity-=a.quantity;replacement.id=uid();sale.items.push(replacement);a.sale_item_id=replacement.id;}
 source.available+=a.quantity;source.revision++;target.available-=a.quantity;target.revision++;
 s.products.find(p=>p.id===source.product_id).stock+=a.quantity;product.stock-=a.quantity;
 if(s.products.some(p=>p.stock<0))throw Error('La corrección produciría inventario negativo.');
 move(s,p.id,source,a.quantity,'sale_reassignment_in');move(s,p.id,target,-a.quantity,'sale_reassignment_out');a.lot_id=target.id;
 const correction={id:p.id,owner_id:'demo',sale_id:sale.id,allocation_id:a.id,source_lot_id:source.id,target_lot_id:target.id,quantity:a.quantity,reason:p.reason.trim(),before,after:{allocation:structuredClone(a),item:structuredClone(sale.items.find(i=>i.id===a.sale_item_id)),source:structuredClone(source),target:structuredClone(target)},created_at:now()};
 s.sale_corrections.push(correction);return {state:s,correction};
}
