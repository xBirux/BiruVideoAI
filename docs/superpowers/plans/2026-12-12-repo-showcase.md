# Escaparate del repositorio — plan de implementación

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** README atractivo y bien estructurado, con capturas y antes/después reales, la parte técnica movida a `docs/desarrollo.md`, y la ficha de GitHub completa.

**Architecture:** un script (`scripts/readme_images.sh`) genera todas las imágenes a partir de un vídeo: capturas de la app con el modo oculto `--ui-demo` + `screencapture -l <ventana>`, y el antes/después con `--selftest-preview` más un script Swift que extrae y compone fotogramas. El README enlaza esas imágenes desde `docs/images/`.

**Tech Stack:** bash, Swift scripts (AVFoundation, CoreImage, CoreGraphics/CoreText), `screencapture`, `sips`, `gh`, Claude in Chrome (solo para la imagen social).

**Spec:** `docs/superpowers/specs/2026-12-12-repo-showcase-design.md`

## Global Constraints

- Todo el texto visible en español, con los nombres de la interfaz tal cual aparecen en la app (Estilo: Anime / Anime suave / Vídeo real; Tamaño; Fluidez; Avanzado; Exportar…).
- Material de imágenes: solo el tráiler de *Sintel* (`/private/tmp/claude-501/s/922690381934/scratchpad/sintel/sintel_trailer-480p.mp4`, 854×480). Nunca el DVDRip de `~/Movies` ni clips sintéticos en el README. El vídeo no entra en el repositorio.
- Crédito obligatorio junto a las imágenes y en Créditos: «Sintel © copyright Blender Foundation | durian.blender.org», CC BY 3.0, con enlace a https://durian.blender.org.
- Imágenes en `docs/images/`, PNG, cada una ≲ 600 KB (reducir con `sips` si hace falta).
- No mover el ratón ni pulsar nada en la pantalla del usuario: solo `--ui-demo` + `screencapture -l`.
- Ningún dato personal (email, rutas con el email) en archivos ni imágenes.
- Rutas relativas en los comandos (el path del proyecto contiene el email).

## Review Focus

- Antes y después deben ser exactamente el mismo fotograma: un desfase de un fotograma haría la comparación engañosa.
- La comparación debe ser justa: el «antes» es un ampliado Lanczos normal al mismo tamaño, no píxeles gordos.
- Las capturas en oscuro y claro deben verse bien en el tema correspondiente de GitHub (`<picture>`).
- Ningún enlace relativo del README o de `docs/desarrollo.md` puede apuntar a un archivo inexistente.
- Lo que el README promete (requisitos, pasos, cifras) debe coincidir con la app y con `docs/benchmarks.md`.

---

### Task 1: Generador de imágenes

**Files:**
- Create: `scripts/readme_images.sh`, `scripts/readme_compare.swift`, `scripts/readme_social.swift`
- Create (salida): `docs/images/app-light.png`, `app-dark.png`, `paso-1-abrir.png`, `paso-2-vista-previa.png`, `paso-3-exportar.png`, `antes-despues.png`, `icono.png`, `social-preview.png`
- Modify: `Makefile` (objetivo `readme-images`)

**Interfaces:**
- `scripts/readme_images.sh <vídeo>` — requiere `build/BiruVideoAI.app` (`make app`); escribe todo en `docs/images/`.
- `scripts/readme_compare.swift <fuente.mp4> <reescalado.mp4> <t_fuente> <t_reescalado> <salida.png>` — compone el antes/después.
- `scripts/readme_social.swift <icono.png> <captura.png> <salida.png>` — 1280×640.

