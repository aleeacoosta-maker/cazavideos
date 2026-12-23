# Descargador de vídeos en mp4, varios a la vez, desde ok.ru, Yandex, YouTube,
# TikTok, Twitch y Archive.org.
# El sitio se elige en las pestañas de la derecha y se puede cambiar sin perder la
# lista; en la página de inicio se reconoce solo al pegar un enlace.
# Necesita en esta carpeta yt-dlp.exe y, para YouTube, deno.exe (ejecuta el código JavaScript que YouTube exige) y ffmpeg.exe (une
# imagen y sonido, y arregla los vídeos que llegan en trozos).
#
# Cómo funciona: cada enlace es una "descarga" de $script:descargas. Un
# temporizador lee lo que escribe cada yt-dlp, actualiza su fila y, cuando queda
# un hueco libre, arranca la siguiente de la cola. Los enlaces del buscador de
# Yandex pasan antes por "Buscando": su página dice en qué web está el vídeo.
# Las descargas añadidas mientras hay otras en marcha forman un "lote": su
# progreso sale en la barra de tareas y, al acabar, Windows muestra un aviso.
# Pausar cierra yt-dlp y deja lo bajado en un archivo .part; al reanudar se abre otra
# vez con lo mismo y sigue desde ahí.
# El Buscador de vídeos (buscador_videos.py) deja enlaces en la carpeta
# "entrantes": el temporizador los recoge y los añade a la lista, de cualquier
# sitio, incluidos archivos de vídeo directos (.mp4...) de otras webs.

Add-Type -AssemblyName System.Windows.Forms, System.Drawing, System.Net.Http

