# Guía de desarrollo

Cómo compilar BiruVideoAI, generar el instalador y usar las herramientas internas.
Para usar la app basta con el [README](../README.md).

- [Requisitos](#requisitos)
- [Compilar y abrir](#compilar-y-abrir)
- [Instalador (DMG)](#instalador-dmg)
- [Otros objetivos de `make`](#otros-objetivos-de-make)
- [Opciones ocultas de la app](#opciones-ocultas-de-la-app)
- [`upscale-bench`](#upscale-bench)
- [Imágenes del README](#imágenes-del-readme)
- [Estructura del proyecto](#estructura-del-proyecto)

## Requisitos

- Mac con Apple Silicon (desarrollado en un M4).
- macOS 26 o posterior.
- Xcode 27 (Swift 6.2 o posterior).

## Compilar y abrir

```sh
make app && open build/BiruVideoAI.app
```

`make app` compila en modo release, compila los modelos Core ML de `Models/` dentro
de la app y la firma ad hoc. La app no necesita conexión ni dependencias externas.

El icono es un paquete de Icon Composer (`Resources/AppIcon.icon`) que `actool` compila
al construir la app.

## Instalador (DMG)

```sh
make dmg
```

Genera el instalador en `build/`: una ventana para arrastrar la app a Aplicaciones, con
fondo e icono de volumen propios (`scripts/make_dmg.sh`, `tools/dmg_settings.py`; usa
`dmgbuild`, que se instala solo en `tools/.venv`).

- **Sin certificado Developer ID** firma en local: el DMG solo sirve en este Mac.
- **Con «Developer ID Application»** en el llavero firma con runtime endurecido, para
  repartirlo. El certificado se crea en
  [developer.apple.com](https://developer.apple.com/account/resources/certificates/add)
  (o en Xcode → Ajustes → Cuentas → Gestionar certificados, si eres el titular del equipo).
- **Notarización:** guarda una vez las credenciales y `make dmg` notarizará y grapará el
  ticket él solo:

  ```sh
  xcrun notarytool store-credentials BiruVideoAI
  ```

El nombre del DMG lleva la versión de `Resources/Info.plist` (con 1.0.1, `BiruVideoAI-1.0.1.dmg`) y dice qué es, para no repartir uno equivocado:

| Archivo | Qué es |
|---|---|
| `BiruVideoAI-<versión>.dmg` | Notarizado: listo para dárselo a cualquiera |
| `BiruVideoAI-<versión>-sin-notarizar.dmg` | Firmado con Developer ID, sin notarizar |
| `BiruVideoAI-<versión>-solo-este-Mac.dmg` | Firma local: solo para este Mac |

Si Apple rechaza la notarización, `make dmg` muestra su registro y termina con error.
Con varios certificados, `DEVELOPER_ID=<hash o nombre> make dmg` elige uno.
`make dmg-test` prueba todos estos casos sin firmar nada de verdad.

Para publicar una versión: sube `CFBundleShortVersionString` y `CFBundleVersion` en `Resources/Info.plist`
(y en `Tests/BiruVideoAITests/AppIdentityTests.swift`),
ejecuta `make dmg` y crea una Release en GitHub con el DMG notarizado.

## Otros objetivos de `make`

La caché de compilación de SwiftPM va a `~/Library/Caches/BiruVideoAI/swiftpm`, fuera de
la carpeta del proyecto, para que un disco en la nube no intente sincronizarla
(`SWIFT_SCRATCH=<carpeta>` la cambia). Un `swift build` a mano, sin `make`, vuelve a
crear `.build/` dentro del proyecto.

```sh
make test     # pruebas (Swift Testing)
make build    # compilación de depuración
make bench ARGS="…"  # upscale-bench en release (ver más abajo)
make models   # opcional: regenera Models/*.mlpackage desde los pesos originales
```

Los `.mlpackage` ya están en el repositorio; `make models` solo hace falta si cambia
el script de conversión (necesita `uv`; ver [`tools/README.md`](../tools/README.md)).

La app busca los modelos compilados dentro de su paquete; `BIRU_MODELS_DIR=<carpeta>`
apunta a otra carpeta con `.mlmodelc`. En las compilaciones de depuración y en las
pruebas, si no los encuentra, compila los `.mlpackage` del repositorio (en caché en
`$TMPDIR/BiruVideoAIModels`).

## Opciones ocultas de la app

Se ejecutan sin abrir ventana y terminan con código 0 (bien) o 1 (error):

```sh
APP=build/BiruVideoAI.app/Contents/MacOS/BiruVideoAI
$APP --check-models                       # dónde encuentra cada archivo de modelo
$APP --selftest-export entrada.mp4 salida.mp4 [--frames off|x2|60|120] [--scale 2|4|off]
$APP --selftest-preview entrada.mp4 salida.mp4 [--start S] [--seconds 20]
```

`--ui-demo file:///ruta/al/vídeo.mp4 [estado] [opciones]` abre la ventana y la deja sola en
un estado (`empty`, `loaded`, `rendering`, `ready`, `exporting`, `exporting-ready`, `done`)
para capturarla con `screencapture -l`. El vídeo va como URL `file://`: con una ruta normal,
macOS lo trataría como un documento que abrir y no mostraría la ventana. Las opciones están
documentadas en `Sources/BiruVideoAI/UIDemo.swift`.

## `upscale-bench`

Mide el rendimiento real de una exportación o genera un clip sintético:

```sh
make bench ARGS="--make-clip clip.mp4 --width 1280 --height 720 --seconds 30 [--on-twos]"
make bench ARGS="clip.mp4 --model anime --scale 2 --frames double --units ane [--max-seconds 60]"
```

`--model`: `anime` (Real-CUGAN), `anime-soft` (AnimeVideo v3), `general-low`,
`general-medium` o `general-high`. Los resultados medidos están en
[`benchmarks.md`](benchmarks.md).

## Imágenes del README

```sh
make readme-images VIDEO=sintel_trailer-480p.mp4
```

Regenera `docs/images/` sin tocar la pantalla: capturas de la ventana de la app en cada
estado (modo `--ui-demo`), el antes/después con el mismo fotograma alineado
automáticamente, el icono y la imagen para compartir (1280×640). Los valores por defecto
están pensados para el [tráiler de *Sintel*](https://download.blender.org/durian/trailer/sintel_trailer-480p.mp4)
(Blender Foundation, CC BY 3.0); con otro vídeo, ajusta `START`, `COMPARE_AT` y `CROP`
(ver `scripts/readme_images.sh`). Si la ventana pierde el foco durante una captura, el
script la repite; `make readme-images-test` comprueba esos reintentos sin abrir la app.

## Estructura del proyecto

| Ruta | Qué contiene |
|---|---|
| `Sources/UpscaleCore/` | Motor: lectura y escritura de vídeo, reescalado por teselas en Core ML, interpolación, deduplicación |
| `Sources/BiruVideoAI/` | La app (SwiftUI) |
| `Sources/UpscaleBench/` | `upscale-bench` |
| `Tests/` | Pruebas del motor y de la app |
| `Models/` | Modelos Core ML (`.mlpackage`) y sus licencias |
| `Resources/` | `Info.plist`, icono, marca y fondo del DMG |
| `scripts/` | Construcción de la app y del DMG, imágenes del README |
| `tools/` | Conversión de modelos y ajustes del DMG |
| `docs/` | Esta guía, benchmarks e imágenes del README |
