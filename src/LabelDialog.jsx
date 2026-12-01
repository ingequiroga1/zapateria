import React,{useEffect,useRef,useState} from 'react';
import {labelName,money,dateLabel} from './domain.js';
import {buildLabels} from './entryActions.js';
import {productLabelEntries,entryForLabels} from './data.js';
export default function LabelDialog({target,client,onClose,onPrint}){
 const dialog=useRef(null);
 const [entries,setEntries]=useState(target.entry?[target.entry]:[]),[entryId,setEntryId]=useState(target.entry?.id||''),[counts,setCounts]=useState(target.entry?target.entry.items.map(i=>String(i.quantity)):['1']),[size,setSize]=useState('a4-30x20'),[mode,setMode]=useState(target.entry?'original':'current'),[error,setError]=useState(''),[loading,setLoading]=useState(true);
 useEffect(()=>{dialog.current.showModal();let live=true;const request=target.entry?entryForLabels(client,target.entry.id).then(e=>[e]):productLabelEntries(client,target.product);request.then(es=>{if(live){setEntries(es);if(target.entry)setCounts(es[0].items.map(i=>String(i.quantity)));setLoading(false)}}).catch(e=>{if(live){setError(e.message);setLoading(false);setEntries([])}});return()=>{live=false}},[]);
 const entry=entries.find(e=>e.id===entryId);
 const items=target.entry?(entry?.items||[]):mode==='original'&&entry?entry.items:[target.product];
 function chooseEntry(id){setEntryId(id);const e=entries.find(e=>e.id===id);setCounts(mode==='original'&&e?e.items.map(()=> '1'):['1'])}
 function chooseMode(next){setMode(next);setCounts(next==='original'&&entry?entry.items.map(()=> '1'):['1'])}
 function submit(e){e.preventDefault();try{if(!target.entry&&mode==='original'&&!entry)throw Error('Selecciona una entrada para usar sus datos originales.');const labels=buildLabels(items,counts,entry?.entry_date||'');onPrint({labels,size,nonce:Date.now()});onClose()}catch(e){setError(e.message)}}
 return <dialog ref={dialog} className="action-dialog" onCancel={onClose} aria-labelledby="labels-title"><form onSubmit={submit}><div className="action-heading"><h2 id="labels-title">{target.entry?'Reimprimir etiquetas':'Imprimir etiquetas'}</h2><button type="button" className="secondary" onClick={onClose}>Cerrar</button></div><p>La impresión no modifica el inventario. Máximo 1,000 etiquetas por lote.</p>
 {loading?<p role="status">Buscando entradas del producto…</p>:<>
 {!target.entry&&<><label>Datos y precio de la etiqueta<select value={mode} onChange={e=>chooseMode(e.target.value)}><option value="current">Catálogo actual</option><option value="original" disabled={!entries.length}>Datos vigentes de una entrada</option></select></label><label>Fecha de entrada<select value={entryId} onChange={e=>chooseEntry(e.target.value)}><option value="">Sin fecha de entrada</option>{entries.map(e=><option key={e.id} value={e.id}>{e.folio} · {dateLabel(e.entry_date)}</option>)}</select></label>{!entries.length&&<p>No hay entradas confirmadas vinculadas. Puedes imprimir el precio actual sin fecha de entrada.</p>}</>}
 {target.entry&&<p><b>{entry?.folio}</b> · {dateLabel(entry?.entry_date)} · Datos vigentes de la entrada</p>}
 <label>Formato<select value={size} onChange={e=>setSize(e.target.value)}><option value="a4-30x20">Hoja A4 · 3 × 2 cm</option><option value="a4">Hoja A4 · 60 × 40 mm</option><option value="60x40">60 × 40 mm</option><option value="50x30">50 × 30 mm</option><option value="70x50">70 × 50 mm</option></select></label>
 <div className="label-quantities">{items.map((item,i)=><label key={i}><span>{labelName(item)}<small>{money(item.price)} · Copias (0 para omitir)</small></span><input aria-label={'Copias de '+labelName(item)} type="number" min="0" max="1000" step="1" required value={counts[i]??'0'} onChange={e=>setCounts(cs=>{const next=[...cs];next[i]=e.target.value;return next})}/></label>)}</div>
 <p className="hint">{size==='a4-30x20'?'72 etiquetas por hoja. Márgenes de 10 mm y separación de 2 mm. ':''}Imprime al 100%, sin encabezados ni pies de página.</p>
 </>}{error&&<p role="alert" className="error-text">{error}</p>}<div className="modal-footer"><button type="button" className="secondary" onClick={onClose}>Cancelar</button><button className="primary" disabled={loading||!items.length}>Imprimir etiquetas</button></div></form></dialog>
}
