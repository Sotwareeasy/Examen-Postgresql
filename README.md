# Kinetika · Tienda por sede

El módulo `store` registra los pedidos de los socios y muestra qué productos puede entregar cada sede.
Distingue las unidades físicas de las reservadas y deja en el kárdex cada entrada y cada venta.

## Orden de ejecución

Usar una base `kinetika` de PostgreSQL 18 con el DDL de clase ya instalado. Abrir los archivos en UTF-8 y ejecutar cada script completo, en este orden.

1. [01_ddl_store.sql](01_ddl_store.sql) elimina el esquema `store` anterior con `CASCADE` y crea los tres tipos y las cinco tablas. **Este paso borra los datos anteriores de la tienda.**
2. [02_dml_examen.sql](02_dml_examen.sql) carga los datos originales del examen. Al final, los ocho controles deben mostrar `OK`.
3. [03_examen_store.sql](03_examen_store.sql) registra el reabastecimiento del 30 de noviembre de 2026 y cancela `KS-1058`. Luego ejecuta las cinco consultas y la bonificación. Por último, crea y prueba la función, el procedimiento y el trigger.

Para reproducir los resultados originales, ejecutar los archivos 01, 02 y 03 en orden. El archivo 03 también se puede repetir por separado. Consulta el kárdex antes de sumar las entradas del proveedor, entrega `KS-1055` solo si está pendiente y omite el pedido de mostrador y los renglones que ya existen. Al repetirlo, los reportes reflejan la entrega y el pedido de mostrador de la primera ejecución.

Los casos de rechazo están comentados con el mensaje obtenido en PostgreSQL 18. Para reproducir uno, ejecutar únicamente esa sentencia en su etapa correspondiente, con confirmación automática.

## Diagrama E-R

Las cinco tablas sin prefijo pertenecen a `store`. Las entidades `org_branches` y `commerce_members` representan tablas externas y muestran solo sus columnas de identificación.

```mermaid
erDiagram
    org_branches ||--o{ branch_stock : almacena
    org_branches ||--o{ orders : entrega
    commerce_members ||--o{ orders : realiza
    products ||--o{ branch_stock : figura_en
    orders ||--o{ order_items : contiene
    products ||--o{ order_items : aparece_en
    branch_stock ||--o{ stock_movements : registra
    orders |o--o{ stock_movements : origina_venta

    org_branches {
        bigint id PK
        varchar name
    }
    commerce_members {
        bigint id PK
        varchar document_number
    }
    products {
        bigint id PK
        varchar sku UK
        varchar name
        product_category category
        numeric price
        boolean is_active
    }
    branch_stock {
        bigint id PK
        int quantity
        bigint branch_id FK
        bigint product_id FK
    }
    orders {
        bigint id PK
        varchar order_number UK
        timestamp ordered_at
        order_status status
        timestamp delivered_at
        payment_method payment_method
        varchar payment_reference UK
        varchar app_os
        varchar app_version
        varchar coupon_code
        bigint member_id FK
        bigint branch_id FK
    }
    order_items {
        bigint id PK
        int quantity
        numeric unit_price
        bigint order_id FK
        bigint product_id FK
    }
    stock_movements {
        bigint id PK
        timestamp moved_at
        movement_type movement_type
        int quantity
        text reason
        bigint branch_stock_id FK
        bigint order_id FK
    }
```

| Clave foránea de la tienda | Tabla y columna de destino | Significado |
| --- | --- | --- |
| `store.branch_stock.branch_id` | `org.branches.id` | Sede que tiene las unidades |
| `store.orders.branch_id` | `org.branches.id` | Sede elegida para recoger el pedido |
| `store.orders.member_id` | `commerce.members.id` | Socio que hizo el pedido |

El método de pago reutiliza el tipo `commerce.payment_method`. La consulta de bonificación cruza las ventas con `training.routines` por socio, sin agregar una clave foránea a esa tabla.

## Precio histórico de cada renglón

En el pedido `KS-1055`, la proteína `SUP-WHEY-1K` costaba $189.900 en el catálogo. Con el cupón `BLACKFIT` se cobraron $161.415. Usar el catálogo para reconstruir esa venta sumaría $28.485 de más. Por eso cada renglón guarda su propio `unit_price` y los reportes suman `quantity * unit_price`. Así, un cambio de precio posterior conserva el valor de la venta original.

