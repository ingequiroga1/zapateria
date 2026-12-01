import React,{useRef,useState} from 'react';
import {labelName,dateLabel,money} from './domain.js';
import {compareLots,reassignmentProblem} from './fifo.js';
import {saveSaleLotCorrection} from './data.js';
export default function SaleLotCorrection({ctx,allocation,data,client,busy,setBusy,onDone,onCancel}){
 const source=ctx.lots.find(l=>l.id===allocation.lot_id),sale=ctx.sales.find(s=>s.id===allocation.sale_id);
 const [productId,setProductId]=useState(source.product_id),[targetId,setTargetId]=useState(''),[reason,setReason]=useState(''),[confirmed,setConfirmed]=useState(false),[error,setError]=useState('');
 const request=useRef(null),flight=useRef(false),operation=useRef(crypto.randomUUID());
 const target=ctx.lots.find(l=>l.id===targetId),problem=reassignmentProblem(ctx,allocation,target),product=id=>data.products.find(p=>p.id===id);
 const origin=l=>ctx.entries.find(e=>e.id===l?.entry_id)?.folio||(l?.origin==='opening'?'Saldo inicial':'Devolución antigua');
 const line=sale?.items?.find(i=>i.id===allocation.sale_item_id),qty=allocation.quantity;
 async function submit(e){e.preventDefault();if(flight.current)return;flight.current=true;setBusy(true);setError('');
 const p=request.current||{id:operation.current,allocation_id:allocation.id,source_lot_id:source.id,target_lot_id:target.id,source_revision:source.revision,target_revision:target.revision,reason,confirmed};request.current=p;
 try{await saveSaleLotCorrection(client,p);request.current=null;await onDone()}catch(e){setError(e.message);if(!client||e.code)request.current=null}finally{setBusy(false);flight.current=false}}
 return <form onSubmit={submit} className="sale-lot-correction"><h3>Corregir producto / lote de la venta</h3><p><b>{sale?.folio}</b> · {qty} pieza(s) asignadas a {origin(source)}.</p><p>Elige el producto que realmente entregaste y el lote del que debió descontarse. Se corrige esta asignación completa; las otras partidas de la venta se conservan.</p>
 <fieldset disabled={busy||!!request.current}><label>Producto realmente vendido<select value={productId} onChange={e=>{setProductId(e.target.value);setTargetId('');setConfirmed(false)}}>{data.products.map(p=><option key={p.id} value={p.id}>{labelName(p)}</option>)}</select></label>
 <label>Lote correcto de origen<select required value={targetId} onChange={e=>{setTargetId(e.target.value);setConfirmed(false)}}><option value="">Selecciona el lote correcto</option>{ctx.lots.filter(l=>l.product_id===productId&&l.id!==source.id).sort(compareLots).map(l=><option key={l.id} value={l.id}>{origin(l)} · {dateLabel(l.received_date)} · {l.available} disponibles · {l.id.slice(0,8)}</option>)}</select></label>
 {target&&<div className="cancellation-info"><h4>Vista previa del ajuste</h4><p>{origin(source)} · {labelName(product(source.product_id)||{})}: <b>{source.available} → {source.available+qty}</b>.</p><p>{origin(target)} · {labelName(product(target.product_id)||{})}: <b>{target.available} → {target.available-qty}</b>.</p><p>La venta quedará con {qty} pieza(s) de <b>{labelName(product(target.product_id)||{})}</b>. {line?`Precio cobrado por pieza: ${money(line.price)}.`:''} El importe total, fecha y forma de pago no cambian.</p><p>Es una corrección de registro. No es una devolución física ni genera reembolso.</p></div>}
 {problem&&<p role="alert" className="error-text">{problem}</p>}
 <label>Motivo de la corrección de venta<textarea required maxLength="500" value={reason} onChange={e=>setReason(e.target.value)}/></label>
 <label className="check-label"><input type="checkbox" required checked={confirmed} onChange={e=>setConfirmed(e.target.checked)}/>Verifiqué el producto entregado y el lote de origen seleccionado.</label></fieldset>
 {error&&<p role="alert" className="error-text">{error}</p>}<div className="modal-footer"><button type="button" className="secondary" disabled={busy} onClick={onCancel}>Cancelar corrección de venta</button><button className="primary" disabled={busy||!!problem||!confirmed||!reason.trim()}>{busy?'Guardando…':request.current?'Reintentar sin duplicar':'Confirmar corrección de venta'}</button></div>
 {request.current&&<p className="hint">Si la conexión se interrumpió, reintenta esta misma solicitud. No se repetirá el movimiento.</p>}
 </form>
}
