# L2 Sur para Mac

Instala, actualiza y abre el cliente de **L2 Sur** en Mac con un solo archivo. No hace falta instalar Wine, CrossOver ni Rosetta, ni usar `sudo`.

## Instalación

Abre la aplicación **Terminal** y pega esta línea:

```bash
curl -fL https://l2sur.cl/mac.sh -o l2sur.sh && bash l2sur.sh
```

La primera vez descarga unos 12 GB. Se puede cortar cuando quieras: al volver a ejecutarlo sigue desde donde quedó. Al terminar, el juego se abre solo y queda un acceso directo **L2 Sur** en la carpeta Aplicaciones de tu usuario (`~/Applications`).

Mientras juegas queda abierta una ventana de Terminal. Se puede minimizar, pero no la cierres.

## Requisitos

- Mac con **Apple Silicon** (M1 o posterior). Los Mac con Intel no son compatibles.
- **macOS 27** o posterior.
- **28 GB** libres en un disco con formato de Mac (APFS). Otros formatos, como exFAT, no están probados.

Para instalar en otro disco:

```bash
L2SUR_HOME="/Volumes/Otro disco/l2sur" bash l2sur.sh
```

## Actualizaciones

Cada vez que abres el juego, el script busca archivos nuevos y descarga solo los que cambiaron. También se actualiza a sí mismo. Si no hay conexión con el servidor de descargas, abre la versión instalada. Si la conexión se corta durante una descarga, espera hasta 5 minutos a que vuelva.

## Opciones

| Opción | Qué hace |
|---|---|
| `--sin-actualizar` | Abre el juego sin buscar actualizaciones |
| `--reparar` | Revisa todos los archivos, repone los dañados y restablece la configuración. Guarda una copia de la anterior en `cliente/system`, con `.bak` en el nombre |
| `--log` | Guarda un diagnóstico para pedir ayuda |
| `--desinstalar` | Borra el juego y todo lo que instaló el script |

Se usan con la copia instalada:

```bash
bash ~/Library/Application\ Support/l2sur/l2sur.sh --reparar
```

Si elegiste otra carpeta, usa el `l2sur.sh` que está dentro de ella:

```bash
bash "/Volumes/Otro disco/l2sur/l2sur.sh" --reparar
```

La pantalla y los gráficos se cambian desde las opciones del juego.

## Qué instala

Todo queda en `~/Library/Application Support/l2sur`, salvo el acceso directo. No toca otros programas ni otras instalaciones de Wine.

| Componente | Origen |
|---|---|
| Cliente del juego | `files.l2sur.cl`, el mismo servidor del launcher de Windows |
| Mach9 0.8.0 (Wine para Apple Silicon, con Direct3D 9 sobre Metal) | [athei/mach9](https://github.com/athei/mach9) |
| Fuentes Tahoma, Arial y Times New Roman | Las que trae macOS |

Cada descarga se verifica antes de usarse.

### Cambios en Mach9

El script hace cuatro cambios en su propia copia de Mach9. Cada uno se aplica solo si el archivo original es exactamente el esperado.

| Archivo | Qué pasa sin el cambio |
|---|---|
| `kernel32.dll` | El juego se cierra al iniciar sesión |
| `mtld3d.so` | Los personajes se ven con los colores quemados |
| `msctf.dll` | El juego falla al cerrarse y no guarda la posición de las ventanas |
| `ws2_32.dll` | El juego se congela al aceptar una ventana de confirmación, como al crear un personaje o comprar |

Incluso con el cambio de `msctf.dll`, el cliente no termina solo después de cerrar su ventana. El script lo detecta y lo finaliza a los pocos segundos. Si aparece un informe de error, espera a que lo cierres.

## Desarrollo

```bash
tests/run.sh            # todas las pruebas, con un servidor local y un Mach9 simulado
tests/run.sh update     # solo las que contienen "update" en el nombre
```

Las pruebas necesitan Python 3 y un compilador de C, que vienen con las herramientas de línea de comandos de Xcode.

El script funciona con el bash 3.2 de macOS y solo usa programas que trae el sistema. Al cambiar de versión de Mach9 hay que actualizar juntas la dirección y todas las sumas de verificación del comienzo del script; al cambiar solo los parches, hay que subir `PATCH_REVISION`.

Para publicar una versión: subir el número de `VERSION` en `l2sur.sh` y crear un release con ese archivo adjunto. Los jugadores la reciben la próxima vez que abren el juego.

`https://l2sur.cl/mac.sh` debe ser una regla de redirección de Cloudflare (código 302) hacia `https://github.com/southgames-ai/l2sur-mac/releases/latest/download/l2sur.sh`. Tanto el comando de instalación como la actualización automática usan esa dirección.

## Licencia

El script se distribuye bajo la licencia [MIT](LICENSE). Este repositorio no contiene archivos del juego. Lineage II es una marca de NCSOFT; Mach9, Wine y las fuentes tienen sus propias licencias.
