# BiruVideoAI

App nativa de macOS que mejora vídeos **en local, sin nube**:

- **Reescala** con IA (2× o 4×) usando modelos convertidos a Core ML: Real-CUGAN
  para anime (2× y 4× nativos), Real-ESRGAN AnimeVideo v3 como anime "suave" y
  Real-ESRGAN general para imagen real (tres niveles de reducción de ruido).
- **Genera fotogramas intermedios** con la interpolación por IA de macOS para subir
  los FPS (×2, 60 fps o 120 fps), sin interpolar a través de los cambios de plano.
- Detecta los fotogramas repetidos del anime ("a doses") para no reescalarlos dos
  veces y para interpolar entre dibujos distintos.

Todo se procesa en streaming (sin fotogramas temporales en disco) y el audio se copia
tal cual (o se convierte a AAC si el contenedor no lo admite).

## Requisitos

- Mac con Apple Silicon (desarrollado en un M4).
- macOS 26 o posterior.
- Xcode 27 (Swift 6.2 o posterior) para compilar.

## Compilar y abrir

```sh
make app && open build/BiruVideoAI.app
```

`make app` compila en modo release, compila los modelos Core ML de `Models/` dentro
de la app y la firma ad hoc. La app no necesita conexión ni dependencias externas.

## Instalador (DMG)

```sh
make dmg
```

Genera el instalador en `build/`: una ventana para arrastrar la app a Aplicaciones, con
fondo e icono de volumen propios (`scripts/make_dmg.sh`, `tools/dmg_settings.py`; usa
`dmgbuild`, que se instala solo en `tools/.venv`).

- **Sin certificado Developer ID** firma en local: el DMG solo sirve en este Mac.
- **Con «Developer ID Application»** en el llavero (Xcode → Ajustes → Cuentas → Gestionar
  certificados) firma con runtime endurecido, para repartirlo.
- **Notarización:** guarda una vez las credenciales y `make dmg` notarizará y grapará el
  ticket él solo:

  ```sh
  xcrun notarytool store-credentials BiruVideoAI
  ```

El nombre del DMG dice qué es, para no repartir uno equivocado:

| Archivo | Qué es |
|---|---|
| `BiruVideoAI-1.0.dmg` | Notarizado: listo para dárselo a cualquiera |
| `BiruVideoAI-1.0-sin-notarizar.dmg` | Firmado con Developer ID, sin notarizar |
| `BiruVideoAI-1.0-solo-este-Mac.dmg` | Firma local: solo para este Mac |

Si Apple rechaza la notarización, `make dmg` muestra su registro y termina con error.
Con varios certificados, `DEVELOPER_ID=<hash o nombre> make dmg` elige uno.
`make dmg-test` prueba todos estos casos sin firmar nada de verdad.

El icono es un paquete de Icon Composer (`Resources/AppIcon.icon`) que `actool` compila
al construir la app.

Otros objetivos:

```sh
make test     # pruebas (Swift Testing)
make build    # compilación de depuración
make models   # opcional: regenera Models/*.mlpackage desde los pesos originales
```

Los `.mlpackage` ya están en el repositorio; `make models` solo hace falta si cambia
el script de conversión (necesita `uv`; ver `tools/README.md`).

## Uso

1. Arrastra un vídeo a la ventana (o **Archivo ▸ Abrir…**, ⌘O). Se muestra su
   resolución, FPS, duración, audio y los avisos que haya (HDR, entrelazado).
2. Elige un momento con el deslizador y pulsa **Generar vista** para comparar antes
   y después con el modelo y la escala elegidos.
3. Ajustes:
   - **Reescalado**: modelo y escala (2×, 4× o No).
     - *Anime* (por defecto): Real-CUGAN *conservative*, líneas más nítidas y limpias.
       Usa un modelo 2× nativo para 2× y uno 4× nativo para 4×.
     - *Anime (suave)*: Real-ESRGAN AnimeVideo v3, el modelo anime anterior. Útil
       para fuentes con mucho ruido.
     - *Vídeo real*: Real-ESRGAN general, con reducción de ruido Baja/Media/Alta.
   - **Fotogramas**: Desactivado, ×2, 60 fps o 120 fps (las opciones que no suben
     los FPS del vídeo aparecen desactivadas).
   - **Detectar fotogramas repetidos**: activado por defecto con los dos modelos de
     anime y desactivado con *Vídeo real* (se puede cambiar; pasar de *Anime* a
     *Anime (suave)* o al revés conserva lo elegido).
   - **Salida**: HEVC o H.264 (H.264 hasta 4096×2304), calidad Media, Alta o Máxima.
   - La línea inferior muestra la resolución, los FPS y el tamaño estimado de la salida.
