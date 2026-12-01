export function summarizeReports(sales,items,returns=[],returnItems=[]){
 const days=new Map(),products=new Map();
 for(const s of sales){const d=days.get(s.sale_date)||{date:s.sale_date,sales:0,pieces:0,cents:0};d.sales++;d.cents+=Math.round(Number(s.total)*100);days.set(d.date,d)}
 const dates=new Map(sales.map(s=>[s.id,s.sale_date]));
 for(const i of items){const date=dates.get(i.sale_id);if(!date)continue;const qty=Number(i.quantity),cents=Math.round(Number(i.price)*100)*qty;days.get(date).pieces+=qty;const p=products.get(i.product_id)||{id:i.product_id,kind:i.kind,name:i.name,color:i.color,size:i.size,quantity:0,cents:0};p.quantity+=qty;p.cents+=cents;products.set(p.id,p)}

 for(const d of days.values()){d.returnCents=0;d.returnPieces=0}
 for(const p of products.values()){p.returnQuantity=0;p.returnCents=0}
 const returnDates=new Map(returns.map(r=>[r.id,r.return_date]));
 for(const r of returns){const d=days.get(r.return_date)||{date:r.return_date,sales:0,pieces:0,cents:0,returnCents:0,returnPieces:0};d.returnCents+=Math.round(Number(r.total)*100);days.set(d.date,d)}
 for(const i of returnItems){const date=returnDates.get(i.return_id);if(!date)continue;const qty=Number(i.quantity),cents=Math.round(Number(i.price)*100)*qty;days.get(date).returnPieces+=qty;const p=products.get(i.product_id)||{id:i.product_id,kind:i.kind,name:i.name,color:i.color,size:i.size,quantity:0,cents:0,returnQuantity:0,returnCents:0};p.returnQuantity+=qty;p.returnCents+=cents;products.set(p.id,p)}
 const total=sales.reduce((s,r)=>s+Math.round(Number(r.total)*100),0)/100;
 const refund=returns.reduce((s,r)=>s+Math.round(Number(r.total)*100),0)/100;
 const pieces=items.reduce((s,r)=>s+(dates.has(r.sale_id)?Number(r.quantity):0),0);
 const returnedPieces=returnItems.reduce((s,r)=>s+(returnDates.has(r.return_id)?Number(r.quantity):0),0);
 return {daily:[...days.values()].sort((a,b)=>b.date.localeCompare(a.date)),products:[...products.values()].sort((a,b)=>(b.quantity-b.returnQuantity)-(a.quantity-a.returnQuantity)||b.cents-a.cents),total,refund,net:total-refund,pieces,returnedPieces,netPieces:pieces-returnedPieces,count:sales.length};
}