## Reglas de negocio

| Reglas | Cómo se cumplen |
| --- | --- |
| RT-01 y RT-02 | El SKU es único, la categoría pertenece al enum y el precio es positivo. El inventario admite cero y solo hay un registro por par de sede y producto. |
| RT-03 y RT-04 | Cada pedido tiene número único, socio, sede y método de pago. Nace `PENDIENTE`. Dos restricciones `CHECK` exigen una fecha de entrega exactamente cuando está `ENTREGADO` y evitan entregas anteriores al pedido. |
| RT-05 y RT-06 | La referencia es única y obligatoria para pagos distintos del efectivo. El efectivo exige `NULL`. La web carece de versión y el mostrador omite sistema, versión y cupón. |
| RT-07 y RT-08 | Cada producto aparece una sola vez por pedido. Las cantidades y los precios cobrados son positivos. Solo los movimientos de tipo `VENTA` llevan pedido y toda venta lo exige. |
| RT-09 | La función calcula las unidades libres. El trigger verifica el pedido pendiente, el producto activo y la disponibilidad antes de aceptar el renglón. |
| RT-10 | El procedimiento bloquea el pedido, sus renglones y el inventario correspondiente. Valida todos los productos antes de descontar, registra una venta por renglón y marca la entrega en la misma transacción. |
| RT-11 | Las consultas de ventas usan la fecha de entrega y el estado `ENTREGADO`. Las consultas de demanda usan la fecha del pedido y excluyen cancelaciones. Solo los pendientes comprometen inventario. |
| RT-12 | Cada tabla genera su clave primaria con `BIGINT GENERATED ALWAYS AS IDENTITY`. |

En el ranking, el puesto depende de las unidades vendidas y la participación mide el porcentaje del dinero vendido en la categoría. En la bonificación, la última rutina se elige por fecha de asignación y, en caso de empate, por el mayor identificador.

## Por qué la función es STABLE

`store.fn_stock_disponible` solo lee datos. Con los mismos argumentos usa la misma versión de los datos durante una sentencia. Otra sentencia puede ver un pedido nuevo o un reabastecimiento, así que el resultado puede cambiar. Esa es la razón para declararla `STABLE`.

La función resta del inventario físico las unidades de todos los pedidos pendientes de esa sede. Si falta el renglón de inventario, parte de cero. Si la sede o el producto no existen, devuelve `NULL`. Una disponibilidad negativa señala un faltante. Al entregar se verifica el inventario físico para evitar descontar dos veces la reserva del propio pedido.

## Por qué el trigger es BEFORE INSERT

Un trigger `BEFORE` puede completar `NEW.unit_price` con el precio de catálogo antes de que PostgreSQL compruebe `NOT NULL`. Si el pedido trae un precio con descuento, se conserva. También permite rechazar el renglón antes de guardarlo. Un trigger `AFTER` se ejecutaría cuando la fila ya pasó las restricciones y sería demasiado tarde para completar el precio omitido.

## Resultados de control

| Momento | Productos | Inventarios | Pedidos | Renglones | Movimientos |
| --- | ---: | ---: | ---: | ---: | ---: |
| Carga inicial | 16 | 55 | 60 | 105 | 53 |
| Reabastecimiento y cancelación | 16 | 57 | 60 | 105 | 57 |
| Entrega y pedido de mostrador | 16 | 57 | 61 | 107 | 59 |

Antes de las pruebas de entrega hay 5 pedidos pendientes, 51 entregados y 4 cancelados. Los reportes se generan en ese momento.

- **Entrega de KS-1055.** En Cabecera los shakers pasan de 15 a 14 y las proteínas de 18 a 17. El kárdex registra dos ventas.
- **Rechazo de KS-1056.** En Chapinero se piden 3 pre-entrenos y solo hay 2. El pedido sigue pendiente, sin movimientos, con las 5 creatinas y los 2 pre-entrenos intactos.
- **Mostrador.** En `KS-CAJA-0001` la creatina recibe el precio de catálogo de $119.900 y las dos bebidas conservan el precio unitario indicado de $6.900.
