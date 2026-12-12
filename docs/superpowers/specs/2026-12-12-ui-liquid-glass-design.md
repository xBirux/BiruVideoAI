# Rediseño Liquid Glass y vista previa de 20 s — diseño corto

**Para qué.** El usuario quiere una app moderna, amigable y fácil de usar, con el estilo Liquid
Glass de macOS. También quiere decidir los ajustes viendo **20 s reales procesados**, con la
generación de fotogramas incluida, antes de lanzar exportaciones de media hora o más. La vista
previa actual es un solo fotograma reescalado y no muestra la interpolación. El usuario aprobó
el diseño propuesto en el chat ("Si").

## Objetivos

### Motor
`VideoPipeline` puede exportar **solo un tramo** (inicio y duración) con los mismos ajustes que
la exportación completa:
- reescalado, generación de fotogramas, detección de repetidos y audio;
- salida que empieza en t = 0.

### Vista previa de 20 s
- La línea de tiempo tiene una **ventana de 20 s** que el usuario arrastra. Si el vídeo dura
  menos de 20 s, la ventana cubre el vídeo entero.
- Botón **"Vista previa (20 s)"**. Mientras procesa muestra progreso y se puede cancelar.
- El tramo procesado se guarda en un archivo temporal de la app. Se borra al abrir otro vídeo,
  al cambiar los ajustes y al salir.
- Al terminar, se reproduce **en bucle** con **cortina comparativa**:
  - un divisor arrastrable, con el original a la izquierda y la IA a la derecha;
  - los dos vídeos sincronizados y ajustados al mismo rectángulo;
  - controles de play/pausa y pantalla completa.
- La velocidad medida en la vista previa (fps de origen por segundo) da el **tiempo estimado**
  de la exportación completa. Sin vista previa no se muestra estimación.

### Interfaz Liquid Glass (macOS 26+)
- **Sin vídeo.** Una tarjeta de cristal grande: "Arrastra un vídeo o haz clic". La ventana
  entera acepta arrastrar y soltar.
- **Con vídeo.** El vídeo ocupa la ventana sobre fondo oscuro. Antes de la vista previa se ve
  el fotograma original en la posición de la línea de tiempo. Los controles flotan en paneles
  de cristal:
  - **Arriba:** el nombre del archivo; etiquetas de resolución, fps, duración y audio; y el
    botón "Cambiar".
  - **A la derecha**, tarjetas en lenguaje claro:
    - **Estilo:** Anime / Anime suave / Vídeo real, con una línea de descripción cada uno.
      Vídeo real añade el nivel de reducción de ruido.
    - **Tamaño:** 2× / 4× / Original, mostrando la resolución final.
    - **Fluidez:** Original / ×2 / 60 / 120 fps, mostrando los fps finales.
    - **Avanzado**, plegado: códec, calidad y detección de repetidos.
    - Los avisos del plan (demasiado grande, entrelazado, HDR, MKV…) aparecen en la propia tarjeta.
  - **Abajo:** la línea de tiempo con la ventana de 20 s y el botón de vista previa.
  - **Abajo a la derecha:** **"Exportar"**, el botón principal, con el tiempo estimado si se conoce.
  - **Durante la exportación:** una píldora de cristal con progreso, tiempo restante y "Cancelar".
    Al terminar: "Mostrar en Finder" y los avisos.
- **Comportamientos que se conservan:**
  - confirmación al cerrar o salir durante una exportación;
  - el Mac no se duerme mientras exporta;
  - notificación al terminar;
  - prohibido exportar sobre el archivo de entrada.
- **Textos y accesibilidad.** Todo el texto en español. Cada control tiene etiqueta accesible.
  Se respetan *Reducir transparencia* y *Aumentar contraste*: el cristal se vuelve opaco.

## No objetivos
- Cola de lotes.
- Ajustes persistentes.
- Vista lado a lado o solo resultado.
- Un nuevo motor de interpolación.

## Decisiones mías (a revisar)
- **Se elimina la vista previa de un fotograma** ("Generar vista", `PreviewRenderer`): la de 20 s
  la sustituye. El flag oculto `--selftest-preview` pasa a probar la vista previa de un tramo.
- La ventana de 20 s empieza por defecto en el mismo punto que hoy usa la vista previa (≈10 % del vídeo).
- El sonido de la vista previa sale de la pista procesada. El original se reproduce en silencio.
- Tamaño mínimo de ventana: 1000×680.

## Enfoques considerados
1. **Elegido.** El escenario de vídeo ocupa la ventana y los paneles de cristal flotan encima.
   Es el estilo de las apps de vídeo de macOS 26 y deja el vídeo como protagonista.
2. **Descartado.** Barra lateral con formulario y el vídeo a la derecha. Es más clásico y
   aprovecha peor el espacio del vídeo.
3. **Descartado.** Asistente paso a paso. Es más lento para un uso repetido.
