"""Cazavídeos para macOS: la parte que no se ve.

Reconoce los enlaces, elige la calidad y lleva la cola de descargas. Hace lo mismo que
Descargador.ps1, el programa para Windows. La ventana está en cazavideos.py.

Cada enlace es una Descarga. Cola.paso(), que la ventana llama varias veces por segundo,
lee lo que escribe cada yt-dlp y, cuando queda un hueco libre, arranca la siguiente.
Pausar cierra yt-dlp y deja lo bajado en un archivo .part; al reanudar se abre otra vez
con lo mismo y sigue desde ahí.
"""
import json
import os
import queue
import re
import shutil
import signal
import subprocess
import sys
import threading
import urllib.error
import urllib.request
from collections import namedtuple
from pathlib import Path
from urllib.parse import quote, urlsplit

ES_MAC = sys.platform == 'darwin'
ES_WINDOWS = os.name == 'nt'  # Solo para probar el programa en Windows.

# --- Enlaces de cada sitio ---
# Cada función devuelve un Enlace, o None si no es de ese sitio. "clave" identifica el
# vídeo, para no bajarlo dos veces a la vez. "id" solo lo llevan los enlaces del buscador
# de Yandex, que hay que resolver antes.

Enlace = namedtuple('Enlace', 'url clave id')
Uri = namedtuple('Uri', 'host ruta consulta completa')


def _uri(texto):
    texto = texto.strip()
    if not texto or re.search(r'[\s"]', texto):
        return None
    if not re.match(r'[a-z][a-z0-9+.-]*://', texto, re.I):
        texto = 'https://' + texto
    try:
        u = urlsplit(texto)
        host, puerto = (u.hostname or '').lower(), u.port
    except ValueError:
        return None
    if u.scheme.lower() not in ('http', 'https') or not host:
        return None
    ruta = quote(u.path or '/', safe="/%:@!$&'()*+,;=~-._")
    consulta = '?' + quote(u.query, safe="/%:@!$&'()*+,;=~-._?") if u.query else ''
    ancla = '#' + quote(u.fragment, safe="/%:@!$&'()*+,;=~-._?") if u.fragment else ''
    sitio = f'{host}:{puerto}' if puerto and puerto not in (80, 443) else host
    return Uri(host, ruta, consulta, f'{u.scheme.lower()}://{sitio}{ruta}{consulta}{ancla}')


def _busca(patron, texto):
    return re.search(patron, texto, re.I)


def enlace_ok(texto):
    u = _uri(texto)
    if not u or not _busca(r'^((www|m|mobile)\.)?(ok|odnoklassniki)\.ru$', u.host):
        return None
    m = _busca(r'/(?:video(?:embed)?|live)/([\d-]+)', u.ruta)
    return Enlace(u.completa, 'ok:' + (m[1] if m else u.completa.split('?')[0]), None)


def enlace_yandex(texto):
    u = _uri(texto)
    if not u:
        return None
    sitio = re.sub(r'^(www|m)\.', '', u.host)
    paises = r'(ru|com|by|kz|uz|com\.tr)'
    if _busca(rf'^(yandex\.{paises}|ya\.ru)$', sitio) and u.ruta.lower().startswith('/video/'):
        todo = u.ruta + u.consulta
        m = _busca(r'/preview/(\d+)', todo) or _busca(r'[?&]filmId=(\d+)', todo)
        return Enlace(f'https://yandex.ru/video/preview/{m[1]}', f'yandex:{m[1]}', m[1]) if m else None
    es_dzen = sitio in ('dzen.ru', 'zen.yandex.ru')
    es_disk = _busca(rf'^(yadi\.sk|disk\.yandex\.{paises})$', sitio) and _busca(r'^/(i/|d/|public)', u.ruta)
    if not (es_dzen or es_disk):
        return None
    # Lo que va tras "?" no cambia el vídeo, salvo en /public?hash=... de Disk.
    clave = u.completa if _busca(r'[?&]hash=', u.completa) else u.completa.split('?')[0]
    return Enlace(u.completa, f'yandex:{clave}', None)


