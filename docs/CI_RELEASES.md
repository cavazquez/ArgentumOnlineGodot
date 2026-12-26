# CI y publicación en GitHub

Cada push y PR ejecuta tests de herramientas, importación y compilación de scripts
con Godot oficial verificado, smokes de escenas, privacidad, protocolo y TLS. No
exporta ejecutables ni construye Snaps. `Seguridad y workflows` valida expresiones
y shell con actionlint/ShellCheck, y rechaza dependencias nuevas vulnerables de
severidad alta o crítica. Las revisiones programadas y Dependabot corren sólo el 1 de diciembre de cada año a las 10:00 de Argentina (13:00 UTC); en este fork
GitHub requiere habilitar **Dependabot version updates** en sus ajustes.

## Preparar una nueva entrega

1. Fusionar ambos commits, aprobar sus chequeos y usar la misma versión en
   `project.godot` y `pyproject.toml`. Crear el mismo tag `v<VERSION>` en ambos
   repositorios. Crear tags no compila ni modifica releases.
2. Ejecutar manualmente `Cliente Linux` sobre el commit etiquetado de `main`
   con `build_packages=true`, `native_platform=all`, `test_gameplay=all`
   y `server_ref` igual al SHA completo del servidor.
   Conservar el ID de ejecución. Los artefactos duran siete días.
3. Preparar las distribuciones y Snaps del servidor siguiendo su guía de CI.
4. Ejecutar `Release GitHub` sobre main, indicando tag y el ID del workflow de
   compilación completo. Por defecto crea un borrador tras verificar los jobs
   obligatorios, ambos tags fusionados, versión, procedencia limpia y hashes.
   Cada portable y ambos Snaps deben acreditar el mismo par de commits.
5. Completar ambos borradores y comparar `server_commit` y `client_commit` de
   ambos archivos `release-manifest.json` antes de hacer pública la pareja.
   Los recibos conservan el manifiesto y `SHA256SUMS`. `publish=true`
   permite hacer público un borrador nuevo dentro de esa ejecución, tras
   descargar y verificar todos los archivos. Para dos borradores ya preparados,
   publicarlos juntos desde GitHub/CLI después de revisarlos. GitHub no ofrece
   una transacción atómica entre dos repositorios.

Una release existente se rechaza; no se sobreescriben assets. Si falla una subida,
queda el borrador para inspección y recuperación manual. Las prereleases siguen
marcadas como tales; `/releases/latest` sólo apunta a versiones estables. Los
lectores de RC deben consultar el listado o el enlace explícito al tag.

La Store se gestiona mediante `tools/release-pair.py`, con aceptación R01–R10 y
promoción coordinada. Los seis comprobantes de la campaña deben tener hashes
distintos e identificar el escenario correspondiente. Estos workflows no
publican canales Snap automáticamente.

## Comprobaciones de la campaña y la publicación

Para repetir la campaña sin construir instaladores, elegir `test_gameplay=all`,
`build_packages=false` y dejar `native_only=false`. La exportación Linux alimenta
las 20 pruebas de mecánicas. Chromium comprueba dos sesiones WSS simultáneas, chat
cruzado, música, cambio de mapa y reconexión. La opción `native_only` queda
reservada para diagnosticar las plataformas nativas por separado.

Con `build_packages=true`, los dos Snap pueden compilarse y probarse tan pronto
como terminen la exportación Linux y las pruebas web, incluso si todavía falta
asignar una Mac. `Release GitHub` y `tools/release-pair.py` exigen los mismos
32 trabajos aprobados en una única ejecución del cliente.

* Calidad, selección de plataformas, exportación Linux, web e integración.
* Los cinco portables probados en Linux x86_64 y ARM64, Windows x86_64,
  macOS Apple Silicon e Intel.
* Ambos Snap del cliente, amd64 y arm64.
* Las 20 mecánicas individuales, incluidas `storage-protocol`, `lottery` y
  `durable-items`.

Se consultan todas las páginas de intentos del mismo ID y commit. Para cada
nombre se usa el último resultado disponible. Si se repite sólo una prueba,
las demás conservan sus resultados anteriores. Un trabajo pendiente, cancelado,
omitido o fallido impide publicar. Se puede reintentar ese trabajo en la misma
ejecución. Al preparar los archivos se verifica además que cada manifiesto
acredite la arquitectura del equipo que probó su portable.

## Tamaño del ejecutable de macOS

