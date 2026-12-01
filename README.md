# Mi tienda — React + Supabase

## Conexión por variables de entorno
1. Instala dependencias con `npm install`.
2. Copia `.env.example` a `.env.local`, junto a `package.json`.
3. Configura:

```dotenv
VITE_SUPABASE_URL=https://tu-proyecto.supabase.co
VITE_SUPABASE_PUBLISHABLE_KEY=sb_publishable_TU_CLAVE
VITE_DEMO_MODE=false
```

También se admite `VITE_SUPABASE_ANON_KEY` para la clave anon legacy.
Nunca uses `service_role` ni claves `sb_secret_`. Todas las variables VITE_ son
públicas en el navegador. La seguridad depende de Auth y RLS en Supabase.
La configuración antigua guardada en localStorage ya no se utiliza.

4. En Supabase nuevo ejecuta `public/supabase/schema.sql`. Si ya tienes la base,
   aplica en orden las migraciones 002 a 008 que aún no hayas instalado.
5. Crea un usuario confirmado en Authentication e inicia sesión.
6. Ejecuta `npm run dev`. Reinicia el servidor si cambias `.env.local`.

## Producción
Configura las mismas variables antes de `npm run build`; publica `dist/`.
Vite incorpora las variables durante la compilación: cambiarlas requiere volver a
compilar y desplegar. No subas `.env.local` al repositorio ni lo incluyas en ZIP.
El cliente no captura ni cambia credenciales en la pantalla de configuración.
Sin credenciales válidas se muestra Configuración pendiente y no se permite operar.

## Demostración
Para probar sin Supabase establece `VITE_DEMO_MODE=true` y reinicia o recompila.
El modo demo es explícito y usa almacenamiento local. No hay botón para cambiar
entre demo y producción. El sitio de muestra se compila en modo demo al no tener
las credenciales del cliente.

## Funciones
Productos y proveedores, recepción con protección de cambio de proveedor,
ventas con descuento FIFO por lotes, correcciones auditadas, historial, reportes por periodo e impresión.
A4 3 × 2 cm: 72 etiquetas por hoja, márgenes 10 mm y separación 2 mm.
Imprime al 100% sin encabezados ni pies y verifica el formato con tu impresora.
No incluye API C# ni operación completamente offline con base local.

## Verificación
`npm test` ejecuta pruebas de dominio y configuración. `npm run build` compila.
La conexión real requiere el proyecto Supabase del cliente; no se ha validado
contra su base de datos. La impresión física debe probarse en la tienda.

## Devoluciones de clientes
Para actualizar una base existente, ejecuta `public/supabase/004_customer_returns.sql`
después de 003. No ejecutes de nuevo el esquema completo sobre una base existente.
Desde Historial de ventas pulsa Registrar devolución o entra a Devoluciones y busca
por folio/fecha. Selecciona cantidades, motivo y estado por renglón. Los reembolsos
usan el precio original; el gerente entrega el dinero por el medio indicado.
Buen estado reintegra stock; dañado se registra sin stock disponible. El historial
conserva la venta original, fecha, motivo, método de reembolso y usuario propietario.
La función register_return registra todo en una transacción, bloquea la venta para
validar devoluciones acumuladas concurrentes y acepta reintentos con el mismo id.
Los reportes restan devoluciones en su fecha de registro, aunque la venta original
sea de otro periodo. Esto puede generar netos negativos. El ranking usa piezas netas.
El modo demo solo es para pruebas locales y no garantiza concurrencia entre pestañas.
Verificación: 26 pruebas de dominio y configuración, y build. La migración SQL no
se ha ejecutado en tu Supabase. El flujo visual completo queda pendiente de prueba.

## Filtros y eliminación de proveedores
Inventario y Productos permiten combinar texto (nombre, modelo, color, talla),
proveedor, tipo y disponibilidad. La búsqueda ignora acentos y mayúsculas.
Limpiar filtros restaura el listado completo.

