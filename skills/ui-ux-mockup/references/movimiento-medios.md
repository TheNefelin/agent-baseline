## Fase 5 — Movimiento, medios y efectos inmersivos

Elige interacción y movimiento para sostener el concepto y el contenido.

Técnicas posibles:

- Apariciones (reveals) disparadas por scroll.
- Secciones sticky o fijas (pinned).
- Parallax y profundidad por capas.
- Secciones visuales a pantalla completa.
- Video de fondo con un overlay estático.
- Sliders o carruseles.
- Microinteracciones y estados hover/focus intencionales.
- Transiciones sutiles entre secciones.

Usa librerías como SwiperJS, Font Awesome, Tailwind CSS, utilidades de animación de Tailwind, GSAP u otras herramientas solo cuando sean útiles y compatibles con el proyecto. Verifica las APIs reales y las versiones instaladas en lugar de asumir que un paquete está presente.

### Guía para video de fondo

Para experiencias atmosféricas, un video de fondo puede ser apropiado; por ejemplo, un sitio de tarot con luz de vela lenta, humo a la deriva o un cielo nocturno. Debe quedar siempre subordinado al contenido.

Al usar video de fondo:

- Prefiere material silenciado, en loop y no esencial; nunca hagas que el audio se reproduzca automáticamente.
- Agrega un overlay de contraste o un gradiente donde haga falta para que el texto sea legible.
- Asegura que los controles y el contenido en primer plano sigan siendo accesibles.
- Ofrece un póster o una imagen estática de respaldo, sobre todo para móvil y situaciones de pocos datos.
- Respeta `prefers-reduced-motion`; ofrece una alternativa estática cuando corresponda.
- Optimiza tamaño de archivo, resolución y codificación; evita videos grandes que retrasen el contenido relevante.
- No asumas que `background-attachment: fixed` se comporta igual en móvil. Prueba los navegadores objetivo y usa una capa de video fija u otro efecto si hace falta.
- Asegúrate de que el video sea decorativo, no la única forma de entender el contenido.

### Accesibilidad y responsividad

- Usa landmarks semánticos y un orden de encabezados coherente.
- Haz que la navegación y las interacciones sean accesibles por teclado.
- Proporciona estados de foco visibles.
- Mantén contraste de texto suficiente sobre imágenes y video.
- Evita movimiento que pueda causar incomodidad; respeta las preferencias de movimiento reducido.
- Diseña para pantallas angostas, touch y distintos tamaños de viewport.
- No escondas información esencial detrás de comportamiento solo-hover.
