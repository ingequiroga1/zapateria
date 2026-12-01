import test from 'node:test';import assert from 'node:assert/strict';
import {migrateLots,receiveLots,sellLots,returnLots,correctLot,cancelLots} from '../src/lotDomain.js';
const row={kind:'Monedero',name:'Luna',color:'Azul',size:'Chico',quantity:10,cost:20,price:50};
const fresh=()=>({products:[],entries:[],suppliers:[{id:'supplier'}]});
const entry=(id,date='2026-11-01',items=[row])=>({id,supplier_id:'supplier',entry_date:date,items});
function setup(){let s=receiveLots(fresh(),entry('e1')).state;s=receiveLots(s,entry('e2','2026-11-02')).state;return s}
const sale=(s,q=12,id='s1')=>({id,sale_date:'2026-11-20',payment_method:'Efectivo',items:[{product_id:s.products[0].id,quantity:q,price:50}]});
function invariant(s){for(const p of s.products)assert.equal(p.stock,s.lots.filter(l=>l.product_id===p.id).reduce((n,l)=>n+l.available,0));assert(s.lots.every(l=>l.available>=0&&l.available<=l.received))}
function target(s){s.products.push({...s.products[0],id:'red',color:'Rojo',stock:0});return s}
const correction=(l,extra={})=>({id:'c1',lot_id:l.id,revision:l.revision,product_id:l.product_id,quantity:l.received,reason:'Error de captura',correct_sales:false,...extra});
test('FIFO 10+10 vende 12, registra 10/2 y reintentos no duplican',()=>{const start=setup(),p=sale(start),r=sellLots(start,p),s=r.state;assert.deepEqual(s.lots.map(l=>l.available),[0,8]);assert.deepEqual(s.allocations.map(a=>a.quantity),[10,2]);assert.equal(s.movements.length,4);assert.deepEqual(sellLots(s,p).state,s);assert.equal(start.products[0].stock,20);invariant(s)});
test('FIFO empata por ID y ordena por fecha, no orden de captura',()=>{let s=setup();s.lots[0].received_date='2026-12-01';s=sellLots(s,sale(s,5)).state;assert.deepEqual(s.lots.map(l=>l.available),[10,5]);s=setup();s.lots.forEach(l=>{l.received_date='2026-11-01';l.fifo_registered_at='2026-11-01T00:00:00Z'});s.lots[0].id='z';s.lots[1].id='a';s=sellLots(s,sale(s,5)).state;assert.deepEqual(s.lots.map(l=>l.available),[10,5])});
test('venta insuficiente no cambia nada, incluso con saldo desincronizado',()=>{const s=setup(),before=structuredClone(s);assert.throws(()=>sellLots(s,sale(s,21)),/insuficientes/);s.lots[0].available=0;assert.throws(()=>sellLots(s,sale(s,12)),/lote insuficientes/);s.lots[0].available=10;assert.deepEqual(s,before)});
test('corrección de cantidad respeta salidas, revisión y reintento',()=>{let s=setup();s=sellLots(s,sale(s,5)).state;const p=correction(s.lots[0],{quantity:6});s=correctLot(s,p).state;assert.equal(s.lots[0].available,1);assert.deepEqual(correctLot(s,p).state,s);invariant(s)});
test('cantidad y producto con ventas: divide la partida y conserva importe',()=>{let s=target(setup());s=sellLots(s,sale(s)).state;const l=s.lots[1];const p=correction(l,{product_id:'red',quantity:9,correct_sales:true});const r=correctLot(s,p),next=r.state;assert.equal(next.products[0].stock,0);assert.equal(next.products[1].stock,7);assert.deepEqual(next.sales[0].items.map(i=>[i.product_id,i.quantity]),[[s.products[0].id,10],['red',2]]);assert.equal(next.sales[0].total,600);assert.equal(next.corrections[0].sales_before.length,1);assert.deepEqual(correctLot(next,p).state,next);invariant(next)});
test('bloquea corrección sin autorización, con devolución, obsoleta y negativa',()=>{let s=target(setup());s=sellLots(s,sale(s)).state;const l=s.lots[1];assert.throws(()=>correctLot(s,correction(l,{quantity:1})),/menor/);assert.throws(()=>correctLot(s,correction(l,{revision:0,quantity:9})),/cambió/);assert.throws(()=>correctLot(s,correction(l,{product_id:'red'})),/Confirma/);s=returnLots(s,{id:'r1',sale_id:'s1',return_date:'2026-11-20',reason:'Cambio',refund_method:'Efectivo',items:[{sale_item_id:s.sales[0].items[0].id,quantity:1,restock:true}]}).state;assert.throws(()=>correctLot(s,correction(s.lots[1],{product_id:'red',correct_sales:true})),/devoluciones/);invariant(s)});
test('devoluciones restauran lotes y dañados no suman stock; reintentos seguros',()=>{let s=setup();s=sellLots(s,sale(s)).state;const p={id:'r1',sale_id:'s1',return_date:'2026-11-20',reason:'Cambio',refund_method:'Efectivo',items:[{sale_item_id:s.sales[0].items[0].id,quantity:12,restock:true}]};s=returnLots(s,p).state;assert.deepEqual(s.lots.map(l=>l.available),[10,10]);assert.deepEqual(returnLots(s,p).state,s);invariant(s);s=sellLots(s,sale(s,1,'s2')).state;const damaged={...p,id:'r2',sale_id:'s2',items:[{sale_item_id:s.sales[0].items[0].id,quantity:1,restock:false}]};s=returnLots(s,damaged).state;assert.equal(s.products[0].stock,19);invariant(s)});
test('anulación descuenta lote correcto sin bloquear ventas de otra entrada',()=>{let s=setup();s=sellLots(s,sale(s,2)).state;s=cancelLots(s,'e2','Duplicada').state;assert.equal(s.products[0].stock,8);assert.throws(()=>cancelLots(s,'e1','Error'),/ventas relacionadas/);assert.deepEqual(cancelLots(s,'e2','Duplicada').state,s);invariant(s)});
test('migración conserva saldo sin inventar relación a entrada ni venta histórica',()=>{const legacy={...fresh(),products:[{id:'p',stock:8}],entries:[{id:'old',items:[]}]};const s=migrateLots(legacy);assert.equal(s.lots[0].origin,'opening');assert.equal(s.lots[0].entry_id,null);assert.deepEqual(s.allocations,[]);assert.deepEqual(migrateLots(s),s);assert.throws(()=>cancelLots(s,'old','Error'),/anterior/);invariant(s)});

