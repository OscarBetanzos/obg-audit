# OBG Audit

Sistema de control para negocios: **inventario, producción, ventas, ganancias y pérdidas** en una sola app web.

## Qué hace

- **Panel:** utilidad neta, ingresos, márgenes, gastos, pérdidas y valor del inventario, con comparación contra el periodo anterior.
- **Inventario:** productos terminados y materias primas, existencias, costo promedio, margen y alertas de existencia mínima.
- **Compras:** entradas de mercancía que actualizan la existencia y el costo promedio.
- **Producción:** cada lote descuenta sus insumos y calcula el costo real por unidad. Recuerda la receta de cada producto.
- **Ventas:** guardan el costo del momento, así la utilidad es exacta aunque los costos cambien.
- **Pérdidas:** merma, caducidad, daño, robo, con análisis por motivo y por artículo.
- **Gastos:** renta, sueldos, servicios y demás gastos de operación.
- **Reportes:** estado de resultados por periodo, rentabilidad por producto y exportación a CSV (Excel / Google Sheets).
- **Ajustes:** nombre del negocio, moneda, tema claro u oscuro, respaldo y restauración de datos.

Trae datos de ejemplo de una panadería para ver cómo funciona; con “Empezar con mi negocio” se queda en blanco.

## Cómo usarla

Es un solo archivo, `index.html`, sin instalar nada:

1. Ábrelo en el navegador, o
2. Publícalo con **GitHub Pages**: *Settings → Pages → Deploy from a branch → `main` / root*. Queda en `https://<usuario>.github.io/obg-audit/`.

## Datos

Los datos se guardan en el navegador (localStorage) del equipo donde se usa. Descarga un respaldo desde **Ajustes** con frecuencia; con ese archivo puedes pasar tus datos a otra computadora.

## Próximos pasos posibles

- Base de datos en la nube para usarla desde varios equipos y usuarios.
- Inicio de sesión y roles (dueño, encargado, cajero).
- Lector de código de barras y ticket de venta.
