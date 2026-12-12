# IAUpscaling

App nativa de macOS que mejora vídeos **en local, sin nube**:

- **Reescala** con IA (2× o 4×) usando modelos Real-ESRGAN convertidos a Core ML
  (uno para anime y uno para imagen real con tres niveles de reducción de ruido).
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
make app && open build/IAUpscaling.app
```

`make app` compila en modo release, compila los modelos Core ML de `Models/` dentro
de la app y la firma ad hoc. La app no necesita conexión ni dependencias externas.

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
   - **Reescalado**: *Anime* o *Vídeo real* (con reducción de ruido Baja/Media/Alta),
     escala 2×, 4× o No.
   - **Fotogramas**: Desactivado, ×2, 60 fps o 120 fps (las opciones que no suben
     los FPS del vídeo aparecen desactivadas).
   - **Detectar fotogramas repetidos**: activado por defecto con *Anime* y
     desactivado con *Vídeo real* (se puede cambiar).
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
  de 24 min a 720p reescalado ×2 tarda unas 2 h 45 min (menos con fotogramas
  repetidos). Las cifras completas están en [`docs/benchmarks.md`](docs/benchmarks.md).

## Herramientas para desarrollo

### Opciones ocultas de la app

Se ejecutan sin abrir ventana y terminan con código 0 (bien) o 1 (error):

```sh
APP=build/IAUpscaling.app/Contents/MacOS/IAUpscaling
$APP --check-models                       # dónde encuentra cada modelo
$APP --selftest-export entrada.mp4 salida.mp4 [--frames off|x2|60|120] [--scale 2|4|off]
$APP --selftest-preview entrada.mp4 despues.png [--seconds S] [--scale 2|4|off]
```

### `upscale-bench`

Mide el rendimiento real de una exportación o genera un clip sintético:

```sh
swift run -c release upscale-bench --make-clip clip.mp4 --width 1280 --height 720 --seconds 30 [--on-twos]
swift run -c release upscale-bench clip.mp4 --model anime --scale 2 --frames double --units ane [--max-seconds 60]
```

## Licencias

Los modelos de `Models/` (y los compilados dentro de la app) se han convertido a
partir de los pesos de [Real-ESRGAN](https://github.com/xinntao/Real-ESRGAN)
(`realesr-animevideov3`, `realesr-general-x4v3`, `realesr-general-wdn-x4v3`),
**Copyright (c) 2021, Xintao Wang**, distribuidos bajo la licencia **BSD-3-Clause**.
El texto completo está en [`Models/LICENSE-Real-ESRGAN.txt`](Models/LICENSE-Real-ESRGAN.txt)
y se copia en `IAUpscaling.app/Contents/Resources/`.