- [ ] **Step 1:** Comprobar que la captura funciona: lanzar `build/BiruVideoAI.app/Contents/MacOS/BiruVideoAI --ui-demo <vídeo> loaded --appearance dark` en segundo plano, esperar la línea `UIDEMO window=N`, `screencapture -l N -o x.png`, matar el proceso por su pid. Expected: PNG de la ventana (≈2480×1600 en Retina) con el fotograma de Sintel. Si `screencapture` falla por permisos, parar y pedir al usuario que dé permiso de Grabación de pantalla.
- [ ] **Step 2:** Escribir `readme_images.sh`: capturas `ready` claro y oscuro (`app-light/dark`), `loaded` oscuro (`paso-1`), `ready` oscuro (`paso-2`, puede ser copia de `app-dark`), `done` oscuro (`paso-3`); sombra de ventana incluida (sin `-o`) en `app-*`, sin sombra en los pasos. Tamaño de ventana 1240×800. Cada proceso demo se mata por su pid al capturar.
- [ ] **Step 3:** Escribir `readme_compare.swift`: extrae con `AVAssetImageGenerator` (tolerancias cero) el fotograma del original en `t_fuente` y del reescalado en `t_reescalado`; amplía el original ×2 con `CILanczosScaleTransform`; recorta la misma región (la más detallada de un plano con personaje, unos 480×300 px de salida por lado) y compone en horizontal con etiquetas «Ampliado normal» y «BiruVideoAI ×2 · Anime» (SF Pro, sobre una franja oscura) y una separación fina.
- [ ] **Step 4:** En `readme_images.sh`, generar el reescalado con `--selftest-preview <vídeo> <tmp>.mp4 --start S --seconds 3` y llamar a `readme_compare.swift` con `t_fuente = S + 1`, `t_reescalado = 1`. Elegir `S` mirando miniaturas del tráiler (un plano nítido, con cara o detalle).
- [ ] **Step 5:** Verificar la alineación: reducir el fotograma reescalado a 854×480 y compararlo con el original (diferencia media por píxel). Expected: mucho menor que con el fotograma anterior o el siguiente (si no, el desfase de tiempo está mal).
- [ ] **Step 6:** `icono.png` (256 px) con `scripts/render_app_icon.swift`; `social-preview.png` con `readme_social.swift`: fondo con el degradado violeta de la marca, icono, «BiruVideoAI», la frase del README y la captura `app-dark` a la derecha.
- [ ] **Step 7:** `make readme-images VIDEO=<vídeo>` ejecuta todo. Run it. Expected: los 8 PNG existen; `sips -g pixelWidth -g pixelHeight` da tamaños coherentes; ninguno pasa de ~600 KB. Mirar cada imagen (Read) y descartar las que salgan con la ventana inactiva, a medio animar o con el fotograma en negro.
- [ ] **Step 8:** Commit: `git add scripts/readme_*.s* Makefile docs/images && git commit -m "docs: README image generator and images"`

### Task 2: README y docs/desarrollo.md

**Files:**
- Rewrite: `README.md`
- Create: `docs/desarrollo.md`

**Interfaces:**
- Consumes: las imágenes de Task 1 por su nombre en `docs/images/`.

- [ ] **Step 1:** `docs/desarrollo.md`: mover sin perder nada las secciones técnicas del README actual (Compilar y abrir, Instalador (DMG) con la tabla de nombres, otros objetivos de make, opciones ocultas, `upscale-bench`, `make readme-images`), con un índice al principio.
- [ ] **Step 2:** `README.md` con la estructura del diseño: cabecera centrada (icono, nombre, frase, insignias shields.io de última versión/macOS 26+/Apple Silicon/notarizada, botón de descarga a `releases/latest`), captura `<picture>` claro/oscuro, antes/después con crédito, Características, Instalación, Cómo se usa (3 pasos con imagen), Modelos (tabla), Rendimiento (cifras de `docs/benchmarks.md`), Privacidad, Limitaciones, Compilar desde el código (enlace), Créditos y licencias (modelos + Sintel).
- [ ] **Step 3:** Comprobar los nombres de la interfaz citados contra `Sources/IAUpscaling/Views/*.swift` (grep de cada etiqueta). Expected: todas existen.
- [ ] **Step 4:** Comprobar enlaces relativos: extraer cada `](...)` y `src="..."` locales de `README.md` y `docs/desarrollo.md` y verificar que el archivo existe. Expected: 0 rotos.
- [ ] **Step 5:** Commit: `git add README.md docs/desarrollo.md && git commit -m "docs: showcase README and developer guide"`

### Task 3: Publicar y ficha de GitHub

- [ ] **Step 1:** Subir la rama (`git push -u origin 2026-12-12-repo-showcase`) y revisar en Chrome cómo se ve el README de la rama en GitHub, en tema claro (y oscuro si se puede). Corregir lo que se vea mal.
- [ ] **Step 2:** `gh repo edit xBirux/BiruVideoAI --homepage https://github.com/xBirux/BiruVideoAI/releases/latest --add-topic macos,swiftui,coreml,anime,video-upscaling,super-resolution,real-esrgan,real-cugan,frame-interpolation,apple-silicon`. Expected: `gh repo view --json repositoryTopics,homepageUrl` los muestra.
- [ ] **Step 3:** Subir `docs/images/social-preview.png` como imagen social en Settings → General → Social preview, en Chrome. Expected: la página de Settings muestra la imagen.
- [ ] **Step 4:** La fusión en `main` la decide el usuario (finishing-a-development-branch).
