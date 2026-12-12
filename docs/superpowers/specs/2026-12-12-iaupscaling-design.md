# IAUpscaling — Diseño

Fecha: 2026-12-12 · Estado: listo para aprobación

## 1. Qué es y por qué

Una app nativa de macOS, al estilo de Topaz Video AI, que mejora vídeos **en local, sin nube**:

1. **Reescala** el vídeo con IA (2× o 4×).
2. **Genera fotogramas intermedios** con IA para subir la tasa de FPS (p. ej. 24 → 60).

Uso principal: **anime**. Uso secundario: **vídeo casero** (móvil, cámaras antiguas).
Equipo de referencia: MacBook con Apple M4, 16 GB de RAM, macOS 27.2 y Xcode 27.2.

## 2. Objetivos, no-objetivos y anti-objetivos

**Objetivos**
- Un vídeo de entrada y un vídeo de salida (`.mp4`/`.mov`), con el audio original copiado sin recodificar.
- Reescalado con modelos de IA adecuados al contenido (anime o imagen real).
- Interpolación de fotogramas a un FPS objetivo, también cuando no es múltiplo exacto (24 → 60).
- Vista previa antes/después de un fotograma, antes de exportar.
- Progreso con fps de proceso y tiempo restante, y opción de cancelar.
- Todo funciona sin conexión una vez compilada la app.

**No-objetivos (primera versión)**
- Cola de varios vídeos, estabilización, restauración de caras, HDR (la entrada HDR se trata como SDR y se muestra un aviso), Windows/Intel, distribución en App Store o notarización.

**Anti-objetivos** (aunque funcione, sería un fracaso si…)
- Llena el disco con fotogramas temporales (todo se hace en memoria, en streaming).
- Bloquea la interfaz mientras procesa.
- Pierde o desincroniza el audio.
- El anime interpolado “tartamudea” por los fotogramas repetidos (animación “a doses”) o crea morphing raro en los cambios de plano.

## 3. Restricciones

- Apple Silicon y macOS 26 o superior (lo exige el procesador de fotogramas de VideoToolbox).
- Sin dependencias en tiempo de ejecución fuera del sistema: nada de ffmpeg ni de Python dentro de la app.
- Python solo se usa una vez, en desarrollo, para convertir los modelos a Core ML.
- Salida máxima de 8K (7680×4320), el límite práctico de HEVC. Si la escala elegida lo supera, se avisa y no se permite.

## 4. Enfoques considerados

### Motor de reescalado (decidido por el usuario: Core ML nativo)
| Enfoque | Ventajas | Inconvenientes |
|---|---|---|
| **Core ML nativo (elegido)** | El más rápido (Neural Engine/GPU), app autónoma y sin escribir en disco | Hay que convertir los modelos e implementar el troceado en tiles |
| Envolver `realesrgan-ncnn-vulkan` y ffmpeg | Se monta rápido | Decenas de GB de PNG temporales, más lento (Vulkan sobre Metal) y binarios externos |
| Python/PyTorch detrás de SwiftUI | Flexible | Varios GB de dependencias, lento al arrancar y difícil de empaquetar |

### Generación de fotogramas (decisión del diseñador)
| Enfoque | Ventajas | Inconvenientes |
|---|---|---|
| **`VTFrameRateConversion` de macOS (elegido)** | IA de Apple ya incluida en el sistema; comprobado que funciona en este Mac hasta 8K; sin modelo que convertir | Calidad en anime no comprobada; caja negra |
| RIFE convertido a Core ML | Muy usado para anime (Flowframes, SVP) | Conversión delicada (`grid_sample`), relleno a múltiplos de 32 y más código |

Se empieza con el de Apple, detrás de una interfaz `FrameInterpolator`. **Decisión del usuario (opción A, “probar primero”):** en cuanto la interpolación funcione de principio a fin, se prueba con un clip de anime real del usuario. Si muestra deformaciones o bordes temblorosos, **se añade RIFE (Core ML) dentro de esta misma v1** como segundo motor, que se elige en la app. Si convence, RIFE queda fuera de la v1. Lo que de verdad evita el tartamudeo en anime es la detección de fotogramas repetidos (§6.3), y eso se aplica con cualquiera de los dos motores.

## 5. Experiencia de uso

Una sola ventana:

