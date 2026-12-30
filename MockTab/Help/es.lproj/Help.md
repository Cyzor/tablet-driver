[about]

## Tabletas gráficas

Una tableta gráfica es un dispositivo de entrada con lápiz que informa la posición absoluta, la presión, la inclinación y la rotación.

## MockTab

MockTab es un controlador para macOS de tabletas gráficas Wacom y Xencelabs. Es compatible con tabletas USB y Bluetooth de las familias Wacom Intuos, Intuos Pro, Cintiq, Bamboo y Graphire, además de algunos modelos de Xencelabs. Se centra en hardware que el controlador oficial de Wacom ya no admite en las versiones modernas de macOS.

## Desinstalar MockTab

Sal de MockTab y muévelo a la Papelera. Para borrar también sus ajustes, abre cada elemento de abajo en el Finder con **Ir a la carpeta** (⇧⌘G) y muévelo a la Papelera:

- `~/Library/Preferences/com.cyzor.mocktab.plist` – ajustes  
- `~/Library/Application Support/com.cyzor.mocktab` – ajustes anteriores, guardados cada vez que arranca una versión distinta  

[tabletArea]

## Área activa

El área activa es la parte de la superficie de la tableta que se asigna a la pantalla. Fuera de este rectángulo, el cursor se queda en el borde del área de pantalla.

**Redimensionar** – Arrastra el área o sus tiradores; cerca de la forma del área de pantalla se ajusta a ella (**⌘** lo evita, **⇧** conserva su forma, **⌥** redimensiona desde el centro). Haz clic en la anchura o la altura de abajo para escribir un tamaño exacto.

**Teclado** – En macOS 14 o posterior, haz clic en el área y muévela con las flechas, o mantén **⌥** para redimensionarla. Con **⇧**, los pasos son más grandes.

**Asignación proporcional** – Mantiene iguales los recorridos del cursor en horizontal y vertical. Desactívala para estirar o comprimir la asignación.

**Restablecer a área completa** – Restaura toda la superficie de la tableta. ⌘Z lo deshace.

## Orientación

Elige la orientación que coincida con la posición actual de la tableta (⌘⌥1 a ⌘⌥4 en el panel Área de tableta). El lápiz, el toque y la inclinación siguen la elección, y el panel Botones dibuja la tableta en consecuencia.

Al girar la tableta, cada asignación pasa a la tecla que ahora ocupa su lugar, en todos los perfiles y excepciones de app. Deshacer revierte ambas cosas a la vez.

**Invertir asignaciones** – Haz clic derecho en el dibujo de la tableta del panel Botones para pasar cada asignación a la tecla opuesta sin cambiar la orientación. Elígelo de nuevo para dejarlo como estaba. Solo afecta a la app y al perfil que estás viendo.

## Calibración (pantallas con lápiz)

**Calibrar…** muestra objetivos a pantalla completa para tocar con la punta del lápiz. Corrige la separación que el cristal introduce entre la punta y el cursor.

**Desplazamiento del puntero** corrige cualquier pequeña separación que quede, por ejemplo una que cambie con el ángulo de visión.

[penFeel]

Cada lápiz conserva sus propios ajustes. Un ratón de tableta muestra solo los que le afectan.

## Presión

Sube la curva para que los trazos suaves cuenten más, o bájala para necesitar más fuerza. Lineal, Suave y Firme son preajustes.

En macOS 14 o posterior, haz clic en la curva y mueve con las flechas el tirador del lado de presión ligera, o mantén **⌥** para mover el otro. Con **⇧**, los pasos son más grandes.

**Suavizado** – Iguala el grosor de línea en trazos lentos y suaves.

## Movimiento

**Estabilización** – Reduce el temblor del cursor causado por el pulso, a cambio de algo de retraso.

**Invertir dirección de rotación** – Cambia si girar el cuerpo del lápiz produce un giro en el sentido de las agujas del reloj o en el contrario.

**Movimiento relativo del cursor** – Mueve el cursor como un ratón en lugar de asignar la tableta a la pantalla. Un ratón de tableta tiene su propio ajuste, activado de forma predeterminada.

**Velocidad del cursor** – La rapidez con la que el cursor sigue a un ratón de tableta. Aparece cuando usas uno.

## Desplazar vista

**Velocidad**, **Invertir dirección** y **Desplazamiento con inercia** definen cómo se mueve el contenido mientras mantienes pulsado un botón de Desplazar vista. Asigna Desplazar vista en el panel Botones.

## Comportamiento de clic

**Distancia de doble clic** – Lo cerca que deben caer dos toques para contar como doble clic.

**Ayuda al levantar** – Evita que los trazos rápidos se corten cuando la punta se levanta un instante.

