# Benchmarks

Medido con `upscale-bench` (`swift run -c release upscale-bench ...`) en un Apple M4 (16 GB), con los modelos Core ML reales y un clip sintético (formas en movimiento, degradados, rayas tipo texto y ruido fino, H.264) generado con `upscale-bench --make-clip`. Salida HEVC calidad Media, repeticiones/cortes activados. Fecha: 2026-12-12.

"Proyección 24 min" = tiempo para un episodio de 24 min a 24 fps con el mismo rendimiento (fps de fotogramas de origen).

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

## Conclusiones

- El cuello de botella es la inferencia en el Neural Engine (≈93 % del tiempo del hilo de reescalado según `sample`); vImage/copias son marginales. No hay optimización barata en el código propio.
- ×4 cuesta lo mismo que ×2 (mismo número de teselas; el ×2 solo añade un Lanczos barato).
- El coste es proporcional al área: 1080p ≈ 2,25× más teselas que 720p (3,5 → 1,8 fps).
- `ane` es ligeramente más rápida que `all` (+3,5 % en anime, empate en general-medium) y 1,7× más rápida que la GPU. **Valor por defecto de `CoreMLUpscaler`: `.cpuAndNeuralEngine`.**
- Un episodio de anime de 24 min a 720p tarda unas 2 h 45 min (menos con dedupe: material "a doses" reduce a la mitad el trabajo de reescalado).