def enlace_youtube(texto):
    # Acepta watch?v=, youtu.be, /shorts/, /live/ y /embed/, sin listas de reproducción.
    u = _uri(texto)
    if not u:
        return None
    sitio = re.sub(r'^(www|m|music)\.', '', u.host)
    id_ = ''
    if sitio == 'youtu.be':
        id_ = u.ruta.strip('/')
    elif sitio in ('youtube.com', 'youtube-nocookie.com'):
        m = _busca(r'[?&]v=([^&#]+)', u.consulta) if u.ruta.lower() == '/watch' else None
        n = _busca(r'^/(shorts|live|embed|v)/([^/?#]+)', u.ruta)
        id_ = m[1] if m else n[2] if n else ''
    if not re.fullmatch(r'[A-Za-z0-9_-]{11}', id_):
        return None
    return Enlace(f'https://www.youtube.com/watch?v={id_}', f'youtube:{id_}', None)


def enlace_tiktok(texto):
    # Vídeos sueltos y enlaces cortos de "compartir" (vm.tiktok.com, vt.tiktok.com, /t/).
    u = _uri(texto)
    if not u or not _busca(r'^((www|m|vm|vt)\.)?tiktok\.com$', u.host):
        return None
    m = _busca(r'^/(?:@([\w.-]*)/video|v|embed(?:/v2)?)/(\d+)', u.ruta)
    if m:
        return Enlace(f"https://www.tiktok.com/@{m[1] or ''}/video/{m[2]}", f'tiktok:{m[2]}', None)
    m = _busca(r'^/t/(\w+)/?$', u.ruta)
    if not m and _busca(r'^v[mt]\.', u.host):
        m = _busca(r'^/(\w+)/?$', u.ruta)
    return Enlace(f'https://{u.host}{u.ruta}', f'tiktok:{m[1]}', None) if m else None


def enlace_twitch(texto):
    # Clips y directos ya guardados. Un canal en directo no: su descarga no acabaría nunca.
    u = _uri(texto)
    if not u or not _busca(r'^((www|m|go|clips)\.)?twitch\.tv$', u.host):
        return None
    if u.host == 'clips.twitch.tv':
        m = _busca(r'[?&]clip=([\w-]+)', u.consulta) if u.ruta.lower() == '/embed' else _busca(r'^/([\w-]+)/?$', u.ruta)
        if m and m[1].lower() == 'embed':
            m = None
    else:
        m = _busca(r'^/[^/]+/clip/([\w-]+)', u.ruta)
    if m:
        return Enlace(f'https://clips.twitch.tv/{m[1]}', f'twitch:{m[1]}', None)
    m = _busca(r'^/(?:videos|[^/]+/(?:v|video))/(\d+)', u.ruta)
    return Enlace(f'https://www.twitch.tv/videos/{m[1]}', f'twitch:v{m[1]}', None) if m else None


def enlace_archive(texto):
    # La página de una obra (/details/obra) o uno de sus archivos (/details/obra/archivo).
    u = _uri(texto)
    if not u or not _busca(r'^(www\.)?archive\.org$', u.host):
        return None
    m = _busca(r'^/(?:details|embed|download)/([^/]+)(/.+)?$', u.ruta)
    if not m:
        return None
    obra = m[1] + (m[2] or '').rstrip('/')
    return Enlace(f'https://archive.org/details/{obra}', f'archive:{obra}', None)


Sitio = namedtuple('Sitio', 'nombre detalle reconocer necesita color')
SITIOS = {s.nombre: s for s in (
    Sitio('ok.ru', 'Vídeos de ok.ru', enlace_ok, ('yt-dlp',), '#EE8208'),
    Sitio('Yandex', 'Buscador de vídeos, Dzen y Disk', enlace_yandex, ('yt-dlp',), '#FFCC00'),
    Sitio('YouTube', 'Vídeos, Shorts y directos', enlace_youtube, ('yt-dlp', 'deno', 'ffmpeg'), '#CC0000'),
    Sitio('TikTok', 'Vídeos cortos', enlace_tiktok, ('yt-dlp',), '#22D3EE'),
    Sitio('Twitch', 'Clips y directos ya guardados', enlace_twitch, ('yt-dlp', 'ffmpeg'), '#9146FF'),
    Sitio('Archive.org', 'Cine antiguo y vídeos libres', enlace_archive, ('yt-dlp',), '#4ADE80'),
)}