Para una base Supabase existente ejecuta public/supabase/005_supplier_delete.sql
(requiere la migración 002). No vuelvas a ejecutar schema.sql; es para bases nuevas.
La eliminación requiere confirmación y solo permite proveedores sin productos
asociados ni entradas. La función delete_supplier comprueba propiedad del usuario,
consulta todo el historial en servidor y bloquea el proveedor; las claves foráneas
impiden referencias concurrentes a un proveedor eliminado. Una captura local
pendiente también bloquea el botón. No se eliminan productos ni movimientos.

Para Netlify: sube el código actualizado a tu repositorio y vuelve a desplegar,
conservando tus variables VITE_SUPABASE_* y VITE_DEMO_MODE=false.
Validación de esta actualización: 29 pruebas de dominio/configuración; build;
revisión visual de filtros, bloqueo, confirmación y cancelación en modo demo.
La migración 005 no se ha ejecutado contra la base Supabase del cliente.

## Anulación de entradas y reimpresión (actualización 006)
En una base existente, aplica `public/supabase/006_entry_cancellation.sql` después
de 005 desde el editor SQL de Supabase. No ejecutes el esquema completo sobre una
base con datos. En una base nueva, `schema.sql` ya incluye todas las migraciones.

Historial de entradas permite Ver detalle, Reimprimir etiquetas y Anular entrada.
Anular exige motivo, revierte las piezas en una transacción y conserva partidas,
folio, fecha, motivo y usuario de anulación. Reintentar no descuenta dos veces.
Desde la actualización 007, se bloquea si un lote de esa entrada tiene ventas,
o si es una entrada anterior a FIFO sin lotes identificados. Las entradas anuladas
conservan el historial. No se restauran costos ni precios del catálogo.

Productos e Inventario incluyen Imprimir etiquetas: selecciona copias, formato,
datos actuales o históricos y, opcionalmente, una entrada para su fecha. Las etiquetas de entradas reflejan las correcciones vigentes: al cambiar el producto
usan sus datos actuales; sin cambio de producto conservan la descripción y precio
de la recepción original. Las partidas corregidas a cero no se imprimen. Sin entrada no se inventa
fecha. La reimpresión nunca modifica existencias. A4 3×2 cm sigue disponible,
72 etiquetas por hoja, al 100%, sin encabezados/pies. Usa 0 copias para omitir una
partida. Máximo 1,000 etiquetas por impresión.

El historial muestra las últimas 100 entradas, pero la búsqueda de entradas para
etiquetar un producto consulta todas sus partidas con paginación.
Modo demo antiguo: identifica partidas por variante si falta product_id; si el
producto fue renombrado y no puede identificarse, bloquea la anulación.
Las entradas nuevas guardan product_id. El modo demo no ofrece concurrencia entre
pestañas; las protecciones transaccionales corresponden a Supabase.

Verificado: 35 pruebas JS, compilación y flujo visual de anulación, stock cero,
historial preservado y selección de etiquetas. No se ha ejecutado esta migración
en tu proyecto Supabase ni probado una impresora física.
El SQL también se ejecutó en PostgreSQL embebido (PGlite) con Auth/Storage simulados:
esquema nuevo, migración repetible, anulación, reintento sin doble descuento,
conservación de partidas, bloqueo por ventas/stock y rechazo de otra cuenta o anónimo.
Esto no sustituye la prueba de concurrencia e integración en Supabase real.

## Lotes, FIFO y correcciones (actualización 007)

### Instalar en tu Supabase / Netlify
1. Respalda tu base. En una base existente, ejecuta únicamente
   `public/supabase/007_inventory_lots.sql` después de instalar 002 a 006.
   No vuelvas a ejecutar `schema.sql` sobre tus datos. El esquema completo es para
   instalaciones nuevas.
2. Reemplaza el código de tu repositorio con esta versión, conserva tus variables
   `VITE_SUPABASE_*` y `VITE_DEMO_MODE=false`, y despliega en Netlify.
3. La app verifica la migración antes de registrar entradas, ventas, devoluciones
   o anulaciones. Si falta, bloquea el movimiento con un mensaje de configuración.
4. Valida primero con una cuenta de pruebas. La migración no fue ejecutada en la
   base del cliente. La demo publicada sigue siendo local al navegador.

