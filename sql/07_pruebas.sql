/* =====================================================================
   PetShop Nova - Proyecto Programado II
   07_pruebas.sql : pruebas obligatorias (sección 10 de la especificación)
                    y evidencia de los índices (sección 4.2)
   Requiere 01 a 06. Se ejecuta con un login administrador (SSMS o sqlcmd):
       sqlcmd -S localhost -E -C -I -b -f 65001 -i sql\07_pruebas.sql

   Cómo leer el resultado
   - Cada prueba muestra en "Resultados" una tabla ANTES y otra DESPUÉS, y
     en "Mensajes" la acción, lo esperado, lo obtenido y PASÓ / FALLÓ.
   - Al final hay una tabla RESUMEN. Si alguna prueba falla, el script
     termina con error (sqlcmd -b devuelve un código distinto de 0).

   Cómo se preparan los datos
   - Cada prueba arma su propio escenario con los MISMOS procedimientos que
     usa la aplicación (sp_Carrito_*, sp_Inventario_RegistrarMovimiento...).
     Los movimientos de preparación llevan el motivo "Prueba 07 (Pn): ...",
     así que el inventario sigue conciliando con los movimientos.
   - Funciona sobre la base recién creada y también después de usar la
     página, y se puede ejecutar varias veces.
   - MODIFICA la base como un uso real: crea pedidos y cancelaciones. Para
     volver a los datos iniciales se ejecutan otra vez 01 ... 06.
   - Después de la prueba 10 el cliente 18 ya tiene una compra y deja de
     salir en R8: conviene mostrar los reportes antes de ejecutar este archivo.

   Pruebas
     P1  Compra exitosa y descuento correcto del inventario
     P2  Compra fallida por falta de existencias y comprobación de ROLLBACK
     P3  Pedido con dos productos, uno sin stock, sin afectar ningún inventario
     P4  Cancelación con reintegro de existencias; segundo intento sin reintegro
     P5  Transición de estado inválida
     P6  Cambio de precio sin modificar el precio histórico de los pedidos
     P7  Dato duplicado rechazado por restricción de la base
     P8  Trigger de auditoría ante un UPDATE que modifica varias filas
     P9  Reporte R1 (lo que muestra la interfaz) contra una consulta SQL independiente
     P10 Dos compras del último ejemplar sin sobreventa
     C1  Conciliación final: inventario = suma de movimientos
   Después: evidencia de 4 índices no agrupados (lecturas lógicas con y sin
   índice) y, comentada al final, la versión de P10 con dos ventanas de SSMS.
   ===================================================================== */

USE PetShopNova;
GO
SET NOCOUNT ON;
GO

/* ---------------------------------------------------------------------
   Apoyo: tabla de resultados y procedimientos TEMPORALES (#) de la sesión.
   No quedan guardados en la base; desaparecen al cerrar la ventana.
   --------------------------------------------------------------------- */
DROP TABLE IF EXISTS #Resultados;
CREATE TABLE #Resultados (
    prueba    NVARCHAR(5)    NOT NULL PRIMARY KEY,
    nombre    NVARCHAR(150)  NOT NULL,
    esperado  NVARCHAR(600)  NOT NULL,
    obtenido  NVARCHAR(1500) NOT NULL,
    resultado NVARCHAR(10)   NOT NULL
);
GO

IF OBJECT_ID(N'tempdb..#Registrar') IS NOT NULL DROP PROCEDURE #Registrar;
GO
CREATE PROCEDURE #Registrar
    @prueba   NVARCHAR(5),
    @nombre   NVARCHAR(150),
    @esperado NVARCHAR(600),
    @obtenido NVARCHAR(1500),
    @paso     BIT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @resultado NVARCHAR(10) = CASE WHEN @paso = 1 THEN N'PASÓ' ELSE N'FALLÓ' END;

    DELETE FROM #Resultados WHERE prueba = @prueba;
    INSERT INTO #Resultados (prueba, nombre, esperado, obtenido, resultado)
    VALUES (@prueba, @nombre, @esperado, ISNULL(@obtenido, N'(sin datos)'), @resultado);

    PRINT CONCAT(N'  Obtenido : ', ISNULL(@obtenido, N'(sin datos)'));
    PRINT CONCAT(N'  Resultado: ', @resultado);
    PRINT N'';
END;
GO

/* Deja la existencia de un producto en @objetivo registrando el movimiento
   que corresponda (ENTRADA o SALIDA) con el procedimiento de la aplicación. */
IF OBJECT_ID(N'tempdb..#FijarExistencia') IS NOT NULL DROP PROCEDURE #FijarExistencia;
GO
CREATE PROCEDURE #FijarExistencia
    @idProducto INT,
    @objetivo   INT,
    @motivo     NVARCHAR(200),
    @idUsuario  INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @actual INT, @delta INT, @tipo NVARCHAR(10), @idMovimiento INT;

    SELECT @actual = existencia FROM PetShopNova.dbo.Inventario WHERE idProducto = @idProducto;
    SET @delta = @objetivo - @actual;
    IF @delta = 0 RETURN;

    SET @tipo  = CASE WHEN @delta > 0 THEN N'ENTRADA' ELSE N'SALIDA' END;
    SET @delta = ABS(@delta);

    EXEC PetShopNova.dbo.sp_Inventario_RegistrarMovimiento
         @idProducto = @idProducto, @tipo = @tipo, @cantidad = @delta,
         @idUsuario = @idUsuario, @motivo = @motivo, @idMovimiento = @idMovimiento OUTPUT;
END;
GO

/* Vacía el carrito activo del cliente y lo llena con @lineas ('SKU:cantidad,SKU:cantidad').
   Si un producto no alcanza la cantidad, primero registra una ENTRADA de reposición. */
IF OBJECT_ID(N'tempdb..#PrepararCarrito') IS NOT NULL DROP PROCEDURE #PrepararCarrito;
GO
CREATE PROCEDURE #PrepararCarrito
    @idCliente INT,
    @lineas    NVARCHAR(400),
    @prueba    NVARCHAR(5),
    @idUsuario INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @idProducto INT, @cantidad INT, @existencia INT, @motivo NVARCHAR(200),
            @i INT = 1, @n INT, @pedidas INT;
    DECLARE @LineasPedido TABLE (n INT IDENTITY(1,1), idProducto INT, cantidad INT);

    -- 1. Vaciar el carrito activo, línea por línea
    WHILE 1 = 1
    BEGIN
        SET @idProducto = NULL;
        SELECT TOP (1) @idProducto = dc.idProducto
        FROM PetShopNova.dbo.DetalleCarrito dc
        JOIN PetShopNova.dbo.Carrito c ON c.idCarrito = dc.idCarrito
        WHERE c.idCliente = @idCliente AND c.activo = 1;

        IF @idProducto IS NULL BREAK;
        EXEC PetShopNova.dbo.sp_Carrito_EliminarLinea @idCliente = @idCliente, @idProducto = @idProducto;
    END;

    -- 2. Interpretar las líneas pedidas
    INSERT INTO @LineasPedido (idProducto, cantidad)
    SELECT p.idProducto,
           CAST(SUBSTRING(s.value, CHARINDEX(N':', s.value) + 1, 10) AS INT)
    FROM STRING_SPLIT(@lineas, N',') s
    JOIN PetShopNova.dbo.Producto p
      ON p.sku = LTRIM(RTRIM(LEFT(s.value, CHARINDEX(N':', s.value) - 1)));

    SET @n = (SELECT COUNT(*) FROM @LineasPedido);
    SET @pedidas = LEN(@lineas) - LEN(REPLACE(@lineas, N',', N'')) + 1;
    IF @n <> @pedidas
        THROW 50000, N'Prueba 07: algún SKU de la preparación no existe.', 1;

    -- 3. Agregar cada línea con el procedimiento de la aplicación
    WHILE @i <= @n
    BEGIN
        SELECT @idProducto = idProducto, @cantidad = cantidad FROM @LineasPedido WHERE n = @i;
        SELECT @existencia = existencia FROM PetShopNova.dbo.Inventario WHERE idProducto = @idProducto;

        IF @existencia < @cantidad
        BEGIN
            SET @motivo = CONCAT(N'Prueba 07 (', @prueba, N'): reposición para preparar el carrito');
            EXEC #FijarExistencia @idProducto = @idProducto, @objetivo = @cantidad,
                                  @motivo = @motivo, @idUsuario = @idUsuario;
        END;

        EXEC PetShopNova.dbo.sp_Carrito_AgregarProducto
             @idCliente = @idCliente, @idProducto = @idProducto, @cantidad = @cantidad;
        SET @i += 1;
    END;
END;
GO

PRINT N'=====================================================================';
PRINT N' PetShop Nova - 07_pruebas.sql';
PRINT CONCAT(N' Inicio: ', CONVERT(NVARCHAR(19), SYSDATETIME(), 120), N' · servidor ', @@SERVERNAME);
PRINT N'=====================================================================';
PRINT N'';
GO

/* =====================================================================
   P1. COMPRA EXITOSA Y DESCUENTO CORRECTO DEL INVENTARIO
   Cliente 2 (Andrea). Carrito: PSN-004 x1 y PSN-014 x2.
   ===================================================================== */
PRINT N'=== P1. Compra exitosa y descuento correcto del inventario';
PRINT N'  Acción   : EXEC dbo.sp_Pedido_Confirmar (cliente 2, carrito PSN-004 x1 y PSN-014 x2)';
PRINT N'  Esperado : se crea el pedido Confirmado; cada existencia baja exactamente lo comprado;';
PRINT N'             una línea de detalle y un movimiento SALIDA por producto; pago Aprobado por el total.';

DECLARE @admin INT, @idCliente INT = 2, @idDireccion INT, @idMetodoPago INT, @idPedido INT,
        @lineas INT, @okExistencias BIT, @okDetalle BIT, @okPrecio BIT, @movSalida INT,
        @estado NVARCHAR(30), @estadoPago NVARCHAR(20), @montoPago DECIMAL(12,2), @total DECIMAL(12,2),
        @cambios NVARCHAR(400), @obtenido NVARCHAR(1500), @paso BIT;

