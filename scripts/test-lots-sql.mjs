process.on('uncaughtException',e=>{console.error(e.message,e.where||'');process.exit(1)});
// npm install --prefix /tmp/piel-sql-check @electric-sql/pglite
// PGLITE_MODULE=/tmp/piel-sql-check/node_modules/@electric-sql/pglite/dist/index.js node scripts/test-lots-sql.mjs
import {readFile} from 'node:fs/promises';import assert from 'node:assert/strict';import {randomUUID as uuid} from 'node:crypto';
const {PGlite}=await import(process.env.PGLITE_MODULE||'@electric-sql/pglite');const db=new PGlite();
await db.exec(`create role anon;create role authenticated;create schema auth;create table auth.users(id uuid primary key);create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('test.uid',true),'')::uuid$$;create schema storage;create table storage.buckets(id text primary key,name text,public boolean,file_size_limit bigint,allowed_mime_types text[]);create table storage.objects(id uuid,name text,bucket_id text);create function storage.foldername(text) returns text[] language sql immutable as $$select string_to_array($1,'/')$$;`);
const schema=await readFile(new URL('../public/supabase/schema.sql',import.meta.url),'utf8');await db.exec(schema.split('-- Ejecutar después de 007.')[0]);
const owner=uuid(),other=uuid(),supplier=uuid();await db.query('insert into auth.users values($1),($2)',[owner,other]);await db.query("select set_config('test.uid',$1,false)",[owner]);await db.query('insert into suppliers(id,owner_id,name) values($1,$2,$3)',[supplier,owner,'Proveedor prueba']);
const row={kind:'Monedero',name:'Luna',color:'Azul',size:'Chico',quantity:10,cost:20,price:50};
async function receive(id,date='2026-11-01',items=[row]){return (await db.query('select receive_merchandise($1,$2,$3,$4,$5,$6) r',[id,supplier,date,'','',JSON.stringify(items)])).rows[0].r}
async function sell(id,pid,quantity){return (await db.query('select register_sale($1,$2,$3,$4) r',[id,'2026-11-20','Efectivo',JSON.stringify([{product_id:pid,quantity,price:50}])])).rows[0].r}
async function ctx(){return (await db.query('select inventory_lot_context() r')).rows[0].r}
async function correct(p){return (await db.query('select correct_inventory_lot($1,$2,$3,$4,$5,$6,$7) r',[p.id,p.lot_id,p.revision,p.product_id,p.quantity,'Error de captura',p.correct_sales||false])).rows[0].r}
async function check(){const r=await db.query('select p.id,p.stock,coalesce(sum(l.available),0)::int available from products p left join inventory_lots l on p.id=l.product_id group by p.id');for(const p of r.rows)assert.equal(p.stock,p.available)}
const e1=await receive(uuid()),e2=await receive(uuid(),'2026-11-02'),pid=e1.items[0].product_id;
await receive(e1.id);assert.equal((await ctx()).lots.length,2);
const sold=await sell(uuid(),pid,12);let c=await ctx();assert.deepEqual(c.lots.sort((a,b)=>a.received_date.localeCompare(b.received_date)).map(l=>l.available),[0,8]);assert.deepEqual(c.allocations.map(a=>a.quantity).sort((a,b)=>a-b),[2,10]);await sell(sold.id,pid,12);assert.equal((await ctx()).movements.length,4);await check();
const before=await ctx();await assert.rejects(sell(uuid(),pid,9),/insuficientes/);assert.deepEqual(await ctx(),before);
const red=uuid();await db.query('select register_product($1,$2,$3)',[red,JSON.stringify({...row,color:'Rojo'}),[supplier]]);
let lot=c.lots.find(l=>l.entry_id===e2.id),payload={id:uuid(),lot_id:lot.id,revision:lot.revision,product_id:red,quantity:9,correct_sales:true};
await assert.rejects(correct({...payload,correct_sales:false}),/Confirma/);await assert.rejects(correct({...payload,revision:-1}),/cambió/);await assert.rejects(correct({...payload,quantity:1}),/menor/);
await correct(payload);await correct(payload);await check();c=await ctx();assert.equal(c.corrections.length,1);assert.equal(c.lots.find(l=>l.id===lot.id).available,7);
const lines=(await db.query('select * from sale_items where sale_id=$1 order by quantity',[sold.id])).rows;assert.deepEqual(lines.map(l=>l.quantity),[2,10]);assert.equal(lines[0].product_id,red);assert.equal((await db.query('select total from sales where id=$1',[sold.id])).rows[0].total,'600.00');
const retId=uuid(),returnArgs=[retId,sold.id,'2026-11-20','Cambio','Efectivo','',JSON.stringify([{sale_item_id:lines[0].id,quantity:1,restock:true}])];await db.query('select register_return($1,$2,$3,$4,$5,$6,$7)',returnArgs);await db.query('select register_return($1,$2,$3,$4,$5,$6,$7)',returnArgs);await check();c=await ctx();lot=c.lots.find(l=>l.id===lot.id);assert.equal(lot.available,8);
await assert.rejects(correct({id:uuid(),lot_id:lot.id,revision:lot.revision,product_id:pid,quantity:9,correct_sales:true}),/devoluciones/);
await assert.rejects(db.query('select cancel_entry($1,$2)',[e2.id,'Error']),/ventas relacionadas/);
const e3=await receive(uuid(),'2026-11-03');await db.query('select cancel_entry($1,$2)',[e3.id,'Duplicada']);await db.query('select cancel_entry($1,$2)',[e3.id,'Duplicada']);await check();assert.equal((await ctx()).lots.find(l=>l.entry_id===e3.id).available,0);
// Otra cuenta no obtiene datos ni puede operar un lote ajeno.
await db.query("select set_config('test.uid',$1,false)",[other]);assert.equal((await ctx()).lots.length,0);await assert.rejects(correct({...payload,id:uuid()}),/no disponible/);await assert.rejects(sell(uuid(),pid,1),/cuenta/);
// Privilegios: no se puede saltar FIFO ni escribir en las tablas de auditoría.
for(const sig of ['receive_merchandise_pre_fifo(uuid,uuid,date,text,text,jsonb)','register_sale_pre_fifo(uuid,date,text,jsonb)','register_return_pre_fifo(uuid,uuid,date,text,text,text,jsonb)'])assert.equal((await db.query("select has_function_privilege('authenticated',$1,'EXECUTE') ok",[sig])).rows[0].ok,false);
for(const t of ['inventory_lots','sale_lot_details','inventory_movements','entry_corrections'])assert.equal((await db.query("select has_table_privilege('authenticated',$1,'UPDATE') ok",[t])).rows[0].ok,false);
await db.query("select set_config('test.uid',$1,false)",[owner]);const migration=await readFile(new URL('../public/supabase/007_inventory_lots.sql',import.meta.url),'utf8');const snapshot=await ctx();await db.exec(migration);assert.deepEqual(await ctx(),snapshot);await check();
// Rollback posterior al descuento del catálogo si los lotes no alcanzan.
await db.query('update products set stock=stock+100 where id=$1',[pid]);const stockBefore=(await db.query('select stock from products where id=$1',[pid])).rows[0].stock;const rejected=uuid();await assert.rejects(sell(rejected,pid,50),/lote insuficientes/);assert.equal((await db.query('select stock from products where id=$1',[pid])).rows[0].stock,stockBefore);assert.equal((await db.query('select count(*)::int n from sales where id=$1',[rejected])).rows[0].n,0);