def separar_pegados(texto):
    # Al pegar un enlace detrás de otro quedan juntos: cada uno pasa a su línea. Tras un
    # "=" no se separa, porque ahí la dirección forma parte del enlace.
    return re.sub(r'(?<=[^\s=])(?=https?://)', '\n', texto)


def reconocer(texto, solo=None):
    """Separa el texto en [(sitio, enlace)] y en lo que parece un enlace y no se reconoce.

    Las palabras sueltas se ignoran: al compartir, muchas webs copian también el título.
    """
    buenos, raros = [], []
    for t in texto.split():
        for s in ([solo] if solo else SITIOS.values()):
            e = s.reconocer(t)
            if e:
                buenos.append((s, e))
                break
        else:
            if re.search(r'^(https?://|www\.)|^[\w-]+(\.[\w-]+)+/', t, re.I):
                raros.append(t)
    return buenos, raros


# --- Calidad y argumentos de yt-dlp ---

CALIDADES = {'La mejor': 0, 'Hasta 1080p': 1080, 'Hasta 720p': 720, 'Hasta 480p': 480, 'Hasta 360p': 360}
# Nombres que da ok.ru a sus calidades.
ALTURAS_OK = {'ultra': 2160, 'quad': 1440, 'full': 1080, 'hd': 720, 'sd': 480, 'low': 360, 'lowest': 240, 'mobile': 144}


def nombre_calidad(ancho, alto, formato):
    # Un vídeo vertical de 1080x1920 y uno panorámico de 1920x800 también son "1080p".
    if ancho.isdigit() and alto.isdigit():
        corto, largo = sorted((int(ancho), int(alto)))
        return f'{max(corto, round(largo * 9 / 16))}p'
    if alto.isdigit():
        return f'{alto}p'
    if formato in ALTURAS_OK:
        return f'{ALTURAS_OK[formato]}p'
    m = re.match(r'(\d{3,4})(p|$)', formato)
    return f'{m[1]}p' if m else ''


def formato_de(sitio, alto):
    # Aquí la calidad la decide el orden de argumentos_sitio.
    if sitio in ('TikTok', 'Twitch', 'Archive.org'):
        return 'b[ext=mp4]/b'
    if sitio == 'YouTube':
        # YouTube da imagen y sonido por separado y ffmpeg los une. Se prefiere
        # H.264 + AAC (avc1 + m4a), que abre cualquier reproductor.
        if not alto:
            return 'bv*[vcodec^=avc1]+ba[ext=m4a]/b[ext=mp4]/bv*+ba/b'
        h = f'[height<={alto}]'
        return f'bv*[vcodec^=avc1]{h}+ba[ext=m4a]/b[ext=mp4]{h}/bv*{h}+ba/b{h}/b'
    # ok.ru da cada calidad como un mp4 completo con nombre propio, y muchos vídeos del
    # buscador de Yandex están en ok.ru. Las demás webs dan la altura.
    validos = '/'.join(n for n, a in ALTURAS_OK.items() if not alto or a <= alto)
    if not alto:
        return validos + '/b[ext=mp4]/b'
    return validos + f'/b[ext=mp4][height<={alto}]/b[ext=mp4][height<=?{alto}]'


def argumentos_sitio(sitio, alto):
    if sitio not in ('TikTok', 'Twitch', 'Archive.org'):
        return []
    # "res" es el lado corto, así que vale también para vídeos verticales.
    mas = ['-S', 'vcodec:h264,res' + (f':{alto}' if alto else '')]
    # Una página de Archive.org puede tener decenas de vídeos: se baja solo el primero.
    if sitio == 'Archive.org':
        mas += ['--playlist-items', '1', '--print', 'before_dl:VARIOS|%(playlist_count)s']
    return mas


