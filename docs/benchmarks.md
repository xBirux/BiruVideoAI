# Benchmarks

Medido con `upscale-bench` (`swift run -c release upscale-bench ...`) en un Apple M4 (16 GB), con los modelos Core ML reales y un clip sintético (formas en movimiento, degradados, rayas tipo texto y ruido fino, H.264) generado con `upscale-bench --make-clip`. Salida HEVC calidad Media, repeticiones/cortes activados. Fecha: 2026-12-12.

"Proyección 24 min" = tiempo para un episodio de 24 min a 24 fps con el mismo rendimiento (fps de fotogramas de origen).

Las tablas de exportación completa se midieron antes de Real-CUGAN: "anime" en ellas es Real-ESRGAN AnimeVideo v3, hoy *Anime (suave)* (`--model anime-soft`), y "general-medium" es `--model general-medium`. Las cifras de Real-CUGAN están en [su sección](#real-cugan-anime-tiempo-por-tesela-y-proyección).

## Unidades de cómputo (anime ×2, sin interpolación, 1280×720 → 2560×1440, 24 fps, 30 s = 720 fotogramas)

| Unidades | Tiempo | fps de salida | Proyección 24 min |
|---|---|---|---|
| `ane` (CPU + Neural Engine) | 206,6 s | **3,49** | 2 h 45 min |
| `all` | 213,4 s | 3,37 | 2 h 51 min |
| `gpu` (CPU + GPU) | 342 s* | 2,10 | 4 h 34 min |
| `cpu` | no completa (muy lento; se canceló tras >3 min sin llegar al 20 %) | — | — |

\* de 720 fotogramas / 2,10 fps. En una medición corta previa (45 s, extrapolada): ane 3,29, all 3,26, gpu 1,99.

## Otras configuraciones (unidades `ane`)

| Prueba | Salida | fps salida | fotogramas origen/s | Proyección 24 min |
|---|---|---|---|---|
| (b) anime ×4, sin interpolación, 720p | 5120×2880 | 3,56 | 3,56 | 2 h 42 min |
| (c) anime ×2 + doble fps, clip "a doses" (360 únicos de 720) | 2560×1440 @ 48 | 10,63 | 5,31 | 1 h 48 min |
| (d) general-medium ×2, 720p | 2560×1440 | 1,94 (medido 60 s) | 1,94 | 4 h 56 min |
| (d') general-medium ×2, unidades `all` | 2560×1440 | 1,95 (medido 60 s) | 1,95 | 4 h 55 min |
| (e) anime ×2, 1080p, 10 s | 3840×2160 | 1,81 | 1,81 | 5 h 18 min |

(c) muestra el ahorro del dedupe: solo se reescalan los fotogramas únicos (la mitad), así que el rendimiento en fotogramas de origen casi se multiplica por 1,5 aun añadiendo la interpolación.

## Real-CUGAN (*Anime*): tiempo por tesela y proyección

**Estas cifras no son de una exportación completa.** Salen del arnés de benchmark de la conversión (Task 1): 30 predicciones de calentamiento y 300 medidas, con una entrada de 256×256, unidades `ane` (CPU + Neural Engine), dos ejecuciones. Todas las operaciones corren en el ANE. Fecha: 2026-12-12, Apple M4.

| Modelo | Escala | Salida por tesela | Mediana ms/tesela |
|---|---|---|---|
| `AnimeCUGAN2x` (*Anime* ×2) | ×2 nativo | 512×512 | 9,65–10,15 |
| `AnimeCUGAN4x` (*Anime* ×4) | ×4 nativo | 1024×1024 | 13,6–14,0 |
| `AnimeV3` (*Anime (suave)*, referencia) | ×4 (Lanczos para ×2) | 1024×1024 | 10,5–10,6 |

Un fotograma 720p son 24 teselas (6 × 4, teselas de 256 con solape de 16) a cualquier escala.

**Proyección (estimada, no medida).** Se escala el tiempo de exportación medido con AnimeV3 (tablas de arriba: 2 h 45 min a ×2, 2 h 42 min a ×4, 720p, sin interpolación) por la razón de tiempos por tesela. Supone que la inferencia domina, como mostró `sample` (≈93 %):

| Configuración (720p, 24 fps, sin interpolación) | Inferencia por fotograma | Proyección 24 min |
|---|---|---|
| *Anime* ×2 (CUGAN 2× nativo) | 232–244 ms | ≈ 2 h 31 min – 2 h 39 min |
| *Anime* ×4 (CUGAN 4× nativo) | 326–336 ms | ≈ 3 h 29 min – 3 h 35 min |
| *Anime (suave)* ×2 / ×4 (medido) | ≈ 252 ms | 2 h 45 min / 2 h 42 min |

El ×2 nativo además se ahorra el intermedio ×4 y el Lanczos, así que la cifra real de ×2 puede quedar algo por debajo. El dedupe reduce estos tiempos igual que con AnimeV3 en material "a doses".

**Regla de reserva para ×4: no se activa.** El plan pedía usar AnimeV3 para *Anime* ×4 si el 4× de Real-CUGAN no convertía con PSNR > 40 dB o tardaba más de 3× por tesela que el 2×. Convierte con 53,6–63,3 dB y tarda ≈1,4× el 2× (13,8 frente a 9,9 ms), así que *Anime* ×4 usa `AnimeCUGAN4x`.

**Costuras.** Real-CUGAN calcula medias globales por tesela (bloques SE), así que se comprobó el teselado: en un fotograma real de 624×480 a ×2, la salida por teselas en Core ML (ANE) frente al fotograma completo en PyTorch da **45,29 dB**, sin costuras visibles en zonas de color plano. A ×4 (`AnimeCUGAN4x`, mismo fotograma) da **45,06 dB**; el salto de tono medio entre teselas es inferior a 1/255, sin costuras visibles.

**Exportación real (medida).** DVDRip de anime 624×480 a 25 fps, ×2, sin interpolación, deduplicación activada, 120 s de reloj (`upscale-bench --max-seconds 120`): *Anime* (Real-CUGAN) **22,5 fps** (≈ 27 min por episodio de 24 min) frente a *Anime (suave)* (AnimeV3) **18,8 fps** (≈ 32 min).

## Conclusiones

- El cuello de botella es la inferencia en el Neural Engine (≈93 % del tiempo del hilo de reescalado según `sample`); vImage/copias son marginales. No hay optimización barata en el código propio.
- Con los modelos ×4 de Real-ESRGAN (*Anime (suave)*, *Vídeo real*), ×4 cuesta lo mismo que ×2 (mismo número de teselas; el ×2 solo añade un Lanczos barato). Con *Anime* (Real-CUGAN) el ×4 usa otro modelo, ≈1,4× más lento por tesela que el 2×.
- El coste es proporcional al área: 1080p ≈ 2,25× más teselas que 720p (3,5 → 1,8 fps).
- `ane` es ligeramente más rápida que `all` (+3,5 % en anime, empate en general-medium) y 1,7× más rápida que la GPU. **Valor por defecto de `CoreMLUpscaler`: `.cpuAndNeuralEngine`.**
- Un episodio de anime de 24 min a 720p tarda unas 2 h 45 min con *Anime (suave)* (medido) y, según la proyección, unas 2 h 30–2 h 40 min con *Anime* ×2 (menos con dedupe: material "a doses" reduce a la mitad el trabajo de reescalado).