**Umbral de arrastre** – Evita que un toque se convierta en un pequeño arrastre.

**Requerir contacto** – Las acciones marcadas de los botones laterales esperan a que la punta toque. Las acciones de clic sin marcar también funcionan en proximidad, incluso para arrastrar.

[buttons]

## Diagrama del lápiz

Pulsa cualquier botón mientras la ventana está abierta para resaltar su posición; así puedes identificar qué botón físico corresponde a cada ranura de asignación. Haz clic en la punta, el borrador o un botón lateral del diagrama para grabar una nueva asignación.

## Ratones

Un ratón de Wacom tiene su propio diagrama y sus propias filas de botones. Sus tres primeros botones empiezan como clic izquierdo, derecho y central.

## Diagrama de la tableta

El diagrama muestra la posición de las teclas, anillos y diales de una tableta. Haz clic en un elemento para asignarle una acción.

## Tipos de asignación

- **Botones del ratón** – Clic izquierdo, derecho y central, doble clic y bloqueo de clic, que mantiene pulsado el botón izquierdo hasta la siguiente pulsación  
- **Atajos de teclado** – Haz clic en el campo del atajo y pulsa cualquier combinación de teclas  
- **Modificadores mantenidos** – ⌘ ⌥ ⇧ ⌃ se mantienen mientras el botón siga pulsado  
- **Acciones especiales** – Desplazar vista, Borrador, Barra espaciadora, Escape, F13 a F19, Cambiar pantalla, Distribuir en pantallas, Cambiar modo relativo, Mostrar ajustes de MockTab y modos de anillos, diales y franjas  
- **Abrir** – Arrastra una app, un archivo, un enlace o una macro de Keyboard Maestro a la fila de un botón. Un signo de interrogación indica que el destino ya no está. Para escribir o corregir una URL, haz clic derecho en la fila y elige Editar URL  

Para ejecutar un script, un flujo de trabajo de Automator o un atajo, guárdalo como app y arrástrala, o dale una combinación de teclas en Ajustes del Sistema o en Atajos y asigna esa combinación.

## Anillo táctil y dial

Los anillos, diales y franjas táctiles tienen cada uno sus propios modos. Haz clic en un modo, o en su sector del diagrama, para cambiar sus ajustes. Para cambiar de modo con un botón, asigna **Ciclo** o **Ir al modo**.

**Desplazar** – Funciona como una rueda de desplazamiento. A 1×, cada paso desplaza una línea.

**Zoom** y **Girar** – Amplían o giran el lienzo, igual que un gesto en el trackpad. La velocidad va de Desactivado a Máximo; en Máximo, una vuelta del anillo gira el lienzo por completo. La compatibilidad varía según la app.

**Tecla** – Envía un atajo de teclado en cada dirección.

## Pantallas de teclas

Una Intuos4 con pantallas de teclas muestra la acción de cada tecla a su lado, y las pantallas se atenúan cuando no hay actividad.

## Iluminación

Los dispositivos con anillo del dial iluminado o botones retroiluminados te permiten ajustar su color y brillo. El hardware mantiene su último color hasta que lo cambies.

## Borrador

El extremo borrador tiene su propia asignación en la sección del lápiz. En un lápiz sin borrador, asigna Borrador a un botón lateral y mantenlo pulsado para borrar con la punta.

## Excepciones de app

La barra de excepciones de la parte superior de un panel da a una app sus propios ajustes: botones, área activa, respuesta del lápiz, toque o asignación de pantalla. Las excepciones se activan automáticamente cuando esa app pasa al primer plano. La configuración global se aplica en todos los demás casos. Mientras hay un perfil activo, la configuración global es la de ese perfil.

**Restablecer** elimina las excepciones de la app actual en el panel que estás viendo. Mantén **⌥** para cambiarlo a **Eliminar todo**, que elimina las excepciones de todas las apps para esta tableta. Mientras hay un perfil activo, ambos eliminan solo las de ese perfil.

[touch]

## Táctil

Algunas tabletas también detectan los dedos. MockTab mantiene el toque desactivado de forma predeterminada; activa **Habilitar toque con el dedo** para usarlo. La respuesta varía según la app.

**Tocar para hacer clic** – Un toque breve sin movimiento apreciable envía un clic izquierdo.

**Clic derecho con dos dedos** – Un toque breve con dos dedos, separados el ancho de una yema, envía un clic derecho.

**Arrastrar con tres dedos** – Al apoyar tres dedos a la vez, el botón del ratón queda pulsado. Muévelos para arrastrar y levántalos para soltar.

**Velocidad del cursor** – Ajusta la velocidad del puntero al arrastrar con un solo dedo. Los valores más bajos permiten un control más fino; los más altos cubren más distancia con menos movimiento.

## Gestos