BEGIN TRY
    SELECT @admin = idUsuario FROM dbo.Usuario WHERE correo = N'admin@petshopnova.cr';
    SELECT TOP (1) @idDireccion = idDireccion FROM dbo.Direccion
    WHERE idCliente = @idCliente AND activo = 1 ORDER BY esPrincipal DESC, idDireccion;
    SELECT TOP (1) @idMetodoPago = idMetodoPago FROM dbo.MetodoPago WHERE activo = 1 ORDER BY idMetodoPago;

    EXEC #PrepararCarrito @idCliente = @idCliente, @lineas = N'PSN-004:1,PSN-014:2',
                          @prueba = N'P1', @idUsuario = @admin;

    DROP TABLE IF EXISTS #P1;
    SELECT dc.idProducto, p.sku, dc.cantidad, i.existencia AS existenciaAntes
    INTO #P1
    FROM dbo.DetalleCarrito dc
    JOIN dbo.Carrito c    ON c.idCarrito = dc.idCarrito
    JOIN dbo.Producto p   ON p.idProducto = dc.idProducto
    JOIN dbo.Inventario i ON i.idProducto = dc.idProducto
    WHERE c.idCliente = @idCliente AND c.activo = 1;
    SET @lineas = @@ROWCOUNT;

    SELECT N'P1 · ANTES' AS momento, sku, cantidad AS enCarrito, existenciaAntes AS existencia FROM #P1;

    EXEC dbo.sp_Pedido_Confirmar @idCliente = @idCliente, @idDireccion = @idDireccion,
                                 @idMetodoPago = @idMetodoPago, @idPedido = @idPedido OUTPUT;

    SET @okExistencias = CASE WHEN EXISTS (SELECT 1 FROM #P1 a JOIN dbo.Inventario i ON i.idProducto = a.idProducto
                                           WHERE i.existencia <> a.existenciaAntes - a.cantidad)
                              THEN 0 ELSE 1 END;
    SET @okDetalle = CASE WHEN (SELECT COUNT(*) FROM dbo.DetallePedido WHERE idPedido = @idPedido) = @lineas
                           AND NOT EXISTS (SELECT 1 FROM #P1 a
                                           LEFT JOIN dbo.DetallePedido d ON d.idPedido = @idPedido AND d.idProducto = a.idProducto
                                           WHERE d.idProducto IS NULL OR d.cantidad <> a.cantidad)
                          THEN 1 ELSE 0 END;
    SET @okPrecio = CASE WHEN EXISTS (SELECT 1 FROM dbo.DetallePedido d JOIN dbo.Producto p ON p.idProducto = d.idProducto
                                      WHERE d.idPedido = @idPedido
                                        AND (d.precioUnitario <> p.precioVigente OR d.costoUnitario <> p.costo))
                         THEN 0 ELSE 1 END;
    SELECT @movSalida = COUNT(*) FROM dbo.MovimientoInventario WHERE idPedido = @idPedido AND tipo = N'SALIDA';
    SELECT @estado = e.nombreEstadoPedido, @total = p.total
    FROM dbo.Pedido p JOIN dbo.EstadoPedido e ON e.idEstado = p.idEstado WHERE p.idPedido = @idPedido;
    SELECT @estadoPago = estadoPago, @montoPago = monto FROM dbo.Pago WHERE idPedido = @idPedido;

    SELECT N'P1 · DESPUÉS' AS momento, a.sku, a.cantidad AS comprado, a.existenciaAntes, i.existencia AS existenciaDespues,
           d.precioUnitario, d.descuentoUnitario, @idPedido AS idPedido
    FROM #P1 a
    JOIN dbo.Inventario i ON i.idProducto = a.idProducto
    LEFT JOIN dbo.DetallePedido d ON d.idPedido = @idPedido AND d.idProducto = a.idProducto;

    SELECT @cambios = STRING_AGG(CONCAT(a.sku, N' ', a.existenciaAntes, N'→', i.existencia), N', ')
    FROM #P1 a JOIN dbo.Inventario i ON i.idProducto = a.idProducto;

    SET @obtenido = CONCAT(N'Pedido #', @idPedido, N' en estado ', @estado, N'; existencias: ', @cambios,
                           N'; líneas de detalle: ', (SELECT COUNT(*) FROM dbo.DetallePedido WHERE idPedido = @idPedido),
                           N'; movimientos SALIDA: ', @movSalida, N'; pago ', @estadoPago, N' por ₡', @montoPago,
                           N' (total ₡', @total, N').');

    SET @paso = CASE WHEN @idPedido IS NOT NULL AND @okExistencias = 1 AND @okDetalle = 1 AND @okPrecio = 1
                  AND @movSalida = @lineas AND @estado = N'Confirmado'
                  AND @estadoPago = N'Aprobado' AND @montoPago = @total THEN 1 ELSE 0 END;

    EXEC #Registrar @prueba = N'P1', @nombre = N'Compra exitosa y descuento correcto del inventario',
         @esperado = N'Pedido Confirmado, existencias descontadas, detalle con precio histórico, SALIDA por línea y pago Aprobado',
         @obtenido = @obtenido,
         @paso = @paso;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    SET @obtenido = CONCAT(N'Error inesperado ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
    EXEC #Registrar @prueba = N'P1', @nombre = N'Compra exitosa y descuento correcto del inventario',
         @esperado = N'Pedido Confirmado y existencias descontadas', @obtenido = @obtenido, @paso = 0;
END CATCH
GO

/* =====================================================================
   P2. COMPRA FALLIDA POR FALTA DE EXISTENCIAS (ROLLBACK)
   Cliente 20 (Kevin). Carrito: PSN-049 x1 con existencia 0.
   Para poder agregarlo al carrito (sp_Carrito_AgregarProducto valida el
   stock) se repone 1 unidad y luego se agota con una SALIDA: así se simula
   que otro cliente compró el último ejemplar mientras estaba en el carrito.
   ===================================================================== */
PRINT N'=== P2. Compra fallida por falta de existencias y comprobación de ROLLBACK';
PRINT N'  Acción   : EXEC dbo.sp_Pedido_Confirmar (cliente 20, carrito PSN-049 x1, existencia 0)';
PRINT N'  Esperado : error 50085; no se crea pedido, pago ni movimiento; la existencia no cambia';
PRINT N'             y el carrito sigue activo (el UPDATE que lo cerraba se deshizo con el ROLLBACK).';

DECLARE @admin INT, @idCliente INT = 20, @idProducto INT, @idDireccion INT, @idMetodoPago INT,
        @idPedido INT, @idCarrito INT, @existenciaOriginal INT, @existenciaAntes INT, @existenciaDespues INT,
        @pedidosAntes INT, @pedidosDespues INT, @movAntes INT, @movDespues INT, @pagosAntes INT, @pagosDespues INT,
        @carritoActivo BIT, @lineasCarrito INT, @err INT, @errMsg NVARCHAR(400), @obtenido NVARCHAR(1500), @paso BIT;

BEGIN TRY
    SELECT @admin = idUsuario FROM dbo.Usuario WHERE correo = N'admin@petshopnova.cr';
    SELECT @idProducto = idProducto FROM dbo.Producto WHERE sku = N'PSN-049';
    SELECT @existenciaOriginal = existencia FROM dbo.Inventario WHERE idProducto = @idProducto;
    SELECT TOP (1) @idDireccion = idDireccion FROM dbo.Direccion
    WHERE idCliente = @idCliente AND activo = 1 ORDER BY esPrincipal DESC, idDireccion;
    SELECT TOP (1) @idMetodoPago = idMetodoPago FROM dbo.MetodoPago WHERE activo = 1 ORDER BY idMetodoPago;

    EXEC #PrepararCarrito @idCliente = @idCliente, @lineas = N'PSN-049:1', @prueba = N'P2', @idUsuario = @admin;
    EXEC #FijarExistencia @idProducto = @idProducto, @objetivo = 0,
         @motivo = N'Prueba 07 (P2): se agota el producto que está en el carrito', @idUsuario = @admin;

    SELECT @existenciaAntes = existencia FROM dbo.Inventario WHERE idProducto = @idProducto;
    SELECT @idCarrito = idCarrito FROM dbo.Carrito WHERE idCliente = @idCliente AND activo = 1;
    SELECT @pedidosAntes = COUNT(*) FROM dbo.Pedido;
    SELECT @movAntes = COUNT(*) FROM dbo.MovimientoInventario;
    SELECT @pagosAntes = COUNT(*) FROM dbo.Pago;

    SELECT N'P2 · ANTES' AS momento, N'PSN-049' AS sku, @existenciaAntes AS existencia, @idCarrito AS carritoActivo,
           @pedidosAntes AS pedidos, @movAntes AS movimientos, @pagosAntes AS pagos;

    BEGIN TRY
        EXEC dbo.sp_Pedido_Confirmar @idCliente = @idCliente, @idDireccion = @idDireccion,
                                     @idMetodoPago = @idMetodoPago, @idPedido = @idPedido OUTPUT;
    END TRY
    BEGIN CATCH
        SELECT @err = ERROR_NUMBER(), @errMsg = ERROR_MESSAGE();
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    END CATCH;

    SELECT @existenciaDespues = existencia FROM dbo.Inventario WHERE idProducto = @idProducto;
    SELECT @pedidosDespues = COUNT(*) FROM dbo.Pedido;
    SELECT @movDespues = COUNT(*) FROM dbo.MovimientoInventario;
    SELECT @pagosDespues = COUNT(*) FROM dbo.Pago;
    SELECT @carritoActivo = activo FROM dbo.Carrito WHERE idCarrito = @idCarrito;
    SELECT @lineasCarrito = COUNT(*) FROM dbo.DetalleCarrito WHERE idCarrito = @idCarrito;

    SELECT N'P2 · DESPUÉS' AS momento, N'PSN-049' AS sku, @existenciaDespues AS existencia, @carritoActivo AS carritoSigueActivo,
           @lineasCarrito AS lineasEnCarrito, @pedidosDespues AS pedidos, @movDespues AS movimientos, @pagosDespues AS pagos,
           @err AS error, @errMsg AS mensaje;

    SET @obtenido = CONCAT(N'Error ', ISNULL(CONVERT(NVARCHAR(10), @err), N'(ninguno)'), N': ', @errMsg,
                           N' | existencia ', @existenciaAntes, N'→', @existenciaDespues,
                           N' | pedidos ', @pedidosAntes, N'→', @pedidosDespues,
                           N' | movimientos ', @movAntes, N'→', @movDespues,
                           N' | pagos ', @pagosAntes, N'→', @pagosDespues,
                           N' | carrito activo: ', CASE WHEN @carritoActivo = 1 THEN N'sí' ELSE N'no' END);

    SET @paso = CASE WHEN @err = 50085 AND @idPedido IS NULL
                  AND @existenciaDespues = @existenciaAntes AND @pedidosDespues = @pedidosAntes
                  AND @movDespues = @movAntes AND @pagosDespues = @pagosAntes
                  AND @carritoActivo = 1 AND @lineasCarrito = 1 THEN 1 ELSE 0 END;

    EXEC #Registrar @prueba = N'P2', @nombre = N'Compra fallida por falta de existencias (ROLLBACK)',
         @esperado = N'Error 50085, sin pedido, pago ni movimientos nuevos; existencia igual; carrito activo',
         @obtenido = @obtenido,
         @paso = @paso;

    -- La existencia vuelve al valor que tenía antes de la prueba
    EXEC #FijarExistencia @idProducto = @idProducto, @objetivo = @existenciaOriginal,
         @motivo = N'Prueba 07 (P2): la existencia vuelve a su valor anterior', @idUsuario = @admin;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    SET @obtenido = CONCAT(N'Error inesperado ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
    EXEC #Registrar @prueba = N'P2', @nombre = N'Compra fallida por falta de existencias (ROLLBACK)',
         @esperado = N'Error 50085 y ROLLBACK completo', @obtenido = @obtenido, @paso = 0;
END CATCH
GO

/* =====================================================================
   P3. PEDIDO CON DOS PRODUCTOS, UNO SIN STOCK, SIN AFECTAR NINGÚN INVENTARIO
   Cliente 20 (Kevin): PSN-012 x1 (con stock) y PSN-049 x1 (sin stock).
   Es el mismo carrito con el que se hace la demostración desde la página.
   ===================================================================== */
PRINT N'=== P3. Pedido con dos productos, uno sin stock, sin afectar ningún inventario';
PRINT N'  Acción   : EXEC dbo.sp_Pedido_Confirmar (cliente 20, carrito PSN-012 x1 con stock y PSN-049 x1 sin stock)';
PRINT N'  Esperado : error 50085; PSN-012 tampoco se descuenta (todo o nada); sin pedido ni movimientos.';

DECLARE @admin INT, @idCliente INT = 20, @id012 INT, @id049 INT, @idDireccion INT, @idMetodoPago INT, @idPedido INT,
        @orig012 INT, @orig049 INT, @antes012 INT, @antes049 INT, @despues012 INT, @despues049 INT,
        @pedidosAntes INT, @pedidosDespues INT, @movAntes INT, @movDespues INT,
        @err INT, @errMsg NVARCHAR(400), @obtenido NVARCHAR(1500), @paso BIT;

BEGIN TRY
    SELECT @admin = idUsuario FROM dbo.Usuario WHERE correo = N'admin@petshopnova.cr';
    SELECT @id012 = idProducto FROM dbo.Producto WHERE sku = N'PSN-012';
    SELECT @id049 = idProducto FROM dbo.Producto WHERE sku = N'PSN-049';
    SELECT @orig012 = existencia FROM dbo.Inventario WHERE idProducto = @id012;
    SELECT @orig049 = existencia FROM dbo.Inventario WHERE idProducto = @id049;
    SELECT TOP (1) @idDireccion = idDireccion FROM dbo.Direccion
    WHERE idCliente = @idCliente AND activo = 1 ORDER BY esPrincipal DESC, idDireccion;
    SELECT TOP (1) @idMetodoPago = idMetodoPago FROM dbo.MetodoPago WHERE activo = 1 ORDER BY idMetodoPago;

    EXEC #PrepararCarrito @idCliente = @idCliente, @lineas = N'PSN-012:1,PSN-049:1', @prueba = N'P3', @idUsuario = @admin;
    EXEC #FijarExistencia @idProducto = @id049, @objetivo = 0,
         @motivo = N'Prueba 07 (P3): se agota el producto que está en el carrito', @idUsuario = @admin;

    SELECT @antes012 = existencia FROM dbo.Inventario WHERE idProducto = @id012;
    SELECT @antes049 = existencia FROM dbo.Inventario WHERE idProducto = @id049;
    SELECT @pedidosAntes = COUNT(*) FROM dbo.Pedido;
    SELECT @movAntes = COUNT(*) FROM dbo.MovimientoInventario;

    SELECT N'P3 · ANTES' AS momento, p.sku, dc.cantidad AS enCarrito, i.existencia
    FROM dbo.DetalleCarrito dc
    JOIN dbo.Carrito c    ON c.idCarrito = dc.idCarrito
    JOIN dbo.Producto p   ON p.idProducto = dc.idProducto
    JOIN dbo.Inventario i ON i.idProducto = dc.idProducto
    WHERE c.idCliente = @idCliente AND c.activo = 1;

    BEGIN TRY
        EXEC dbo.sp_Pedido_Confirmar @idCliente = @idCliente, @idDireccion = @idDireccion,
                                     @idMetodoPago = @idMetodoPago, @idPedido = @idPedido OUTPUT;
    END TRY
    BEGIN CATCH
        SELECT @err = ERROR_NUMBER(), @errMsg = ERROR_MESSAGE();
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    END CATCH;

    SELECT @despues012 = existencia FROM dbo.Inventario WHERE idProducto = @id012;
    SELECT @despues049 = existencia FROM dbo.Inventario WHERE idProducto = @id049;
    SELECT @pedidosDespues = COUNT(*) FROM dbo.Pedido;
    SELECT @movDespues = COUNT(*) FROM dbo.MovimientoInventario;

    SELECT N'P3 · DESPUÉS' AS momento, N'PSN-012' AS sku, @antes012 AS existenciaAntes, @despues012 AS existenciaDespues
    UNION ALL
    SELECT N'P3 · DESPUÉS', N'PSN-049', @antes049, @despues049;

    SET @obtenido = CONCAT(N'Error ', ISNULL(CONVERT(NVARCHAR(10), @err), N'(ninguno)'), N': ', @errMsg,
                           N' | PSN-012 ', @antes012, N'→', @despues012, N', PSN-049 ', @antes049, N'→', @despues049,
                           N' | pedidos ', @pedidosAntes, N'→', @pedidosDespues,
                           N' | movimientos ', @movAntes, N'→', @movDespues);

    SET @paso = CASE WHEN @err = 50085 AND @idPedido IS NULL
                  AND @despues012 = @antes012 AND @despues049 = @antes049
                  AND @pedidosDespues = @pedidosAntes AND @movDespues = @movAntes THEN 1 ELSE 0 END;

    EXEC #Registrar @prueba = N'P3', @nombre = N'Dos productos, uno sin stock: ningún inventario cambia',
         @esperado = N'Error 50085; PSN-012 y PSN-049 sin cambios; sin pedido ni movimientos nuevos',
         @obtenido = @obtenido,
         @paso = @paso;

    EXEC #FijarExistencia @idProducto = @id049, @objetivo = @orig049,
         @motivo = N'Prueba 07 (P3): la existencia vuelve a su valor anterior', @idUsuario = @admin;
    EXEC #FijarExistencia @idProducto = @id012, @objetivo = @orig012,
         @motivo = N'Prueba 07 (P3): la existencia vuelve a su valor anterior', @idUsuario = @admin;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    SET @obtenido = CONCAT(N'Error inesperado ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
    EXEC #Registrar @prueba = N'P3', @nombre = N'Dos productos, uno sin stock: ningún inventario cambia',
         @esperado = N'Error 50085 sin cambios de inventario', @obtenido = @obtenido, @paso = 0;
END CATCH
GO

/* =====================================================================
   P4. CANCELACIÓN Y REINTEGRO ÚNICO DE EXISTENCIAS
   Se crea un pedido nuevo (cliente 3, PSN-018 x1 y PSN-019 x2), se cancela
   y se intenta cancelar por segunda vez.
   ===================================================================== */
PRINT N'=== P4. Cancelación y reintegro de existencias; segundo intento sin reintegro duplicado';
PRINT N'  Acción   : EXEC dbo.sp_Pedido_Cancelar dos veces sobre un pedido Confirmado nuevo';
PRINT N'  Esperado : 1.ª: estado Cancelado, existencias de vuelta, una ENTRADA por línea, pago Reembolsado.';
PRINT N'             2.ª: error 50050 y ninguna existencia ni movimiento cambia.';

DECLARE @admin INT, @idCliente INT = 3, @idDireccion INT, @idMetodoPago INT, @idPedido INT, @lineas INT,
        @ok1 BIT, @ok2 BIT, @entradas1 INT, @entradas2 INT, @estado NVARCHAR(30), @estadoPago NVARCHAR(20),
        @err INT, @errMsg NVARCHAR(400), @cambios NVARCHAR(400), @obtenido NVARCHAR(1500), @paso BIT;

BEGIN TRY
    SELECT @admin = idUsuario FROM dbo.Usuario WHERE correo = N'admin@petshopnova.cr';
    SELECT TOP (1) @idDireccion = idDireccion FROM dbo.Direccion
    WHERE idCliente = @idCliente AND activo = 1 ORDER BY esPrincipal DESC, idDireccion;
    SELECT TOP (1) @idMetodoPago = idMetodoPago FROM dbo.MetodoPago WHERE activo = 1 ORDER BY idMetodoPago;

    EXEC #PrepararCarrito @idCliente = @idCliente, @lineas = N'PSN-018:1,PSN-019:2', @prueba = N'P4', @idUsuario = @admin;

    DROP TABLE IF EXISTS #P4;
    SELECT dc.idProducto, p.sku, dc.cantidad, i.existencia AS existenciaInicial, CAST(NULL AS INT) AS existenciaConPedido
    INTO #P4
    FROM dbo.DetalleCarrito dc
    JOIN dbo.Carrito c    ON c.idCarrito = dc.idCarrito
    JOIN dbo.Producto p   ON p.idProducto = dc.idProducto
    JOIN dbo.Inventario i ON i.idProducto = dc.idProducto
    WHERE c.idCliente = @idCliente AND c.activo = 1;
    SET @lineas = @@ROWCOUNT;

    EXEC dbo.sp_Pedido_Confirmar @idCliente = @idCliente, @idDireccion = @idDireccion,
                                 @idMetodoPago = @idMetodoPago, @idPedido = @idPedido OUTPUT;

    UPDATE a SET a.existenciaConPedido = i.existencia
    FROM #P4 a JOIN dbo.Inventario i ON i.idProducto = a.idProducto;

    SELECT N'P4 · ANTES' AS momento, @idPedido AS idPedido, sku, cantidad, existenciaInicial, existenciaConPedido FROM #P4;

    -- Primera cancelación: debe funcionar
    EXEC dbo.sp_Pedido_Cancelar @idPedido = @idPedido, @idUsuario = @admin, @motivo = N'Prueba 07 (P4)';

    SET @ok1 = CASE WHEN EXISTS (SELECT 1 FROM #P4 a JOIN dbo.Inventario i ON i.idProducto = a.idProducto
                                 WHERE i.existencia <> a.existenciaInicial) THEN 0 ELSE 1 END;
    SELECT @entradas1 = COUNT(*) FROM dbo.MovimientoInventario WHERE idPedido = @idPedido AND tipo = N'ENTRADA';
    SELECT @estado = e.nombreEstadoPedido FROM dbo.Pedido p JOIN dbo.EstadoPedido e ON e.idEstado = p.idEstado
    WHERE p.idPedido = @idPedido;
    SELECT @estadoPago = estadoPago FROM dbo.Pago WHERE idPedido = @idPedido;
    SELECT @cambios = STRING_AGG(CONCAT(a.sku, N' ', a.existenciaConPedido, N'→', i.existencia), N', ')
    FROM #P4 a JOIN dbo.Inventario i ON i.idProducto = a.idProducto;

    -- Segunda cancelación: debe fallar sin devolver nada
    BEGIN TRY
        EXEC dbo.sp_Pedido_Cancelar @idPedido = @idPedido, @idUsuario = @admin, @motivo = N'Prueba 07 (P4), 2.º intento';
    END TRY
    BEGIN CATCH
        SELECT @err = ERROR_NUMBER(), @errMsg = ERROR_MESSAGE();
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    END CATCH;

    SET @ok2 = CASE WHEN EXISTS (SELECT 1 FROM #P4 a JOIN dbo.Inventario i ON i.idProducto = a.idProducto
                                 WHERE i.existencia <> a.existenciaInicial) THEN 0 ELSE 1 END;
    SELECT @entradas2 = COUNT(*) FROM dbo.MovimientoInventario WHERE idPedido = @idPedido AND tipo = N'ENTRADA';

    SELECT N'P4 · DESPUÉS' AS momento, a.sku, a.existenciaConPedido, i.existencia AS existenciaFinal,
           @estado AS estadoPedido, @estadoPago AS estadoPago, @entradas2 AS entradasDelPedido, @err AS error2doIntento
    FROM #P4 a JOIN dbo.Inventario i ON i.idProducto = a.idProducto;

    SET @obtenido = CONCAT(N'Pedido #', @idPedido, N' → ', @estado, N'; pago ', @estadoPago,
                           N'; existencias ', @cambios, N'; ENTRADAS tras la 1.ª: ', @entradas1,
                           N' | 2.ª cancelación: error ', ISNULL(CONVERT(NVARCHAR(10), @err), N'(ninguno)'), N': ', @errMsg,
                           N'; ENTRADAS tras la 2.ª: ', @entradas2);

    SET @paso = CASE WHEN @idPedido IS NOT NULL AND @ok1 = 1 AND @entradas1 = @lineas AND @estado = N'Cancelado'
                  AND @estadoPago = N'Reembolsado' AND @err = 50050 AND @ok2 = 1 AND @entradas2 = @lineas
                 THEN 1 ELSE 0 END;

    EXEC #Registrar @prueba = N'P4', @nombre = N'Cancelación con reintegro único de existencias',
         @esperado = N'Cancelado, existencias restituidas, 1 ENTRADA por línea, pago Reembolsado; 2.º intento: error 50050 sin reintegro',
         @obtenido = @obtenido,
         @paso = @paso;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    SET @obtenido = CONCAT(N'Error inesperado ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
    EXEC #Registrar @prueba = N'P4', @nombre = N'Cancelación con reintegro único de existencias',
         @esperado = N'Reintegro una sola vez', @obtenido = @obtenido, @paso = 0;
END CATCH
GO

/* =====================================================================
   P5. TRANSICIÓN DE ESTADO INVÁLIDA
   a) Un pedido Entregado no puede volver a Pendiente (se prefiere el #35).
   b) Un pedido Confirmado no puede saltar directo a Entregado.
   ===================================================================== */
PRINT N'=== P5. Intento de transición de estado inválida';
PRINT N'  Acción   : EXEC dbo.sp_Pedido_CambiarEstado  a) Entregado → Pendiente   b) Confirmado → Entregado';
PRINT N'  Esperado : error 50041 en ambos; el estado, el historial y la auditoría no cambian.';

DECLARE @admin INT, @idEntregado INT, @idConfirmado INT, @estadoA INT, @estadoB INT,
        @histAntes INT, @histDespues INT, @audAntes INT, @audDespues INT,
        @errA INT, @msgA NVARCHAR(400), @errB INT, @msgB NVARCHAR(400), @obtenido NVARCHAR(1500), @paso BIT;

BEGIN TRY
    SELECT @admin = idUsuario FROM dbo.Usuario WHERE correo = N'admin@petshopnova.cr';
    SELECT TOP (1) @idEntregado = idPedido FROM dbo.Pedido WHERE idEstado = 5
    ORDER BY CASE WHEN idPedido = 35 THEN 0 ELSE 1 END, idPedido DESC;
    SELECT TOP (1) @idConfirmado = idPedido FROM dbo.Pedido WHERE idEstado = 2 ORDER BY idPedido DESC;

    SELECT @histAntes = COUNT(*) FROM dbo.HistorialEstadoPedido WHERE idPedido IN (@idEntregado, @idConfirmado);
    SELECT @audAntes  = COUNT(*) FROM dbo.AuditoriaCambio
    WHERE tablaAfectada = N'Pedido' AND idRegistro IN (@idEntregado, @idConfirmado);

    SELECT N'P5 · ANTES' AS momento, p.idPedido, e.nombreEstadoPedido AS estado
    FROM dbo.Pedido p JOIN dbo.EstadoPedido e ON e.idEstado = p.idEstado
    WHERE p.idPedido IN (@idEntregado, @idConfirmado);

    BEGIN TRY
        EXEC dbo.sp_Pedido_CambiarEstado @idPedido = @idEntregado, @idEstadoNuevo = 1, @idUsuario = @admin;
    END TRY
    BEGIN CATCH
        SELECT @errA = ERROR_NUMBER(), @msgA = ERROR_MESSAGE();
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    END CATCH;

    IF @idConfirmado IS NOT NULL
    BEGIN
        BEGIN TRY
            EXEC dbo.sp_Pedido_CambiarEstado @idPedido = @idConfirmado, @idEstadoNuevo = 5, @idUsuario = @admin;
        END TRY
        BEGIN CATCH
            SELECT @errB = ERROR_NUMBER(), @msgB = ERROR_MESSAGE();
            IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        END CATCH;
    END;

    SELECT @estadoA = idEstado FROM dbo.Pedido WHERE idPedido = @idEntregado;
    SELECT @estadoB = idEstado FROM dbo.Pedido WHERE idPedido = @idConfirmado;
    SELECT @histDespues = COUNT(*) FROM dbo.HistorialEstadoPedido WHERE idPedido IN (@idEntregado, @idConfirmado);
    SELECT @audDespues  = COUNT(*) FROM dbo.AuditoriaCambio
    WHERE tablaAfectada = N'Pedido' AND idRegistro IN (@idEntregado, @idConfirmado);

    SELECT N'P5 · DESPUÉS' AS momento, p.idPedido, e.nombreEstadoPedido AS estado,
           CASE WHEN p.idPedido = @idEntregado THEN @errA ELSE @errB END AS error,
           CASE WHEN p.idPedido = @idEntregado THEN @msgA ELSE @msgB END AS mensaje
    FROM dbo.Pedido p JOIN dbo.EstadoPedido e ON e.idEstado = p.idEstado
    WHERE p.idPedido IN (@idEntregado, @idConfirmado);

    SET @obtenido = CONCAT(N'a) pedido #', @idEntregado, N': error ', ISNULL(CONVERT(NVARCHAR(10), @errA), N'(ninguno)'), N' - ', @msgA,
                           N' | b) ', CASE WHEN @idConfirmado IS NULL THEN N'no hay pedidos Confirmados (subcaso omitido)'
                                           ELSE CONCAT(N'pedido #', @idConfirmado, N': error ',
                                                       ISNULL(CONVERT(NVARCHAR(10), @errB), N'(ninguno)'), N' - ', @msgB) END,
                           N' | historial ', @histAntes, N'→', @histDespues, N', auditoría ', @audAntes, N'→', @audDespues);

    SET @paso = CASE WHEN @idEntregado IS NOT NULL AND @errA = 50041 AND @estadoA = 5
                  AND (@idConfirmado IS NULL OR (@errB = 50041 AND @estadoB = 2))
                  AND @histDespues = @histAntes AND @audDespues = @audAntes THEN 1 ELSE 0 END;

    EXEC #Registrar @prueba = N'P5', @nombre = N'Transición de estado inválida',
         @esperado = N'Error 50041; estado, historial y auditoría sin cambios',
         @obtenido = @obtenido,
         @paso = @paso;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    SET @obtenido = CONCAT(N'Error inesperado ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
    EXEC #Registrar @prueba = N'P5', @nombre = N'Transición de estado inválida',
         @esperado = N'Error 50041', @obtenido = @obtenido, @paso = 0;
END CATCH
GO

/* =====================================================================
   P6. EL CAMBIO DE PRECIO NO ALTERA EL PRECIO HISTÓRICO
   Producto 1 (Croquetas Puppy Premium 3 kg): se sube 10 % con
   sp_Producto_Actualizar (como en la pantalla de edición), se comprueba
   que DetallePedido no cambió y después se restaura el precio original.
   ===================================================================== */
PRINT N'=== P6. Actualización de precio sin modificar el precio histórico de pedidos anteriores';
PRINT N'  Acción   : EXEC dbo.sp_Producto_Actualizar con el precio +10 % (y luego se restaura)';
PRINT N'  Esperado : Producto.precioVigente cambia y queda auditado; las líneas de DetallePedido de ese producto no cambian.';

DECLARE @admin INT, @idProducto INT, @sku NVARCHAR(30), @idMarca INT, @idCategoria INT, @nombre NVARCHAR(150),
        @descripcion NVARCHAR(600), @especificaciones NVARCHAR(600), @precio DECIMAL(12,2), @costo DECIMAL(12,2),
        @stockMinimo INT, @destacado BIT, @activo BIT, @precioNuevo DECIMAL(12,2), @precioLeido DECIMAL(12,2),
        @lineasAntes INT, @lineasDespues INT, @diferentes INT, @auditado INT, @maxAuditoria INT,
        @obtenido NVARCHAR(1500), @paso BIT;

BEGIN TRY
    SELECT @admin = idUsuario FROM dbo.Usuario WHERE correo = N'admin@petshopnova.cr';
    SELECT TOP (1) @idProducto = idProducto FROM dbo.DetallePedido
    GROUP BY idProducto ORDER BY CASE WHEN idProducto = 1 THEN 0 ELSE 1 END, COUNT(*) DESC;

    SELECT @sku = sku, @idMarca = idMarca, @idCategoria = idCategoria, @nombre = nombreProducto,
           @descripcion = descripcion, @especificaciones = especificaciones, @precio = precioVigente,
           @costo = costo, @stockMinimo = stockMinimo, @destacado = destacado, @activo = activo
    FROM dbo.Producto WHERE idProducto = @idProducto;
    SET @precioNuevo = CAST(ROUND(@precio * 1.10, 2) AS DECIMAL(12,2));
    SELECT @maxAuditoria = ISNULL(MAX(idAuditoria), 0) FROM dbo.AuditoriaCambio;

    DROP TABLE IF EXISTS #P6;
    SELECT idDetallePedido, idPedido, precioUnitario, descuentoUnitario, costoUnitario
    INTO #P6 FROM dbo.DetallePedido WHERE idProducto = @idProducto;
    SET @lineasAntes = @@ROWCOUNT;

    SELECT TOP (5) N'P6 · ANTES' AS momento, @sku AS sku, @precio AS precioVigente,
           idPedido, precioUnitario AS precioHistorico, descuentoUnitario
    FROM #P6 ORDER BY idDetallePedido;

    EXEC dbo.sp_Producto_Actualizar
         @idProducto = @idProducto, @sku = @sku, @idMarca = @idMarca, @idCategoria = @idCategoria,
         @nombreProducto = @nombre, @descripcion = @descripcion, @especificaciones = @especificaciones,
         @precioVigente = @precioNuevo, @costo = @costo, @stockMinimo = @stockMinimo,
         @destacado = @destacado, @activo = @activo, @idUsuario = @admin;

    SELECT @precioLeido = precioVigente FROM dbo.Producto WHERE idProducto = @idProducto;
    SELECT @lineasDespues = COUNT(*) FROM dbo.DetallePedido WHERE idProducto = @idProducto;
    SELECT @diferentes = COUNT(*) FROM (
        SELECT idDetallePedido, idPedido, precioUnitario, descuentoUnitario, costoUnitario FROM #P6
        EXCEPT
        SELECT idDetallePedido, idPedido, precioUnitario, descuentoUnitario, costoUnitario
        FROM dbo.DetallePedido WHERE idProducto = @idProducto
    ) x;
    SELECT @auditado = COUNT(*) FROM dbo.AuditoriaCambio
    WHERE idAuditoria > @maxAuditoria AND tablaAfectada = N'Producto' AND idRegistro = @idProducto
      AND campo = N'precioVigente'
      AND valorAnterior = CONVERT(NVARCHAR(100), @precio) AND valorNuevo = CONVERT(NVARCHAR(100), @precioNuevo);

    SELECT TOP (5) N'P6 · DESPUÉS' AS momento, @sku AS sku, @precioLeido AS precioVigente,
           d.idPedido, d.precioUnitario AS precioHistorico, d.descuentoUnitario
    FROM dbo.DetallePedido d WHERE d.idProducto = @idProducto ORDER BY d.idDetallePedido;

    SET @obtenido = CONCAT(@sku, N': precio vigente ₡', @precio, N' → ₡', @precioLeido,
                           N'; líneas históricas ', @lineasAntes, N' → ', @lineasDespues,
                           N', modificadas: ', @diferentes, N'; filas de auditoría del cambio: ', @auditado,
                           N'. Precio restaurado a ₡', @precio, N'.');

    -- Restaurar el precio original (también queda auditado)
    EXEC dbo.sp_Producto_Actualizar
         @idProducto = @idProducto, @sku = @sku, @idMarca = @idMarca, @idCategoria = @idCategoria,
         @nombreProducto = @nombre, @descripcion = @descripcion, @especificaciones = @especificaciones,
         @precioVigente = @precio, @costo = @costo, @stockMinimo = @stockMinimo,
         @destacado = @destacado, @activo = @activo, @idUsuario = @admin;

    SET @paso = CASE WHEN @precioLeido = @precioNuevo AND @lineasAntes > 0 AND @lineasDespues = @lineasAntes
                  AND @diferentes = 0 AND @auditado = 1 THEN 1 ELSE 0 END;

    EXEC #Registrar @prueba = N'P6', @nombre = N'Cambio de precio sin alterar el precio histórico',
         @esperado = N'precioVigente nuevo y auditado; 0 líneas de DetallePedido modificadas',
         @obtenido = @obtenido,
         @paso = @paso;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    SET @obtenido = CONCAT(N'Error inesperado ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
    EXEC #Registrar @prueba = N'P6', @nombre = N'Cambio de precio sin alterar el precio histórico',
         @esperado = N'Precio histórico intacto', @obtenido = @obtenido, @paso = 0;
END CATCH
GO

/* =====================================================================
   P7. DATO DUPLICADO RECHAZADO POR LA BASE
   a) sp_Marca_Crear con un nombre existente (el SP traduce el 2627 a 50001)
   b) INSERT directo en Marca: lo rechaza UQ_Marca_Nombre (error 2627)
   c) sp_Cliente_Registrar con un correo existente (UQ_Usuario_Correo)
   ===================================================================== */
PRINT N'=== P7. Inserción con clave o valor duplicado y rechazo por restricción de base de datos';
PRINT N'  Acción   : a) EXEC dbo.sp_Marca_Crear   b) INSERT INTO dbo.Marca   c) EXEC dbo.sp_Cliente_Registrar';
PRINT N'  Esperado : a) error 50001  b) error 2627 (UQ_Marca_Nombre)  c) error 50001; no se agrega ninguna fila.';

DECLARE @marca NVARCHAR(100), @correo NVARCHAR(150), @idMarca INT, @idCliente INT,
        @marcasAntes INT, @marcasDespues INT, @usuariosAntes INT, @usuariosDespues INT,
        @errA INT, @msgA NVARCHAR(400), @errB INT, @msgB NVARCHAR(400), @errC INT, @msgC NVARCHAR(400),
        @obtenido NVARCHAR(1500), @paso BIT;

BEGIN TRY
    SELECT TOP (1) @marca = nombreMarca FROM dbo.Marca ORDER BY idMarca;
    SELECT @correo = u.correo FROM dbo.Cliente c JOIN dbo.Usuario u ON u.idUsuario = c.idUsuario WHERE c.idCliente = 1;
    SELECT @marcasAntes = COUNT(*) FROM dbo.Marca;
    SELECT @usuariosAntes = COUNT(*) FROM dbo.Usuario;

    SELECT N'P7 · ANTES' AS momento, @marca AS marcaExistente, @correo AS correoExistente,
           @marcasAntes AS marcas, @usuariosAntes AS usuarios;

    BEGIN TRY
        EXEC dbo.sp_Marca_Crear @nombreMarca = @marca, @idMarca = @idMarca OUTPUT;
    END TRY
    BEGIN CATCH
        SELECT @errA = ERROR_NUMBER(), @msgA = ERROR_MESSAGE();
    END CATCH;

    BEGIN TRY
        INSERT INTO dbo.Marca (nombreMarca) VALUES (@marca);
    END TRY
    BEGIN CATCH
        SELECT @errB = ERROR_NUMBER(), @msgB = ERROR_MESSAGE();
    END CATCH;

    BEGIN TRY
        EXEC dbo.sp_Cliente_Registrar @correo = @correo,
             @passwordHash = N'$2a$12$hashDePruebaQueNuncaSeGuarda.......................',
             @nombreCliente = N'Duplicado', @apellidos = N'De Prueba', @telefono = NULL,
             @fechaNacimiento = '1990-01-01', @idCliente = @idCliente OUTPUT;
    END TRY
    BEGIN CATCH
        SELECT @errC = ERROR_NUMBER(), @msgC = ERROR_MESSAGE();
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    END CATCH;

    SELECT @marcasDespues = COUNT(*) FROM dbo.Marca;
    SELECT @usuariosDespues = COUNT(*) FROM dbo.Usuario;

    SELECT N'P7 · DESPUÉS' AS momento, N'a) sp_Marca_Crear' AS intento, @errA AS error, @msgA AS mensaje
    UNION ALL SELECT N'P7 · DESPUÉS', N'b) INSERT directo', @errB, @msgB
    UNION ALL SELECT N'P7 · DESPUÉS', N'c) sp_Cliente_Registrar', @errC, @msgC;

    SET @obtenido = CONCAT(N'a) ', ISNULL(CONVERT(NVARCHAR(10), @errA), N'(sin error)'),
                           N' | b) ', ISNULL(CONVERT(NVARCHAR(10), @errB), N'(sin error)'),
                           N' | c) ', ISNULL(CONVERT(NVARCHAR(10), @errC), N'(sin error)'),
                           N' | marcas ', @marcasAntes, N'→', @marcasDespues,
                           N', usuarios ', @usuariosAntes, N'→', @usuariosDespues);

    SET @paso = CASE WHEN @errA = 50001 AND @errB = 2627 AND @errC = 50001
                  AND @marcasDespues = @marcasAntes AND @usuariosDespues = @usuariosAntes THEN 1 ELSE 0 END;

    EXEC #Registrar @prueba = N'P7', @nombre = N'Dato duplicado rechazado por restricción UNIQUE',
         @esperado = N'a) 50001, b) 2627, c) 50001; sin filas nuevas',
         @obtenido = @obtenido,
         @paso = @paso;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    SET @obtenido = CONCAT(N'Error inesperado ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
    EXEC #Registrar @prueba = N'P7', @nombre = N'Dato duplicado rechazado por restricción UNIQUE',
         @esperado = N'Rechazo por UNIQUE', @obtenido = @obtenido, @paso = 0;
END CATCH
GO

/* =====================================================================
   P8. TRIGGER DE AUDITORÍA CON VARIAS FILAS
   Un solo UPDATE (sp_Producto_AjustarPrecioPorCategoria, +5 % a "Snacks
   y premios") debe dejar UNA fila de auditoría POR CADA producto.
   Al final se restauran los precios con otro UPDATE multi-fila directo,
   que el trigger también registra.
   ===================================================================== */
PRINT N'=== P8. Trigger de auditoría ante una actualización que modifica varias filas';
PRINT N'  Acción   : EXEC dbo.sp_Producto_AjustarPrecioPorCategoria (+5 %, un solo UPDATE sobre toda la categoría)';
PRINT N'  Esperado : tantas filas nuevas en AuditoriaCambio como productos actualizados, con el precio anterior y el nuevo.';

DECLARE @admin INT, @idCategoria INT, @categoria NVARCHAR(100), @productos INT, @filas INT,
        @maxAuditoria INT, @auditadas INT, @distintos INT, @correctas INT, @restauradas INT,
        @obtenido NVARCHAR(1500), @paso BIT;

BEGIN TRY
    SELECT @admin = idUsuario FROM dbo.Usuario WHERE correo = N'admin@petshopnova.cr';
    SELECT TOP (1) @idCategoria = c.idCategoria, @categoria = c.nombreCategoria
    FROM dbo.Categoria c JOIN dbo.Producto p ON p.idCategoria = c.idCategoria AND p.activo = 1
    GROUP BY c.idCategoria, c.nombreCategoria
    ORDER BY CASE WHEN c.nombreCategoria = N'Snacks y premios' THEN 0 ELSE 1 END, COUNT(*) DESC;

    DROP TABLE IF EXISTS #P8;
    SELECT idProducto, sku, precioVigente INTO #P8
    FROM dbo.Producto WHERE idCategoria = @idCategoria AND activo = 1;
    SET @productos = @@ROWCOUNT;
    SELECT @maxAuditoria = ISNULL(MAX(idAuditoria), 0) FROM dbo.AuditoriaCambio;

    SELECT N'P8 · ANTES' AS momento, @categoria AS categoria, sku, precioVigente FROM #P8 ORDER BY sku;

    EXEC dbo.sp_Producto_AjustarPrecioPorCategoria @idCategoria = @idCategoria, @porcentaje = 5,
         @idUsuario = @admin, @filasAfectadas = @filas OUTPUT;

    SELECT @auditadas = COUNT(*), @distintos = COUNT(DISTINCT a.idRegistro),
           @correctas = SUM(CASE WHEN a.valorAnterior = CONVERT(NVARCHAR(100), s.precioVigente)
                                  AND a.valorNuevo = CONVERT(NVARCHAR(100), p.precioVigente) THEN 1 ELSE 0 END)
    FROM dbo.AuditoriaCambio a
    JOIN #P8 s          ON s.idProducto = a.idRegistro
    JOIN dbo.Producto p ON p.idProducto = a.idRegistro
    WHERE a.idAuditoria > @maxAuditoria AND a.tablaAfectada = N'Producto' AND a.campo = N'precioVigente';

    SELECT N'P8 · DESPUÉS' AS momento, a.idAuditoria, p.sku, a.valorAnterior, a.valorNuevo,
           a.fechaCambio, a.usuarioBd, a.idUsuarioApp
    FROM dbo.AuditoriaCambio a JOIN dbo.Producto p ON p.idProducto = a.idRegistro
    WHERE a.idAuditoria > @maxAuditoria AND a.tablaAfectada = N'Producto'
    ORDER BY a.idAuditoria;

    -- Restaurar los precios exactos (UPDATE multi-fila directo: también queda auditado)
    UPDATE p SET p.precioVigente = s.precioVigente
    FROM dbo.Producto p JOIN #P8 s ON s.idProducto = p.idProducto
    WHERE p.precioVigente <> s.precioVigente;
    SET @restauradas = @@ROWCOUNT;

    SET @obtenido = CONCAT(N'Categoría "', @categoria, N'": ', @filas, N' productos actualizados en un solo UPDATE; ',
                           @auditadas, N' filas de auditoría (', @distintos, N' productos distintos, ',
                           @correctas, N' con valor anterior y nuevo correctos). Precios restaurados: ', @restauradas, N'.');

    SET @paso = CASE WHEN @productos >= 2 AND @filas = @productos AND @auditadas = @productos
                  AND @distintos = @productos AND @correctas = @productos THEN 1 ELSE 0 END;

    EXEC #Registrar @prueba = N'P8', @nombre = N'Trigger de auditoría multi-fila',
         @esperado = N'Una fila de auditoría por producto actualizado (más de una fila en el mismo UPDATE)',
         @obtenido = @obtenido,
         @paso = @paso;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    SET @obtenido = CONCAT(N'Error inesperado ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
    EXEC #Registrar @prueba = N'P8', @nombre = N'Trigger de auditoría multi-fila',
         @esperado = N'Una fila de auditoría por producto', @obtenido = @obtenido, @paso = 0;
END CATCH
GO

/* =====================================================================
   P9. VERIFICACIÓN DE UN REPORTE
   La pantalla de reportes muestra exactamente lo que devuelve
   sp_R01_TopClientes. Aquí se compara contra una consulta escrita de nuevo
   sobre las TABLAS (sin usar vw_VentasDetalle), excluyendo cancelados y
   usando el importe histórico del detalle.
   ===================================================================== */
PRINT N'=== P9. Verificación de un reporte: resultado de la interfaz contra consulta SQL';
PRINT N'  Acción   : EXEC dbo.sp_R01_TopClientes  frente a  SELECT independiente sobre Pedido y DetallePedido';
PRINT N'  Esperado : las mismas 5 filas con los mismos montos, pedidos y productos distintos.';

DECLARE @filasApp INT, @filasSql INT, @difApp INT, @difSql INT, @obtenido NVARCHAR(1500), @paso BIT;

BEGIN TRY
    DROP TABLE IF EXISTS #R1App;
    DROP TABLE IF EXISTS #R1Sql;
    CREATE TABLE #R1App (
        idCliente INT, cliente NVARCHAR(200), correo NVARCHAR(150),
        montoComprado DECIMAL(18,2), cantidadPedidos INT, productosDistintos INT
    );

    INSERT INTO #R1App EXEC dbo.sp_R01_TopClientes;   -- lo mismo que recibe la pantalla
    SET @filasApp = @@ROWCOUNT;

    SELECT TOP (5)
           pe.idCliente,
           CONCAT(c.nombreCliente, N' ', c.apellidos)                               AS cliente,
           CAST(SUM(d.cantidad * (d.precioUnitario - d.descuentoUnitario)) AS DECIMAL(18,2)) AS montoComprado,
           COUNT(DISTINCT pe.idPedido)                                              AS cantidadPedidos,
           COUNT(DISTINCT d.idProducto)                                             AS productosDistintos
    INTO #R1Sql
    FROM dbo.Pedido pe
    JOIN dbo.DetallePedido d ON d.idPedido = pe.idPedido
    JOIN dbo.Cliente c       ON c.idCliente = pe.idCliente
    WHERE pe.idEstado <> 6
    GROUP BY pe.idCliente, c.nombreCliente, c.apellidos
    ORDER BY montoComprado DESC, cliente;
    SET @filasSql = @@ROWCOUNT;

    SELECT @difApp = COUNT(*) FROM (
        SELECT idCliente, montoComprado, cantidadPedidos, productosDistintos FROM #R1App
        EXCEPT SELECT idCliente, montoComprado, cantidadPedidos, productosDistintos FROM #R1Sql) x;
    SELECT @difSql = COUNT(*) FROM (
        SELECT idCliente, montoComprado, cantidadPedidos, productosDistintos FROM #R1Sql
        EXCEPT SELECT idCliente, montoComprado, cantidadPedidos, productosDistintos FROM #R1App) x;

    SELECT N'P9 · INTERFAZ (sp_R01_TopClientes)' AS origen, idCliente, cliente, montoComprado, cantidadPedidos, productosDistintos
    FROM #R1App;
    SELECT N'P9 · CONSULTA SQL INDEPENDIENTE' AS origen, idCliente, cliente, montoComprado, cantidadPedidos, productosDistintos
    FROM #R1Sql ORDER BY montoComprado DESC, cliente;

    SET @obtenido = CONCAT(N'Filas: interfaz ', @filasApp, N', consulta ', @filasSql,
                           N'; diferencias interfaz−consulta: ', @difApp, N', consulta−interfaz: ', @difSql, N'.');

    SET @paso = CASE WHEN @filasApp > 0 AND @filasApp = @filasSql AND @difApp = 0 AND @difSql = 0 THEN 1 ELSE 0 END;

    EXEC #Registrar @prueba = N'P9', @nombre = N'Reporte R1: interfaz contra consulta SQL',
         @esperado = N'Mismas filas y cifras (0 diferencias)',
         @obtenido = @obtenido,
         @paso = @paso;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    SET @obtenido = CONCAT(N'Error inesperado ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
    EXEC #Registrar @prueba = N'P9', @nombre = N'Reporte R1: interfaz contra consulta SQL',
         @esperado = N'0 diferencias', @obtenido = @obtenido, @paso = 0;
END CATCH
GO

/* =====================================================================
   P10. DOS COMPRAS DEL ÚLTIMO EJEMPLAR SIN SOBREVENTA
   Clientes 18 y 19 con PSN-050 x1 en el carrito y existencia 1.
   Aquí los dos intentos van uno tras otro en la misma sesión; la versión
   SIMULTÁNEA con dos ventanas de SSMS está comentada al final del archivo.
   La protección es la misma en ambos casos: el UPDATE de Inventario solo
   descuenta si existencia >= cantidad, y la fila queda bloqueada hasta el
   COMMIT, así que el segundo intento ve la existencia ya en 0.
   ===================================================================== */
PRINT N'=== P10. Dos intentos de compra con stock limitado, sin sobreventa';
PRINT N'  Acción   : EXEC dbo.sp_Pedido_Confirmar para el cliente 18 y luego para el 19 (PSN-050, existencia 1)';
PRINT N'  Esperado : el primero crea el pedido; el segundo falla con 50085; la existencia queda en 0 (nunca negativa).';

DECLARE @admin INT, @id050 INT, @dir18 INT, @dir19 INT, @idMetodoPago INT, @pedidoA INT, @pedidoB INT,
        @existenciaAntes INT, @existenciaDespues INT, @maxMovimiento INT, @salidas INT, @carritoB BIT,
        @errA INT, @msgA NVARCHAR(400), @errB INT, @msgB NVARCHAR(400), @obtenido NVARCHAR(1500), @paso BIT;

BEGIN TRY
    SELECT @admin = idUsuario FROM dbo.Usuario WHERE correo = N'admin@petshopnova.cr';
    SELECT @id050 = idProducto FROM dbo.Producto WHERE sku = N'PSN-050';
    SELECT TOP (1) @dir18 = idDireccion FROM dbo.Direccion WHERE idCliente = 18 AND activo = 1 ORDER BY esPrincipal DESC, idDireccion;
    SELECT TOP (1) @dir19 = idDireccion FROM dbo.Direccion WHERE idCliente = 19 AND activo = 1 ORDER BY esPrincipal DESC, idDireccion;
    SELECT TOP (1) @idMetodoPago = idMetodoPago FROM dbo.MetodoPago WHERE activo = 1 ORDER BY idMetodoPago;

    EXEC #PrepararCarrito @idCliente = 18, @lineas = N'PSN-050:1', @prueba = N'P10', @idUsuario = @admin;
    EXEC #PrepararCarrito @idCliente = 19, @lineas = N'PSN-050:1', @prueba = N'P10', @idUsuario = @admin;
    EXEC #FijarExistencia @idProducto = @id050, @objetivo = 1,
         @motivo = N'Prueba 07 (P10): queda un solo ejemplar', @idUsuario = @admin;

    SELECT @existenciaAntes = existencia FROM dbo.Inventario WHERE idProducto = @id050;
    SELECT @maxMovimiento = ISNULL(MAX(idMovimiento), 0) FROM dbo.MovimientoInventario;

    SELECT N'P10 · ANTES' AS momento, c.idCliente, N'PSN-050' AS sku, dc.cantidad AS enCarrito, @existenciaAntes AS existencia
    FROM dbo.Carrito c JOIN dbo.DetalleCarrito dc ON dc.idCarrito = c.idCarrito AND dc.idProducto = @id050
    WHERE c.idCliente IN (18, 19) AND c.activo = 1;

    BEGIN TRY
        EXEC dbo.sp_Pedido_Confirmar @idCliente = 18, @idDireccion = @dir18,
                                     @idMetodoPago = @idMetodoPago, @idPedido = @pedidoA OUTPUT;
    END TRY
    BEGIN CATCH
        SELECT @errA = ERROR_NUMBER(), @msgA = ERROR_MESSAGE();
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    END CATCH;

    BEGIN TRY
        EXEC dbo.sp_Pedido_Confirmar @idCliente = 19, @idDireccion = @dir19,
                                     @idMetodoPago = @idMetodoPago, @idPedido = @pedidoB OUTPUT;
    END TRY
    BEGIN CATCH
        SELECT @errB = ERROR_NUMBER(), @msgB = ERROR_MESSAGE();
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    END CATCH;

    SELECT @existenciaDespues = existencia FROM dbo.Inventario WHERE idProducto = @id050;
    SELECT @salidas = COUNT(*) FROM dbo.MovimientoInventario
    WHERE idMovimiento > @maxMovimiento AND idProducto = @id050 AND tipo = N'SALIDA';
    SELECT @carritoB = 1 FROM dbo.Carrito c JOIN dbo.DetalleCarrito dc ON dc.idCarrito = c.idCarrito
    WHERE c.idCliente = 19 AND c.activo = 1 AND dc.idProducto = @id050;

    SELECT N'P10 · DESPUÉS' AS momento, N'Cliente 18 (A)' AS intento, @pedidoA AS idPedido, @errA AS error, @msgA AS mensaje,
           @existenciaDespues AS existenciaFinal
    UNION ALL
    SELECT N'P10 · DESPUÉS', N'Cliente 19 (B)', @pedidoB, @errB, @msgB, @existenciaDespues;

    SET @obtenido = CONCAT(N'A: ', CASE WHEN @pedidoA IS NOT NULL THEN CONCAT(N'pedido #', @pedidoA)
                                        ELSE CONCAT(N'error ', @errA, N' ', @msgA) END,
                           N' | B: ', CASE WHEN @pedidoB IS NOT NULL THEN CONCAT(N'pedido #', @pedidoB)
                                           ELSE CONCAT(N'error ', @errB) END,
                           N' | existencia ', @existenciaAntes, N'→', @existenciaDespues,
                           N' | SALIDAS de PSN-050: ', @salidas,
                           N' | carrito de B intacto: ', CASE WHEN @carritoB = 1 THEN N'sí' ELSE N'no' END);

    SET @paso = CASE WHEN @existenciaAntes = 1 AND @pedidoA IS NOT NULL AND @pedidoB IS NULL AND @errB = 50085
                  AND @existenciaDespues = 0 AND @salidas = 1 AND @carritoB = 1 THEN 1 ELSE 0 END;

    EXEC #Registrar @prueba = N'P10', @nombre = N'Dos compras del último ejemplar sin sobreventa',
         @esperado = N'Un pedido creado, el otro con error 50085; existencia 0; una sola SALIDA',
         @obtenido = @obtenido,
         @paso = @paso;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    SET @obtenido = CONCAT(N'Error inesperado ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
    EXEC #Registrar @prueba = N'P10', @nombre = N'Dos compras del último ejemplar sin sobreventa',
         @esperado = N'Sin sobreventa', @obtenido = @obtenido, @paso = 0;
END CATCH
GO

/* =====================================================================
   C1. CONCILIACIÓN FINAL
   Después de todas las pruebas, la existencia de cada producto debe ser
   igual a la suma de sus movimientos (criterio de aceptación de la sección 14).
   ===================================================================== */
PRINT N'=== C1. Conciliación final: existencias contra movimientos';

DECLARE @diferencias INT, @negativas INT, @obtenido NVARCHAR(1500), @paso BIT;

SELECT @diferencias = COUNT(*)
FROM dbo.Inventario i
CROSS APPLY (SELECT ISNULL(SUM(CASE m.tipo WHEN N'SALIDA' THEN -m.cantidad ELSE m.cantidad END), 0) AS calculada
             FROM dbo.MovimientoInventario m WHERE m.idProducto = i.idProducto) c
WHERE i.existencia <> c.calculada;
SELECT @negativas = COUNT(*) FROM dbo.Inventario WHERE existencia < 0;

SET @obtenido = CONCAT(N'Productos con diferencia: ', @diferencias, N'; existencias negativas: ', @negativas, N'.');
SET @paso = CASE WHEN @diferencias = 0 AND @negativas = 0 THEN 1 ELSE 0 END;

EXEC #Registrar @prueba = N'C1', @nombre = N'Conciliación inventario = suma de movimientos',
     @esperado = N'0 diferencias y 0 existencias negativas', @obtenido = @obtenido,
     @paso = @paso;
GO

/* =====================================================================
   EVIDENCIA DE ÍNDICES (sección 4.2)
   Para 4 índices no agrupados se ejecuta la misma consulta dos veces:
     - con el índice (INDEX(nombre)), y
     - obligando a recorrer la tabla completa (INDEX(0) = índice agrupado).
   Se fuerza el índice en ambos casos para que la comparación no dependa del
   tamaño de los datos de prueba (con pocas filas el optimizador a veces
   prefiere recorrer la tabla aunque exista el índice).

   Las lecturas lógicas se toman de sys.dm_exec_requests y también aparecen
   en "Mensajes" gracias a SET STATISTICS IO ON (cifra oficial).
   Para verlo en el plan de ejecución: Ctrl+M (Incluir plan de ejecución
   real), ejecutar solo este bloque y comparar "Index Seek" contra
   "Clustered Index Scan" en cada par de consultas.
   ===================================================================== */
PRINT N'=== Evidencia de índices: lecturas lógicas con índice y recorriendo la tabla';
SET STATISTICS IO ON;
GO

DROP TABLE IF EXISTS #Indices;
CREATE TABLE #Indices (
    indice          NVARCHAR(60),
    consulta        NVARCHAR(200),
    lecturasConIndice INT,
    lecturasSinIndice INT
);

DECLARE @r0 BIGINT, @r1 BIGINT, @r2 BIGINT, @n INT, @s DECIMAL(18,2);

-- 1. IX_Producto_Categoria_Marca: filtro del catálogo por categoría y marca
SELECT @r0 = logical_reads FROM sys.dm_exec_requests WHERE session_id = @@SPID;
SELECT @n = COUNT(*), @s = SUM(precioVigente) FROM dbo.Producto WITH (INDEX(IX_Producto_Categoria_Marca))
WHERE idCategoria = 4 AND idMarca = 8 AND activo = 1;
SELECT @r1 = logical_reads FROM sys.dm_exec_requests WHERE session_id = @@SPID;
SELECT @n = COUNT(*), @s = SUM(precioVigente) FROM dbo.Producto WITH (INDEX(0))
WHERE idCategoria = 4 AND idMarca = 8 AND activo = 1;
SELECT @r2 = logical_reads FROM sys.dm_exec_requests WHERE session_id = @@SPID;
INSERT INTO #Indices VALUES (N'IX_Producto_Categoria_Marca', N'Productos de la categoría 4 y la marca 8 (sp_Producto_Buscar)', @r1 - @r0, @r2 - @r1);

-- 2. IX_Pedido_Cliente_Fecha: historial de pedidos de un cliente
SELECT @r0 = logical_reads FROM sys.dm_exec_requests WHERE session_id = @@SPID;
SELECT @n = COUNT(*), @s = SUM(total) FROM dbo.Pedido WITH (INDEX(IX_Pedido_Cliente_Fecha))
WHERE idCliente = 5 AND fechaPedido >= '2026-01-01';
SELECT @r1 = logical_reads FROM sys.dm_exec_requests WHERE session_id = @@SPID;
SELECT @n = COUNT(*), @s = SUM(total) FROM dbo.Pedido WITH (INDEX(0))
WHERE idCliente = 5 AND fechaPedido >= '2026-01-01';
SELECT @r2 = logical_reads FROM sys.dm_exec_requests WHERE session_id = @@SPID;
INSERT INTO #Indices VALUES (N'IX_Pedido_Cliente_Fecha', N'Pedidos del cliente 5 en el año (sp_Pedido_ListarPorCliente, R1)', @r1 - @r0, @r2 - @r1);

-- 3. IX_DetallePedido_Producto: unidades e ingresos de un producto (R5, R7)
SELECT @r0 = logical_reads FROM sys.dm_exec_requests WHERE session_id = @@SPID;
SELECT @n = SUM(cantidad), @s = SUM(cantidad * (precioUnitario - descuentoUnitario))
FROM dbo.DetallePedido WITH (INDEX(IX_DetallePedido_Producto)) WHERE idProducto = 9;
SELECT @r1 = logical_reads FROM sys.dm_exec_requests WHERE session_id = @@SPID;
SELECT @n = SUM(cantidad), @s = SUM(cantidad * (precioUnitario - descuentoUnitario))
FROM dbo.DetallePedido WITH (INDEX(0)) WHERE idProducto = 9;
SELECT @r2 = logical_reads FROM sys.dm_exec_requests WHERE session_id = @@SPID;
INSERT INTO #Indices VALUES (N'IX_DetallePedido_Producto', N'Unidades e ingresos del producto 9 (R5, R7)', @r1 - @r0, @r2 - @r1);

-- 4. IX_MovimientoInventario_Producto_Fecha: kardex de un producto
SELECT @r0 = logical_reads FROM sys.dm_exec_requests WHERE session_id = @@SPID;
SELECT @n = COUNT(*), @s = SUM(CASE tipo WHEN N'SALIDA' THEN -cantidad ELSE cantidad END)
FROM dbo.MovimientoInventario WITH (INDEX(IX_MovimientoInventario_Producto_Fecha)) WHERE idProducto = 9;
SELECT @r1 = logical_reads FROM sys.dm_exec_requests WHERE session_id = @@SPID;
SELECT @n = COUNT(*), @s = SUM(CASE tipo WHEN N'SALIDA' THEN -cantidad ELSE cantidad END)
FROM dbo.MovimientoInventario WITH (INDEX(0)) WHERE idProducto = 9;
SELECT @r2 = logical_reads FROM sys.dm_exec_requests WHERE session_id = @@SPID;
INSERT INTO #Indices VALUES (N'IX_MovimientoInventario_Producto_Fecha', N'Kardex del producto 9 (sp_Inventario_Movimientos)', @r1 - @r0, @r2 - @r1);

SELECT N'ÍNDICES · LECTURAS LÓGICAS' AS evidencia, indice, consulta, lecturasConIndice, lecturasSinIndice,
       lecturasSinIndice - lecturasConIndice AS lecturasAhorradas,
       CASE WHEN lecturasConIndice = 0 AND lecturasSinIndice = 0
                THEN N'Sin datos de sys.dm_exec_requests: ver las lecturas en la pestaña Mensajes'
            WHEN lecturasConIndice < lecturasSinIndice
                THEN N'El índice lee menos páginas que recorrer la tabla'
            ELSE N'La tabla cabe en muy pocas páginas con los datos de prueba: la diferencia crece con el volumen. '
                 + N'El plan (Ctrl+M) muestra Index Seek contra Clustered Index Scan'
       END AS observacion
FROM #Indices;
GO

SET STATISTICS IO OFF;
GO

-- Uso real de los índices desde que arrancó SQL Server (incluye la página y estas pruebas)
SELECT N'ÍNDICES · USO' AS evidencia, OBJECT_NAME(i.object_id) AS tabla, i.name AS indice,
       ISNULL(us.user_seeks, 0) AS busquedas, ISNULL(us.user_scans, 0) AS recorridos,
       ISNULL(us.user_lookups, 0) AS lookups, us.last_user_seek AS ultimaBusqueda
FROM sys.indexes i
LEFT JOIN sys.dm_db_index_usage_stats us
       ON us.object_id = i.object_id AND us.index_id = i.index_id AND us.database_id = DB_ID()
WHERE i.name LIKE N'IX[_]%'
ORDER BY tabla, indice;
GO

/* =====================================================================
   RESUMEN
   ===================================================================== */
DECLARE @total INT, @pasaron INT;
SELECT @total = COUNT(*), @pasaron = SUM(CASE WHEN resultado = N'PASÓ' THEN 1 ELSE 0 END) FROM #Resultados;

SELECT N'RESUMEN' AS tabla, prueba, nombre, resultado, esperado, obtenido
FROM #Resultados
ORDER BY CASE WHEN prueba LIKE N'P%' THEN 0 ELSE 1 END, LEN(prueba), prueba;

PRINT N'=====================================================================';
PRINT CONCAT(N' RESUMEN: ', @pasaron, N' de ', @total, N' PASÓ');
PRINT N'=====================================================================';

IF @pasaron < @total
    THROW 50000, N'07_pruebas.sql: una o más pruebas FALLARON. Revise la tabla RESUMEN y la pestaña Mensajes.', 1;
ELSE
    PRINT N'07_pruebas.sql ejecutado correctamente.';
GO

/* =====================================================================
   P10 CON DOS VENTANAS DE SSMS (compra realmente simultánea)
   Copiar cada parte en su propia ventana de consulta conectada a PetShopNova.

   -- Paso 0 (una vez, en cualquier ventana): PSN-050 con 1 unidad y en el
   -- carrito de los clientes 18 y 19. Se puede repetir las veces que haga falta.
   DECLARE @actual INT, @delta INT, @tipo NVARCHAR(10), @mov INT;
   SELECT @actual = existencia FROM dbo.Inventario WHERE idProducto = 50;
   IF @actual <> 1
   BEGIN
       SELECT @tipo = CASE WHEN @actual < 1 THEN N'ENTRADA' ELSE N'SALIDA' END, @delta = ABS(1 - @actual);
       EXEC dbo.sp_Inventario_RegistrarMovimiento @idProducto = 50, @tipo = @tipo, @cantidad = @delta,
            @idUsuario = 1, @motivo = N'Prueba 10 manual: queda un solo ejemplar', @idMovimiento = @mov OUTPUT;
   END;
   IF NOT EXISTS (SELECT 1 FROM dbo.Carrito c JOIN dbo.DetalleCarrito dc ON dc.idCarrito = c.idCarrito
                  WHERE c.idCliente = 18 AND c.activo = 1 AND dc.idProducto = 50)
       EXEC dbo.sp_Carrito_AgregarProducto @idCliente = 18, @idProducto = 50, @cantidad = 1;
   ELSE
       EXEC dbo.sp_Carrito_CambiarCantidad @idCliente = 18, @idProducto = 50, @cantidad = 1;
   IF NOT EXISTS (SELECT 1 FROM dbo.Carrito c JOIN dbo.DetalleCarrito dc ON dc.idCarrito = c.idCarrito
                  WHERE c.idCliente = 19 AND c.activo = 1 AND dc.idProducto = 50)
       EXEC dbo.sp_Carrito_AgregarProducto @idCliente = 19, @idProducto = 50, @cantidad = 1;
   ELSE
       EXEC dbo.sp_Carrito_CambiarCantidad @idCliente = 19, @idProducto = 50, @cantidad = 1;

   -- Ventana A (deja la transacción abierta 15 segundos)
   BEGIN TRAN;
   DECLARE @id INT;
   EXEC dbo.sp_Pedido_Confirmar @idCliente = 18, @idDireccion = 18, @idMetodoPago = 1, @idPedido = @id OUTPUT;
   SELECT @id AS pedidoVentanaA;
   WAITFOR DELAY '00:00:15';
   COMMIT;

   -- Ventana B (ejecutar mientras A está esperando)
   DECLARE @id INT;
   EXEC dbo.sp_Pedido_Confirmar @idCliente = 19, @idDireccion = 19, @idMetodoPago = 1, @idPedido = @id OUTPUT;
   -- B se queda esperando hasta el COMMIT de A y luego falla con el error 50085.

   -- Verificación (cualquier ventana): debe dar 0, nunca negativa
   SELECT existencia FROM dbo.Inventario WHERE idProducto = 50;
   ===================================================================== */