# Progreso en el botón de la barra de tareas (interfaz ITaskbarList3 de Windows).
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
[ComImport, Guid("ea1afb91-9e28-4b86-90e9-9e9f8a5eefaf"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface ITaskbarList3 {
    void HrInit(); void AddTab(IntPtr h); void DeleteTab(IntPtr h); void ActivateTab(IntPtr h); void SetActiveAlt(IntPtr h);
    void MarkFullscreenWindow(IntPtr h, [MarshalAs(UnmanagedType.Bool)] bool pantallaCompleta);
    void SetProgressValue(IntPtr h, ulong hecho, ulong total);
    void SetProgressState(IntPtr h, int estado);
}
[ComImport, Guid("56FDF344-FD6D-11d0-958A-006097C9A090"), ClassInterface(ClassInterfaceType.None)]
class TaskbarList { }
public static class BarraDeTareas {
    [StructLayout(LayoutKind.Sequential)]
    struct FLASHWINFO { public uint cbSize; public IntPtr hwnd; public uint dwFlags; public uint uCount; public uint dwTimeout; }
    [DllImport("user32.dll")] static extern bool FlashWindowEx(ref FLASHWINFO info);
    // Hace parpadear el botón hasta que se vuelve a la ventana (FLASHW_TRAY | FLASHW_TIMERNOFG).
    public static void Parpadear(IntPtr ventana) {
        var f = new FLASHWINFO(); f.cbSize = (uint)Marshal.SizeOf(f); f.hwnd = ventana; f.dwFlags = 2 | 12; f.uCount = uint.MaxValue;
        try { FlashWindowEx(ref f); } catch { }
    }
    static ITaskbarList3 lista;
    static ITaskbarList3 Lista { get { if (lista == null) { lista = (ITaskbarList3)new TaskbarList(); lista.HrInit(); } return lista; } }
    public static void Progreso(IntPtr ventana, double porcentaje, bool pausa) {
        try { Lista.SetProgressState(ventana, pausa ? 8 : 2); Lista.SetProgressValue(ventana, (ulong)Math.Round(porcentaje * 10), 1000); } catch { }
    }
    public static void Quitar(IntPtr ventana) { try { Lista.SetProgressState(ventana, 0); } catch { } }
}
'@

$script:carpetaApp = $PSScriptRoot
$script:ytDlp = Join-Path $script:carpetaApp 'yt-dlp.exe'
$script:deno = Join-Path $script:carpetaApp 'deno.exe'
$script:ffmpeg = Join-Path $script:carpetaApp 'ffmpeg.exe'
$script:rutaAjustes = Join-Path $script:carpetaApp 'ajustes.json'
$script:carpetaEntrada = Join-Path $script:carpetaApp 'entrantes'
$script:ultimaEntrada = [DateTime]::MinValue
# El buscador mira esta marca para saber si la ventana ya está abierta.
$script:instancia = New-Object Threading.Mutex($false, 'Local\DescargadorDeVideos')
$script:descargas = New-Object 'Collections.Generic.List[object]'
$script:lote = New-Object 'Collections.Generic.List[object]'
$script:contador = 0
$script:sitioActual = $null
$script:tituloBase = 'Descargador de vídeos'

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$script:http = New-Object Net.Http.HttpClient
$script:http.Timeout = [TimeSpan]::FromSeconds(25)
[void]$script:http.DefaultRequestHeaders.TryAddWithoutValidation('User-Agent', 'Mozilla/5.0 (Windows NT 10.0) WindowsPowerShell/5.1')

# --- Enlaces de cada sitio ---
# Cada función devuelve @{ Url; Id; Clave }, o $null si el enlace no es de ese
# sitio. Clave identifica el vídeo, para no bajarlo dos veces a la vez. Id solo
# lo llevan los enlaces del buscador de Yandex, que hay que resolver antes.

function ConvertTo-Uri([string]$texto) {
    $texto = $texto.Trim()
    if ($texto -eq '' -or $texto -match '[\s"]') { return $null }
    if ($texto -notmatch '^[a-zA-Z][a-zA-Z0-9+.-]*://') { $texto = "https://$texto" }
    $uri = $null
    if (-not [Uri]::TryCreate($texto, [UriKind]::Absolute, [ref]$uri)) { return $null }
    if ($uri.Scheme -notin 'http', 'https') { return $null }
    return $uri
}

function New-Enlace([string]$url, [string]$clave, [string]$id) {
    return [pscustomobject]@{ Url = $url; Id = $id; Clave = $clave }
}

function Get-EnlaceOk([string]$texto) {
    $uri = ConvertTo-Uri $texto
    if (-not $uri -or $uri.Host -notmatch '^((www|m|mobile)\.)?(ok|odnoklassniki)\.ru$') { return $null }
    $clave = ($uri.AbsoluteUri -split '\?')[0]
    if ($uri.AbsolutePath -match '/(?:video(?:embed)?|live)/([\d-]+)') { $clave = $Matches[1] }
    return New-Enlace $uri.AbsoluteUri "ok:$clave" $null
}

function Get-EnlaceYandex([string]$texto) {
    $uri = ConvertTo-Uri $texto
    if (-not $uri) { return $null }
    $sitio = $uri.Host -replace '^(www|m)\.', ''
    $paises = '(ru|com|by|kz|uz|com\.tr)'
    if ($sitio -match "^(yandex\.$paises|ya\.ru)$" -and $uri.AbsolutePath -like '/video/*') {
        if ($uri.PathAndQuery -match '/preview/(\d+)' -or $uri.PathAndQuery -match '[?&]filmId=(\d+)') {
            $id = $Matches[1]
            return New-Enlace "https://yandex.ru/video/preview/$id" "yandex:$id" $id
        }
        return $null
    }
    $esDzen = $sitio -in 'dzen.ru', 'zen.yandex.ru'
    $esDisk = $sitio -match "^(yadi\.sk|disk\.yandex\.$paises)$" -and $uri.AbsolutePath -match '^/(i/|d/|public)'
    if (-not ($esDzen -or $esDisk)) { return $null }
    # Lo que va tras "?" no cambia el vídeo, salvo en /public?hash=... de Disk.
    $clave = $uri.AbsoluteUri
    if ($clave -notmatch '[?&]hash=') { $clave = ($clave -split '\?')[0] }
    return New-Enlace $uri.AbsoluteUri "yandex:$clave" $null
}

function Get-EnlaceYouTube([string]$texto) {
    # Acepta watch?v=, youtu.be, /shorts/, /live/ y /embed/, sin listas de reproducción.
    $uri = ConvertTo-Uri $texto
    if (-not $uri) { return $null }
    $sitio = $uri.Host -replace '^(www|m|music)\.', ''
    $id = $null
    if ($sitio -eq 'youtu.be') { $id = $uri.AbsolutePath.Trim('/') }
    elseif ($sitio -in 'youtube.com', 'youtube-nocookie.com') {
        if ($uri.AbsolutePath -eq '/watch' -and $uri.Query -match '[?&]v=([^&#]+)') { $id = $Matches[1] }
        elseif ($uri.AbsolutePath -match '^/(shorts|live|embed|v)/([^/?#]+)') { $id = $Matches[2] }
    }
    if ($id -notmatch '^[A-Za-z0-9_-]{11}$') { return $null }
    return New-Enlace "https://www.youtube.com/watch?v=$id" "youtube:$id" $null
}

function Get-EnlaceTikTok([string]$texto) {
    # Vídeos sueltos y enlaces cortos de "compartir" (vm.tiktok.com, vt.tiktok.com, /t/).
    $uri = ConvertTo-Uri $texto
    if (-not $uri -or $uri.Host -notmatch '^((www|m|vm|vt)\.)?tiktok\.com$') { return $null }
    $ruta = $uri.AbsolutePath
    if ($ruta -match '^/(?:@([\w.-]*)/video|v|embed(?:/v2)?)/(\d+)') {
        return New-Enlace "https://www.tiktok.com/@$($Matches[1])/video/$($Matches[2])" "tiktok:$($Matches[2])" $null
    }
    if ($ruta -match '^/t/(\w+)/?$' -or ($uri.Host -match '^v[mt]\.' -and $ruta -match '^/(\w+)/?$')) {
        return New-Enlace "https://$($uri.Host)$ruta" "tiktok:$($Matches[1])" $null
    }
    return $null
}

function Get-EnlaceTwitch([string]$texto) {
    # Clips y directos ya guardados. Un canal en directo no: su descarga no acabaría nunca.
    $uri = ConvertTo-Uri $texto
    if (-not $uri -or $uri.Host -notmatch '^((www|m|go|clips)\.)?twitch\.tv$') { return $null }
    $ruta = $uri.AbsolutePath
    $clip = $null
    if ($uri.Host -eq 'clips.twitch.tv') {
        if ($ruta -eq '/embed' -and $uri.Query -match '[?&]clip=([\w-]+)') { $clip = $Matches[1] }
        elseif ($ruta -match '^/([\w-]+)/?$' -and $Matches[1] -ne 'embed') { $clip = $Matches[1] }
    }
    elseif ($ruta -match '^/[^/]+/clip/([\w-]+)') { $clip = $Matches[1] }
    if ($clip) { return New-Enlace "https://clips.twitch.tv/$clip" "twitch:$clip" $null }
    if ($ruta -match '^/(?:videos|[^/]+/(?:v|video))/(\d+)') {
        return New-Enlace "https://www.twitch.tv/videos/$($Matches[1])" "twitch:v$($Matches[1])" $null
    }
    return $null
}

function Get-EnlaceArchive([string]$texto) {
    # La página de una obra (/details/obra) o uno de sus archivos (/details/obra/archivo).
    $uri = ConvertTo-Uri $texto
    if (-not $uri -or $uri.Host -notmatch '^(www\.)?archive\.org$') { return $null }
    if ($uri.AbsolutePath -notmatch '^/(?:details|embed|download)/([^/]+)(/.+)?$') { return $null }
    $obra = $Matches[1] + ([string]$Matches[2]).TrimEnd('/')
    return New-Enlace "https://archive.org/details/$obra" "archive:$obra" $null
}

function Get-EnlaceWeb([string]$texto) {
    # Archivo de vídeo directo de cualquier web. Solo llega desde el buscador.
    $uri = ConvertTo-Uri $texto
    if (-not $uri -or $uri.AbsolutePath -notmatch '\.(mp4|m4v|webm|mov|mkv|avi|m3u8)$') { return $null }
    return New-Enlace $uri.AbsoluteUri "web:$($uri.AbsoluteUri)" $null
}

# No sale entre los botones de sitio: se usa para los enlaces del buscador.
$script:sitioWeb = [pscustomobject]@{ Nombre = 'Web'; Detalle = 'Archivos de vídeo directos'; Funcion = 'Get-EnlaceWeb'
                                      Necesita = @('yt-dlp.exe'); Fondo = '#475569'; Tinta = '#334155' }

$script:sitios = [ordered]@{
    'ok.ru'   = [pscustomobject]@{ Nombre = 'ok.ru'; Detalle = 'Vídeos de ok.ru'; Funcion = 'Get-EnlaceOk'
                                   Necesita = @('yt-dlp.exe'); Fondo = '#EE8208'; Tinta = '#C2410C' }
    'Yandex'  = [pscustomobject]@{ Nombre = 'Yandex'; Detalle = 'Buscador de vídeos, Dzen y Disk'; Funcion = 'Get-EnlaceYandex'
                                   Necesita = @('yt-dlp.exe'); Fondo = '#FFCC00'; Tinta = '#A16207' }
    'YouTube' = [pscustomobject]@{ Nombre = 'YouTube'; Detalle = 'Vídeos, Shorts y directos'; Funcion = 'Get-EnlaceYouTube'
                                   Necesita = @('yt-dlp.exe', 'deno.exe', 'ffmpeg.exe'); Fondo = '#CC0000'; Tinta = '#B91C1C' }
    'TikTok'  = [pscustomobject]@{ Nombre = 'TikTok'; Detalle = 'Vídeos cortos'; Funcion = 'Get-EnlaceTikTok'
                                   Necesita = @('yt-dlp.exe'); Fondo = '#22D3EE'; Tinta = '#0E7490' }
    'Twitch'  = [pscustomobject]@{ Nombre = 'Twitch'; Detalle = 'Clips y directos ya guardados'; Funcion = 'Get-EnlaceTwitch'
                                   Necesita = @('yt-dlp.exe', 'ffmpeg.exe'); Fondo = '#9146FF'; Tinta = '#6D28D9' }
    'Archive.org' = [pscustomobject]@{ Nombre = 'Archive.org'; Detalle = 'Cine antiguo y vídeos libres'; Funcion = 'Get-EnlaceArchive'
                                       Necesita = @('yt-dlp.exe'); Fondo = '#4ADE80'; Tinta = '#15803D' }
}
$script:nombresSitios = (@($script:sitios.Keys | Select-Object -SkipLast 1) -join ', ') + ' y ' + @($script:sitios.Keys)[-1]

# --- Calidad y argumentos de yt-dlp ---

$script:calidades = [ordered]@{ 'La mejor' = 0; 'Hasta 1080p' = 1080; 'Hasta 720p' = 720; 'Hasta 480p' = 480; 'Hasta 360p' = 360 }

# Nombres que da ok.ru a sus calidades.
$script:alturasOk = [ordered]@{ ultra = 2160; quad = 1440; full = 1080; hd = 720; sd = 480; low = 360; lowest = 240; mobile = 144 }

function Get-NombreCalidad([string]$ancho, [string]$alto, [string]$formato) {
    # Un vídeo vertical de 1080x1920 y uno panorámico de 1920x800 también son "1080p".
    if ($ancho -match '^\d+$' -and $alto -match '^\d+$') {
        $corto = [Math]::Min([int]$ancho, [int]$alto)
        $largo = [Math]::Max([int]$ancho, [int]$alto)
        return "$([Math]::Max($corto, [int]($largo * 9 / 16)))p"
    }
    if ($alto -match '^\d+$') { return "${alto}p" }
    if ($script:alturasOk.Contains($formato)) { return "$($script:alturasOk[$formato])p" }
    if ($formato -match '^(\d{3,4})(p|$)') { return "$($Matches[1])p" }
    return ''
}

function Get-Formato([string]$sitio, [int]$alto) {
    # Un archivo directo solo tiene una calidad.
    if ($sitio -eq 'Web') { return 'b' }
    # Aquí la calidad la decide el orden de Get-ArgumentosSitio.
    if ($sitio -in 'TikTok', 'Twitch', 'Archive.org') { return 'b[ext=mp4]/b' }
    if ($sitio -eq 'YouTube') {
        # YouTube da imagen y sonido por separado y ffmpeg los une. Se prefiere
        # H.264 + AAC (avc1 + m4a), que abre cualquier reproductor.
        if (-not $alto) { return 'bv*[vcodec^=avc1]+ba[ext=m4a]/b[ext=mp4]/bv*+ba/b' }
        $h = "[height<=$alto]"
        return "bv*[vcodec^=avc1]$h+ba[ext=m4a]/b[ext=mp4]$h/bv*$h+ba/b$h/b"
    }
    # ok.ru da cada calidad como un mp4 completo con nombre propio, y muchos
    # vídeos del buscador de Yandex están en ok.ru. Las demás webs dan la altura.
    $nombres = $script:alturasOk
    $validos = @($nombres.Keys | Where-Object { -not $alto -or $nombres[$_] -le $alto })
    if (-not $alto) { return ($validos -join '/') + '/b[ext=mp4]/b' }
    return ($validos -join '/') + "/b[ext=mp4][height<=$alto]/b[ext=mp4][height<=?$alto]"
}

function Get-ArgumentosSitio([string]$sitio, [int]$alto) {
    if ($sitio -notin 'TikTok', 'Twitch', 'Archive.org') { return @() }
    # Primero H.264: TikTok da lo más nítido en H.265, que Windows 10 no abre sin una
    # extensión. "res" es el lado corto, así que vale también para vídeos verticales.
    $mas = @("-S `"vcodec:h264,res$(if ($alto) { ":$alto" })`"")
    # Una página de Archive.org puede tener decenas de vídeos: se baja solo el primero.
    if ($sitio -eq 'Archive.org') { $mas += '--playlist-items 1', '--print "before_dl:VARIOS|%(playlist_count)s"' }
    return $mas
}

function Get-Argumentos([string]$url, [string]$carpeta, [string]$formato, [string]$nombre, [string[]]$mas, [string]$elegido) {
    # Una barra final escaparía la comilla de cierre ("C:\"), así que se duplica.
    $carpeta = $carpeta -replace '\\+$', '\\'
    # La calidad va en el nombre para no reanudar una descarga con otra calidad.
    # Con nombre (lo da el buscador a los archivos directos) se usa en lugar del título.
    # Al reanudar se pide lo mismo que la primera vez. YouTube no ofrece siempre los mismos
    # sonidos: con otro cambiaría el nombre y la imagen empezaría de cero. El nombre solo
    # se fija si van aparte, porque ahí cada parte lleva además su formato (.f298.mp4).
    $calidad = '%(format_id)s'
    if ($elegido -like '*+*') { $calidad = $elegido; $formato = "$elegido/$(($elegido -split '\+')[0])+ba[ext=m4a]/$formato" }
    elseif ($elegido) { $formato = "$elegido/$formato" }
    $plantilla = "%(title).150B [%(id).60B-$calidad].%(ext)s"
    $limpio = (($nombre -replace '[\\/:*?"<>|%\x00-\x1f]', ' ') -replace '\s+', ' ').Trim(' .')
    if ($limpio.Length -gt 150) { $limpio = $limpio.Substring(0, 150).Trim() }
    if ($limpio) { $plantilla = "$limpio [%(id)s-$calidad].%(ext)s" }
    $extra = @()
    if (Test-Path -LiteralPath $script:ffmpeg) { $extra += "--ffmpeg-location `"$script:ffmpeg`"", '--merge-output-format mp4' }
    if (Test-Path -LiteralPath $script:deno) { $extra += "--js-runtimes `"deno:$script:deno`"" }
    return @(
        '--ignore-config', '--no-playlist', '--newline', '--progress',
        '--windows-filenames', '--encoding utf-8'
    ) + $extra + @($mas | Where-Object { $_ }) + @(
        "-f `"$formato`"",
        "-P `"$carpeta`"",
        "-o `"$plantilla`"",
        '--progress-template "download:PROG|%(progress._percent_str)s|%(progress.speed)s|%(progress._eta_str)s|%(info.vcodec)s|%(progress.total_bytes)s|%(progress.total_bytes_estimate)s"',
        '--print "before_dl:TITULO|%(title)s"',
        '--print "before_dl:CALIDAD|%(width)s|%(height)s|%(format_id)s"',
        '--print "after_move:ARCHIVO|%(filepath)s"',
        "-- `"$url`""
    ) -join ' '
}

# --- Ajustes que se recuerdan entre usos ---

function Read-Ajustes {
    $a = @{ Carpeta = [Environment]::GetFolderPath('MyVideos'); Calidad = 'La mejor'; ALaVez = 2; Sitio = ''; Ancho = 0; Alto = 0; Maximizada = $false }
    if (-not (Test-Path -LiteralPath $script:rutaAjustes)) { return $a }
    try {
        $j = Get-Content -LiteralPath $script:rutaAjustes -Raw -Encoding UTF8 | ConvertFrom-Json
        # Cada valor se comprueba: un archivo tocado a mano no debe romper el programa.
        if ($j.Carpeta -and (Test-Path -LiteralPath ([string]$j.Carpeta) -PathType Container)) { $a.Carpeta = [string]$j.Carpeta }
        if ($script:calidades.Contains([string]$j.Calidad)) { $a.Calidad = [string]$j.Calidad }
        if ([int]$j.ALaVez -ge 1 -and [int]$j.ALaVez -le 4) { $a.ALaVez = [int]$j.ALaVez }
        if ($script:sitios.Contains([string]$j.Sitio)) { $a.Sitio = [string]$j.Sitio }
        if ([int]$j.Ancho -ge 1040 -and [int]$j.Alto -ge 660) { $a.Ancho = [int]$j.Ancho; $a.Alto = [int]$j.Alto }
        $a.Maximizada = [bool]$j.Maximizada
    }
    catch { }
    return $a
}

function Save-Ajustes {
    $marco = if ($form.WindowState -eq 'Normal') { $form.Bounds } else { $form.RestoreBounds }
    $sitio = if ($script:sitioActual) { $script:sitioActual.Nombre } else { $script:ajustes.Sitio }
    $a = [ordered]@{
        Carpeta = $txtCarpeta.Text; Calidad = [string]$cmbCalidad.SelectedItem; ALaVez = [int]$numMax.Value; Sitio = $sitio
        Ancho = $marco.Width; Alto = $marco.Height; Maximizada = ($form.WindowState -eq 'Maximized')
    }
    try { [IO.File]::WriteAllText($script:rutaAjustes, ($a | ConvertTo-Json), (New-Object Text.UTF8Encoding $false)) } catch { }
}

# --- Estado de la lista ---

function Get-PorEstado([string[]]$estados) {
    return $script:descargas | Where-Object { $_.Estado -in $estados }
}

function Get-Seleccion {
    return @($grid.SelectedRows | ForEach-Object { $_.Tag } | Where-Object { $_ } | Sort-Object Numero)
}

function Write-Registro([string]$linea) {
    $txtLog.AppendText($linea + [Environment]::NewLine)
}

function Set-Estado($d, [string]$estado) {
    $d.Estado = $estado
    $d.Fila.Cells['Estado'].Value = $estado
    $d.Fila.Cells['Velocidad'].Value = ''
    $d.Fila.Cells['Queda'].Value = ''
    if ($estado -ne 'Error') { $d.Fila.Cells['Estado'].ToolTipText = '' }
    $color = switch ($estado) {
        'Listo' { '#15803D' }
        'Error' { '#B91C1C' }
        'Cancelado' { '#6B7280' }
        'En cola' { '#6B7280' }
        'En pausa' { '#B45309' }
        default { '#1D4ED8' }
    }
    $d.Fila.Cells['Estado'].Style.ForeColor = Get-Color $color
    $d.Fila.Cells['Estado'].Style.SelectionForeColor = Get-Color $color
    Update-Resumen
}

function Update-Resumen {
    $n = @{}
    foreach ($d in $script:descargas) { $n[$d.Estado] = 1 + [int]$n[$d.Estado] }
    $partes = @()
    if ($n['Buscando']) { $partes += "$($n['Buscando']) buscando" }
    if ($n['Descargando']) { $partes += "$($n['Descargando']) descargando" }
    if ($n['En cola']) { $partes += "$($n['En cola']) en cola" }
    if ($n['En pausa']) { $partes += "$($n['En pausa']) en pausa" }
    if ($n['Listo']) { $partes += "$($n['Listo']) terminada$(if ($n['Listo'] -gt 1) { 's' })" }
    if ($n['Error']) { $partes += "$($n['Error']) con error" }
    if ($n['Cancelado']) { $partes += "$($n['Cancelado']) cancelada$(if ($n['Cancelado'] -gt 1) { 's' })" }
    $lblEstado.Text = if ($partes) { $partes -join '  ·  ' } else { 'Pega los enlaces y pulsa Descargar.' }
    $lblResumen.Text = $partes -join '  ·  '
    Update-Botones
}

function Get-Objetivo([string]$accion) {
    # Sobre qué descargas actúa un botón: las seleccionadas o, si no hay, toda la lista.
    $sel = @(Get-Seleccion)
    $todo = $sel.Count -eq 0
    $lista = if ($todo) { $script:descargas.ToArray() } else { $sel }
    $estados = switch ($accion) {
        'Pausar' { 'En cola', 'Buscando', 'Descargando' }
        'Cancelar' { 'En cola', 'Buscando', 'Descargando', 'En pausa' }
        'Reanudar' {
            # "Reanudar todo" no debe revivir las que se cancelaron a propósito.
            if (-not $todo) { 'En pausa', 'Error', 'Cancelado' }
            elseif ($lista | Where-Object { $_.Estado -eq 'En pausa' }) { 'En pausa' }
            else { 'Error' }
        }
    }
    return @($lista | Where-Object { $_.Estado -in $estados })
}

function Set-Encendido($b, [bool]$si) {
    $b.Enabled = $si
    $b.BackColor = if ($si) { $script:col.Blanco } else { $script:col.Fondo }
}

function Update-Botones {
    # Los botones dicen a qué afectan y se apagan cuando no hay nada que hacer.
    $sufijo = if (@(Get-Seleccion).Count -eq 0) { ' todo' } else { '' }
    foreach ($accion in 'Pausar', 'Reanudar', 'Cancelar') {
        $lista = @(Get-Objetivo $accion)
        $nombre = $accion
        if ($accion -eq 'Reanudar' -and $lista -and -not ($lista | Where-Object { $_.Estado -eq 'En pausa' })) { $nombre = 'Reintentar' }
        foreach ($b in @($botonera | Where-Object { $_.Tag -eq $accion })) {
            $b.Text = $nombre + $sufijo
            Set-Encendido $b ($lista.Count -gt 0)
        }
    }
    $acabadas = @(Get-PorEstado 'Listo', 'Error', 'Cancelado').Count -gt 0
    Set-Encendido $btnQuitar $acabadas
    Set-Encendido $btnQuitarInicio $acabadas
}

# --- Acciones ---

function Add-TextoEnlaces($cuadro, [string]$texto) {
    # Para el botón Pegar y para los enlaces arrastrados a la ventana.
    $texto = $texto.Trim()
    if (-not $texto) { return }
    if ($cuadro.Text.Trim()) { $cuadro.AppendText([Environment]::NewLine + $texto) } else { $cuadro.Text = $texto }
    $cuadro.SelectionStart = $cuadro.TextLength
    [void]$cuadro.Focus()
}

function Split-Pegados($cuadro) {
    # Al pegar un enlace detrás de otro quedan juntos: cada uno pasa a su línea. Tras un
    # "=" no se separa, porque ahí la dirección forma parte del enlace.
    $bien = $cuadro.Text -replace '(?<!\r)\n', "`r`n" -replace '(?<=[^\s=])(?=https?://)', "`r`n"
    if ($bien -ceq $cuadro.Text) { return }
    $cuadro.Text = $bien
    $cuadro.Select($cuadro.TextLength, 0)
    $cuadro.ScrollToCaret()
}

function Get-EnlacesInicio {
    # Lo escrito en el inicio, separado en enlaces que se reconocen y enlaces que no.
    # Las palabras sueltas se ignoran: al compartir, muchas webs copian también el título.
    $r = [pscustomobject]@{ Buenos = @(); Raros = @() }
    foreach ($t in ($txtInicio.Text -split '\s+')) {
        if ($t -eq '') { continue }
        $e = $null
        foreach ($s in $script:sitios.Values) {
            $e = & $s.Funcion $t
            if ($e) { $r.Buenos += [pscustomobject]@{ Sitio = $s; Enlace = $e }; break }
        }
        if (-not $e -and $t -match '^(https?://|www\.)|^[\w-]+(\.[\w-]+)+/') { $r.Raros += $t }
    }
    return $r
}

function Update-Pista {
    # Debajo del cuadro se dice de qué sitios son los enlaces, según se pegan.
    $hay = $txtInicio.Text.Trim()
    $lblHueco.Visible = $txtInicio.TextLength -eq 0
    $r = Get-EnlacesInicio
    $lblPista.ForeColor = if (-not $hay) { $script:col.Suave } elseif ($r.Buenos) { Get-Color '#15803D' } else { Get-Color '#B91C1C' }
    if (-not $hay) { $lblPista.Text = "Sirven enlaces de $script:nombresSitios."; return }
    if (-not $r.Buenos) { $lblPista.Text = 'Eso no es un enlace a un vídeo de los sitios de la derecha.'; return }
    $grupos = @($r.Buenos | Group-Object { $_.Sitio.Nombre })
    $total = $r.Buenos.Count
    $texto = if ($grupos.Count -eq 1) { "$total $(if ($total -eq 1) { 'enlace' } else { 'enlaces' }) de $($grupos[0].Name)." }
    else {
        $partes = @($grupos | ForEach-Object { "$($_.Count) de $($_.Name)" })
        "$total enlaces: $(($partes | Select-Object -SkipLast 1) -join ', ') y $($partes[-1])."
    }
    if ($r.Raros.Count -eq 1) { $texto += ' Hay 1 que no se reconoce.' } elseif ($r.Raros) { $texto += " Hay $($r.Raros.Count) que no se reconocen." }
    $lblPista.Text = $texto
}

function Add-DesdeInicio {
    # Descarga todo lo pegado en el inicio, aunque sea de sitios distintos. Lo que no se
    # reconoce se queda en el cuadro para corregirlo.
    $r = Get-EnlacesInicio
    if (-not $r.Buenos) {
        if (-not $txtInicio.Text.Trim()) { $lblPista.ForeColor = Get-Color '#B91C1C'; $lblPista.Text = 'Pega primero un enlace en el cuadro.' }
        [void]$txtInicio.Focus()
        return
    }
    foreach ($s in @($r.Buenos | ForEach-Object { $_.Sitio } | Select-Object -Unique)) { if (-not (Test-Necesita $s)) { return } }
    $carpeta = $txtCarpeta.Text
    if (-not (Test-Carpeta $carpeta)) { return }
    $alto = $script:calidades[[string]$cmbCalidad.SelectedItem]
    $script:sitioActual = $r.Buenos[0].Sitio
    $n = 0
    foreach ($x in $r.Buenos) { if (Add-Descarga $x.Sitio $x.Enlace $carpeta $alto '') { $n++ } }
    foreach ($x in $r.Raros) { Write-Registro "No se reconoce, sigue en Inicio: $x" }
    $txtInicio.Text = $r.Raros -join [Environment]::NewLine
    if (-not $r.Raros) {
        $lblPista.ForeColor = Get-Color $(if ($n) { '#15803D' } else { '#B45309' })
        $lblPista.Text = if ($n -eq 0) { 'Ya estaba en la lista de abajo.' } elseif ($n -eq 1) { '1 enlace añadido a la lista.' } else { "$n enlaces añadidos a la lista." }
    }
    [void]$txtInicio.Focus()
}

function Select-Carpeta {
    # Vale para los enlaces que se añadan después: los de la lista ya tienen la suya.
    $dlg = New-Object Windows.Forms.FolderBrowserDialog
    $dlg.Description = 'Elige dónde guardar los vídeos'
    $dlg.SelectedPath = $txtCarpeta.Text
    if ($dlg.ShowDialog($form) -eq 'OK') { $txtCarpeta.Text = $dlg.SelectedPath; Save-Ajustes }
    $dlg.Dispose()
}

function Open-Carpeta {
    if (Test-Path -LiteralPath $txtCarpeta.Text) { Start-Process explorer.exe -ArgumentList "`"$($txtCarpeta.Text)`"" }
}

function Update-Carpeta {
    # La carpeta se ve en las dos páginas; los últimos vídeos son los de esa carpeta.
    $txtCarpetaInicio.Text = $txtCarpeta.Text
    foreach ($c in $txtCarpetaInicio, $txtCarpeta) { $ayuda.SetToolTip($c, $txtCarpeta.Text) }
    Update-Inicio
}

function Update-Inicio {
    # Bajo el cuadro se ven las descargas o, mientras no hay ninguna, los últimos vídeos.
    $hay = $script:descargas.Count -gt 0
    $pnlLista.Visible = $hay
    $pnlUltimos.Visible = -not $hay
    if (-not $hay) { Update-Ultimos }
}

function Update-Ultimos {
    # Los descargados con este programa se reconocen porque su nombre acaba en "[id-calidad]".
    $archivos = @()
    if (Test-Path -LiteralPath $txtCarpeta.Text -PathType Container) {
        $archivos = @(Get-ChildItem -LiteralPath $txtCarpeta.Text -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '\[[^\[\]]+-[^\[\]]+\]\.(mp4|mkv|webm|m4v|mov)$' } |
            Sort-Object CreationTime -Descending | Select-Object -First 7)
    }
    $ultimos.Rows.Clear()
    foreach ($f in $archivos) {
        $i = $ultimos.Rows.Add([object[]]@(($f.BaseName -replace '\s*\[[^\[\]]+\]$', ''), (Get-TextoBytes $f.Length), $f.CreationTime.ToString('dd/MM/yyyy HH:mm')))
        $ultimos.Rows[$i].Tag = $f.FullName
        foreach ($c in 'Tamano', 'Fecha') { $ultimos.Rows[$i].Cells[$c].Style.ForeColor = $script:col.Suave }
    }
    $ultimos.ClearSelection()
    $ultimos.Visible = $archivos.Count -gt 0
    $lblSinVideos.Visible = $archivos.Count -eq 0
    $lblDoble.Visible = $archivos.Count -gt 0
}

function Test-Necesita($sitio) {
    $faltan = @($sitio.Necesita | Where-Object { -not (Test-Path -LiteralPath (Join-Path $script:carpetaApp $_)) })
    if (-not $faltan) { return $true }
    [void][Windows.Forms.MessageBox]::Show("Para $($sitio.Nombre) falta $($faltan -join ', '). Tiene que estar en:`n$script:carpetaApp", 'Faltan archivos', 'OK', 'Warning')
    return $false
}

function Test-Carpeta([string]$carpeta) {
    if (Test-Path -LiteralPath $carpeta -PathType Container) { return $true }
    [void][Windows.Forms.MessageBox]::Show('La carpeta de destino no existe. Elige otra.', 'Carpeta no válida', 'OK', 'Warning')
    return $false
}

function Add-Descarga($sitio, $e, [string]$carpeta, [int]$alto, [string]$nombre) {
    # Pone un enlace en la cola. Devuelve $false si ya estaba.
    $clave = "$($e.Clave)|$($carpeta.ToLowerInvariant())"
    if (Get-PorEstado 'En cola', 'Buscando', 'Descargando', 'En pausa' | Where-Object { $_.Clave -eq $clave }) {
        Write-Registro "Ya está en la lista: $($e.Url)"
        return $false
    }
    $script:contador++
    $i = $grid.Rows.Add([object[]]@($script:contador, $sitio.Nombre, $e.Url, '', '', 0.0, '', '', ''))
    $d = [pscustomobject]@{
        Numero = $script:contador; Sitio = $sitio.Nombre; Url = $e.Url; Id = $e.Id; Clave = $clave; Carpeta = $carpeta
        Formato = Get-Formato $sitio.Nombre $alto; Mas = @(Get-ArgumentosSitio $sitio.Nombre $alto); Nombre = $nombre
        Estado = ''; Fila = $grid.Rows[$i]; Proc = $null; Lectores = $null; Tareas = $null
        Archivo = $null; Parada = ''; Elegido = ''; Busqueda = $null; Destino = $null
    }
    $d.Fila.Tag = $d
    $d.Fila.Cells['Sitio'].Style.ForeColor = Get-Color $sitio.Tinta
    $d.Fila.Cells['Sitio'].Style.SelectionForeColor = Get-Color $sitio.Tinta
    $script:descargas.Add($d)
    $script:lote.Add($d)
    if ($script:descargas.Count -eq 1) {
        Update-Inicio
        # Windows selecciona sola la primera fila, y los botones valdrían solo para ella.
        $grid.ClearSelection()
    }
    Set-Estado $d 'En cola'
    return $true
}

function Add-Enlaces {
    $sitio = $script:sitioActual
    if (-not (Test-Necesita $sitio)) { return }
    $carpeta = $txtCarpeta.Text
    if (-not (Test-Carpeta $carpeta)) { return }
    $alto = $script:calidades[[string]$cmbCalidad.SelectedItem]

    $noValidos = @()
    foreach ($texto in ($txtUrls.Text -split '\s+')) {
        if ($texto -eq '') { continue }
        $e = & $sitio.Funcion $texto
        if (-not $e) { $noValidos += $texto; continue }
        [void](Add-Descarga $sitio $e $carpeta $alto '')
    }
    # Los enlaces no válidos se quedan arriba para poder corregirlos.
    $txtUrls.Text = $noValidos -join [Environment]::NewLine
    foreach ($x in $noValidos) {
        $otro = $script:sitios.Values | Where-Object { $_ -ne $sitio -and (& $_.Funcion $x) } | Select-Object -First 1
        if ($otro) { Write-Registro "Es de $($otro.Nombre), no de $($sitio.Nombre): elige su pestaña a la derecha. $x" }
        else { Write-Registro "No es un enlace a un vídeo de $($sitio.Nombre): $x" }
    }
}

function Add-EnlacesExternos([string[]]$lineas) {
    # Llegan del Buscador de vídeos, una por línea: "enlace<TAB>nombre", de cualquier sitio.
    $llegados = @()
    foreach ($linea in $lineas) {
        $partes = $linea -split "`t", 2
        $texto = $partes[0].Trim()
        if (-not $texto) { continue }
        $sitio = $null
        $e = $null
        foreach ($s in @($script:sitios.Values) + $script:sitioWeb) {
            $e = & $s.Funcion $texto
            if ($e) { $sitio = $s; break }
        }
        if (-not $sitio) { Write-Registro "Del buscador, pero no sé descargarlo: $texto"; continue }
        # El nombre del buscador solo se usa en los archivos directos; los demás traen su título.
        $nombre = if ($sitio -eq $script:sitioWeb -and $partes.Count -gt 1) { $partes[1].Trim() } else { '' }
        $llegados += [pscustomobject]@{ Sitio = $sitio; Enlace = $e; Nombre = $nombre }
    }
    if (-not $llegados) { return }
    if (-not $script:sitioActual) {
        # Aún no se ha elegido ninguno: se abre el sitio del primer enlace.
        $primero = $llegados | Where-Object { $script:sitios.Contains($_.Sitio.Nombre) } | Select-Object -First 1
        $nombreSitio = if ($primero) { $primero.Sitio.Nombre } elseif ($script:ajustes.Sitio) { $script:ajustes.Sitio } else { @($script:sitios.Keys)[0] }
        Show-Sitio $nombreSitio
    }
    $carpeta = $txtCarpeta.Text
    if (-not (Test-Carpeta $carpeta)) { return }
    $alto = $script:calidades[[string]$cmbCalidad.SelectedItem]
    $preparados = @{}
    $n = 0
    foreach ($x in $llegados) {
        $s = $x.Sitio.Nombre
        if (-not $preparados.ContainsKey($s)) { $preparados[$s] = Test-Necesita $x.Sitio }
        if (-not $preparados[$s]) { continue }
        if (Add-Descarga $x.Sitio $x.Enlace $carpeta $alto $x.Nombre) { $n++ }
    }
    Write-Registro $(if ($n -eq 1) { 'Llegó 1 enlace del Buscador de vídeos.' } else { "Llegaron $n enlaces del Buscador de vídeos." })
    if ($form.WindowState -eq 'Minimized') { $form.WindowState = 'Normal' }
    $form.Activate()
}

function Receive-Entrantes {
    # El buscador escribe cada envío como un .txt nuevo (lo crea con otro nombre y
    # luego lo renombra, así nunca se lee a medias). Se mira cada medio segundo.
    if (([DateTime]::Now - $script:ultimaEntrada).TotalMilliseconds -lt 500) { return }
    $script:ultimaEntrada = [DateTime]::Now
    if (-not (Test-Path -LiteralPath $script:carpetaEntrada -PathType Container)) { return }
    $lineas = @()
    foreach ($f in @(Get-ChildItem -LiteralPath $script:carpetaEntrada -Filter '*.txt' -File | Sort-Object Name)) {
        try {
            $lineas += [IO.File]::ReadAllLines($f.FullName, [Text.Encoding]::UTF8)
            Remove-Item -LiteralPath $f.FullName -Force
        }
        catch { }
    }
    if ($lineas) { Add-EnlacesExternos $lineas }
}

function Start-Descarga($d) {
    if (-not $d.Id) { Start-YtDlp $d $d.Url; return }
    # El buscador de Yandex solo enlaza vídeos de otras webs: su página dice en cuál está.
    $d.Busqueda = $script:http.GetAsync($d.Url)
    Set-Estado $d 'Buscando'
}

function Start-YtDlp($d, [string]$url) {
    $d.Destino = $url
    $d.Archivo = $null
    $d.Parada = ''
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $script:ytDlp
    $info.Arguments = Get-Argumentos $url $d.Carpeta $d.Formato $d.Nombre $d.Mas $d.Elegido
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = [Text.Encoding]::UTF8
    $info.StandardErrorEncoding = [Text.Encoding]::UTF8
    try {
        $d.Proc = [Diagnostics.Process]::Start($info)
    }
    catch {
        Set-Estado $d 'Error'
        Write-Registro "[$($d.Numero)] No se pudo abrir yt-dlp.exe: $($_.Exception.Message)"
        return
    }
    $d.Lectores = @{ out = $d.Proc.StandardOutput; err = $d.Proc.StandardError }
    $d.Tareas = @{ out = $d.Lectores.out.ReadLineAsync(); err = $d.Lectores.err.ReadLineAsync() }
    Set-Estado $d 'Descargando'
}

function Stop-Descarga($d, [string]$final) {
    # $final es 'Cancelado' o 'En pausa'. En los dos casos lo bajado se queda en la carpeta.
    if ($d.Estado -in 'En cola', 'Buscando', 'En pausa') { $d.Busqueda = $null; Set-Estado $d $final }
    elseif ($d.Proc -and -not $d.Proc.HasExited) {
        $d.Parada = $final
        # yt-dlp.exe abre un proceso hijo, por eso se cierra el árbol entero.
        & "$env:SystemRoot\System32\taskkill.exe" /PID $d.Proc.Id /T /F | Out-Null
    }
}

function Restart-Descargas($lista) {
    foreach ($d in $lista) {
        if ($d.Estado -notin 'En pausa', 'Error', 'Cancelado') { continue }
        if (Get-PorEstado 'En cola', 'Buscando', 'Descargando' | Where-Object { $_.Clave -eq $d.Clave }) { continue }
        if (-not $script:lote.Contains($d)) { $script:lote.Add($d) }
        Set-Estado $d 'En cola'
    }
}

function Invoke-Accion([string]$accion) {
    $lista = @(Get-Objetivo $accion)
    switch ($accion) {
        'Pausar' { foreach ($d in $lista) { Stop-Descarga $d 'En pausa' } }
        'Cancelar' { foreach ($d in $lista) { Stop-Descarga $d 'Cancelado' } }
        'Reanudar' { Restart-Descargas $lista }
    }
}

function Remove-Descargas($lista) {
    foreach ($d in @($lista | Where-Object { $_.Estado -in 'Listo', 'Error', 'Cancelado' })) {
        $grid.Rows.Remove($d.Fila)
        [void]$script:descargas.Remove($d)
    }
    if ($script:descargas.Count -eq 0) { Update-Inicio }
    Update-Resumen
}

function Open-Archivo($d) {
    if ($d -and $d.Estado -eq 'Listo' -and $d.Archivo -and (Test-Path -LiteralPath $d.Archivo)) { Start-Process -FilePath $d.Archivo }
}

function Show-EnCarpeta($d) {
    if ($d -and $d.Archivo -and (Test-Path -LiteralPath $d.Archivo)) {
        Start-Process -FilePath "$env:SystemRoot\explorer.exe" -ArgumentList "/select,`"$($d.Archivo)`""
    }
}

# --- Seguimiento ---

function Test-EsTs([string]$ruta) {
    # Sin ffmpeg, los vídeos en trozos (HLS) quedan como MPEG-TS, que empieza por 0x47.
    $f = [IO.File]::OpenRead($ruta)
    try { return $f.ReadByte() -eq 0x47 } finally { $f.Dispose() }
}

function Get-Destino([string]$pagina, [string]$id) {
    # La página trae también vídeos relacionados: vale el reproductor que sigue a nuestro id.
    foreach ($m in [regex]::Matches($pagina, '"player":\{"embedUrl":"[^"]*","playerId":"[^"]*","videoUrl":"([^"]*)"')) {
        $previo = [regex]::Match($pagina.Substring(0, $m.Index), '"videoId":"(\d+)', 'RightToLeft')
        if ($previo.Groups[1].Value -ne $id) { continue }
        $url = ('{"u":"' + $m.Groups[1].Value + '"}' | ConvertFrom-Json).u
        if ($url -match '^https?://[^\s"]+$') { return $url }
    }
    return $null
}

function Update-Busqueda($d) {
    $tarea = $d.Busqueda
    if (-not $tarea.IsCompleted) { return }
    $d.Busqueda = $null
    $destino = $null
    $motivo = 'No se pudo abrir la página de Yandex.'
    if ($tarea.Status -eq 'RanToCompletion') {
        $r = $tarea.Result
        if ($r.RequestMessage.RequestUri.AbsolutePath -like '*captcha*') { $motivo = 'Yandex pide un captcha. Prueba más tarde.' }
        elseif (-not $r.IsSuccessStatusCode) { $motivo = "Yandex respondió con el código $([int]$r.StatusCode)." }
        else {
            $motivo = 'Yandex no indica dónde está alojado este vídeo.'
            $destino = Get-Destino $r.Content.ReadAsStringAsync().Result $d.Id
        }
        $r.Dispose()
    }
    if (-not $destino) {
        Set-Estado $d 'Error'
        $d.Fila.Cells['Estado'].ToolTipText = $motivo
        Write-Registro "[$($d.Numero)] $motivo"
        return
    }
    # Dos resultados del buscador pueden ser el mismo vídeo.
    $igual = Get-PorEstado 'Descargando' | Where-Object { $_.Destino -eq $destino -and $_.Carpeta -eq $d.Carpeta } | Select-Object -First 1
    if ($igual) {
        Set-Estado $d 'Cancelado'
        Write-Registro "[$($d.Numero)] Es el mismo vídeo que el $($igual.Numero)."
        return
    }
    Write-Registro "[$($d.Numero)] Está alojado en $destino"
    Start-YtDlp $d $destino
}

function Get-TextoBytes([double]$b) {
    if ($b -ge 1000MB) { return '{0:N1} GB' -f ($b / 1GB) }
    if ($b -ge 100KB) { return '{0:N1} MB' -f ($b / 1MB) }
    return '{0:N0} KB' -f ($b / 1KB)
}

function Read-Linea($d, [string]$linea) {
    if ($linea -match '^PROG\|\s*([\d.]+)%\|([^|]*)\|([^|]*)\|([^|]*)\|([^|]*)\|([^|]*)$') {
        # Si imagen y sonido van aparte, primero baja la imagen y luego el sonido;
        # al acabar el sonido, ffmpeg los une.
        $inv = [Globalization.CultureInfo]::InvariantCulture
        $pct = [double]::Parse($Matches[1], $inv)
        $parte = if ($Matches[4] -eq 'none') { 'sonido' } else { 'vídeo' }
        $d.Fila.Cells['Estado'].Value = if ($parte -eq 'sonido' -and $pct -ge 100) { 'Uniendo' } else { "Bajando $parte" }
        $d.Fila.Cells['Progreso'].Value = $pct
        $bytes = 0.0
        $d.Fila.Cells['Velocidad'].Value = if ([double]::TryParse($Matches[2], 'Float', $inv, [ref]$bytes)) { "$(Get-TextoBytes $bytes)/s" } else { '' }
        $d.Fila.Cells['Queda'].Value = $Matches[3].Trim()
        # El tamaño es el de la imagen; el sonido se suma al final. Si la web no
        # lo dice, yt-dlp lo calcula según avanza y lleva "~".
        $bytes = 0.0
        if ($parte -eq 'vídeo') {
            if ([double]::TryParse($Matches[5], 'Float', $inv, [ref]$bytes) -and $bytes -gt 0) { $d.Fila.Cells['Tamano'].Value = Get-TextoBytes $bytes }
            elseif ([double]::TryParse($Matches[6], 'Float', $inv, [ref]$bytes) -and $bytes -gt 0) { $d.Fila.Cells['Tamano'].Value = "~$(Get-TextoBytes $bytes)" }
        }
    }
    elseif ($linea.StartsWith('PROG|')) { }
    elseif ($linea.StartsWith('TITULO|')) { $d.Fila.Cells['Video'].Value = $(if ($d.Nombre) { $d.Nombre } else { $linea.Substring(7) }) }
    elseif ($linea -match '^CALIDAD\|([^|]*)\|([^|]*)\|(.*)$') {
        $formato = $Matches[3]
        $d.Fila.Cells['Calidad'].Value = Get-NombreCalidad $Matches[1] $Matches[2] $formato
        if (-not $d.Elegido -and $formato -match '^[\w.+-]+$') { $d.Elegido = $formato }
    }
    elseif ($linea.StartsWith('VARIOS|')) {
        if ($linea -match '^VARIOS\|(\d+)$' -and [int]$Matches[1] -gt 1) { Write-Registro "[$($d.Numero)] Esa página tiene $($Matches[1]) vídeos y se baja el primero. Para otro, ábrelo en la página y copia su enlace." }
    }
    elseif ($linea.StartsWith('ARCHIVO|')) { $d.Archivo = $linea.Substring(8) }
    elseif ($linea.Trim() -ne '') {
        # El motivo de un error se ve también al pasar el ratón por el estado.
        if ($linea.StartsWith('ERROR')) { $d.Fila.Cells['Estado'].ToolTipText = $linea }
        Write-Registro "[$($d.Numero)] $linea"
    }
}

function Update-Descarga($d) {
    foreach ($k in 'out', 'err') {
        $n = 0
        while ($d.Tareas[$k] -and $d.Tareas[$k].IsCompleted -and $n -lt 200) {
            $linea = $null
            if (-not $d.Tareas[$k].IsFaulted) { $linea = $d.Tareas[$k].Result }
            if ($null -eq $linea) { $d.Tareas[$k] = $null }
            else {
                Read-Linea $d $linea
                $d.Tareas[$k] = $d.Lectores[$k].ReadLineAsync()
            }
            $n++
        }
    }
    if ($d.Tareas.out -or $d.Tareas.err -or -not $d.Proc.HasExited) { return }

    $codigo = $d.Proc.ExitCode
    $d.Proc.Dispose()
    $d.Proc = $null
    if ($codigo -eq 0 -and $d.Archivo -and (Test-Path -LiteralPath $d.Archivo)) {
        $mb = (Get-Item -LiteralPath $d.Archivo).Length / 1MB
        $d.Fila.Cells['Progreso'].Value = 100.0
        $d.Fila.Cells['Tamano'].Value = Get-TextoBytes ($mb * 1MB)
        Set-Estado $d 'Listo'
        Write-Registro ('[{0}] Guardado ({1:N1} MB): {2}' -f $d.Numero, $mb, $d.Archivo)
        if (Test-EsTs $d.Archivo) { Write-Registro "[$($d.Numero)] Esta web lo reparte en trozos y quedó en formato TS. Si no se abre, usa VLC." }
    }
    elseif ($d.Parada) { Set-Estado $d $d.Parada }
    else {
        Set-Estado $d 'Error'
        Write-Registro "[$($d.Numero)] No se pudo descargar (código $codigo)."
    }
}

function Update-Lote {
    # Progreso conjunto del lote en el título y en la barra de tareas; al acabar, aviso.
    if ($script:lote.Count -eq 0) { return }
    if (@(Get-PorEstado 'En cola', 'Buscando', 'Descargando').Count -gt 0) {
        $suma = 0.0
        foreach ($d in $script:lote) {
            if ($d.Estado -in 'Listo', 'Error', 'Cancelado') { $suma += 100 } else { $suma += [double]$d.Fila.Cells['Progreso'].Value }
        }
        $pct = $suma / $script:lote.Count
        [BarraDeTareas]::Progreso($form.Handle, $pct, $false)
        $form.Text = '{0:N0} % · {1}' -f $pct, $script:tituloBase
        return
    }
    $listas = @($script:lote | Where-Object { $_.Estado -eq 'Listo' }).Count
    $errores = @($script:lote | Where-Object { $_.Estado -eq 'Error' }).Count
    # Las que están en pausa siguen en el lote: se avisará de ellas cuando terminen.
    $pausadas = @($script:lote | Where-Object { $_.Estado -eq 'En pausa' })
    $script:lote.Clear()
    if ($pausadas) {
        foreach ($d in $pausadas) { $script:lote.Add($d) }
        $pct = ($pausadas | ForEach-Object { [double]$_.Fila.Cells['Progreso'].Value } | Measure-Object -Average).Average
        [BarraDeTareas]::Progreso($form.Handle, $pct, $true)
        $form.Text = "En pausa · $script:tituloBase"
    }
    else {
        [BarraDeTareas]::Quitar($form.Handle)
        $form.Text = $script:tituloBase
    }
    if ($listas + $errores -eq 0) { return }
    $texto = if ($listas -eq 1) { '1 vídeo descargado' } else { "$listas vídeos descargados" }
    if ($errores) { $texto += " y $errores con error" }
    $tipo = if ($errores) { 'Warning' } else { 'Info' }
    $script:aviso.Visible = $true
    $script:aviso.ShowBalloonTip(6000, 'Descargas terminadas', "$texto.", $tipo)
    # Windows calla los avisos con un juego o un vídeo a pantalla completa; el parpadeo se ve igual.
    if ([Windows.Forms.Form]::ActiveForm -ne $form) { [BarraDeTareas]::Parpadear($form.Handle) }
}

function Update-Cola {
    foreach ($d in @(Get-PorEstado 'Buscando')) { Update-Busqueda $d }
    foreach ($d in @(Get-PorEstado 'Descargando')) { Update-Descarga $d }
    $huecos = [int]$numMax.Value - @(Get-PorEstado 'Buscando', 'Descargando').Count
    if ($huecos -gt 0) {
        foreach ($d in @(Get-PorEstado 'En cola' | Select-Object -First $huecos)) { Start-Descarga $d }
    }
    Update-Lote
}

# --- Aspecto ---

function Get-Color([string]$html) { return [Drawing.ColorTranslator]::FromHtml($html) }

$script:col = @{
    Fondo = Get-Color '#F3F4F6'; Blanco = [Drawing.Color]::White; Texto = Get-Color '#111827'; Suave = Get-Color '#6B7280'
    Borde = Get-Color '#D1D5DB'; Linea = Get-Color '#E5E7EB'; Acento = Get-Color '#2563EB'; AcentoOscuro = Get-Color '#1D4ED8'
    Cabecera = Get-Color '#1E293B'; CabeceraBoton = Get-Color '#334155'; Seleccion = Get-Color '#DBEAFE'
    Verde = Get-Color '#22C55E'; Azul = Get-Color '#3B82F6'; Pista = Get-Color '#E5E7EB'; Gris = Get-Color '#F9FAFB'
}
$script:letra = New-Object Drawing.Font('Segoe UI', 10)
$script:letraFuerte = New-Object Drawing.Font('Segoe UI Semibold', 10)
$script:letraPequena = New-Object Drawing.Font('Segoe UI', 9)

function Add-Control($padre, $tipo, $x, $y, $ancho, $alto, $texto, $anclaje) {
    $c = New-Object "Windows.Forms.$tipo"
    $c.SetBounds($x, $y, $ancho, $alto)
    if ($texto) { $c.Text = $texto }
    $c.Anchor = $anclaje
    $padre.Controls.Add($c)
    return $c
}

function Add-Etiqueta($padre, $x, $y, $ancho, $texto, $anclaje, $letra, $color) {
    $l = Add-Control $padre 'Label' $x $y $ancho 22 $texto $anclaje
    if ($letra) { $l.Font = $letra }
    if ($color) { $l.ForeColor = $color }
    return $l
}

function Set-Boton($b, $fondo, $letra, $encima, [bool]$borde) {
    $b.FlatStyle = 'Flat'
    $b.BackColor = $fondo
    $b.ForeColor = $letra
    $b.FlatAppearance.MouseOverBackColor = $encima
    $b.FlatAppearance.BorderSize = if ($borde) { 1 } else { 0 }
    $b.FlatAppearance.BorderColor = $script:col.Borde
    $b.Cursor = [Windows.Forms.Cursors]::Hand
}

function Add-Boton($padre, $x, $y, $ancho, $texto, $anclaje, [bool]$principal) {
    $b = Add-Control $padre 'Button' $x $y $ancho 36 $texto $anclaje
    if ($principal) {
        Set-Boton $b $script:col.Acento $script:col.Blanco $script:col.AcentoOscuro $false
        $b.Font = $script:letraFuerte
    }
    else { Set-Boton $b $script:col.Blanco $script:col.Texto $script:col.Gris $true }
    return $b
}

function Add-Marco($padre, $x, $y, $ancho, $alto, $anclaje, $control, [int]$relleno) {
    # Un borde fino y claro alrededor del control (el de Windows es oscuro y grueso).
    $borde = Add-Control $padre 'Panel' $x $y $ancho $alto '' $anclaje
    $borde.BackColor = $script:col.Borde
    $borde.Padding = New-Object Windows.Forms.Padding 1
    $dentro = New-Object Windows.Forms.Panel
    $dentro.Dock = 'Fill'
    $dentro.BackColor = $control.BackColor
    $dentro.Padding = New-Object Windows.Forms.Padding $relleno
    $control.Dock = 'Fill'
    $dentro.Controls.Add($control)
    $borde.Controls.Add($dentro)
    return $borde
}

function New-Lista {
    # Tabla con el aspecto del programa: la usan las descargas y los últimos vídeos.
    $t = New-Object Windows.Forms.DataGridView
    $t.BorderStyle = 'None'
    $t.BackgroundColor = $script:col.Blanco
    $t.AllowUserToAddRows = $false
    $t.AllowUserToDeleteRows = $false
    $t.AllowUserToResizeRows = $false
    $t.ReadOnly = $true
    $t.RowHeadersVisible = $false
    $t.SelectionMode = 'FullRowSelect'
    $t.CellBorderStyle = 'SingleHorizontal'
    $t.GridColor = $script:col.Linea
    $t.RowTemplate.Height = 34
    $t.EnableHeadersVisualStyles = $false
    $t.ColumnHeadersBorderStyle = 'None'
    $t.ColumnHeadersHeightSizeMode = 'DisableResizing'
    $t.ColumnHeadersHeight = 36
    $t.ColumnHeadersDefaultCellStyle.BackColor = $script:col.Gris
    $t.ColumnHeadersDefaultCellStyle.SelectionBackColor = $script:col.Gris
    $t.ColumnHeadersDefaultCellStyle.ForeColor = $script:col.Suave
    $t.ColumnHeadersDefaultCellStyle.Font = $script:letraFuerte
    $t.ColumnHeadersDefaultCellStyle.Padding = New-Object Windows.Forms.Padding(6, 0, 6, 0)
    $t.DefaultCellStyle.Padding = New-Object Windows.Forms.Padding(6, 0, 6, 0)
    $t.DefaultCellStyle.ForeColor = $script:col.Texto
    $t.DefaultCellStyle.SelectionBackColor = $script:col.Seleccion
    $t.DefaultCellStyle.SelectionForeColor = $script:col.Texto
    # Evita el parpadeo al actualizar las barras.
    [Windows.Forms.DataGridView].GetProperty('DoubleBuffered', [Reflection.BindingFlags]'Instance, NonPublic').SetValue($t, $true, $null)
    return $t
}

function Add-Columnas($tabla, $columnas) {
    # Cada columna es: nombre, título, ancho (0 = ocupa lo que quede).
    foreach ($c in $columnas) {
        $columna = New-Object Windows.Forms.DataGridViewTextBoxColumn
        $columna.Name = $c[0]
        $columna.HeaderText = $c[1]
        $columna.SortMode = 'NotSortable'
        if ($c[2] -eq 0) { $columna.AutoSizeMode = 'Fill' } else { $columna.Width = $c[2] }
        [void]$tabla.Columns.Add($columna)
    }
}

function Add-Calidad($padre, [int]$x, [int]$y, [int]$ancho) {
    $c = Add-Control $padre 'ComboBox' $x $y $ancho 28 '' 'Top, Left'
    $c.DropDownStyle = 'DropDownList'
    $c.FlatStyle = 'Flat'
    $c.BackColor = $script:col.Blanco
    # Dibujado a mano: si no, Windows pinta la opción elegida sobre fondo gris.
    $c.DrawMode = 'OwnerDrawFixed'
    $c.ItemHeight = 22
    $c.Add_DrawItem({
        param($origen, $e)
        if ($e.Index -lt 0) { return }
        $marcada = ($e.State -band [Windows.Forms.DrawItemState]::Selected) -and -not ($e.State -band [Windows.Forms.DrawItemState]::ComboBoxEdit)
        $pincel = New-Object Drawing.SolidBrush $(if ($marcada) { $script:col.Seleccion } else { $script:col.Blanco })
        $e.Graphics.FillRectangle($pincel, $e.Bounds)
        $pincel.Dispose()
        $zona = New-Object Drawing.Rectangle(($e.Bounds.X + 4), $e.Bounds.Y, ($e.Bounds.Width - 4), $e.Bounds.Height)
        [Windows.Forms.TextRenderer]::DrawText($e.Graphics, [string]$origen.Items[$e.Index], $origen.Font, $zona, $script:col.Texto, [Windows.Forms.TextFormatFlags]'Left, VerticalCenter')
    })
    foreach ($q in $script:calidades.Keys) { [void]$c.Items.Add($q) }
    $c.SelectedItem = $script:ajustes.Calidad
    return $c
}

function Add-Botonera($padre, [int]$x, [int]$y) {
    # Pausar, Reanudar y Cancelar. Su texto lo pone Update-Botones.
    $anchos = [ordered]@{ Pausar = 110; Reanudar = 130; Cancelar = 122 }
    foreach ($n in $anchos.Keys) {
        $b = Add-Boton $padre $x $y $anchos[$n] $n 'Top, Left' $false
        $b.Tag = $n
        $b.Add_Click({ Invoke-Accion $this.Tag })
        $x += $anchos[$n] + 8
        $b
    }
}

# --- Ventana ---

[Windows.Forms.Application]::EnableVisualStyles()
$script:ajustes = Read-Ajustes
$form = New-Object Windows.Forms.Form
$form.Text = $script:tituloBase
$form.Font = $script:letra
$form.BackColor = $script:col.Fondo
$form.ClientSize = New-Object Drawing.Size(1080, 700)
$form.MinimumSize = New-Object Drawing.Size(1040, 660)
$form.StartPosition = 'CenterScreen'
$form.KeyPreview = $true
$icono = Join-Path $script:carpetaApp 'Descargador.ico'
if (Test-Path -LiteralPath $icono) { $form.Icon = New-Object Drawing.Icon $icono }

$script:aviso = New-Object Windows.Forms.NotifyIcon
$script:aviso.Icon = if ($form.Icon) { $form.Icon } else { [Drawing.SystemIcons]::Information }
$script:aviso.Text = 'Descargador de vídeos'

# Arriba la cabecera, a la derecha las pestañas y en el hueco que queda una de las
# dos páginas: inicio o descargas. Los paneles se crean ya con su tamaño: si no, los
# controles anclados se colocan según un panel pequeño y al mostrarse quedan fuera de sitio.
function New-Panel([int]$ancho, [int]$alto, [string]$acople, $fondo) {
    $p = New-Object Windows.Forms.Panel
    $p.Size = New-Object Drawing.Size($ancho, $alto)
    $p.Dock = $acople
    $p.BackColor = $fondo
    return $p
}
$cabecera = New-Panel 1080 56 'Top' $script:col.Cabecera
$lateral = New-Panel 168 644 'Right' $script:col.Cabecera
$pnlInicio = New-Panel 912 644 'Fill' $script:col.Fondo
$pnlDescargas = New-Panel 912 644 'Fill' $script:col.Fondo
$pnlDescargas.Visible = $false
$form.Controls.AddRange(@($pnlDescargas, $pnlInicio, $lateral, $cabecera))

function Get-ImagenIcono([int]$lado) {
    # Cada tamaño del icono es un PNG, que Drawing.Icon no sabe convertir: se lee el
    # menor que llegue a $lado y se reduce con buena calidad.
    try {
        $b = [IO.File]::ReadAllBytes($icono)
        $tamanos = foreach ($i in 0..([BitConverter]::ToUInt16($b, 4) - 1)) {
            $p = 6 + 16 * $i
            [pscustomobject]@{ Ancho = $(if ($b[$p] -eq 0) { 256 } else { [int]$b[$p] }); Largo = [BitConverter]::ToInt32($b, $p + 8); Pos = [BitConverter]::ToInt32($b, $p + 12) }
        }
        $t = @($tamanos | Where-Object { $_.Ancho -ge $lado } | Sort-Object Ancho) + @($tamanos | Sort-Object Ancho -Descending) | Select-Object -First 1
        $original = [Drawing.Image]::FromStream((New-Object IO.MemoryStream($b, $t.Pos, $t.Largo)))
        $imagen = New-Object Drawing.Bitmap $lado, $lado
        $g = [Drawing.Graphics]::FromImage($imagen)
        $g.InterpolationMode = 'HighQualityBicubic'
        $g.DrawImage($original, 0, 0, $lado, $lado)
        $g.Dispose()
        $original.Dispose()
        return $imagen
    }
    catch { return $null }
}

if ($form.Icon) {
    $mini = Add-Control $cabecera 'PictureBox' 20 12 32 32 '' 'Top, Left'
    $mini.Image = Get-ImagenIcono 32
    $mini.SizeMode = 'Zoom'
}
$nombreApp = Add-Etiqueta $cabecera 60 14 300 'Descargador de vídeos' 'Top, Left' (New-Object Drawing.Font('Segoe UI Semibold', 13)) $script:col.Blanco
$nombreApp.Height = 30

# Pestañas. Son botones dibujados a mano: la elegida es más larga y del color de la
# página, así que parece unida a ella. La banda del color del sitio va por fuera en la
# elegida y por dentro en las demás.
$script:pestana = 'Inicio'
$script:letraPestana = New-Object Drawing.Font('Segoe UI Semibold', 14)
$script:letraPestanaInicio = New-Object Drawing.Font('Segoe UI Semibold', 11)

function Show-Pestana($p, $g) {
    $activa = $p.Tag -eq $script:pestana
    $encima = $p.ClientRectangle.Contains($p.PointToClient([Windows.Forms.Cursor]::Position))
    $s = $script:sitios[[string]$p.Tag]
    $fondo = if ($activa) { $script:col.Fondo } elseif ($encima) { Get-Color '#475569' } else { $script:col.CabeceraBoton }
    $w = $p.Width - 1
    $h = $p.Height - 1
    $g.Clear($script:col.Cabecera)
    $g.SmoothingMode = 'AntiAlias'
    $forma = New-Object Drawing.Drawing2D.GraphicsPath
    $forma.AddLine(-1, 0, ($w - 20), 0)
    $forma.AddArc(($w - 20), 0, 20, 20, 270, 90)
    $forma.AddArc(($w - 20), ($h - 20), 20, 20, 0, 90)
    $forma.AddLine(($w - 20), $h, -1, $h)
    $forma.CloseFigure()
    $pincel = New-Object Drawing.SolidBrush $fondo
    $g.FillPath($pincel, $forma)
    $pincel.Color = if ($s) { Get-Color $s.Fondo } else { $script:col.Acento }
    $g.SetClip($forma)
    $g.FillRectangle($pincel, $(if ($activa) { $w - 7 } else { 0 }), 0, $(if ($activa) { 8 } else { 6 }), $p.Height)
    $g.ResetClip()
    if ($p.Focused) {
        $lapiz = New-Object Drawing.Pen($script:col.Azul, 2)
        $g.DrawPath($lapiz, $forma)
        $lapiz.Dispose()
    }
    $pincel.Dispose()
    $forma.Dispose()

    $colorNombre = if ($activa) { $script:col.Texto } else { $script:col.Blanco }
    if (-not $s) {
        $zona = New-Object Drawing.Rectangle(18, 0, ($w - 20), $p.Height)
        [Windows.Forms.TextRenderer]::DrawText($g, [string]$p.Tag, $script:letraPestanaInicio, $zona, $colorNombre, [Windows.Forms.TextFormatFlags]'Left, VerticalCenter, NoPadding')
        return
    }
    $ultimo = if ($script:sitioActual) { $script:sitioActual.Nombre } else { $script:ajustes.Sitio }
    $detalle = if ($script:pestana -eq 'Inicio' -and $s.Nombre -eq $ultimo) { 'Usado la última vez' } else { $s.Detalle }
    $colorDetalle = if ($activa) { $script:col.Suave } else { Get-Color '#CBD5E1' }
    $zona = New-Object Drawing.Rectangle(18, 7, ($w - 20), 26)
    [Windows.Forms.TextRenderer]::DrawText($g, $s.Nombre, $script:letraPestana, $zona, $colorNombre, [Windows.Forms.TextFormatFlags]'Left, VerticalCenter, NoPadding')
    $zona = New-Object Drawing.Rectangle(18, 34, ($w - 24), ($h - 36))
    [Windows.Forms.TextRenderer]::DrawText($g, $detalle, $script:letraPequena, $zona, $colorDetalle, [Windows.Forms.TextFormatFlags]'Left, Top, WordBreak, NoPadding')
}

function Set-Pestana([string]$nombre) {
    $script:pestana = $nombre
    foreach ($p in $pestanas) {
        $p.Width = if ($p.Tag -eq $nombre) { 158 } else { 142 }
        $p.Invalidate()
    }
}

[void](Add-Etiqueta $lateral 8 56 150 'Elige el sitio' 'Top, Left' $script:letraPequena (Get-Color '#94A3B8'))
$pestanas = @()
$y = 80
foreach ($nombre in @('Inicio') + @($script:sitios.Keys)) {
    if ($nombre -eq 'Inicio') { $p = Add-Control $lateral 'Button' 0 10 142 40 $nombre 'Top, Left' }
    else { $p = Add-Control $lateral 'Button' 0 $y 142 70 $nombre 'Top, Left'; $y += 78 }
    Set-Boton $p $script:col.Cabecera $script:col.Blanco $script:col.Cabecera $false
    $p.Tag = $nombre
    $p.Add_Paint({ param($origen, $e) Show-Pestana $origen $e.Graphics })
    $p.Add_Click({ if ($this.Tag -eq 'Inicio') { Show-Inicio } else { Show-Sitio $this.Tag } })
    $pestanas += $p
}

# Página de inicio. Un cuadro de texto para los enlaces (el sitio se reconoce solo) y,
# debajo, las descargas o los últimos vídeos. El bloque se queda centrado al cambiar el tamaño.
$caja = Add-Control $pnlInicio 'Panel' 48 52 816 540 '' 'None'
$titulo = Add-Etiqueta $caja 0 0 816 '¿Qué quieres descargar?' 'Top, Left' (New-Object Drawing.Font('Segoe UI Semibold', 20)) $script:col.Texto
$titulo.Height = 42
$titulo.TextAlign = 'MiddleCenter'
$sub = Add-Etiqueta $caja 0 42 816 'Pega uno o varios enlaces, aunque sean de sitios distintos: el programa los reconoce.' 'Top, Left' $null $script:col.Suave
$sub.TextAlign = 'MiddleCenter'

$tarjeta = Add-Control $caja 'Panel' 0 76 816 156 '' 'Top, Left'
$txtInicio = New-Object Windows.Forms.TextBox
$txtInicio.Multiline = $true
$txtInicio.ScrollBars = 'Vertical'
$txtInicio.AcceptsReturn = $true
$txtInicio.BorderStyle = 'None'
$txtInicio.BackColor = $script:col.Blanco
$marcoInicio = Add-Marco $tarjeta 0 0 816 90 'Top, Left' $txtInicio 7
$marcoInicio.BackColor = Get-Color '#93C5FD'
$marcoInicio.Padding = New-Object Windows.Forms.Padding 2
# Texto gris mientras está vacío. Va desactivado para que el ratón lo atraviese: así el
# clic, el menú de pegar y lo que se arrastra llegan al cuadro.
$lblHueco = Add-Control $txtInicio 'Panel' 5 0 600 40 '' 'Top, Left'
$lblHueco.Enabled = $false
$lblHueco.Add_Paint({
    param($origen, $e)
    [Windows.Forms.TextRenderer]::DrawText($e.Graphics, "Pega aquí tus enlaces (Ctrl+V), uno por línea.`nTambién puedes arrastrarlos desde el navegador.", $script:letra, $origen.ClientRectangle, $script:col.Suave, [Windows.Forms.TextFormatFlags]'Left, Top, NoPadding')
})
$lblPista = Add-Control $tarjeta 'Label' 0 94 816 20 '' 'Top, Left'
$lblPista.Font = $script:letraPequena
$lblPista.TextAlign = 'MiddleLeft'
$lblCalidad = Add-Control $tarjeta 'Label' 0 120 56 36 'Calidad' 'Top, Left'
$cmbCalidadInicio = Add-Calidad $tarjeta 58 123 126
$lblGuardar = Add-Control $tarjeta 'Label' 196 120 78 36 'Guardar en' 'Top, Left'
foreach ($l in $lblCalidad, $lblGuardar) { $l.ForeColor = $script:col.Suave; $l.TextAlign = 'MiddleLeft' }
$txtCarpetaInicio = New-Object Windows.Forms.TextBox
$txtCarpetaInicio.ReadOnly = $true
$txtCarpetaInicio.BorderStyle = 'None'
$txtCarpetaInicio.BackColor = $script:col.Blanco
$marcoCarpetaInicio = Add-Marco $tarjeta 276 123 206 30 'Top, Left' $txtCarpetaInicio 5
$btnCarpetaInicio = Add-Boton $tarjeta 488 123 84 'Cambiar' 'Top, Left' $false
$btnAbrirInicio = Add-Boton $tarjeta 578 123 72 'Abrir' 'Top, Left' $false
$btnCarpetaInicio.Height = 30
$btnAbrirInicio.Height = 30
$btnInicio = Add-Boton $tarjeta 666 120 150 'Descargar' 'Top, Left' $true
$ayuda = New-Object Windows.Forms.ToolTip

# Las descargas. La tabla es la misma que la de las pestañas: cambia de sitio con la página.
$letraTitulo = New-Object Drawing.Font('Segoe UI Semibold', 11)
$pnlLista = Add-Control $caja 'Panel' 0 248 816 288 '' 'Top, Left'
$pnlLista.Visible = $false
[void](Add-Etiqueta $pnlLista 0 0 270 'Descargas' 'Top, Left' $letraTitulo $script:col.Texto)
$lblResumen = Add-Etiqueta $pnlLista 0 21 274 '' 'Top, Left' $script:letraPequena $script:col.Suave
$lblResumen.Height = 18
$lblResumen.AutoEllipsis = $true
$botonera = @(Add-Botonera $pnlLista 280 0)
$btnQuitarInicio = Add-Boton $pnlLista 666 0 150 'Quitar terminadas' 'Top, Left' $false
$huecoInicio = Add-Control $pnlLista 'Panel' 0 46 816 242 '' 'Top, Left'

# Los últimos vídeos.
$pnlUltimos = Add-Control $caja 'Panel' 0 248 816 288 '' 'Top, Left'
[void](Add-Etiqueta $pnlUltimos 0 14 400 'Últimos vídeos descargados' 'Top, Left' $letraTitulo $script:col.Texto)
$lblDoble = Add-Etiqueta $pnlUltimos 516 16 300 'Doble clic para verlo' 'Top, Left' $script:letraPequena $script:col.Suave
$lblDoble.TextAlign = 'TopRight'
$ultimos = New-Lista
$ultimos.ColumnHeadersVisible = $false
$ultimos.MultiSelect = $false
$ultimos.ScrollBars = 'None'
Add-Columnas $ultimos @(@('Video', 'Vídeo', 0), @('Tamano', 'Tamaño', 100), @('Fecha', 'Fecha', 150))
$marcoUltimos = Add-Marco $pnlUltimos 0 46 816 240 'Top, Left' $ultimos 0
$lblSinVideos = New-Object Windows.Forms.Label
$lblSinVideos.Dock = 'Fill'
$lblSinVideos.BackColor = $script:col.Blanco
$lblSinVideos.ForeColor = $script:col.Suave
$lblSinVideos.TextAlign = 'MiddleCenter'
$lblSinVideos.Text = "Todavía no hay ninguno.`nCuando descargues un vídeo, saldrá aquí."
$ultimos.Parent.Controls.Add($lblSinVideos)
$lblSinVideos.BringToFront()


# Página de descargas.
$lblUrls = Add-Etiqueta $pnlDescargas 20 16 600 '' 'Top, Left' (New-Object Drawing.Font('Segoe UI Semibold', 11)) $script:col.Texto
$lblUrls.Height = 24
[void](Add-Etiqueta $pnlDescargas 20 40 772 'Uno por línea. También puedes arrastrarlos a la ventana. Ctrl+Intro descarga.' 'Top, Left, Right' $script:letraPequena $script:col.Suave)
$txtUrls = New-Object Windows.Forms.TextBox
$txtUrls.Multiline = $true
$txtUrls.ScrollBars = 'Vertical'
$txtUrls.AcceptsReturn = $true
$txtUrls.BorderStyle = 'None'
$txtUrls.BackColor = $script:col.Blanco
$marcoUrls = Add-Marco $pnlDescargas 20 66 772 84 'Top, Left, Right' $txtUrls 6
$btnPegar = Add-Boton $pnlDescargas 802 66 90 'Pegar' 'Top, Right' $false

[void](Add-Etiqueta $pnlDescargas 20 162 160 'Calidad' 'Top, Left' $script:letraPequena $script:col.Suave)
$cmbCalidad = Add-Calidad $pnlDescargas 20 184 170

[void](Add-Etiqueta $pnlDescargas 205 162 70 'A la vez' 'Top, Left' $script:letraPequena $script:col.Suave)
$numMax = Add-Control $pnlDescargas 'NumericUpDown' 205 184 60 28 '' 'Top, Left'
$numMax.Minimum = 1
$numMax.Maximum = 4
$numMax.Value = $script:ajustes.ALaVez
$numMax.BorderStyle = 'FixedSingle'

[void](Add-Etiqueta $pnlDescargas 280 162 200 'Guardar en' 'Top, Left' $script:letraPequena $script:col.Suave)
$txtCarpeta = New-Object Windows.Forms.TextBox
$txtCarpeta.ReadOnly = $true
$txtCarpeta.BorderStyle = 'None'
$txtCarpeta.BackColor = $script:col.Blanco
$txtCarpeta.Text = $script:ajustes.Carpeta
$marcoCarpeta = Add-Marco $pnlDescargas 280 183 412 30 'Top, Left, Right' $txtCarpeta 5
$btnCarpeta = Add-Boton $pnlDescargas 702 183 90 'Cambiar' 'Top, Right' $false
$btnAbrir = Add-Boton $pnlDescargas 802 183 90 'Abrir' 'Top, Right' $false
$btnCarpeta.Height = 30
$btnAbrir.Height = 30

$btnDescargar = Add-Boton $pnlDescargas 20 230 150 'Descargar' 'Top, Left' $true
$botonera += @(Add-Botonera $pnlDescargas 180 230)
$btnQuitar = Add-Boton $pnlDescargas 732 230 160 'Quitar terminadas' 'Top, Right' $false

$grid = New-Lista
Add-Columnas $grid @(@('Numero', '#', 44), @('Sitio', 'Sitio', 94), @('Video', 'Vídeo', 0), @('Calidad', 'Calidad', 70), @('Estado', 'Estado', 108),
                      @('Progreso', 'Progreso', 128), @('Tamano', 'Tamaño', 84), @('Velocidad', 'Velocidad', 86), @('Queda', 'Queda', 68))
$huecoDescargas = Add-Control $pnlDescargas 'Panel' 20 280 872 224 '' 'Top, Bottom, Left, Right'
$marcoGrid = Add-Marco $huecoDescargas 0 0 872 224 'Top, Left' $grid 0
$marcoGrid.Dock = 'Fill'

$lblEstado = Add-Etiqueta $pnlDescargas 20 514 872 'Pega los enlaces y pulsa Descargar.' 'Bottom, Left, Right' $script:letraFuerte $script:col.Texto
$txtLog = New-Object Windows.Forms.TextBox
$txtLog.Multiline = $true
$txtLog.ScrollBars = 'Vertical'
$txtLog.ReadOnly = $true
$txtLog.BorderStyle = 'None'
$txtLog.BackColor = $script:col.Gris
$txtLog.ForeColor = Get-Color '#374151'
$txtLog.Font = $script:letraPequena
$marcoLog = Add-Marco $pnlDescargas 20 540 872 88 'Bottom, Left, Right' $txtLog 6

# Menú del clic derecho sobre la lista.
$menu = New-Object Windows.Forms.ContextMenuStrip
$menu.Font = $script:letra
$miAbrir = $menu.Items.Add('Abrir vídeo')
$miAbrir.Font = $script:letraFuerte
$miCarpeta = $menu.Items.Add('Mostrar en la carpeta')
$miCopiar = $menu.Items.Add('Copiar enlace')
[void]$menu.Items.Add((New-Object Windows.Forms.ToolStripSeparator))
$miPausar = $menu.Items.Add('Pausar')
$miReintentar = $menu.Items.Add('Reanudar')
$miCancelar = $menu.Items.Add('Cancelar')
$miQuitar = $menu.Items.Add('Quitar de la lista')
$grid.ContextMenuStrip = $menu

function Set-LugarLista($hueco) {
    # Pasa la tabla de descargas a la página que se va a ver, con la misma selección.
    if ($marcoGrid.Parent -eq $hueco) { return }
    $sel = @(Get-Seleccion)
    $hueco.Controls.Add($marcoGrid)
    $grid.Columns['Numero'].Visible = $hueco -ne $huecoInicio
    $grid.ClearSelection()
    foreach ($d in $sel) { $d.Fila.Selected = $true }
}

function Show-Sitio([string]$nombre) {
    $s = $script:sitios[$nombre]
    $script:sitioActual = $s
    Set-Pestana $nombre
    $lblUrls.Text = "Enlaces de $nombre"
    $lblUrls.ForeColor = Get-Color $s.Tinta
    $script:tituloBase = "Descargador de vídeos · $nombre"
    $form.Text = $script:tituloBase
    Set-LugarLista $huecoDescargas
    $pnlInicio.Visible = $false
    $pnlDescargas.Visible = $true
    [void]$txtUrls.Focus()
    $txtUrls.Select($txtUrls.TextLength, 0)
}

function Show-Inicio {
    # Las descargas en marcha siguen: solo cambia la página que se ve.
    Set-Pestana 'Inicio'
    $script:tituloBase = 'Descargador de vídeos'
    $form.Text = $script:tituloBase
    Update-Pista
    Set-LugarLista $huecoInicio
    Update-Inicio
    $pnlDescargas.Visible = $false
    $pnlInicio.Visible = $true
    $ultimos.ClearSelection()
    [void]$txtInicio.Focus()
    $txtInicio.Select($txtInicio.TextLength, 0)
}

$timer = New-Object Windows.Forms.Timer
$timer.Interval = 150

$btnDescargar.Add_Click({ Add-Enlaces })
$btnPegar.Add_Click({ Add-TextoEnlaces $txtUrls ([Windows.Forms.Clipboard]::GetText()) })
$btnQuitar.Add_Click({ Remove-Descargas $script:descargas })
$btnQuitarInicio.Add_Click({ Remove-Descargas $script:descargas })
$grid.Add_SelectionChanged({ Update-Botones })
Update-Botones
$timer.Add_Tick({
    try { Receive-Entrantes } catch { Write-Registro "No se pudieron leer los enlaces del buscador: $($_.Exception.Message)" }
    Update-Cola
})
foreach ($b in $btnCarpeta, $btnCarpetaInicio) { $b.Add_Click({ Select-Carpeta }) }
foreach ($b in $btnAbrir, $btnAbrirInicio) { $b.Add_Click({ Open-Carpeta }) }
$txtCarpeta.Add_TextChanged({ Update-Carpeta })
# La calidad se elige en cualquiera de las dos páginas.
$cmbCalidad.Add_SelectedIndexChanged({ $cmbCalidadInicio.SelectedIndex = $cmbCalidad.SelectedIndex })
$cmbCalidadInicio.Add_SelectedIndexChanged({ $cmbCalidad.SelectedIndex = $cmbCalidadInicio.SelectedIndex })
Update-Carpeta
$txtUrls.Add_TextChanged({ Split-Pegados $txtUrls })
$txtUrls.Add_KeyDown({
    param($origen, $e)
    if ($e.Control -and $e.KeyCode -eq 'Return') { $e.SuppressKeyPress = $true; Add-Enlaces }
})

$btnInicio.Add_Click({ Add-DesdeInicio })
$txtInicio.Add_TextChanged({ Split-Pegados $txtInicio; Update-Pista })
$txtInicio.Add_KeyDown({
    param($origen, $e)
    if ($e.Control -and $e.KeyCode -eq 'Return') { $e.SuppressKeyPress = $true; Add-DesdeInicio }
})
$form.Add_KeyDown({
    param($origen, $e)
    # Ctrl+V en cualquier parte del inicio pega en el cuadro.
    if ($pnlInicio.Visible -and $e.Control -and $e.KeyCode -eq 'V' -and -not $txtInicio.Focused) {
        $e.SuppressKeyPress = $true
        [void]$txtInicio.Focus()
        $txtInicio.Paste()
    }
})
$ultimos.Add_CellDoubleClick({
    param($origen, $e)
    if ($e.RowIndex -lt 0) { return }
    $ruta = [string]$ultimos.Rows[$e.RowIndex].Tag
    if (Test-Path -LiteralPath $ruta) { Start-Process -FilePath $ruta } else { Update-Ultimos }
})

# Arrastrar enlaces desde el navegador a la ventana.
$aceptarTexto = {
    param($origen, $e)
    if ($e.Data.GetDataPresent([Windows.Forms.DataFormats]::UnicodeText) -or $e.Data.GetDataPresent([Windows.Forms.DataFormats]::Text)) { $e.Effect = 'Copy' }
}
function Get-TextoSoltado($e) {
    $texto = [string]$e.Data.GetData([Windows.Forms.DataFormats]::UnicodeText)
    if (-not $texto) { $texto = [string]$e.Data.GetData([Windows.Forms.DataFormats]::Text) }
    return $texto
}
foreach ($c in @($pnlDescargas, $txtUrls, $grid, $lblUrls)) {
    $c.AllowDrop = $true
    $c.Add_DragEnter($aceptarTexto)
    $c.Add_DragDrop({ param($origen, $e) Add-TextoEnlaces $txtUrls (Get-TextoSoltado $e) })
}
foreach ($c in @($pnlInicio, $caja, $tarjeta, $txtInicio, $lblPista, $btnInicio, $ultimos, $lblSinVideos)) {
    $c.AllowDrop = $true
    $c.Add_DragEnter($aceptarTexto)
    $c.Add_DragDrop({ param($origen, $e) Add-TextoEnlaces $txtInicio (Get-TextoSoltado $e) })
}

$grid.Add_CellDoubleClick({
    param($origen, $e)
    if ($e.RowIndex -ge 0) { Open-Archivo $grid.Rows[$e.RowIndex].Tag }
})
$grid.Add_CellMouseDown({
    param($origen, $e)
    # El clic derecho selecciona la fila, salvo si ya forma parte de la selección.
    if ($e.Button -eq 'Right' -and $e.RowIndex -ge 0 -and -not $grid.Rows[$e.RowIndex].Selected) {
        $grid.ClearSelection()
        $grid.Rows[$e.RowIndex].Selected = $true
    }
})
$grid.Add_KeyDown({
    param($origen, $e)
    if ($e.KeyCode -eq 'Delete') { Remove-Descargas (Get-Seleccion) }
    elseif ($e.KeyCode -eq 'Escape') { $grid.ClearSelection() }
})
$grid.Add_MouseDown({
    param($origen, $e)
    # Un clic en el hueco vacío quita la selección: los botones vuelven a valer para todo.
    if ($grid.HitTest($e.X, $e.Y).Type -eq 'None') { $grid.ClearSelection() }
})
$menu.Add_Opening({
    param($origen, $e)
    # @() porque en PowerShell 5.1 un solo objeto no tiene .Count.
    $sel = @(Get-Seleccion)
    if (-not $sel) { $e.Cancel = $true; return }
    $conArchivo = @($sel | Where-Object { $_.Estado -eq 'Listo' -and $_.Archivo -and (Test-Path -LiteralPath $_.Archivo) })
    $miAbrir.Enabled = $sel.Count -eq 1 -and $conArchivo.Count -eq 1
    $miCarpeta.Enabled = $sel.Count -eq 1 -and $conArchivo.Count -eq 1
    $miPausar.Enabled = @(Get-Objetivo 'Pausar').Count -gt 0
    $seguir = @(Get-Objetivo 'Reanudar')
    $miReintentar.Enabled = $seguir.Count -gt 0
    $miReintentar.Text = if ($seguir -and -not ($seguir | Where-Object { $_.Estado -eq 'En pausa' })) { 'Reintentar' } else { 'Reanudar' }
    $miCancelar.Enabled = @(Get-Objetivo 'Cancelar').Count -gt 0
    $miQuitar.Enabled = @($sel | Where-Object { $_.Estado -in 'Listo', 'Error', 'Cancelado' }).Count -gt 0
})
$miAbrir.Add_Click({ Open-Archivo (Get-Seleccion | Select-Object -First 1) })
$miCarpeta.Add_Click({ Show-EnCarpeta (Get-Seleccion | Select-Object -First 1) })
$miCopiar.Add_Click({ [Windows.Forms.Clipboard]::SetText(((Get-Seleccion | ForEach-Object { $_.Url }) -join [Environment]::NewLine)) })
$miPausar.Add_Click({ Invoke-Accion 'Pausar' })
$miReintentar.Add_Click({ Invoke-Accion 'Reanudar' })
$miCancelar.Add_Click({ Invoke-Accion 'Cancelar' })
$miQuitar.Add_Click({ Remove-Descargas (Get-Seleccion) })

$grid.Add_CellPainting({
    param($origen, $e)
    if ($e.RowIndex -lt 0 -or $grid.Columns[$e.ColumnIndex].Name -ne 'Progreso') { return }
    $pct = [double]$e.Value
    $estado = $grid.Rows[$e.RowIndex].Tag.Estado
    $r = $e.CellBounds
    $e.PaintBackground($r, $true)
    $zona = New-Object Drawing.Rectangle(($r.X + 8), ($r.Y + 11), ($r.Width - 50), ($r.Height - 22))
    $relleno = switch ($estado) { 'Listo' { $script:col.Verde } 'En pausa' { Get-Color '#F59E0B' } 'Error' { Get-Color '#EF4444' } 'Cancelado' { Get-Color '#9CA3AF' } default { $script:col.Azul } }
    $pincel = New-Object Drawing.SolidBrush $script:col.Pista
    $e.Graphics.FillRectangle($pincel, $zona)
    $pincel.Color = $relleno
    $e.Graphics.FillRectangle($pincel, $zona.X, $zona.Y, [int]($zona.Width * [Math]::Min(100, $pct) / 100), $zona.Height)
    $pincel.Dispose()
    $texto = New-Object Drawing.Rectangle(($zona.Right + 4), $r.Y, 38, $r.Height)
    [Windows.Forms.TextRenderer]::DrawText($e.Graphics, ('{0:N0}%' -f $pct), $script:letraPequena, $texto, $script:col.Suave, [Windows.Forms.TextFormatFlags]'Right, VerticalCenter')
    $e.Handled = $true
})

$script:aviso.Add_BalloonTipClicked({
    $script:aviso.Visible = $false
    if ($form.WindowState -eq 'Minimized') { $form.WindowState = 'Normal' }
    $form.Activate()
})
$script:aviso.Add_BalloonTipClosed({ $script:aviso.Visible = $false })

if ($script:ajustes.Ancho) { $form.Size = New-Object Drawing.Size($script:ajustes.Ancho, $script:ajustes.Alto) }
Show-Inicio
$form.Add_Shown({ $ultimos.ClearSelection() })
$form.Add_Shown({ if ($script:ajustes.Maximizada) { $form.WindowState = 'Maximized' } })
$form.Add_FormClosing({
    param($origen, $e)
    $n = @(Get-PorEstado 'En cola', 'Buscando', 'Descargando', 'En pausa').Count
    if ($n -gt 0 -and $e.CloseReason -eq 'UserClosing') {
        $r = [Windows.Forms.MessageBox]::Show("Hay $n sin terminar. ¿Cerrar de todos modos?`n`nLa lista no se guarda, pero lo bajado se queda en la carpeta: si vuelves a pegar el mismo enlace con la misma calidad, normalmente seguirá por donde iba.", 'Descargas sin terminar', 'YesNo', 'Question')
        if ($r -ne 'Yes') { $e.Cancel = $true; return }
    }
    Save-Ajustes
    $timer.Stop()
    foreach ($d in @(Get-PorEstado 'Descargando')) { Stop-Descarga $d 'Cancelado' }
    $script:aviso.Visible = $false
    $script:aviso.Dispose()
})

$timer.Start()
[void]$form.ShowDialog()
