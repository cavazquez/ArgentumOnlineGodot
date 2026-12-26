# Índices de entidades y perfil del juego

Implementación del issue #164, compatible con el protocolo del servidor
`1.0.0rc3`. `MapContainer` localiza personajes por ID/celda y objetos por celda
mediante diccionarios. Las bajas usan intercambio con el último slot del array.
Los setters de `Character` mantienen la posición lógica separada de la
interpolación gráfica. Si hay actores superpuestos se conserva el primero creado.
Las actualizaciones de una celda dependen de su ocupación local; las búsquedas por
ID y objeto tienen costo medio O(1). El almacenamiento adicional es O(entidades).

Se limpian referencias al liberar nodos, cambiar de mapa, reemplazar objetos y
reutilizar IDs antes del borrado diferido. `GameWorld` asigna identidad y celda
antes de registrar el actor. Las regresiones están en `tests/entity_indexes.gd`
y se ejecutan dentro de `tools/smoke-godot.sh`.

En la fixture de 5.000 nodos sintéticos, buscar el último ID pasó de 122,96 a
0,15 µs p50; por posición de 143,87 a 0,25 µs. Mover a otra celda y volver cuesta
1,58 µs; retirar y registrar nuevamente, 3,46 µs. El monitor de memoria de esa
fixture sube de 18,35 a 35,34 MB, incluyendo diccionarios de referencia. No mide
renderizar 5.000 personajes ni la capacidad de 5.000 conexiones.

Ejecutar `tests/structure_benchmark.tscn` con Godot 4.8 y
`PYAO_STRUCTURE_OUTPUT=/ruta/resultado.json`. Con `--headless` mide índices
y memoria. Con `--rendering-method gl_compatibility` agrega cambios de mapa y
el dibujo de 100, 250 y 500 instancias de `character.tscn` con seis capas y
nombres visibles. El escenario gráfico usa un viewport de 1024 × 768, sin red ni
sonido. El informe `rendered_characters` registra reposo y movimiento por
separado. Omite ocho cuadros de calentamiento por modalidad y mide 31 hasta
`frame_post_draw`, con mediana y percentil 95 en microsegundos. También
registra llamadas de dibujo, memoria del proceso y de video en bytes, y el
costo aislado de distribuir los nombres. Los valores dependen del renderizador,
la carga del equipo y el límite de 120 FPS. Se conservan como evidencia sin
umbrales de velocidad en CI.

`MapViewCache` indexa las salidas normales de la topología una vez. Las vistas
precargadas se eligen según la distancia de la casilla local a las salidas
reales cuando hay más de tres destinos. Los contadores de `cache` distinguen
aciertos (`hits`), cargas a demanda (`misses`) y precargas (`preloads`). El
presupuesto de 64 MiB es una estimación del árbol y sus datos. El terreno de
cada visita se copia de la escena ya contrastada con la máscara de agua en
`tools/tests/test_water_masks.py`. La importación de mapas binarios sigue
aplicando la máscara.

En las pruebas gráficas de dos clientes, `login_stages` contiene una lista por
cliente con sus ingresos por contraseña y la reconexión final. Los tiempos se
registran en microsegundos, sin datos de cuentas. `connection_us` comprende desde
el envío del formulario hasta abrir la conexión y `server_reply_us` hasta
recibir Logged. Para cada lote se acumula en `queue_wait_us` la espera desde
el primer paquete hasta iniciar su despacho. `queue_peak` es el máximo de
pendientes al comenzar un lote y `packets` el total procesado. `dispatch_us`
incluye `map_load_us`. `first_draw_us` mide desde el formulario hasta el primer
cuadro renderizado con mapa, personaje, estadísticas y capacidades listas.
El marcador anterior `R10_LOGIN_PERFORMANCE` sigue midiendo en milisegundos
hasta que aparecen el personaje y sus estadísticas.

`tools/integration-world.py --source --scenario structure-profile` ejecuta dos
clientes gráficos, servidor TLS y Redis propios. Compara jugadores concentrados
con/sin lector lento y distribuidos en dos mapas. `--server-profile` permite
activar el diagnóstico acotado del servidor fuente; requiere que su checkout
incluya `tools/profile_runtime.py`. El benchmark del servidor mide ingreso
completo con un PONG ordenado después de LOGIN y registra las primeras
estadísticas aparte. Así no clasifica el resto del spawn como RTT de juego.

La prueba local pasó login, reconexión, inventario/libro, combate, muerte/revivir,
navegación de ambos clientes y cruce de salida marina. Son regresiones sobre
fuentes con renderizado real, independientes de una aceptación prolongada o de
una publicación de paquetes. Los resultados completos, complejidades y hashes se
conservan en [la documentación del servidor](https://github.com/cavazquez/pyao-server/blob/main/docs/operations/runtime-performance.md).

El ensayo `--scenario economy` usa el esquema Redis 6 del servidor: inspecciona
y modifica exclusivamente el campo de la casilla dentro de `ground_items:<mapa>`.
Conserva el TTL al simular el corte diario, sin reemplazar el resto del mapa.
La regresión gráfica comprueba tirar 1.000 monedas desde el HUD, recoger 990 con
el segundo cliente, reiniciar y conservar inventario, libro de hechizos y stock.
La migración del servidor y sus garantías están en
[suelo por casilla](https://github.com/cavazquez/pyao-server/blob/main/docs/operations/redis-ground-layout.md).

La regresión de meditación observa el efecto activo del personaje en ambos
clientes y comprueba que sus frames avanzan. También verifica la reconstrucción
al reconectar el observador y la retirada en ambos al cancelar o caminar. Las
capturas `meditation-both`, `meditation-reconnected` y `meditation-stopped`
acompañan las aserciones; el texto local «Meditando» no acredita el efecto remoto.

`--scenario visual-sync` recorre sólo login/reconexión y meditación en dos
ventanas gráficas. Para cada jugador exige el paquete de aparición y al menos
dos frames visibles en ambos clientes; también comprueba que el efecto finito
termine. Las capturas `login-1` y `login-2` se toman al observar la animación,
sin depender de que un comando posterior llegue antes de su finalización.

En pruebas locales con sonido audible se agrega `--client-audio PulseAudio`.
El driver se exige al iniciar y queda registrado en el resultado; la regresión
también exige el inicio y fin de los WAV de login y curación, con buses sin mute.
`Dummy` sigue disponible para los ensayos de CI que no tienen salida de audio.
