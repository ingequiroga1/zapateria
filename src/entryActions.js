import {variantKey} from './domain.js';
export const isCancelled=e=>e.status==='cancelled';
export function matchesProduct(item,product){return item.product_id?item.product_id===product.id:variantKey(item)===variantKey(product)}
export function applyDemoCancelEntry(state,id,reason){
 const entry=state.entries.find(e=>e.id===id);
 if(!entry)throw Error('Entrada no encontrada.');
 if(isCancelled(entry))return {state,entry};
 reason=reason.trim();if(!reason||reason.length>500)throw Error('Escribe un motivo de entre 1 y 500 caracteres.');
 const quantities=new Map();
 for(const item of entry.items){
  const product=state.products.find(p=>matchesProduct(item,p));
  if(!product)throw Error('No se puede identificar un producto de esta entrada antigua. Requiere revisión manual.');
  quantities.set(product.id,(quantities.get(product.id)||0)+Number(item.quantity));
 }
 for(const [pid,qty] of quantities){
  if([...(state.sales||[]),...(state.returns||[])].some(m=>m.items.some(i=>i.product_id===pid)))throw Error('Un producto tiene ventas o devoluciones registradas. Requiere una corrección de inventario revisada.');
  if(state.products.find(p=>p.id===pid).stock<qty)throw Error('Existencias insuficientes para anular esta entrada.');
 }
 const cancelled={...entry,status:'cancelled',cancelled_at:new Date().toISOString(),cancel_reason:reason};
 return {entry:cancelled,state:{...state,entries:state.entries.map(e=>e.id===id?cancelled:e),products:state.products.map(p=>({...p,stock:p.stock-(quantities.get(p.id)||0)}))}};
}
export function buildLabels(items,counts,date){
 const labels=[];
 items.forEach((item,i)=>{const n=Number(counts[i]);if(!Number.isInteger(n)||n<0||n>1000)throw Error('Las copias deben ser enteros entre 0 y 1,000.');for(let j=0;j<n;j++)labels.push({...item,entry_date:date})});
 if(!labels.length||labels.length>1000)throw Error('Selecciona entre 1 y 1,000 etiquetas por impresión.');
 return labels;
}