El cliente conserva el ejecutable universal y la firma ad hoc. El sufijo
del ZIP indica qué equipo probó el paquete. La comparación local del cliente
`1.0.0rc7` (`9ed459617373b73bc909bfc4ad91635d50901dc9`, Godot 4.8 estable)
se hizo en Linux con `llvm-lipo` 21.1.8 sobre el ejecutable exportado.

| Contenido Mach-O | Bytes | Reducción frente al universal |
| --- | ---: | ---: |
| Universal, ARM64 e Intel | 149.260.672 | — |
| Sólo ARM64 | 70.730.464 | 52,61 % |
| Sólo x86_64 | 78.481.792 | 47,42 % |

Los valores corresponden al ejecutable sin comprimir. Los recursos, la
compresión ZIP y el instalador también influyen en la descarga final. La
medición local no verifica la firma ni la ejecución en macOS.

En cada Mac, después de probar los dos clientes con el servidor y el ciclo
de instalación, actualización y desinstalación en Homebrew, `tools/macos_size.py`
comprueba los hashes del ejecutable y del manifiesto. Usa `lipo -archs` para
exigir las dos arquitecturas y `lipo -thin` para medir una copia temporal de
la arquitectura del equipo. Vuelve a verificar el hash y la firma del original
con `codesign --verify --deep --strict`. El resumen de Actions y el archivo
`native-verification/macos-size.json` del artefacto de cada Mac conservan los
resultados. Las copias temporales se eliminan. Antes de distribuir un paquete
por arquitectura habrá que probar su propia firma, instalación y actualización
en ambos equipos y medir el ahorro del ZIP completo.

## Reintentos de carga y verificación

`tools/github_release_upload.py stage` crea el borrador sin subir archivos en
bloque, carga cada asset por separado y descarga el conjunto final para verificar
tamaño y SHA256. Si ya existe un borrador parcial, verifica los archivos presentes
y sólo carga los faltantes. Un archivo diferente o extra bloquea la operación,
sin sobrescribirlo. Una release publicada sólo admite verificar sus bytes.

`--dry-run` valida las fuentes y describe los faltantes sin crear ni publicar.
`verify` comprueba una release existente; `publish` vuelve a verificarla antes de
hacerla pública. Los tres comandos usan `--directory`, `--tag`, `--version`,
`--commit`, `--repository` y admiten `--receipt`. Los workflows conservan sus
recibos JSON y no promueven canales Snap.

Es posible validar un candidato manualmente sobre main antes de crear el tag
final. Se registra y exige el SHA exacto de cada ejecución; ambos tags finales
deben apuntar a esos mismos commits fusionados antes de preparar los borradores.
Un reintento fallido de CI no requiere mover un tag ya publicado.

La prueba Windows usa Redis oficial dentro de WSL2, en un directorio Linux
privado. Se comprueba el kernel real y se rechaza WSL1: sus pausas al crear el
proceso de una copia RDB pueden superar el timeout del juego. La aceptación
conserva AOF con `appendfsync always`, valida un RDB mayor a 32 MiB y su reinicio,
y fuerza otra copia con más de 400.000 claves y los dos clientes conectados.
El recibo `native-redis-live-snapshot.json` registra la demora del fork y de
cada canal observado. La traza `windows-snapshot-observation.json` permite
comparar los comandos de Redis (incluidos INFO y CONFIG), los eventos de
latencia, el PING asíncrono y la respuesta TLS del juego antes, durante y
después de la copia. Los tiempos usan el reloj monótono de Windows. Los
argumentos de los comandos y los datos de las cuentas quedan fuera de la traza.
La aceptación falla si una operación o el fork tarda cinco segundos o más,
si falta una sonda, si se pierde una sesión o si la copia alcanza los 30
segundos, incluso cuando el último INFO ya indica que terminó.

Sólo en GitHub Actions para Windows, cada copia de prueba de Godot limita su
grupo de trabajo a dos hilos y arranca con prioridad inferior a la normal.
Si hay más de un procesador lógico, los dos clientes dejan uno libre para el
resto de los procesos. El servidor y WSL conservan sus recursos. El archivo
`windows-process-resources.jsonl` registra afinidad, prioridad, CPU acumulada
por proceso y memoria del sistema desde el arranque de ambos clientes. Se
puede cruzar su tiempo monótono con `runtime-profile.json` incluso si falla
la primera transacción antes de iniciar la copia.

La creación inicial de las 427.000 identidades del catálogo y la validación del
bundle tienen un presupuesto propio de 360 segundos en todos los portables
nativos. Este plazo termina antes de lanzar los clientes: no modifica
el timeout Redis del juego, el login ni los demás escenarios.
