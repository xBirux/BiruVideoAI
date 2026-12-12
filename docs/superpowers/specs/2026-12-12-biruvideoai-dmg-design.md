# BiruVideoAI: logo, nombre e instalador DMG — diseño corto

## Intención
La app ya funciona bien. Ahora debe tener aspecto de app de Mac de verdad:
- un nombre propio, **BiruVideoAI**;
- un logo propio;
- un instalador `.dmg` que se pueda dar a otras personas y que se abra sin avisos de Gatekeeper.

## Objetivos
- **Nombre e identificador.** La app pasa a llamarse BiruVideoAI en el nombre visible, la ventana, el ejecutable y el `.app`. El identificador es `com.biruvideoai.app` (decisión mía; el usuario puede cambiarlo antes de repartir). La versión pasa a 1.0 (`CFBundleShortVersionString` 1.0.0).
- **Logo: concepto B, "Play", elegido por el usuario.**
  - Fondo: un cuadrado redondeado en violeta (≈ #4A2FBF) con degradado.
  - Encima, un triángulo de play blanco. A su izquierda, una estela de píxeles que se desvanece: el vídeo gana nitidez.
  - Un destello ✦ dorado (≈ #F2C94C) arriba a la derecha.
  - Es un icono Liquid Glass de macOS 26, hecho con Icon Composer (`.icon`). El play, la estela y el destello van en capas de cristal.
  - El icono funciona en los modos claro, oscuro y tintado.
  - Incluye un `.icns` clásico para Finder y Spotlight.
- **DMG.**
  - Se llama `BiruVideoAI-1.0.dmg`.
  - Al abrirlo aparece una ventana de unos 640×400 con un fondo a juego con la app: la app a la izquierda, una flecha y un acceso a Aplicaciones a la derecha.
  - El volumen lleva su propio icono y se llama "BiruVideoAI".
  - Va comprimido.
- **Firma y notarización.** `make dmg` compila, firma la app y el DMG con "Developer ID Application" y el runtime endurecido, notariza con el perfil de llavero `BiruVideoAI`, y grapa el ticket.
  - Si no hay certificado Developer ID, firma en local y avisa claramente de que el DMG solo sirve en este Mac.
  - Si no hay perfil de notarización, firma sin notarizar y avisa igual.

## Fuera de alcance
- No hay actualizaciones automáticas (Sparkle).
- No se publica en la Mac App Store.
- No se cambian los nombres internos del código: los módulos y targets siguen llamándose IAUpscaling/UpscaleCore porque el usuario no los ve.
- No se renombra la carpeta del proyecto.

## Restricciones
- El usuario crea el certificado y guarda las credenciales de notarización él mismo. Claude no introduce contraseñas.
- Herramientas: Xcode 27 (`actool` compila `.icon`), `iconutil`, `codesign`, `notarytool`, `stapler`, y `dmgbuild` (Python, se instala con uv en `tools/.venv`).
- No se automatiza la interfaz del Finder ni se maneja la pantalla del usuario.
- El runtime endurecido no debe romper Core ML ni AVFoundation. Si hiciera falta algún entitlement, se justifica.
- Los temporales pasan de `IAUpscaling*` a `BiruVideoAI*`. La limpieza de los antiguos no es necesaria: viven en `$TMPDIR`.

## Enfoques considerados
1. **Elegido: `.icon` de Icon Composer + `dmgbuild`.** El icono es Liquid Glass de verdad, compilado por `actool` a `Assets.car` más `.icns`. `dmgbuild` escribe la disposición de la ventana sin abrir el Finder, así que es reproducible y no toca la pantalla.
2. **Solo `.icns` plano.** Es más sencillo, pero no tiene cristal ni variantes oscura y tintada en macOS 26. Desentona con una app Liquid Glass.
3. **`create-dmg` o hdiutil con AppleScript del Finder.** Necesita Homebrew y mueve ventanas del Finder en la pantalla del usuario mientras construye. Es frágil.

## Lo que queda al constructor
- El trazo exacto del logo, dentro del concepto B.
- El diseño del fondo del DMG.
- Las capas del `.icon`.
- La forma de los scripts.

Antes de cerrar, todo se verifica con capturas de los recursos generados, no de la pantalla del usuario.
