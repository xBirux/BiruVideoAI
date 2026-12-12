# Real-CUGAN como modelo Anime — diseño corto

**Para qué:** el usuario quiere más definición en anime. Real-CUGAN 2× *conservative* dio, en
fotogramas reales de un DVDRip (624×480), las líneas más nítidas y limpias sin halos. Fue algo
más rápido que el actual en el Neural Engine del M4: 10,0 ms/tile frente a 10,6, unos
36–46 min por episodio frente a unos 48. Tiene licencia MIT.

**Aprobado por el usuario:**
- Real-CUGAN pasa a ser el modelo **Anime**.
- El actual, Real-ESRGAN AnimeVideo v3, queda como **Anime (suave)**, para fuentes con mucho ruido.

## Objetivos
- **Anime ×2:** Real-CUGAN `up2x-latest-conservative`, como modelo 2× nativo. Sin pasar por 4× ni reescalado Lanczos.
- **Anime ×4:** Real-CUGAN `up4x-latest-conservative`, como modelo 4× nativo. Si no convierte bien a Core ML, o va más de 3× más lento por tile que el 2×, Anime ×4 usa AnimeV3. Se deja constancia en README y benchmarks.
- **Anime (suave):** AnimeV3 tal como funciona hoy, 4× y Lanczos para 2×.
- **Vídeo real:** sin cambios.
- La app admite modelos con escala nativa 2× o 4×. Si la escala nativa coincide con la pedida, la salida se escribe directa. Si el modelo es 4× y se pide 2×, se mantiene el Lanczos actual.

## No objetivos
- Variantes *no-denoise*, *denoise1x-3x* y *pro*.
- AniSD (licencia no comercial y suave).
- RIFE.

## Restricciones
- **Contrato del modelo:** entrada `input` fp16 (1,3,256,256) RGB 0…1. Salida `output` fp16 (1,3,256·s,256·s). PSNR Core ML vs PyTorch > 40 dB.
- **Tiling:** igual que hoy (tiles de 256 px, solape de 16).
  - Real-CUGAN calcula medias globales por tile. En la prueba no hubo costuras visibles: 42 dB entre tiled y frame completo.
  - Se pide una comprobación de costuras en zonas de color plano.
- **Conversión reproducible:** `make models`.
  - Pesos descargados de `huggingface.co/spaces/mayhug/Real-CUGAN` (el espacio enlazado por el README oficial de bilibili), con SHA-256 fijado.
  - `torch.load(weights_only=True)`.
  - Arquitectura vía `spandrel` (versión fijada).
  - Recortes con `F.pad` negativo → slicing, porque Core ML no admite pad negativo.
- Licencias en el bundle: añadir `Models/LICENSE-Real-CUGAN.txt` (MIT).
- **Ajustes guardados:** el valor `anime` pasa a significar Real-CUGAN. Es aceptable que los ajustes del usuario que dicen "anime" pasen al nuevo modelo.
- **Interfaz:** en español. El selector "Modelo" tiene tres opciones: *Anime*, *Anime (suave)* y *Vídeo real*. Las dos de anime tienen dedupe activado por defecto.

## Enfoques considerados
1. **Elegido:** sustituir el modelo Anime y conservar el actual como "suave". Así la mejora va por defecto y queda una salida para fuentes muy ruidosas.
2. Añadir Real-CUGAN como opción extra y dejar el actual por defecto. Se descartó porque el usuario quiere la mejora por defecto.
3. Usar Real-CUGAN 2× dos veces para el 4×. Se descartó: es peor que un 4× nativo y más lento.

## A criterio del implementador
- Cómo exponer la escala nativa: propiedad del enum o lectura del shape de salida del MLModel. Ambas valen si se comprueba al cargar.
- Nombres de archivo de los modelos: `AnimeCUGAN2x` y `AnimeCUGAN4x`.