def argumentos(url, carpeta, formato, mas=(), elegido=''):
    # La calidad va en el nombre para no reanudar una descarga con otra calidad.
    # Al reanudar se pide lo mismo que la primera vez. YouTube no ofrece siempre los mismos
    # sonidos: con otro cambiaría el nombre y la imagen empezaría de cero. El nombre solo
    # se fija si van aparte, porque ahí cada parte lleva además su formato (.f298.mp4).
    calidad = '%(format_id)s'
    if '+' in elegido:
        calidad = elegido
        formato = f"{elegido}/{elegido.split('+')[0]}+ba[ext=m4a]/{formato}"
    elif elegido:
        formato = f'{elegido}/{formato}'
    extra = []
    if herramienta('ffmpeg'):
        extra += ['--ffmpeg-location', herramienta('ffmpeg'), '--merge-output-format', 'mp4']
    if herramienta('deno'):
        extra += ['--js-runtimes', 'deno:' + herramienta('deno')]
    return [
        '--ignore-config', '--no-playlist', '--newline', '--progress',
        # Nombres que valen también en Windows, por si los vídeos se pasan en un USB.
        '--windows-filenames', '--encoding', 'utf-8', *extra, *mas,
        '-f', formato, '-P', str(carpeta),
        '-o', f'%(title).150B [%(id).60B-{calidad}].%(ext)s',
        '--progress-template',
        'download:PROG|%(progress._percent_str)s|%(progress.speed)s|%(progress._eta_str)s|%(info.vcodec)s'
        '|%(progress.total_bytes)s|%(progress.total_bytes_estimate)s',
        '--print', 'before_dl:TITULO|%(title)s',
        '--print', 'before_dl:CALIDAD|%(width)s|%(height)s|%(format_id)s',
        '--print', 'after_move:ARCHIVO|%(filepath)s',
        '--', url,
    ]


# --- Programas que usa ---

# Un programa abierto desde el Finder no recibe el PATH de la terminal, así que se mira
# en las carpetas de Homebrew: la primera es la de los Mac con chip de Apple.
CARPETAS = [p for p in os.environ.get('CAZAVIDEOS_PROGRAMAS', '').split(os.pathsep) if p]
CARPETAS += ['/opt/homebrew/bin', '/usr/local/bin'] if not ES_WINDOWS else []
RUTA = os.pathsep.join(CARPETAS + [os.environ.get('PATH', '')])


def herramienta(nombre):
    return shutil.which(nombre, path=RUTA)


def faltan(sitio):
    return [n for n in sitio.necesita if not herramienta(n)]


# --- Ajustes que se recuerdan entre usos ---

if os.environ.get('CAZAVIDEOS_AJUSTES'):
    RUTA_AJUSTES = Path(os.environ['CAZAVIDEOS_AJUSTES'])
elif ES_MAC:
    RUTA_AJUSTES = Path.home() / 'Library/Application Support/Cazavideos/ajustes.json'
else:
    RUTA_AJUSTES = Path.home() / '.cazavideos.json'


def leer_ajustes():
    videos = Path.home() / ('Movies' if ES_MAC else 'Videos')
    a = {'carpeta': str(videos if videos.is_dir() else Path.home()), 'calidad': 'La mejor', 'a_la_vez': 2, 'ventana': ''}
    try:
        j = json.loads(RUTA_AJUSTES.read_text('utf-8'))
        # Cada valor se comprueba: un archivo tocado a mano no debe romper el programa.
        if isinstance(j.get('carpeta'), str) and os.path.isdir(j['carpeta']):
            a['carpeta'] = j['carpeta']
        if j.get('calidad') in CALIDADES:
            a['calidad'] = j['calidad']
        if j.get('a_la_vez') in (1, 2, 3, 4):
            a['a_la_vez'] = int(j['a_la_vez'])
        if re.fullmatch(r'\d{3,5}x\d{3,5}', str(j.get('ventana'))):
            a['ventana'] = j['ventana']
    except (OSError, ValueError, TypeError, AttributeError):
        pass
    return a


def guardar_ajustes(a):
    try:
        RUTA_AJUSTES.parent.mkdir(parents=True, exist_ok=True)
        RUTA_AJUSTES.write_text(json.dumps(a, ensure_ascii=False, indent=2), 'utf-8')
    except OSError:
        pass


# --- Textos ---

def texto_bytes(b):
    if b >= 1000 * 1024 ** 2:
        t = f'{b / 1024 ** 3:.1f} GB'
    elif b >= 100 * 1024:
        t = f'{b / 1024 ** 2:.1f} MB'
    else:
        t = f'{b / 1024:.0f} KB'
    return t.replace('.', ',')


def _numero(texto):
    try:
        return float(texto)
    except ValueError:
        return 0.0


