# OBG Audit

Sistema de control para negocios: **inventario, producción, ventas, ganancias y pérdidas** en una sola app web.

## Qué hace

- **Panel:** utilidad neta, ingresos, márgenes, gastos, pérdidas y valor del inventario, con comparación contra el periodo anterior.
- **Inventario:** productos terminados y materias primas, existencias, costo promedio, margen y alertas de existencia mínima.
- **Compras:** entradas de mercancía que actualizan la existencia y el costo promedio.
- **Producción:** cada lote descuenta sus insumos y calcula el costo real por unidad. Recuerda la receta de cada producto.
- **Ventas:** varios productos por venta, lector de código de barras, cambio en efectivo y ticket para imprimir o compartir. Guardan el costo del momento, así la utilidad es exacta aunque los costos cambien.
- **Cuentas por cobrar:** lo que deben los clientes de las ventas a crédito, hasta que se marca como cobrado.
- **Pérdidas:** merma, caducidad, daño, robo, con análisis por motivo y por artículo.
- **Gastos:** renta, sueldos, servicios y demás gastos de operación.
- **Reportes:** estado de resultados por periodo, rentabilidad por producto y exportación a CSV (Excel / Google Sheets).
- **Varios negocios:** cada uno con su inventario, ventas, reportes y respaldo por separado.
- **Ajustes:** nombre del negocio, moneda, tema claro u oscuro, respaldo y restauración de datos.

Arranca en blanco: das de alta tus artículos y la app hace el resto.

## Cómo usarla

Es un solo archivo, `index.html`, sin instalar nada:

1. Ábrelo en el navegador, o
2. Publícalo con **GitHub Pages**: *Settings → Pages → Deploy from a branch → `main` / root*. Queda en `https://<usuario>.github.io/obg-audit/`.

## Datos

Mientras `NUBE` esté vacío en `index.html`, los datos se guardan en el navegador (localStorage) del equipo donde se usa. Descarga un respaldo desde **Ajustes** con frecuencia.

## Nube, cuentas y puestos

La app puede trabajar con una base de datos en Supabase:

1. Ejecuta `nube/esquema.sql` en el proyecto de Supabase.
2. Pon la dirección del proyecto y su clave pública (*publishable*) en `NUBE`, dentro de `index.html`. Nunca pongas ahí la clave secreta.

| Puesto | Puede | No puede |
|---|---|---|
| Dueño | Todo | |
| Encargado | Inventario, compras, producción, pérdidas, ventas y cobros | Ver gastos y reportes, borrar registros |
| Vendedor | Registrar ventas al precio del catálogo y ver las suyas | Ver costos, ganancias o ventas de otros |

Los permisos se revisan en la base de datos, no solo en la pantalla.

© Oscar Betanzos D' Gyves. Todos los derechos reservados.
