# Bodega 3D (iPhone)

App para la bodega de insumos clínicos y de seguridad: escanea la casona con el LiDAR, registra entradas y salidas leyendo códigos de barras y muestra el contenido de cada rack. Usa el mismo formato de datos que la app web `bodega3d.html`.

## Qué hace

- **Escanear**: lee con la cámara las etiquetas de ubicación (`A-R01-N2`) y los códigos de los productos (EAN del proveedor o SKU). Modos Entrada, Salida y Consultar, con control de capacidad por medidas reales y peso.
- **Bodega**: piezas, racks y lo que hay en cada nivel. Permite corregir medidas y alturas de los niveles.
- **Medir casona**: escanea cada pieza con RoomPlan (LiDAR). Mide la pieza y detecta las estanterías con su frente, fondo y alto.
- **Datos**: exporta e importa el JSON de la app web.

## Compilar sin Mac

Todo se compila en los Mac de GitHub Actions:

- `Compilar (sin firma)` revisa que el código compile en cada cambio.
- `Subir a TestFlight` firma y sube la app. Necesita los secretos `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` y `APPLE_TEAM_ID` (los mismos que en Aura).

La primera vez, el flujo de TestFlight crea el identificador `cl.bodega3d.app` y se detiene pidiendo crear la app en App Store Connect (Apps → + → Nueva app → ese ID de paquete). Después se vuelve a ejecutar.