def ultimos_videos(carpeta, cuantos=7):
    """Los bajados con este programa se reconocen porque su nombre acaba en "[id-calidad]"."""
    r = []
    try:
        with os.scandir(carpeta) as archivos:
            for f in archivos:
                if re.search(r'\[[^\[\]]+-[^\[\]]+\]\.(mp4|mkv|webm|m4v|mov)$', f.name, re.I) and f.is_file():
                    s = f.stat()
                    r.append((getattr(s, 'st_birthtime', s.st_mtime), s.st_size, f.path))
    except OSError:
        return []
    return sorted(r, reverse=True)[:cuantos]


# --- Descargas ---

class Descarga:
    def __init__(self, numero, sitio, enlace, carpeta, alto, clave):
        self.numero, self.sitio, self.url, self.id = numero, sitio.nombre, enlace.url, enlace.id
        self.carpeta, self.clave = carpeta, clave
        self.formato = formato_de(sitio.nombre, alto)
        self.mas = argumentos_sitio(sitio.nombre, alto)
        self.estado = 'En cola'
        self.fase = ''        # Lo que se ve mientras descarga: "Bajando vídeo", "Uniendo"...
        self.titulo = enlace.url
        self.calidad = self.tamano = self.velocidad = self.queda = self.motivo = ''
        self.progreso = 0.0
        self.archivo = self.destino = self.proc = self.busqueda = None
        self.parada = ''      # Estado en el que quedará al cerrarse, si se paró a propósito.
        self.elegido = ''     # Formato de la primera vez, para reanudar con el mismo.
        self.lineas = None
        self.abiertas = 0     # Salidas de yt-dlp que aún no se han acabado de leer.

    @property
    def texto_estado(self):
        return self.fase if self.estado == 'Descargando' and self.fase else self.estado


VIVAS = ('En cola', 'Buscando', 'Descargando')
ACABADAS = ('Listo', 'Error', 'Cancelado')


