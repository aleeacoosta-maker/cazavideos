# Cazavídeos

**Pega el enlace y caza el vídeo.** Un descargador para Windows y Mac que guarda vídeos en mp4, varios a la vez, desde **ok.ru, Yandex, YouTube, TikTok, Twitch y Archive.org**. La versión de Windows está hecha en PowerShell con Windows Forms y la de Mac, en Python. Las dos usan [yt-dlp](https://github.com/yt-dlp/yt-dlp) para descargar.

![Página de inicio con una descarga en marcha y otra terminada](capturas/v9.png)

## Qué hace

- Pegas uno o varios enlaces, aunque sean de sitios distintos, y reconoce de dónde es cada uno.
- Eliges la calidad y la carpeta donde se guardan.
- Puedes pausar, reanudar, cancelar y reintentar cada descarga, o todas a la vez.
- Muestra el progreso, el tamaño, la velocidad y el tiempo que queda.
- Recuerda tus ajustes y enseña los últimos vídeos descargados.

## Cómo se ha hecho: las versiones

El programa ha pasado por nueve versiones. En **[CAMBIOS.md](CAMBIOS.md)** está qué cambió en cada una, con una captura, y en **[versiones-anteriores](versiones-anteriores)** está el código de todas las anteriores.

## Instalación en Mac

Los pasos están en **[macos](macos)**. Es para los Mac con chip de Apple y macOS 15 o posterior.

> En pruebas: esta versión es nueva y todavía se está probando en Mac.

## Instalación en Windows

Necesitas Windows 10 u 11. Los programas que usa no están aquí porque pesan demasiado: hay que descargarlos aparte.

1. Descarga este repositorio (**Code → Download ZIP**) y descomprímelo.
2. Copia estos archivos en la misma carpeta que `Descargador.ps1`:

   | Archivo | Para qué sirve | Dónde está |
   |---|---|---|
   | `yt-dlp.exe` | Descarga los vídeos. Hace falta siempre. | [yt-dlp](https://github.com/yt-dlp/yt-dlp/releases/latest) |
   | `ffmpeg.exe` y `ffprobe.exe` | Unen la imagen y el sonido. Hacen falta para YouTube y Twitch. | [FFmpeg](https://github.com/yt-dlp/FFmpeg-Builds/releases/latest) |
   | `deno.exe` | Ejecuta el código que exige YouTube. | [Deno](https://github.com/denoland/deno/releases/latest) |

3. Haz doble clic en `Descargador.bat`.

## Qué enlaces valen

| Sitio | Enlaces |
|---|---|
| ok.ru | Vídeos |
| Yandex | Buscador de vídeos, Dzen y Yandex Disk |
| YouTube | Vídeos, Shorts y directos |
| TikTok | Vídeos, también los enlaces cortos de "Compartir" |
| Twitch | Clips y directos ya guardados |
| Archive.org | La página de un vídeo. Si tiene varios, baja el primero |

## Límites

- La lista de descargas no se guarda al cerrar el programa. Lo que quede a medias se queda en la carpeta en un archivo `.part`.
- Si una web cambia por dentro, puede dejar de funcionar hasta que se actualice `yt-dlp.exe`.

## Uso responsable

Descarga solo vídeos tuyos, con licencia libre o que tengas permiso para guardar, y respeta las condiciones de cada web. El vídeo de las capturas es *Big Buck Bunny*, de la Blender Foundation, con licencia Creative Commons.