**Desplazamiento con dos dedos** – Desliza dos dedos en una dirección. Las apps suelen tratarlo como desplazamiento de trackpad.

**Pellizcar para hacer zoom** – Separa o junta dos dedos para hacer zoom.

**Girar** – Coloca dos dedos bien separados sobre la tableta y gíralos alrededor de su centro. Desplazar, hacer zoom y girar son lecturas distintas del mismo gesto con dos dedos, así que cada uno se activa o desactiva por separado.

**Invertir dirección** – On: el contenido se desplaza en sentido contrario al movimiento de los dedos, como una rueda de ratón clásica.

**Desplazamiento con inercia** – El desplazamiento con dos dedos continúa brevemente después de levantar los dedos, igual que la inercia de un trackpad.

## Área táctil

El área táctil funciona de forma independiente al área activa del lápiz. Arrastra los tiradores de la vista previa para recortar la superficie táctil disponible. La entrada de dedos fuera del rectángulo no tiene efecto. Las teclas modificadoras y de flecha funcionan como en el área activa.

**Restablecer a superficie completa** – Restablece el área táctil a toda la superficie compatible con tacto.

## Limitaciones

MockTab no admite Mission Control, Spaces, Launchpad ni App Exposé desde el tacto.

[display]

## Asignación de pantalla

La asignación de pantalla determina qué pantalla trata la tableta como activa.

**Pantalla principal** – Asigna la tableta a tu pantalla principal.

**Una sola pantalla** – Elige una pantalla por su nombre para asignarle solo a ella la tableta.

**Alternar entre pantallas** – Un botón alterna la tableta entre las pantallas que selecciones. Haz ⌘-clic en las pantallas del diagrama para elegirlas, o Mayúsculas-clic para seleccionar un rango.

**Distribuir en pantallas seleccionadas** – Asigna la tableta a las pantallas seleccionadas como una sola superficie.

**Todos** – Asigna la tableta a todas las pantallas como una sola superficie.

**Distribuir en pantallas** – Pulsa un botón con esta acción para distribuir el lápiz en las pantallas seleccionadas en Pantallas activas, y vuelve a pulsarlo para volver a tu ajuste habitual. Si no hay ninguna seleccionada, abarca todas las pantallas.

## Área de pantalla

Como el área activa, pero del lado de la pantalla: recorta la zona de la pantalla que el lápiz puede alcanzar.

**Seleccionar en pantalla…** – Arrastra la región directamente sobre tu escritorio, como con la herramienta de capturas de macOS.

**Usar pantalla completa** – Restablece el área a toda la pantalla.

[devices]

## Dispositivos conectados

El panel Dispositivos muestra todas las tabletas y lápices que MockTab ha detectado. Cada fila indica el nombre y el número de serie o ID del dispositivo. Una marca verde señala una tableta conectada.

Selecciona una tableta para ver sus lápices debajo. Cada tableta guarda sus propios ajustes para un lápiz.

Los dispositivos desconectados permanecen en la lista para que sus perfiles sigan disponibles para inspección o ajuste aunque estén desenchufados. Cuando un dispositivo de la lista vuelve a conectarse, MockTab aplica automáticamente su configuración guardada.

En una Intuos5 o Intuos Pro (2013) con el kit inalámbrico de Wacom, la fila **Batería** del panel Información establece cuánto tiempo puede estar la tableta sin usarse antes de entrar en reposo.

## Ventanas independientes

La ventana principal sigue al lápiz en uso. Para tener a la vista los ajustes de un lápiz, o comparar varios lado a lado, abre cada uno en su propia ventana.

**Mostrar ajustes** – Abre una ventana para un lápiz o un ratón. Elígelo en el menú **…**.

**Mostrar en una ventana nueva** – Abre otra ventana para una tableta.

Haz clic derecho en el nombre de un dispositivo para mostrar sus ajustes por separado.

## Detección de conflictos

Si otro controlador de tabletas, como el controlador oficial de Wacom, se ejecuta al mismo tiempo, MockTab intenta detectarlo y muestra una advertencia en la fila **Conflictos** del panel Información.

[profiles]

## Perfiles

Un perfil tiene sus propias versiones de la configuración de la tableta: área activa, curva de presión, asignaciones de botones y asignación de pantalla. Un perfil nuevo sigue los ajustes de la tableta y solo guarda lo que cambies mientras está activo. Al cambiar de perfil, sus ajustes se aplican de inmediato. La orientación, la calibración, el desplazamiento del puntero y los controles de imagen de una pantalla con lápiz pertenecen a la tableta, así que todos los perfiles los comparten.

## Crear y renombrar

