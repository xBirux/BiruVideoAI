<div align="center">

<img src="docs/images/icono.png" width="128" height="128" alt="Icono de BiruVideoAI">

# BiruVideoAI

**Reescala anime y vídeo con IA, en tu Mac y sin internet.**

[![Última versión](https://img.shields.io/github/v/release/xBirux/BiruVideoAI?label=versi%C3%B3n&color=6c4ee6)](https://github.com/xBirux/BiruVideoAI/releases/latest)
![macOS 26 o posterior](https://img.shields.io/badge/macOS-26%2B-black?logo=apple)
![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-M1%20o%20posterior-555)
![Notarizada por Apple](https://img.shields.io/badge/notarizada-por%20Apple-2ea44f)

[![Descargar para Mac](https://img.shields.io/badge/Descargar_para_Mac-6c4ee6?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/xBirux/BiruVideoAI/releases/latest)

<br>

<img src="docs/images/app.png" width="880" alt="Ventana de BiruVideoAI comparando el original y el resultado con IA">

</div>

## Antes y después

El mismo fotograma, ampliado al doble de la forma habitual y con BiruVideoAI:

![Comparación del mismo fotograma: a la izquierda ampliado normal, a la derecha reescalado ×2 con el estilo Anime](docs/images/antes-despues.png)

<sub>Fotograma de [*Sintel*](https://durian.blender.org) © copyright Blender Foundation | durian.blender.org, [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/). Tráiler original de 854×480, reescalado ×2 con el estilo *Anime*.</sub>

## Qué hace

- **Más resolución con IA.** Amplía el vídeo ×2 o ×4 con modelos entrenados para anime y para imagen real, que reconstruyen líneas y detalles en lugar de solo estirar los píxeles.
- **Movimiento más fluido.** Genera fotogramas intermedios con la IA de macOS para pasar a ×2, 60 o 120 fps, sin mezclar imágenes en los cambios de plano.
- **Prueba antes de exportar.** Genera 20 segundos con IA y compáralos con el original con una cortina que puedes arrastrar.
- **Pensada para anime.** Detecta los fotogramas repetidos (la animación «a doses») para no procesarlos dos veces y para interpolar solo entre dibujos distintos.
- **Todo en tu Mac.** Nada se sube a internet: el vídeo se procesa en el Neural Engine sin guardar fotogramas temporales en disco, y el audio se copia tal cual (o se convierte a AAC si el formato de salida no lo admite).
- **Sin complicaciones.** Tres decisiones (estilo, tamaño y fluidez) y un botón de exportar. Lo demás, en *Avanzado*.

## Instalación

**Requisitos:** un Mac con chip Apple (M1 o posterior) y macOS 26 o posterior.

1. Descarga el archivo `.dmg` de la [última versión](https://github.com/xBirux/BiruVideoAI/releases/latest).
2. Ábrelo y arrastra **BiruVideoAI** a **Aplicaciones**.

La app está firmada y notarizada por Apple, así que se abre sin avisos de seguridad.

## Cómo se usa

### 1. Abre un vídeo

Arrástralo a la ventana o pulsa **Elegir vídeo…** (⌘O). Arriba verás su resolución, fotogramas por segundo, duración y si tiene audio. A la derecha eliges el **Estilo**, el **Tamaño** y la **Fluidez**; junto a cada uno aparece el resultado (por ejemplo, 1708×960 o 24 fps), y las opciones de fluidez que no subirían los fps del vídeo aparecen desactivadas. El botón **Exportar** indica el tamaño aproximado del archivo.

<img src="docs/images/paso-1-abrir.png" width="880" alt="Vídeo abierto, con los ajustes de estilo, tamaño y fluidez">

### 2. Pruébalo con la vista previa

Mueve el **Tramo de la vista previa** a la parte que quieras comprobar y pulsa **Vista previa (20 s)** (⌘R). Al terminar se reproducen a la vez el original y el resultado con IA: arrastra la cortina para compararlos. Si no te convence, cambia el estilo y vuelve a probar.

<img src="docs/images/paso-2-vista-previa.png" width="880" alt="Vista previa comparando el original y el resultado con IA con una cortina">

### 3. Exporta

Pulsa **Exportar** (⌘E) y elige dónde guardarlo (`.mp4` o `.mov`). Verás el progreso, la velocidad y el tiempo que queda; **Cancelar** descarta el archivo a medias. Mientras exporta, el Mac no entra en reposo, y al terminar recibes una notificación.

<img src="docs/images/paso-3-exportar.png" width="880" alt="Exportación en curso al 42 %, con el tiempo restante">

## Estilos

| Estilo | Modelo | Para qué |
|---|---|---|
| **Anime** | [Real-CUGAN](https://github.com/bilibili/ailab/tree/main/Real-CUGAN) *conservative*, ×2 y ×4 nativos | Líneas limpias y máxima nitidez. Es el estilo por defecto. |
| **Anime suave** | [Real-ESRGAN](https://github.com/xinntao/Real-ESRGAN) AnimeVideo v3 | Anime con grano o ruido; acabado más natural. |
| **Vídeo real** | Real-ESRGAN general, con reducción de ruido baja, media o alta | Películas, series y vídeos de cámara. |

En **Avanzado** eliges el códec (HEVC o H.264), la calidad (Media, Alta o Máxima) y si se detectan los fotogramas repetidos (activado por defecto en los estilos de anime).

## Rendimiento

En un Mac mini con M4. El tiempo depende sobre todo del tamaño del vídeo:

| Vídeo de origen | Ajustes | Un episodio de 24 min |
|---|---|---|
| DVD de anime (624×480) | *Anime* ×2, con detección de repetidos | ≈ 27 min (22,5 fps, medido) |
| 720p | *Anime* ×2 | ≈ 2 h 30 min – 2 h 40 min (estimado) |
| 720p | *Anime* ×4 | ≈ 3 h 30 min (estimado) |
| 720p | *Vídeo real* ×2 | ≈ 4 h 55 min (medido) |

La fila del DVD es una exportación real de anime, que ya cuenta con la detección de fotogramas repetidos. Las de 720p salen de un clip de prueba sin fotogramas repetidos; con anime «a doses» tardan bastante menos. Todas las mediciones están en [`docs/benchmarks.md`](docs/benchmarks.md).

## Privacidad

BiruVideoAI funciona sin conexión. No sube vídeos, no recoge datos de uso y no necesita cuenta: los modelos de IA van dentro de la app.

## Limitaciones

- **Formatos:** abre lo que admite macOS (MP4, MOV, M4V…). MKV y AVI no se abren: conviértelos antes a MP4 sin recodificar, por ejemplo con `ffmpeg -i entrada.mkv -c copy salida.mp4`.
- **HDR:** se procesa y se guarda como SDR (Rec.709); la app avisa al abrirlo.
- **Entrelazado:** no se desentrelaza (puede verse efecto «peine»); la app avisa.
- **Salida máxima:** 8K (7680×4320). H.264 llega hasta 4096×2304.
- **Mac con Intel:** no son compatibles.

## Compilar desde el código

```sh
make app && open build/BiruVideoAI.app
```

Necesitas Xcode 27. La [guía de desarrollo](docs/desarrollo.md) explica cómo generar el instalador firmado y notarizado, las pruebas, las herramientas de medición y cómo regenerar las imágenes de este README.

## Créditos y licencias

- **Real-CUGAN** (estilo *Anime*): Copyright (c) 2022 bilibili, licencia MIT. [Texto completo](Models/LICENSE-Real-CUGAN.txt).
- **Real-ESRGAN** (estilos *Anime suave* y *Vídeo real*): Copyright (c) 2021 Xintao Wang, licencia BSD-3-Clause. [Texto completo](Models/LICENSE-Real-ESRGAN.txt).
- **Imágenes de este README:** fotogramas del tráiler de [*Sintel*](https://durian.blender.org), © copyright Blender Foundation | durian.blender.org, licencia [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/). Las capturas muestran el tráiler dentro de la app y reescalado con ella.

Los modelos se convirtieron a Core ML a partir de los pesos originales (`tools/convert_models.py`); los dos textos de licencia se incluyen también dentro de la app.
