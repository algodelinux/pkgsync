# pkgsync: menos tareas repetitivas, más control sobre tus equipos

**Subtítulo:** Una forma sencilla de mantener el software de varios equipos alineado con las necesidades de cada centro.

---

¿Cuántas veces has tenido que revisar equipo por equipo qué paquetes faltan, cuáles sobran y cuáles deberían actualizarse?

Cuando la lista de máquinas crece, repetir estas comprobaciones a mano deja de ser una tarea menor. Ahí es donde **pkgsync** puede ayudarnos: una herramienta de código abierto que sincroniza paquetes a partir de unas reglas claras y deja que la automatización haga la parte repetitiva.

## Tres listas para decir qué esperamos de cada equipo

La idea es tan práctica como potente. pkgsync trabaja con tres tipos de listas:

- **musthave:** paquetes que deben estar instalados.
- **mayhave:** paquetes que pueden permanecer instalados.
- **maynothave:** paquetes que no deben estar instalados.

Si un paquete aparece en `musthave` y también en `maynothave`, gana esta última: **la prohibición tiene prioridad**. Así, las reglas importantes no se pierden entre varias listas.

## Administración compartida, sin complicar el día a día

pkgsync combina los archivos de `/etc/pkgsync/` con las listas `.ies` y los fragmentos de los directorios `.d/`.

Esto permite repartir responsabilidades: la administración de sistemas puede mantener una base común y cada centro puede añadir sus propias necesidades. El resultado es una referencia unificada, en lugar de revisar una configuración distinta en cada máquina.

## Automatizar no significa perder el control

Desde **pkgsync 3.29**, la configuración distribuida en `/etc/default/pkgsync` establece estos valores:

```bash
ENABLE="no"
LAUNCH_SINC_PUPPET="no"
LAUNCHPAD_GETKEYS_PROXY=""
```

La ejecución automática está desactivada, no se lanza `sinc_puppet` y no se utiliza proxy. Para activar la ejecución desatendida, cambia `ENABLE` a `"yes"`; para una ejecución manual puntual puedes usar `pkgsync --force`.

Antes de aplicar cambios podemos lanzar:

```bash
pkgsync --simulate
```

La simulación muestra qué paquetes se instalarían, desinstalarían o actualizarían. Es una parada útil para revisar el resultado antes de actuar.

Durante la sincronización, pkgsync también puede inhibir el apagado o la suspensión del equipo cuando `systemd-inhibit` está disponible. Una pequeña protección para evitar que una tarea a medias interrumpa el trabajo.

## Scripts adicionales para facilitar la administración

Además de sincronizar paquetes, pkgsync ofrece una serie de scripts adicionales que permiten administrar más fácilmente un equipo. Estas herramientas facilitan tareas como gestionar repositorios y sus claves, crear y restaurar copias de seguridad de los repositorios APT, limpiar paquetes y administrar kernels.

## ¿Dónde encaja mejor?

Especialmente en entornos con varios equipos Debian o Ubuntu que necesitan mantener una base común: aulas, centros educativos, laboratorios o pequeñas infraestructuras con administración compartida.

No se trata de cambiar por cambiar. Se trata de **definir qué debe estar, qué se permite y qué debe evitarse**, y después dejar que la herramienta ayude a mantenerlo.

¿Te gustaría probarlo? El proyecto, su documentación y el código están disponibles en:

👉 https://github.com/algodelinux/pkgsync

**¿Qué lista usarías primero en tu entorno: `musthave`, `mayhave` o `maynothave`? Te leo en los comentarios.**

#Linux #Debian #Ubuntu #SysAdmin #CódigoAbierto

---

## Notas de publicación (no forman parte del artículo)

- **Formato:** texto preparado para una publicación en red; si se publica como artículo largo, conservar el título, el subtítulo y los encabezados.
- **Imagen recomendada:** `pkgsync-infografia.png`, en formato vertical 1200 × 1810 px, legible en móvil.
- **Publicación:** copiar el texto desde el gancho inicial hasta los hashtags; adjuntar la infografía y añadir el enlace al repositorio en el cuerpo o en el primer comentario, según la estrategia de alcance elegida.
- **Accesibilidad:** incluir como texto alternativo: «Infografía de pkgsync 3.29: tres listas de paquetes, combinación de configuraciones, sincronización y valores por defecto en Debian y Ubuntu».
- **Recomendación:** responder a los primeros comentarios y fijar una pregunta concreta para favorecer conversación, sin convertir la publicación en una lista excesiva de etiquetas.