4. **Exportar…** (⌘E) y elige el destino (`.mp4` o `.mov`). Se muestran el progreso,
   la velocidad y el tiempo restante; **Cancelar** descarta el archivo a medias.
   Mientras exporta, el Mac no entra en reposo. Al terminar llega una notificación.

## Limitaciones

- **Formatos**: solo lo que lee AVFoundation (MP4, MOV, M4V…). MKV y AVI no se
  abren: conviértelos antes a MP4 sin recodificar (remux), p. ej. con
  `ffmpeg -i entrada.mkv -c copy salida.mp4`.
- **HDR**: la entrada HDR se procesa y se guarda como SDR (Rec.709); se avisa al abrirla.
- **Entrelazado**: el vídeo entrelazado no se desentrelaza (puede verse "peine"); se avisa.
- **Salida máxima**: 8K (7680×4320).
- **Velocidad**: depende sobre todo del Neural Engine. En un M4, un episodio de anime
  de 24 min a 720p reescalado ×2 con *Anime (suave)* tarda unas 2 h 45 min (medido;
  menos con fotogramas repetidos). Con *Anime* (Real-CUGAN) se estiman unas
  2 h 30–2 h 40 min a ×2 y unas 3 h 30 min a ×4, a partir del tiempo por tesela.
  Las cifras completas están en [`docs/benchmarks.md`](docs/benchmarks.md).

## Herramientas para desarrollo

### Opciones ocultas de la app

Se ejecutan sin abrir ventana y terminan con código 0 (bien) o 1 (error):

```sh
APP=build/BiruVideoAI.app/Contents/MacOS/BiruVideoAI
$APP --check-models                       # dónde encuentra cada archivo de modelo
$APP --selftest-export entrada.mp4 salida.mp4 [--frames off|x2|60|120] [--scale 2|4|off]
$APP --selftest-preview entrada.mp4 despues.png [--seconds S] [--scale 2|4|off]
```

### `upscale-bench`

Mide el rendimiento real de una exportación o genera un clip sintético:

```sh
swift run -c release upscale-bench --make-clip clip.mp4 --width 1280 --height 720 --seconds 30 [--on-twos]
swift run -c release upscale-bench clip.mp4 --model anime --scale 2 --frames double --units ane [--max-seconds 60]
```

`--model`: `anime` (Real-CUGAN), `anime-soft` (AnimeVideo v3), `general-low`,
`general-medium` o `general-high`.

## Licencias

Los modelos de `Models/` (y los compilados dentro de la app) se han convertido a
partir de estos pesos:

- `AnimeV3`, `GeneralV3Low`, `GeneralV3Medium`, `GeneralV3High`:
  [Real-ESRGAN](https://github.com/xinntao/Real-ESRGAN)
  (`realesr-animevideov3`, `realesr-general-x4v3`, `realesr-general-wdn-x4v3`),
  **Copyright (c) 2021, Xintao Wang**, licencia **BSD-3-Clause**. Texto completo en
  [`Models/LICENSE-Real-ESRGAN.txt`](Models/LICENSE-Real-ESRGAN.txt).
- `AnimeCUGAN2x`, `AnimeCUGAN4x`:
  [Real-CUGAN](https://github.com/bilibili/ailab/tree/main/Real-CUGAN)
  (`up2x-latest-conservative`, `up4x-latest-conservative`), **Copyright (c) 2022
  bilibili**, licencia **MIT**. Texto completo en
  [`Models/LICENSE-Real-CUGAN.txt`](Models/LICENSE-Real-CUGAN.txt).

Los dos textos de licencia se copian en `BiruVideoAI.app/Contents/Resources/`.
