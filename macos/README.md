# Cazavídeos para macOS

Hace lo mismo que la versión de Windows y con los mismos sitios. Está hecha en Python porque la de Windows usa ventanas que no existen en un Mac.

## Instalación

Necesitas un Mac con chip de Apple (M1 o posterior), macOS 15 o posterior y [Homebrew](https://brew.sh).

1. Descarga este repositorio (**Code → Download ZIP**) y descomprímelo.
2. Abre la aplicación **Terminal**, escribe `bash` y un espacio, arrastra a la ventana el archivo `instalar.sh` de esta carpeta y pulsa Intro.
3. Cuando acabe, abre **Cazavídeos** desde la carpeta Aplicaciones de tu usuario, o búscalo con Spotlight.

El instalador baja con Homebrew yt-dlp, ffmpeg, deno y Python, y crea la aplicación en tu Mac. Para actualizar, repite los pasos. Para quitarla, tira Cazavídeos a la papelera.

## Diferencias con la de Windows

- Los enlaces se pegan, pero no se pueden arrastrar desde el navegador.
- El progreso sale en el título de la ventana, no en el icono del Dock.

## Archivos

| Archivo | Qué es |
|---|---|
| `cazavideos.py` | La ventana |
| `nucleo.py` | Los enlaces, las calidades y la cola de descargas |
| `instalar.sh` | El instalador |
| `probar.py` | La prueba automática, que se pasa en un Mac de GitHub |
