# Conversión de modelos a Core ML

Los modelos Real-ESRGAN v3 (`realesr-animevideov3`, `realesr-general-x4v3` y
`realesr-general-wdn-x4v3`) y Real-CUGAN conservative (`up2x-latest-conservative` y
`up4x-latest-conservative`) se convierten a `.mlpackage` y se guardan en `Models/`.
Los `.mlpackage` ya están en el repositorio; solo hace falta regenerarlos si cambia el script.

## Regenerar

```sh
brew install uv   # una sola vez
make models
```

`make models` crea `tools/.venv` (Python 3.11), instala `tools/requirements.txt`,
descarga los pesos en `tools/weights/` y ejecuta `tools/convert_models.py`.
Si `tools/requirements.txt` cambia, `make models` actualiza el entorno existente.

El script solo genera los `.mlpackage` que faltan en `Models/`, para no reescribir los
ya versionados. Para regenerar uno, bórralo y vuelve a ejecutar `make models`; para
regenerarlos todos, `tools/.venv/bin/python tools/convert_models.py --force`.

| Modelo | Pesos | Escala | Salida |
|---|---|---|---|
| `AnimeV3` | `realesr-animevideov3` | ×4 | (1,3,1024,1024) |
| `GeneralV3Low` / `Medium` / `High` | mezcla `general-x4v3` y `general-wdn-x4v3`, d = 0.2 / 0.5 / 1.0 | ×4 | (1,3,1024,1024) |
| `AnimeCUGAN2x` | Real-CUGAN `up2x-latest-conservative` | ×2 | (1,3,512,512) |
| `AnimeCUGAN4x` | Real-CUGAN `up4x-latest-conservative` | ×4 | (1,3,1024,1024) |

Todos tienen entrada `input` (1,3,256,256) y salida `output`, fp16, RGB 0…1. El script
comprueba que el PSNR entre PyTorch y Core ML sea > 40 dB (si no, termina con error).
Cada modelo se convierte en un temporal oculto (`Models/.<nombre>.partial.mlpackage`) y
solo se mueve a `Models/` si pasa esa comprobación, así que un fallo o una interrupción no
deja un paquete que la siguiente ejecución daría por bueno.

## Real-CUGAN

Los pesos se descargan de
`https://huggingface.co/spaces/mayhug/Real-CUGAN/resolve/main/weights/` y se verifican
con el SHA-256 fijado en el script (si no coincide, el script se detiene). La
arquitectura se carga con [spandrel](https://github.com/chaiNNer-org/spandrel) (versión
fijada en `requirements.txt`) y los pesos con `torch.load(weights_only=True)`.

Dos adaptaciones para Core ML, que no cambian el resultado (salida idéntica a la de
spandrel en PyTorch):

- Real-CUGAN recorta mapas con `F.pad` negativo, que Core ML no admite; se sustituye por
  un recorte con slicing.
- El modelo conserva su propio reflect pad (18 px en ×2, 19 px en ×4), de modo que una
  tesela de 256 px produce exactamente 256·escala px.

Los bloques SE de Real-CUGAN usan la media global de la tesela, así que reescalar por
teselas no es idéntico a reescalar el fotograma entero: las diferencias se concentran en
los bordes del dibujo y no forman costuras visibles en zonas de color plano.

Licencia: MIT, © 2022 bilibili (`Models/LICENSE-Real-CUGAN.txt`).
