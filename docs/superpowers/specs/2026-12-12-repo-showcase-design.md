# Escaparate del repositorio en GitHub — diseño corto

**Para qué:** el repositorio público `xBirux/BiruVideoAI` es lo que verá quien llegue desde la
Release o un enlace. Hoy el README es una guía de compilación sin imágenes. El usuario quiere
que se vea como el de una app de verdad: textos claros, capturas e imágenes, bien estructurado.

**Aprobado por el usuario:** la estructura propuesta, en español; capturas y antes/después
hechas con el tráiler de *Sintel* (Blender Foundation, CC BY 3.0).

## Enfoques considerados

- **Pepper&Carrot (descartado).** Su autor añadió en octubre de 2026 «AI derivation
  prohibited» a su licencia; usar su dibujo para anunciar un reescalador con IA va contra lo que
  pide.
- **Clips sintéticos de `upscale-bench --make-clip` (descartado).** Son patrones de prueba: no
  enseñan la mejora.
- **Película abierta de Blender Studio — *Sintel* (elegido).** CC BY 3.0, vídeo real de calidad,
  material habitual para probar códecs y reescaladores. Es 3D estilizado, no anime 2D.
- El DVDRip del usuario queda excluido siempre.

## Diseño

**README (español):**
1. Cabecera centrada: icono, nombre, frase («Reescala anime y vídeo con IA, en tu Mac y sin
   internet»), insignias (última versión, macOS 26+, Apple Silicon, notarizada) y botón de
   descarga a la última Release.
2. Captura principal de la app con la vista previa comparativa, en claro u oscuro según el tema
   de quien mira (`<picture>` + `prefers-color-scheme`).
3. Antes / después: recorte ampliado del mismo fotograma, «Ampliado normal» frente a
   «BiruVideoAI ×2», etiquetado.
4. Características, Instalación (requisitos + 2 pasos), Cómo se usa (3 pasos, una captura por
   paso), Modelos, Rendimiento (enlaza `docs/benchmarks.md`), Privacidad, Limitaciones,
   Compilar desde el código (enlace), Créditos y licencias.

**Estructura del repositorio:**
- `docs/images/`: capturas y gráficos del README (PNG optimizados, ≲ 600 KB cada uno).
- `docs/desarrollo.md`: lo técnico que hoy está en el README (compilar, DMG y firma, opciones
  ocultas, `upscale-bench`, herramientas).
- `scripts/readme_images.sh <vídeo>`: regenera todas las imágenes del README a partir de un vídeo
  (modo `--ui-demo` + `screencapture -l`, sin tocar la pantalla del usuario), para repetirlas en
  futuras versiones.
- En GitHub: descripción, web (la Release), temas, e imagen para compartir enlaces (1280×640)
  subida en Ajustes del repositorio.

**Créditos:** «Sintel © copyright Blender Foundation | durian.blender.org», CC BY 3.0, en el
README junto a las imágenes. Real-CUGAN (MIT) y Real-ESRGAN (BSD-3) como ya están.

## Fuera de alcance

- Licencia del código propio (no pedida; el repositorio sigue sin LICENSE propio).
- Versión del README en inglés.
- El vídeo de *Sintel* no se sube al repositorio, solo las imágenes derivadas.

## Decisiones mías (corregibles)

- Antes/después a ×2 con el modelo *Anime* (por defecto), comparado con un ampliado Lanczos
  normal, para que la comparación sea justa.
- Capturas a 1240×800 de contenido, en claro y oscuro solo la principal; el resto en oscuro.