### Operación
- **Lotes y trazabilidad** muestra recibidas vigentes, disponibles y vendidas/devueltas
  por lote, con filtros de producto, entrada, venta y disponibilidad.
- **Historial de entradas → Lotes / corregir entrada** abre los lotes de esa entrada.
- **Historial de ventas → Ver lotes de origen** muestra de dónde salieron sus piezas.
- Una venta toma lotes disponibles ordenados por fecha de recepción, hora de registro y UUID como
  último desempate. Puede usar varios lotes. Ejemplo: 10 + 10, venta 12 → disponibles 0 + 8.
- `sale_lot_details` equivale a VentaLoteDetalles. Guarda venta, partida, lote,
  cantidad asignada y cantidad devuelta. Se conserva incluso con saldo cero.
- Las devoluciones restauran los lotes de la venta, en orden de asignación por ID;
  las dañadas consumen el derecho a devolución, pero no reintegran existencias.
  La asignación de devolución es contable; no identifica físicamente cada pieza.

### Corregir una entrada confirmada
1. Abre **Detalle / corregir** en el lote afectado.
2. Selecciona el producto correcto del mismo proveedor y la cantidad total realmente
   recibida (no la cantidad disponible ni la diferencia). Indica motivo.
3. Revisa el saldo resultante y todas las ventas relacionadas, sin límite de 100.
4. Si cambia el producto y existen ventas, verifica físicamente/documentalmente que
   se entregó al cliente el producto correcto elegido y marca la confirmación.
   Si la venta original sí describía el producto entregado, NO la reclasifiques.
5. Confirma. El servidor comprueba de nuevo la revisión del lote dentro de la
   transacción. Si hubo otra venta/devolución/corrección, cierra el detalle,
   actualiza y vuelve a revisar antes de enviar otra solicitud.

Una corrección puede disminuir/aumentar cantidad o trasladar el saldo a otro
producto. La cantidad corregida no puede dejar disponible negativo. Si cambia el
producto, reclasifica únicamente las piezas vendidas de ese lote; divide partidas
que también usaron otros lotes. Conserva precio cobrado, costo registrado de la
partida vendida, total, forma de pago y fecha. Los reportes por producto reflejan
la clasificación corregida; los importes permanecen iguales. No crea reembolsos.
Si cualquier partida relacionada tiene devoluciones, se bloquea el cambio de
producto y se requiere revisión manual; la corrección de cantidad sigue validando
el saldo. No se automatiza una conciliación manual ni se borran ventas.

Las partidas y total originales de la recepción permanecen para auditoría. Los
valores efectivos se consultan en los lotes. La corrección no modifica el costo ni
precio del catálogo. Puedes corregir a cero un lote sin salidas para conservar la
partida equivocada sin existencias. Para productos aún inexistentes, primero
regístralos en Productos con el proveedor correspondiente.

### Migración de existencias históricas
El stock existente se convierte en un **saldo inicial por producto**, sin inventar
una entrada de origen. Esos lotes se consumen antes que las entradas nuevas.
Las ventas previas permanecen sin asignaciones; las devoluciones reintegrables de
ventas previas crean lotes identificados como devolución antigua. Las entradas
previas no se corrigen ni anulan automáticamente: necesitan conciliación manual
con documentos reales. La conversión es repetible y no duplica saldos.

### Integridad e historial
Los RPC de recepción, venta, devolución, corrección y anulación se ejecutan como
una transacción PostgreSQL y toman un bloqueo de inventario por propietario.
Esto serializa sus mutaciones para evitar que dos operaciones consuman el mismo
saldo. Las asignaciones FIFO usan bloqueo de fila y orden estable. Un fallo revierte
también el descuento de catálogo. Restricciones de tabla impiden saldos negativos.
Cada solicitud conserva su UUID: un reintento devuelve la operación existente sin
repetir movimientos. Las funciones anteriores a FIFO quedan sin permiso de ejecución
para clientes. RLS y permisos impiden editar/borrar directamente lotes, asignaciones,
movimientos y correcciones desde la app. La cuenta administradora de la base mantiene
sus privilegios administrativos.

