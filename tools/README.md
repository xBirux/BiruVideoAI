# Conversión de modelos a Core ML

Los modelos Real-ESRGAN v3 (`realesr-animevideov3`, `realesr-general-x4v3` y
`realesr-general-wdn-x4v3`) se convierten a `.mlpackage` y se guardan en `Models/`.
Los `.mlpackage` ya están en el repositorio; solo hace falta regenerarlos si cambia el script.

## Regenerar

```sh
brew install uv   # una sola vez
make models
```

`make models` crea `tools/.venv` (Python 3.11), instala `tools/requirements.txt`,
descarga los pesos en `tools/weights/` y ejecuta `tools/convert_models.py`.

El script genera `AnimeV3`, `GeneralV3Low` (d=0.2), `GeneralV3Medium` (d=0.5) y
`GeneralV3High` (d=1.0), y comprueba que el PSNR entre PyTorch y Core ML sea > 40 dB
(si no, termina con error). Entrada `input` (1,3,256,256) y salida `output` (1,3,1024,1024), fp16, RGB 0…1.