```
┌───────────────────────────────────────────────────────────┐
│  [ Arrastra un vídeo aquí o pulsa Abrir… ]                │
│  anime_ep01.mkv · 1280×720 · 23,976 fps · 23:41 · audio ✓ │
├───────────────────────────────────────────────────────────┤
│   ANTES        ┃        DESPUÉS     (divisor arrastrable) │
│                ┃                                          │
│  ───●───────────────────────  00:04:12   [Generar vista]  │
├───────────────────────────────────────────────────────────┤
│ Reescalado:  Modelo [Anime ▾]  Escala [2× | 4× | No]      │
│              Reducción de ruido [Baja ▾] (solo vídeo real)│
│ Fotogramas:  [Desactivado | ×2 | 60 fps | 120 fps]        │
│              ☑ Detectar fotogramas repetidos (anime)      │
│ Salida:      Códec [HEVC ▾]  Calidad [Alta ▾]             │
│              → 2560×1440 · 59,94 fps · ~2,1 GB            │
├───────────────────────────────────────────────────────────┤
│ [ Exportar… ]   ████████░░░░  41 % · 3,8 fps · quedan 26 min [Cancelar] │
└───────────────────────────────────────────────────────────┘
```

- **Modelos:** *Anime* (Real-ESRGAN AnimeVideo v3) y *Vídeo real* (Real-ESRGAN General v3). La reducción de ruido (Baja/Media/Alta) solo aparece con *Vídeo real*.
- **Escala:** 4× es la salida nativa del modelo. 2× escala a 4× y después reduce con un filtro Lanczos. “No” permite solo interpolar.
- **Fotogramas:** ×2 duplica la tasa de FPS. 60 y 120 son objetivos fijos (si el original ya los iguala o supera, la opción se desactiva).
- **Vista previa:** muestra el reescalado de un solo fotograma. La interpolación no se previsualiza en esta versión.
- La línea “→ …” se actualiza en vivo con la resolución, los fps y el tamaño estimado de la salida.
- Al terminar: notificación del sistema y botón “Mostrar en Finder”.
- La entrada acepta todo lo que lea AVFoundation (`mp4`, `mov`, `m4v`). Para MKV, el formato habitual del anime, ver §9.

## 6. Cómo funciona

### 6.1 Flujo de datos (streaming, todo en memoria)
```
AVAssetReader (BGRA)
  → [Detector de repetidos/cortes]
  → [Reescalador Core ML: tiles → modelo → unir → (Lanczos si 2×)]
  → [Planificador de tiempos + FrameInterpolator (VTFrameProcessor)]
  → AVAssetWriter (HEVC/H.264)  +  audio en passthrough
```
- **Primero se reescala y después se interpola**, sobre fotogramas ya reescalados. El reescalado es lo más caro, así que no se hace dos veces sobre cada fotograma generado.
- Las etapas se conectan con colas acotadas (p. ej. 3 fotogramas cada una), para que el uso de memoria no crezca.
- El proceso va en un `actor`/tarea en segundo plano. La interfaz recibe el progreso con `@Observable` y la cancelación se hace con `Task` cancelable.

### 6.2 Reescalado con Core ML
- Arquitectura: SRVGGNetCompact (la de ambos modelos v3). Es pequeña, de unos 2–5 MB por modelo.
- Se convierte a `.mlpackage` en FP16, con **entrada de tamaño fijo** (tile de 256×256), que es lo que mejor rinde en el Neural Engine.
- Troceado: tiles de 256 px con 16 px de solapamiento. Las costuras se mezclan con un fundido lineal o se recorta el margen. Los bordes de la imagen se rellenan replicando píxeles.
- La reducción de ruido del modelo General se hace como en el Real-ESRGAN original: mezclando los pesos de `realesr-general-x4v3` y `realesr-general-wdn-x4v3`. Como Core ML no puede mezclar pesos al vuelo, **se exportan 3 variantes ya mezcladas** (Baja/Media/Alta). Ocupan poco.
- Unidades de cómputo: `.all`. El builder puede medir `.cpuAndNeuralEngine` frente a `.all` y elegir.

