#!/usr/bin/env python3
"""Prueba Cazavídeos de principio a fin en un Mac: abre la ventana, descarga un vídeo libre,
lo pausa, lo reanuda y comprueba el resultado. Uso: python3 probar.py CARPETA_DE_CAPTURAS
"""
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

capturas = Path(sys.argv[1] if len(sys.argv) > 1 else 'capturas-mac').resolve()
capturas.mkdir(parents=True, exist_ok=True)
temporal = tempfile.TemporaryDirectory()
os.environ['CAZAVIDEOS_AJUSTES'] = str(Path(temporal.name) / 'ajustes.json')
bajadas = Path(temporal.name) / 'videos'
bajadas.mkdir()

import tkinter as tk  # noqa: E402

import cazavideos  # noqa: E402
import nucleo  # noqa: E402

ARCHIVE = 'https://archive.org/details/BigBuckBunny_124'
OTRO = 'https://archive.org/details/ElephantsDream'
YOUTUBE = 'https://www.youtube.com/watch?v=aqz-KE-bpKQ'
fallos = []
raiz = tk.Tk()
raiz.report_callback_exception = lambda *e: fallos.append(f'error interno: {e[1]!r}')
v = cazavideos.Ventana(raiz)


def esperar(segundos, hasta=lambda: False):
    fin = time.time() + segundos
    while time.time() < fin and not hasta():
        raiz.update()
        time.sleep(0.01)
    return hasta()


def ver(que, bien, detalle=''):
    print('bien ' if bien else 'MAL  ', que, detalle, flush=True)
    if not bien:
        fallos.append(que)


def captura(nombre):
    """Solo la ventana, con su barra de título."""
    esperar(0.7)
    zona = f'{raiz.winfo_rootx()},{raiz.winfo_rooty() - 28},{raiz.winfo_width()},{raiz.winfo_height() + 28}'
    p = subprocess.Popen(['screencapture', '-x', '-R', zona, str(capturas / f'{nombre}.png')])
    esperar(15, lambda: p.poll() is not None)


def no_caben():
    """Lo que sale cortado, para no tener que verlo en las capturas."""
    raiz.update()
    cajas = [*v.de_carpeta, v.calidad, v.a_la_vez, *(b for b in v.botones.values() if b.winfo_manager())]
    mal = [b.cget('text') if b.winfo_class() == 'TButton' else 'lista' for b in cajas if b.winfo_width() < b.winfo_reqwidth()]
    if v.cuadro_carpeta.winfo_width() < 150:
        mal.append('carpeta')
    if v.lista.winfo_ismapped() and sum(v.lista.column(c, 'width') for c in ('#0', *v.lista['columns'])) > v.lista.winfo_width():
        mal.append('columnas')
    return mal


print('Python', sys.version.split()[0], '| Tk', raiz.tk.call('info', 'patchlevel'), '|', raiz.tk.call('tk', 'windowingsystem'))
raiz.lift()
raiz.focus_force()
for n in ('yt-dlp', 'ffmpeg', 'deno'):
    ver(f'encuentra {n}', nucleo.herramienta(n), nucleo.herramienta(n))
v.carpeta.set(str(bajadas))
v.mirar_ultimos()
raiz.geometry('1000x660+0+30')
captura('1-inicio')
ver('en la ventana más pequeña cabe todo', not no_caben(), no_caben())

v.poner_texto(YOUTUBE + ARCHIVE)
esperar(0.5)
ver('separa y reconoce los enlaces', v.pista['text'] == '2 enlaces: 1 de YouTube y 1 de Archive.org.', v.pista['text'])
v.poner_texto(f'{ARCHIVE}\n{OTRO}')
v.calidad.set('Hasta 720p')
v.descargar()
ar, otro = v.cola.descargas
for d in (ar, otro):
    d.mas += ['--limit-rate', '6M']  # Sin límite acabarían antes de poder pausarlas.
ver('bajan dos a la vez', esperar(60, lambda: ar.progreso > 3 and otro.progreso > 3), f'{ar.progreso:.0f} % y {otro.progreso:.0f} %')
captura('2-bajando')
ver('con la lista también cabe todo', not no_caben(), no_caben())
v.cola.hacer('Pausar', [ar])
ver('pausa', esperar(10, lambda: ar.estado in ('En pausa', 'Listo')), f'{ar.estado} {ar.progreso:.0f} %')
if ar.estado == 'En pausa':
    antes = ar.progreso
    captura('3-pausa')
    ver('deja lo bajado en un .part', any(bajadas.glob('*.part')))
    ar.progreso = 0
    v.cola.hacer('Reanudar', [ar])
    esperar(40, lambda: ar.progreso > 0)
    ver('sigue donde iba', ar.progreso >= antes - 2, f'{antes:.0f} -> {ar.progreso:.0f} %')
ver('termina', esperar(240, lambda: ar.estado in nucleo.ACABADAS) and ar.estado == 'Listo', f'{ar.estado} {ar.tamano} {ar.motivo}')
if ar.archivo:
    r = subprocess.run([nucleo.herramienta('ffprobe'), '-v', 'error', '-show_entries', 'stream=codec_name:format=duration',
                        '-of', 'csv=p=0', ar.archivo], capture_output=True, text=True, check=False)
    ver('el vídeo se lee bien', r.returncode == 0 and 'h264' in r.stdout, r.stdout.replace('\n', ' ') + r.stderr)
ver('termina el otro', esperar(120, lambda: otro.estado in nucleo.ACABADAS) and otro.estado == 'Listo', f'{otro.estado} {otro.tamano} {otro.motivo}')
captura('4-final')
v.poner_texto(YOUTUBE)
v.descargar()
yt = v.cola.descargas[-1]
esperar(120, lambda: yt.estado in nucleo.ACABADAS)
# YouTube suele rechazar a los ordenadores de los centros de datos: se anota, pero no cuenta como fallo.
print('YouTube:', yt.estado, yt.calidad, yt.tamano, yt.motivo[:160])

proc = None
v.poner_texto(ARCHIVE)
v.cola.quitar()
v.descargar()
if esperar(40, lambda: v.cola.descargas and v.cola.descargas[0].proc):
    proc = v.cola.descargas[0].proc
cazavideos.messagebox.askyesno = lambda *a, **k: True
v.cerrar()
ver('al cerrar no deja descargas abiertas', proc is None or proc.wait(10) is not None)
print('\nFallos:', fallos or 'ninguno')
sys.exit(bool(fallos))