test('contexto de lotes antiguo sin devoluciones permite inspeccionar ventas y conserva sus vínculos',()=>{
 let s=setup();s=sellLots(s,sale(s,1)).state;delete s.returns;
 const context=migrateLots(s),lot=context.lots[0];
 assert.deepEqual(context.returns,[]);
 assert.equal(context.sales.length,1);
 assert.equal(context.allocations.filter(a=>a.lot_id===lot.id).length,1);
 assert.equal(context.allocations.some(a=>context.returns.some(r=>r.items?.some(i=>i.sale_item_id===a.sale_item_id))),false);
 assert.deepEqual(context.lots,s.lots);
 const returned={id:'r',items:[{sale_item_id:context.allocations[0].sale_item_id}]};
 const withReturn=migrateLots({...s,returns:[returned]});
 assert.equal(withReturn.allocations.some(a=>withReturn.returns.some(r=>r.items.some(i=>i.sale_item_id===a.sale_item_id))),true);
});
test('contexto sin ventas o devoluciones normaliza colecciones sin crear movimientos',()=>{
 const s=migrateLots(fresh());delete s.sales;delete s.returns;
 const context=migrateLots(s);assert.deepEqual(context.sales,[]);assert.deepEqual(context.returns,[]);assert.deepEqual(context.movements,s.movements);
});