// Base ya operada: el saldo se migra una sola vez sin fabricar trazabilidad.
const legacy=new PGlite();
await legacy.exec(`create role anon;create role authenticated;create schema auth;create table auth.users(id uuid primary key);create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('test.uid',true),'')::uuid$$;create schema storage;create table storage.buckets(id text primary key,name text,public boolean,file_size_limit bigint,allowed_mime_types text[]);create table storage.objects(id uuid,name text,bucket_id text);create function storage.foldername(text) returns text[] language sql immutable as $$select string_to_array($1,'/')$$;`);
await legacy.exec(schema.split('-- Ejecutar después de 006. Respalda')[0]);
await legacy.query('insert into auth.users values($1)',[owner]);await legacy.query("select set_config('test.uid',$1,false)",[owner]);await legacy.query('insert into suppliers(id,owner_id,name) values($1,$2,$3)',[supplier,owner,'Proveedor']);
const oldEntry=(await legacy.query('select receive_merchandise($1,$2,$3,$4,$5,$6) r',[uuid(),supplier,'2026-11-01','','',JSON.stringify([row])])).rows[0].r;
const oldPid=oldEntry.items[0].product_id,oldSale=uuid();await legacy.query('select register_sale($1,$2,$3,$4)',[oldSale,'2026-11-02','Efectivo',JSON.stringify([{product_id:oldPid,quantity:2,price:50}])]);
await legacy.exec(migration);await legacy.exec(migration);
const migrated=(await legacy.query('select inventory_lot_context() r')).rows[0].r;assert.equal(migrated.lots.length,1);assert.equal(migrated.lots[0].available,8);assert.equal(migrated.lots[0].origin,'opening');assert.equal(migrated.lots[0].entry_id,null);assert.equal(migrated.allocations.length,0);
await assert.rejects(legacy.query('select cancel_entry($1,$2)',[oldEntry.id,'Error']),/anterior a FIFO/);
const oldLine=(await legacy.query('select id from sale_items where sale_id=$1',[oldSale])).rows[0].id;
await legacy.query('select register_return($1,$2,$3,$4,$5,$6,$7)',[uuid(),oldSale,'2026-11-20','Cambio','Efectivo','',JSON.stringify([{sale_item_id:oldLine,quantity:1,restock:true}])]);
assert.equal((await legacy.query('select stock from products where id=$1',[oldPid])).rows[0].stock,9);assert.equal((await legacy.query("select available from inventory_lots where origin='legacy_return'")).rows[0].available,1);
await legacy.close();
await db.close();console.log('SQL FIFO OK: split, retry, atomic rollback, corrections, returns, cancellation, ownership, privileges and repeat migration.');