class Cola:
    def __init__(self, a_la_vez=2, registro=print, al_terminar=lambda listas, errores: None):
        self.descargas, self.lote = [], []
        self.a_la_vez, self.registro, self.al_terminar = a_la_vez, registro, al_terminar
        self.contador = 0

    def en(self, *estados):
        return [d for d in self.descargas if d.estado in estados]

    def anadir(self, sitio, enlace, carpeta, alto):
        """Pone un enlace en la cola. Devuelve None si ya estaba."""
        clave = f'{enlace.clave}|{carpeta}'
        if any(d.clave == clave for d in self.en(*VIVAS, 'En pausa')):
            self.registro(f'Ya está en la lista: {enlace.url}')
            return None
        self.contador += 1
        d = Descarga(self.contador, sitio, enlace, carpeta, alto, clave)
        self.descargas.append(d)
        self.lote.append(d)
        return d

    def _poner(self, d, estado):
        d.estado, d.fase, d.velocidad, d.queda = estado, '', '', ''
        if estado != 'Error':
            d.motivo = ''

    # Sobre qué descargas actúa un botón: las seleccionadas o, si no hay, toda la lista.
    def objetivo(self, accion, seleccion=()):
        lista = list(seleccion) or self.descargas
        if accion == 'Pausar':
            estados = VIVAS
        elif accion == 'Cancelar':
            estados = (*VIVAS, 'En pausa')
        elif seleccion:
            estados = ('En pausa', 'Error', 'Cancelado')
        else:
            # "Reanudar todo" no debe revivir las que se cancelaron a propósito.
            estados = ('En pausa',) if any(d.estado == 'En pausa' for d in lista) else ('Error',)
        return [d for d in lista if d.estado in estados]

    def hacer(self, accion, seleccion=()):
        for d in self.objetivo(accion, seleccion):
            if accion == 'Reanudar':
                if any(o.clave == d.clave for o in self.en(*VIVAS)):
                    continue
                if d not in self.lote:
                    self.lote.append(d)
                self._poner(d, 'En cola')
            else:
                self._parar(d, 'En pausa' if accion == 'Pausar' else 'Cancelado')

    def _parar(self, d, final):
        # En los dos casos lo bajado se queda en la carpeta.
        if d.estado == 'Descargando':
            d.parada = final
            cerrar_arbol(d.proc)
        else:
            d.busqueda = None
            self._poner(d, final)

    def quitar(self, seleccion=()):
        fuera = [d for d in (list(seleccion) or self.descargas) if d.estado in ACABADAS]
        self.descargas = [d for d in self.descargas if d not in fuera]

    def cerrar(self):
        for d in self.en('Descargando'):
            self._parar(d, 'Cancelado')

    def paso(self):
        for d in self.en('Buscando'):
            self._mirar_busqueda(d)
        for d in self.en('Descargando'):
            self._leer(d)
        huecos = self.a_la_vez - len(self.en('Buscando', 'Descargando'))
        for d in self.en('En cola')[:max(0, huecos)]:
            if d.id:
                # El buscador de Yandex solo enlaza vídeos de otras webs: su página dice en cuál está.
                self._poner(d, 'Buscando')
                d.busqueda = Busqueda(d.url, d.id)
            else:
                self._abrir(d, d.url)
        self._mirar_lote()

    def progreso_lote(self):
        """Progreso conjunto de lo que está en marcha, o None si no hay nada."""
        if not self.lote or not self.en(*VIVAS):
            return None
        return sum(100 if d.estado in ACABADAS else d.progreso for d in self.lote) / len(self.lote)

    def _mirar_lote(self):
        if not self.lote or self.en(*VIVAS):
            return
        listas = sum(d.estado == 'Listo' for d in self.lote)
        errores = sum(d.estado == 'Error' for d in self.lote)
        # Las que están en pausa siguen en el lote: se avisará de ellas cuando terminen.
        self.lote = [d for d in self.lote if d.estado == 'En pausa']
        if listas or errores:
            self.al_terminar(listas, errores)

    def _mirar_busqueda(self, d):
        b = d.busqueda
        if not b.acabada.is_set():
            return
        d.busqueda = None
        if not b.destino:
            self._poner(d, 'Error')
            d.motivo = b.motivo
            self.registro(f'[{d.numero}] {b.motivo}')
            return
        # Dos resultados del buscador pueden ser el mismo vídeo.
        igual = next((o for o in self.en('Descargando') if o.destino == b.destino and o.carpeta == d.carpeta), None)
        if igual:
            self._poner(d, 'Cancelado')
            self.registro(f'[{d.numero}] Es el mismo vídeo que el {igual.numero}.')
            return
        self.registro(f'[{d.numero}] Está alojado en {b.destino}')
        self._abrir(d, b.destino)

    def _abrir(self, d, url):
        d.destino, d.archivo, d.parada = url, None, ''
        opciones = {'creationflags': subprocess.CREATE_NO_WINDOW} if ES_WINDOWS else {'start_new_session': True}
        try:
            d.proc = subprocess.Popen(
                [herramienta('yt-dlp') or 'yt-dlp', *argumentos(url, d.carpeta, d.formato, d.mas, d.elegido)],
                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                encoding='utf-8', errors='replace', env={**os.environ, 'PATH': RUTA}, **opciones)
        except OSError as e:
            self._poner(d, 'Error')
            d.motivo = f'No se pudo abrir yt-dlp: {e}'
            self.registro(f'[{d.numero}] {d.motivo}')
            return
        d.lineas, d.abiertas = queue.Queue(), 2
        for salida in (d.proc.stdout, d.proc.stderr):
            threading.Thread(target=_copiar_lineas, args=(salida, d.lineas), daemon=True).start()
        self._poner(d, 'Descargando')

    def _leer(self, d):
        for _ in range(400):
            try:
                linea = d.lineas.get_nowait()
            except queue.Empty:
                break
            if linea is None:
                d.abiertas -= 1
            else:
                self._linea(d, linea.rstrip('\r\n'))
        if d.abiertas or d.proc.poll() is None:
            return
        codigo, d.proc = d.proc.returncode, None
        if codigo == 0 and d.archivo and os.path.isfile(d.archivo):
            d.progreso, d.tamano = 100.0, texto_bytes(os.path.getsize(d.archivo))
            self._poner(d, 'Listo')
            self.registro(f'[{d.numero}] Guardado ({d.tamano}): {d.archivo}')
        elif d.parada:
            self._poner(d, d.parada)
        else:
            self._poner(d, 'Error')
            self.registro(f'[{d.numero}] No se pudo descargar (código {codigo}).')

    def _linea(self, d, linea):
        tipo, _, resto = linea.partition('|')
        if tipo == 'PROG':
            p = resto.split('|')
            m = re.fullmatch(r'\s*([\d.]+)%', p[0])
            if not m or len(p) != 6:
                return
            # Si imagen y sonido van aparte, primero baja la imagen y luego el sonido;
            # al acabar el sonido, ffmpeg los une.
            d.progreso = float(m[1])
            sonido = p[3] == 'none'
            d.fase = 'Uniendo' if sonido and d.progreso >= 100 else 'Bajando sonido' if sonido else 'Bajando vídeo'
            v = _numero(p[1])
            d.velocidad = f'{texto_bytes(v)}/s' if v else ''
            d.queda = p[2].strip() if re.fullmatch(r'[\d:]+', p[2].strip()) else ''
            # El tamaño es el de la imagen; el sonido se suma al final. Si la web no lo
            # dice, yt-dlp lo calcula según avanza y lleva "~".
            if not sonido:
                if _numero(p[4]) > 0:
                    d.tamano = texto_bytes(_numero(p[4]))
                elif _numero(p[5]) > 0:
                    d.tamano = '~' + texto_bytes(_numero(p[5]))
        elif tipo == 'TITULO':
            d.titulo = resto
        elif tipo == 'CALIDAD' and resto.count('|') >= 2:
            ancho, alto, formato = resto.split('|', 2)
            d.calidad = nombre_calidad(ancho, alto, formato)
            if not d.elegido and re.fullmatch(r'[\w.+-]+', formato):
                d.elegido = formato
        elif tipo == 'VARIOS':
            if resto.isdigit() and int(resto) > 1:
                self.registro(f'[{d.numero}] Esa página tiene {resto} vídeos y se baja el primero. '
                              'Para otro, ábrelo en la página y copia su enlace.')
        elif tipo == 'ARCHIVO':
            d.archivo = resto
        elif linea.strip():
            if linea.startswith('ERROR'):
                d.motivo = linea
            self.registro(f'[{d.numero}] {linea}')