`entry_corrections` conserva motivo, propietario, fecha, lote anterior/posterior y
partidas de venta previas. `inventory_movements` registra deltas de stock por lote,
producto y operación, incluidas las devoluciones dañadas con sus piezas afectadas.
El detalle del lote muestra ambos historiales. Se considera propietario al usuario
Supabase autenticado: este esquema no agrega usuarios de empleados de una misma tienda.
La consulta de trazabilidad recupera todo el historial de la cuenta en una instantánea;
para bases muy grandes conviene agregar paginación en servidor antes de escalar.

### Validación de esta versión
- `npm test`: 44 pruebas JS, incluidas FIFO, empates, reintentos, correcciones,
  partidas divididas, devoluciones, anulaciones y saldos iniciales.
- `npm run build`: compilación de producción.
- Integración SQL con PostgreSQL embebido PGlite y Auth/Storage simulados:
  `npm install --prefix /tmp/piel-sql-check @electric-sql/pglite`, luego
  `PGLITE_MODULE=/tmp/piel-sql-check/node_modules/@electric-sql/pglite/dist/index.js node scripts/test-lots-sql.mjs`.
  Comprueba reparto 10/2, stock 0/8, rollback, reintentos, corrección de partidas,
  devoluciones, anulación, propiedad, permisos y repetición de la migración.
- Pendiente: prueba visual en navegador, integración con tu Supabase real y prueba
  de carga/concurrencia con conexiones PostgreSQL independientes. El modo demo no
  garantiza concurrencia entre pestañas y no sustituye la base transaccional.

## Corrección de apertura de lotes con ventas (22/11/2026)
Se normalizan las listas de ventas y devoluciones en datos demo existentes y se
protege la consulta de devoluciones en el detalle. Un lote vendido sin devoluciones
ya puede abrirse sin dejar la pantalla vacía. No requiere una nueva migración SQL.
Verificado: 46 pruebas JS y apertura del detalle en navegador tras registrar una
venta de prueba, con ventas relacionadas y formulario visibles.

## Corrección de ventas y lote de origen (actualización 008)
En una base existente ejecuta `public/supabase/008_sale_lot_reassignment.sql`
después de 007. No ejecutes schema.sql sobre una base con datos. Actualiza el código
en GitHub y vuelve a desplegar en Netlify con tus variables actuales.

En Lotes → Detalle / corregir, cada venta tiene **Corregir venta / lote**. Selecciona
el producto realmente entregado y su lote, revisa los saldos, escribe el motivo y
confirma. La acción mueve toda la cantidad de esa asignación; si la venta usó varios
lotes, cada asignación se revisa por separado. Conserva total, precio cobrado, costo
registrado, fecha y pago; no crea otra venta ni un reembolso.

Ejemplo: ENT-000003 tiene 9 azules y el lote anterior tiene 2 negros. Si se entregó
un negro del lote anterior, reasignar esa pieza deja 10 azules y 1 negro. La partida
vendida vuelve a clasificarse como negra. Las devoluciones posteriores reintegran
al lote corregido.

La corrección de entrada distingue si también estaba equivocado el producto vendido
o si el producto vendido era correcto pero pertenecía a otro lote. En este último
caso, primero corrige la asignación de la venta y después la entrada.

Se bloquean partidas con devoluciones, lotes anulados, saldos insuficientes, cambios
concurrentes y destinos sin evidencia de existencia/disponibilidad en la fecha de
venta. Se registran movimientos compensatorios e historial antes/después con motivo,
fecha y propietario. Reintentar el mismo UUID no duplica movimientos.

FIFO usa fecha de recepción, hora de registro y finalmente ID. La actualización
no reasigna automáticamente ventas históricas. Los datos demo antiguos recuperan
las horas existentes desde entradas/movimientos; si no hay evidencia, se bloquea la
reasignación. El modo demo no garantiza concurrencia entre pestañas.

Pruebas: `npm test`, compilación y scripts SQL `test-lots-sql.mjs` y
`test-reassign-sql.mjs` con PostgreSQL embebido PGlite y Auth/Storage simulados.
La migración no ha sido aplicada a tu Supabase; la integración y concurrencia con
conexiones reales requieren validación en tu instalación.