### 6.3 Generación de fotogramas
- **Planificador de tiempos:** a partir de los fotogramas *únicos* (sin repetidos) y sus tiempos originales, calcula los tiempos de salida al FPS objetivo. Para cada uno busca los dos fotogramas únicos que lo rodean y la fase `t ∈ [0,1)`. Con t = 0 copia el fotograma; con 0 < t < 1 pide uno interpolado a `VTFrameRateConversion` con esa fase. Así funcionan igual ×2, 24 → 60 y el anime animado “a doses”.
- **Repetidos:** un fotograma se considera repetido si, comparado con el último fotograma **no repetido** (así un fundido o paneo lento acumula cambio y no se congela), **ningún bloque** de la miniatura de luminancia (256 px de ancho, en bloques de 8×8) supera un umbral de diferencia (3,0). Se mira el bloque que más cambia, no la media, para no tomar por repetido un fotograma con un cambio pequeño, como una boca que se mueve o un parpadeo. Así, en un anime a doses se interpola entre dibujos reales, en lugar de crear pares idénticos que tartamudean. Se puede desactivar con la casilla (activada por defecto con *Anime*, desactivada con *Vídeo real*). *(Decisión del diseñador: métrica por bloques en lugar de la media.)*
- **Límite de pausa:** solo se interpola entre dos fotogramas únicos si están a **3 fotogramas de origen o menos** uno del otro. Si la pausa es más larga (un plano fijo o una pose mantenida), se deja quieta, y la interpolación solo se aplica al último intervalo antes del siguiente dibujo. Así no se convierte una pausa larga en una transformación lenta. *(Decisión del diseñador.)*
- **Cortes de plano:** si la diferencia media con el fotograma inmediatamente anterior supera un umbral alto (25,0; decisión del usuario tras probar con anime real), no se interpola a través del corte: se repite el fotograma más cercano.
- Los umbrales iniciales los fija el builder y se ajustan con vídeos de prueba.

### 6.4 Codificación
- HEVC (por defecto) o H.264 con el codificador por hardware. La calidad (Media/Alta/Máxima) se traduce en bitrate según la resolución y los fps de salida.
- El audio se copia en passthrough. Si el contenedor no admite ese códec de audio, se recodifica a AAC.
- Se escribe en un archivo temporal en la carpeta de destino y se renombra al terminar. Si se cancela o falla, se borra el temporal.

## 7. Estructura del proyecto (decisión del diseñador)
- **Swift Package** con dos targets: `UpscaleCore` (motor, testeable) e `IAUpscaling` (app SwiftUI). Un `Makefile`/script ensambla el `.app` (Info.plist, compila los `.mlpackage` con `xcrun coremlcompiler` y firma ad-hoc). Así no hace falta un `.xcodeproj` hecho a mano. Si el builder prefiere un proyecto de Xcode, también vale.
- `tools/convert_models.py`: descarga los pesos oficiales de las releases de GitHub de Real-ESRGAN, define SRVGGNetCompact, mezcla las variantes con reducción de ruido y exporta con coremltools. Se ejecuta en un entorno virtual con `uv`. Los `.mlpackage` resultantes se guardan en el repo, para que compilar la app no requiera Python.

## 8. Pruebas
- Unitarias: geometría de tiles y unión sin costuras (una imagen sintética escalada con un “modelo identidad” debe salir igual), planificador de tiempos (24 → 48, 24 → 60, contenido a doses, corte de plano) y cálculo de bitrate.
- Integración: generar un vídeo sintético corto con AVAssetWriter, pasarlo por toda la tubería y comprobar la resolución, los fps, la duración y el audio de la salida.
- Manual: un clip de anime y uno casero reales. Se revisan la nitidez, las costuras, el tartamudeo y la sincronía del audio.

## 8b. Rendimiento y entradas antiguas (decisiones del diseñador)
- **Sin objetivo de velocidad fijo** en v1, pero **se mide pronto**: tras el primer reescalado con Core ML, comparar el tamaño de tile, las unidades de cómputo y la profundidad de las colas con un clip de 720p. Si 2× (que hace un 4× y después reduce) resulta demasiado lento, se valora un modelo 2× nativo.
- **Vídeo entrelazado** (DV/MiniDV/videocámaras antiguas): en v1 se **detecta y se avisa**, como con HDR y MKV, sin desentrelazar. Desentrelazar queda para una versión posterior. AVI y MPEG-2 no se aceptan si AVFoundation no los abre: se muestra un mensaje claro.

## 9. Lo que queda en manos del builder
- Los umbrales exactos de repetidos y cortes, el tamaño de tile final y la tabla de bitrates.
- El formato de píxel intermedio (BGRA para Core ML; convertir al que pida VTFrameProcessor).
- **MKV:** AVFoundation no lee MKV. Para la primera versión, se muestra un mensaje claro que pide remuxar a MP4 (sin perder calidad). Leer MKV de forma nativa queda para más adelante.
- Icono y nombre visible de la app (provisionalmente “IAUpscaling”).