def _copiar_lineas(salida, cola):
    with salida:
        for linea in salida:
            cola.put(linea)
    cola.put(None)


def cerrar_arbol(proc):
    """Cierra yt-dlp y lo que haya abierto (ffmpeg, deno)."""
    if proc is None or proc.poll() is not None:
        return
    if ES_WINDOWS:
        subprocess.run(['taskkill', '/PID', str(proc.pid), '/T', '/F'], capture_output=True,
                       creationflags=subprocess.CREATE_NO_WINDOW, check=False)
        return
    try:
        # Se abrió con su propia sesión, así que el grupo es solo suyo.
        os.killpg(proc.pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        proc.kill()


# --- Buscador de Yandex ---

def destino_yandex(pagina, id_):
    # La página trae también vídeos relacionados: vale el reproductor que sigue a nuestro id.
    for m in re.finditer(r'"player":\{"embedUrl":"[^"]*","playerId":"[^"]*","videoUrl":"([^"]*)"', pagina):
        previos = re.findall(r'"videoId":"(\d+)', pagina[:m.start()])
        if not previos or previos[-1] != id_:
            continue
        try:
            url = json.loads(f'"{m[1]}"')
        except ValueError:
            continue
        if re.fullmatch(r'https?://[^\s"]+', url):
            return url
    return None


class Busqueda:
    """Mira en otro hilo en qué web está un vídeo del buscador de Yandex."""

    def __init__(self, url, id_):
        self.destino, self.motivo, self.acabada = None, 'No se pudo abrir la página de Yandex.', threading.Event()
        threading.Thread(target=self._buscar, args=(url, id_), daemon=True).start()

    def _buscar(self, url, id_):
        try:
            pedido = urllib.request.Request(url, headers={'User-Agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)'})
            with urllib.request.urlopen(pedido, timeout=25) as r:
                if 'captcha' in urlsplit(r.geturl()).path.lower():
                    self.motivo = 'Yandex pide un captcha. Prueba más tarde.'
                else:
                    self.motivo = 'Yandex no indica dónde está alojado este vídeo.'
                    self.destino = destino_yandex(r.read().decode('utf-8', 'replace'), id_)
        except urllib.error.HTTPError as e:
            self.motivo = f'Yandex respondió con el código {e.code}.'
        except (OSError, ValueError):
            pass
        finally:
            self.acabada.set()