Haz clic en **Crear perfil** para empezar un perfil nuevo. Haz doble clic en el nombre de un perfil para cambiarlo, o clic derecho en un perfil para ver más opciones. Mantén **⌥** al abrir ese menú para eliminar todos los perfiles de esta tableta; **⌘Z** los recupera.

## Excepciones de app en los perfiles

Cada perfil guarda sus propias excepciones de app. Las creadas sin perfil siguen aplicándose, pero las del perfil activo tienen prioridad.

## Exportar e importar

Arrastra el recuadro JSON al Finder para exportar una configuración: los ajustes, perfiles, excepciones de app y lápices de todas las tabletas, incluidos números de serie y nombres de apps. Arrastra un archivo al recuadro para importarlo y elige qué tabletas incorporar; **⌘Z** deshace la importación. El menú Perfiles hace lo mismo. Haz ⌥-clic en la casilla de una tableta para marcarlas o desmarcarlas todas.

[scratchpad]

## Área de prueba

Un lienzo de prueba para comprobar que el lápiz registra presión y movimiento. MockTab no guarda los trazos.

[info]

## Entrada en vivo

El panel Información muestra lo que informa la tableta. Los indicadores representan la posición, la presión, la inclinación, la rotación, la altura de proximidad y la actividad táctil.

## Recopilar datos del dispositivo

**Recopilar datos del dispositivo** graba lo que la tableta envía mientras la usas. El resultado es un único archivo ZIP que puedes adjuntar a una solicitud en GitHub o enviar por correo electrónico para añadir o mejorar la compatibilidad con un dispositivo.

## Actualizaciones

**Buscar ahora** pregunta a mocktab.org si hay una versión más reciente, y **Buscar automáticamente** lo hace cada semana. Nada más se conecta a internet.

Una flecha hacia abajo en los iconos de la barra de menús y del Dock indica que hay una actualización. Un signo de exclamación en el icono del Dock indica batería baja o que falta un permiso. **Instalar al salir** la instala cuando sales de MockTab, e **Instalar y volver a abrir** la instala ahora.

Mantén **⌥** para cambiar **Buscar ahora** a **Buscar versión preliminar**, que busca una versión de prueba más reciente. Las versiones preliminares pueden estar incompletas. El comando **Buscar actualizaciones…** del menú cambia igual.

## Dock e inicio de sesión

**Icono del Dock** – Oculta MockTab del Dock. El icono de la barra de menús se mantiene.

**Abrir al iniciar sesión** – Abre MockTab automáticamente al iniciar sesión.

**Permitir…** abre Ajustes del Sistema para un permiso que falta.

[website]

## mocktab.org

El sitio web [mocktab.org](https://mocktab.org) ofrece documentación, notas de versión y la lista completa del hardware compatible.

## GitHub

Los informes de errores y las preguntas van a [github.com/Cyzor/tablet-driver/issues](https://github.com/Cyzor/tablet-driver/issues).

## Agradecimientos

MockTab se apoya en trabajo de código abierto. [OpenTabletDriver](https://opentabletdriver.net/) aporta configuraciones de tabletas de muchas marcas. [Linux Wacom Project](https://linuxwacom.github.io/) aporta las dimensiones y la disposición de controles de Wacom a través de libwacom, y documenta los formatos de datos de Wacom con su controlador input-wacom, incluido también en el kernel de Linux, y su colección wacom-hid-descriptors.

## Licencia

MockTab es software libre bajo la [Licencia Pública General de GNU, versión 3 o posterior](https://www.gnu.org/licenses/gpl-3.0.html). Su código fuente está en [github.com/Cyzor/tablet-driver](https://github.com/Cyzor/tablet-driver). TabletKit, la biblioteca con la que MockTab lee las tabletas, usa la [Mozilla Public License 2.0](https://mozilla.org/MPL/2.0/), salvo su lista de tabletas procedente de OpenTabletDriver, que usa la [Licencia Pública General Reducida de GNU, versión 3 o posterior](https://www.gnu.org/licenses/lgpl-3.0.html).

Los dibujos de tabletas usan disposiciones de controles de libwacom:

Copyright © 2011 Red Hat, Inc.

Permission to use, copy, modify, distribute, and sell this software and its documentation for any purpose is hereby granted without fee, provided that the above copyright notice appear in all copies and that both that copyright notice and this permission notice appear in supporting documentation, and that the name of Red Hat not be used in advertising or publicity pertaining to distribution of the software without specific, written prior permission.  Red Hat makes no representations about the suitability of this software for any purpose.  It is provided "as is" without express or implied warranty.

THE AUTHORS DISCLAIM ALL WARRANTIES WITH REGARD TO THIS SOFTWARE, INCLUDING ALL IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS, IN NO EVENT SHALL THE AUTHORS BE LIABLE FOR ANY SPECIAL, INDIRECT OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
