# Descargador de vídeos en mp4 desde ok.ru, Yandex y YouTube, varios a la vez.
# Al abrirlo pregunta de qué sitio descargar, y luego se puede cambiar de sitio
# sin perder la lista. Necesita en esta carpeta yt-dlp.exe y, para YouTube,
# deno.exe (ejecuta el código JavaScript que YouTube exige) y ffmpeg.exe (une
# imagen y sonido, y arregla los vídeos que llegan en trozos).
#
# Cómo funciona: cada enlace es una "descarga" de $script:descargas. Un
# temporizador lee lo que escribe cada yt-dlp, actualiza su fila y, cuando queda
# un hueco libre, arranca la siguiente de la cola. Los enlaces del buscador de
# Yandex pasan antes por "Buscando": su página dice en qué web está el vídeo.

Add-Type -AssemblyName System.Windows.Forms, System.Drawing, System.Net.Http

$script:carpetaApp = $PSScriptRoot
$script:ytDlp = Join-Path $script:carpetaApp 'yt-dlp.exe'
$script:deno = Join-Path $script:carpetaApp 'deno.exe'
$script:ffmpeg = Join-Path $script:carpetaApp 'ffmpeg.exe'
$script:descargas = New-Object 'Collections.Generic.List[object]'
$script:contador = 0
$script:sitioActual = $null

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

$script:sitios = [ordered]@{
    'ok.ru'   = [pscustomobject]@{ Nombre = 'ok.ru'; Detalle = 'Vídeos de ok.ru'; Ejemplo = 'https://ok.ru/video/123456789'
                                   Funcion = 'Get-EnlaceOk'; Necesita = @('yt-dlp.exe'); Fondo = '#EE8208'; Letra = 'White' }
    'Yandex'  = [pscustomobject]@{ Nombre = 'Yandex'; Detalle = 'Buscador de vídeos, Dzen y Disk'; Ejemplo = 'https://yandex.ru/video/preview/123456789'
                                   Funcion = 'Get-EnlaceYandex'; Necesita = @('yt-dlp.exe'); Fondo = '#FFCC00'; Letra = 'Black' }
    'YouTube' = [pscustomobject]@{ Nombre = 'YouTube'; Detalle = 'Vídeos, Shorts y directos'; Ejemplo = 'https://youtu.be/abcdefghijk'
                                   Funcion = 'Get-EnlaceYouTube'; Necesita = @('yt-dlp.exe', 'deno.exe', 'ffmpeg.exe'); Fondo = '#CC0000'; Letra = 'White' }
}

# --- Calidad y argumentos de yt-dlp ---

$script:calidades = [ordered]@{ 'La mejor' = 0; 'Hasta 1080p' = 1080; 'Hasta 720p' = 720; 'Hasta 480p' = 480; 'Hasta 360p' = 360 }

function Get-Formato([string]$sitio, [int]$alto) {
    if ($sitio -eq 'YouTube') {
        # YouTube da imagen y sonido por separado y ffmpeg los une. Se prefiere
        # H.264 + AAC (avc1 + m4a), que abre cualquier reproductor.
        if (-not $alto) { return 'bv*[vcodec^=avc1]+ba[ext=m4a]/b[ext=mp4]/bv*+ba/b' }
        $h = "[height<=$alto]"
        return "bv*[vcodec^=avc1]$h+ba[ext=m4a]/b[ext=mp4]$h/bv*$h+ba/b$h/b"
    }
    # ok.ru da cada calidad como un mp4 completo con nombre propio, y muchos
    # vídeos del buscador de Yandex están en ok.ru. Las demás webs dan la altura.
    $nombres = [ordered]@{ ultra = 2160; quad = 1440; full = 1080; hd = 720; sd = 480; low = 360; lowest = 240; mobile = 144 }
    $validos = @($nombres.Keys | Where-Object { -not $alto -or $nombres[$_] -le $alto })
    if (-not $alto) { return ($validos -join '/') + '/b[ext=mp4]/b' }
    return ($validos -join '/') + "/b[ext=mp4][height<=$alto]/b[ext=mp4][height<=?$alto]"
}

function Get-Argumentos([string]$url, [string]$carpeta, [string]$formato) {
    # Una barra final escaparía la comilla de cierre ("C:\"), así que se duplica.
    $carpeta = $carpeta -replace '\\+$', '\\'
    $extra = @()
    if (Test-Path -LiteralPath $script:ffmpeg) { $extra += "--ffmpeg-location `"$script:ffmpeg`"", '--merge-output-format mp4' }
    if (Test-Path -LiteralPath $script:deno) { $extra += "--js-runtimes `"deno:$script:deno`"" }
    return @(
        '--ignore-config', '--no-playlist', '--newline', '--progress',
        '--windows-filenames', '--encoding utf-8'
    ) + $extra + @(
        "-f `"$formato`"",
        "-P `"$carpeta`"",
        # La calidad va en el nombre para no reanudar una descarga con otra calidad.
        '-o "%(title).150B [%(id)s-%(format_id)s].%(ext)s"',
        '--progress-template "download:PROG|%(progress._percent_str)s|%(progress._speed_str)s|%(progress._eta_str)s|%(info.vcodec)s"',
        '--print "before_dl:TITULO|%(title)s"',
        '--print "after_move:ARCHIVO|%(filepath)s"',
        "-- `"$url`""
    ) -join ' '
}

# --- Estado de la lista ---

function Get-PorEstado([string[]]$estados) {
    return $script:descargas | Where-Object { $_.Estado -in $estados }
}

function Write-Registro([string]$linea) {
    $txtLog.AppendText($linea + [Environment]::NewLine)
}

function Set-Estado($d, [string]$estado) {
    $d.Estado = $estado
    $d.Fila.Cells['Estado'].Value = $estado
    $d.Fila.Cells['Velocidad'].Value = ''
    $d.Fila.Cells['Queda'].Value = ''
    $color = switch ($estado) {
        'Listo' { [Drawing.Color]::DarkGreen }
        'Error' { [Drawing.Color]::Firebrick }
        'Cancelado' { [Drawing.Color]::DimGray }
        default { [Drawing.Color]::Black }
    }
    $d.Fila.Cells['Estado'].Style.ForeColor = $color
    Update-Resumen
}

function Update-Resumen {
    $n = @{}
    foreach ($d in $script:descargas) { $n[$d.Estado] = 1 + [int]$n[$d.Estado] }
    $partes = @()
    if ($n['Buscando']) { $partes += "$($n['Buscando']) buscando" }
    if ($n['Descargando']) { $partes += "$($n['Descargando']) descargando" }
    if ($n['En cola']) { $partes += "$($n['En cola']) en cola" }
    if ($n['Listo']) { $partes += "$($n['Listo']) terminadas" }
    if ($n['Error']) { $partes += "$($n['Error']) con error" }
    if ($n['Cancelado']) { $partes += "$($n['Cancelado']) canceladas" }
    $lblEstado.Text = if ($partes) { $partes -join ', ' } else { 'Pega los enlaces y pulsa Descargar.' }
}

# --- Acciones ---

function Add-Enlaces {
    $sitio = $script:sitioActual
    $faltan = @($sitio.Necesita | Where-Object { -not (Test-Path -LiteralPath (Join-Path $script:carpetaApp $_)) })
    if ($faltan) {
        [void][Windows.Forms.MessageBox]::Show("Para $($sitio.Nombre) falta $($faltan -join ', '). Tiene que estar en:`n$script:carpetaApp", 'Faltan archivos', 'OK', 'Warning')
        return
    }
    $carpeta = $txtCarpeta.Text
    if (-not (Test-Path -LiteralPath $carpeta -PathType Container)) {
        [void][Windows.Forms.MessageBox]::Show('La carpeta de destino no existe. Elige otra.', 'Carpeta no válida', 'OK', 'Warning')
        return
    }
    $alto = $script:calidades[[string]$cmbCalidad.SelectedItem]

    $noValidos = @()
    foreach ($texto in ($txtUrls.Text -split '\s+')) {
        if ($texto -eq '') { continue }
        $e = & $sitio.Funcion $texto
        if (-not $e) { $noValidos += $texto; continue }
        $clave = "$($e.Clave)|$($carpeta.ToLowerInvariant())"
        if (Get-PorEstado 'En cola', 'Buscando', 'Descargando' | Where-Object { $_.Clave -eq $clave }) {
            Write-Registro "Ya está en la lista: $($e.Url)"
            continue
        }
        $script:contador++
        $i = $grid.Rows.Add([object[]]@($script:contador, $sitio.Nombre, $e.Url, '', 0.0, '', ''))
        $d = [pscustomobject]@{
            Numero = $script:contador; Sitio = $sitio.Nombre; Url = $e.Url; Id = $e.Id; Clave = $clave; Carpeta = $carpeta
            Formato = Get-Formato $sitio.Nombre $alto
            Estado = ''; Fila = $grid.Rows[$i]; Proc = $null; Lectores = $null; Tareas = $null
            Archivo = $null; Cancelado = $false; Busqueda = $null; Destino = $null
        }
        $d.Fila.Tag = $d
        $script:descargas.Add($d)
        Set-Estado $d 'En cola'
    }
    # Los enlaces no válidos se quedan arriba para poder corregirlos.
    $txtUrls.Text = $noValidos -join [Environment]::NewLine
    foreach ($x in $noValidos) {
        $otro = $script:sitios.Values | Where-Object { $_ -ne $sitio -and (& $_.Funcion $x) } | Select-Object -First 1
        if ($otro) { Write-Registro "Es de $($otro.Nombre), no de $($sitio.Nombre): cambia de sitio arriba. $x" }
        else { Write-Registro "No es un enlace de $($sitio.Nombre): $x" }
    }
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
    $d.Cancelado = $false
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $script:ytDlp
    $info.Arguments = Get-Argumentos $url $d.Carpeta $d.Formato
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

function Stop-Descarga($d) {
    if ($d.Estado -in 'En cola', 'Buscando') { $d.Busqueda = $null; Set-Estado $d 'Cancelado' }
    elseif ($d.Proc -and -not $d.Proc.HasExited) {
        $d.Cancelado = $true
        # yt-dlp.exe abre un proceso hijo, por eso se cierra el árbol entero.
        & "$env:SystemRoot\System32\taskkill.exe" /PID $d.Proc.Id /T /F | Out-Null
    }
}

function Restart-Seleccionadas {
    foreach ($fila in @($grid.SelectedRows)) {
        $d = $fila.Tag
        if ($d.Estado -notin 'Error', 'Cancelado') { continue }
        if (Get-PorEstado 'En cola', 'Buscando', 'Descargando' | Where-Object { $_.Clave -eq $d.Clave }) { continue }
        Set-Estado $d 'En cola'
    }
}

function Remove-Terminadas {
    foreach ($d in @(Get-PorEstado 'Listo', 'Error', 'Cancelado')) {
        $grid.Rows.Remove($d.Fila)
        [void]$script:descargas.Remove($d)
    }
    Update-Resumen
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

function Read-Linea($d, [string]$linea) {
    if ($linea -match '^PROG\|\s*([\d.]+)%\|([^|]*)\|([^|]*)\|([^|]*)$') {
        # Si imagen y sonido van aparte, primero baja la imagen y luego el sonido;
        # al acabar el sonido, ffmpeg los une.
        $pct = [double]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture)
        $parte = if ($Matches[4] -eq 'none') { 'sonido' } else { 'vídeo' }
        $d.Fila.Cells['Estado'].Value = if ($parte -eq 'sonido' -and $pct -ge 100) { 'Uniendo' } else { "Bajando $parte" }
        $d.Fila.Cells['Progreso'].Value = $pct
        $d.Fila.Cells['Velocidad'].Value = $Matches[2].Trim()
        $d.Fila.Cells['Queda'].Value = $Matches[3].Trim()
    }
    elseif ($linea.StartsWith('PROG|')) { }
    elseif ($linea.StartsWith('TITULO|')) { $d.Fila.Cells['Video'].Value = $linea.Substring(7) }
    elseif ($linea.StartsWith('ARCHIVO|')) { $d.Archivo = $linea.Substring(8) }
    elseif ($linea.Trim() -ne '') { Write-Registro "[$($d.Numero)] $linea" }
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
        $d.Fila.Cells['Progreso'].Value = 100.0
        Set-Estado $d 'Listo'
        Write-Registro ('[{0}] Guardado ({1:N1} MB): {2}' -f $d.Numero, ((Get-Item -LiteralPath $d.Archivo).Length / 1MB), $d.Archivo)
        if (Test-EsTs $d.Archivo) { Write-Registro "[$($d.Numero)] Esta web lo reparte en trozos y quedó en formato TS. Si no se abre, usa VLC." }
    }
    elseif ($d.Cancelado) { Set-Estado $d 'Cancelado' }
    else {
        Set-Estado $d 'Error'
        Write-Registro "[$($d.Numero)] No se pudo descargar (código $codigo)."
    }
}

function Update-Cola {
    foreach ($d in @(Get-PorEstado 'Buscando')) { Update-Busqueda $d }
    foreach ($d in @(Get-PorEstado 'Descargando')) { Update-Descarga $d }
    $huecos = [int]$numMax.Value - @(Get-PorEstado 'Buscando', 'Descargando').Count
    if ($huecos -gt 0) {
        foreach ($d in @(Get-PorEstado 'En cola' | Select-Object -First $huecos)) { Start-Descarga $d }
    }
}

# --- Ventana ---

[Windows.Forms.Application]::EnableVisualStyles()
$form = New-Object Windows.Forms.Form
$form.Text = 'Descargador de vídeos a mp4'
$form.Font = New-Object Drawing.Font('Segoe UI', 9.5)
$form.ClientSize = New-Object Drawing.Size(860, 640)
$form.MinimumSize = New-Object Drawing.Size(800, 600)
$form.StartPosition = 'CenterScreen'
$icono = Join-Path $script:carpetaApp 'Descargador.ico'
if (Test-Path -LiteralPath $icono) { $form.Icon = New-Object Drawing.Icon $icono }

$pnlInicio = New-Object Windows.Forms.Panel
$pnlInicio.Dock = 'Fill'
$pnlDescargas = New-Object Windows.Forms.Panel
$pnlDescargas.Dock = 'Fill'
$pnlDescargas.Visible = $false
# Los paneles se crean ya con el tamaño de la ventana: si no, los controles anclados
# se colocan según un panel pequeño y al mostrarse quedan fuera de sitio.
$pnlInicio.Size = $form.ClientSize
$pnlDescargas.Size = $form.ClientSize
$form.Controls.AddRange(@($pnlDescargas, $pnlInicio))

function Add-Control($padre, $tipo, $x, $y, $ancho, $alto, $texto, $anclaje) {
    $c = New-Object "Windows.Forms.$tipo"
    if ($c -is [Windows.Forms.TextBox] -and $alto -gt 30) { $c.Multiline = $true; $c.ScrollBars = 'Vertical' }
    $c.SetBounds($x, $y, $ancho, $alto)
    if ($texto) { $c.Text = $texto }
    $c.Anchor = $anclaje
    $padre.Controls.Add($c)
    return $c
}

function Get-Color([string]$html) { return [Drawing.ColorTranslator]::FromHtml($html) }

# Pantalla de inicio: un botón por sitio. El bloque se queda centrado al cambiar el tamaño.
$caja = New-Object Windows.Forms.Panel
$caja.SetBounds(50, 155, 760, 330)
$caja.Anchor = 'None'
$pnlInicio.Controls.Add($caja)
$titulo = Add-Control $caja 'Label' 0 0 760 44 '¿De dónde quieres descargar?' 'Top, Left'
$titulo.Font = New-Object Drawing.Font('Segoe UI', 18)
$titulo.TextAlign = 'MiddleCenter'
$sub = Add-Control $caja 'Label' 0 48 760 24 'Elige un sitio. Luego podrás cambiarlo sin perder las descargas.' 'Top, Left'
$sub.TextAlign = 'MiddleCenter'
$sub.ForeColor = [Drawing.Color]::DimGray
$x = 10
foreach ($s in $script:sitios.Values) {
    $b = Add-Control $caja 'Button' $x 100 220 140 $s.Nombre 'Top, Left'
    $b.Tag = $s.Nombre
    $b.FlatStyle = 'Flat'
    $b.FlatAppearance.BorderSize = 0
    $b.BackColor = Get-Color $s.Fondo
    $b.ForeColor = [Drawing.Color]::FromName($s.Letra)
    $b.Font = New-Object Drawing.Font('Segoe UI', 20, [Drawing.FontStyle]::Bold)
    $b.Cursor = [Windows.Forms.Cursors]::Hand
    $b.Add_Click({ Show-Sitio $this.Tag })
    $det = Add-Control $caja 'Label' $x 248 220 40 $s.Detalle 'Top, Left'
    $det.TextAlign = 'TopCenter'
    $x += 260
}

# Pantalla de descargas. Arriba, los sitios para cambiar de uno a otro.
[void](Add-Control $pnlDescargas 'Label' 15 18 45 20 'Sitio:' 'Top, Left')
$botonesSitio = @()
$x = 65
foreach ($s in $script:sitios.Values) {
    $rb = Add-Control $pnlDescargas 'RadioButton' $x 12 110 32 $s.Nombre 'Top, Left'
    $rb.Tag = $s.Nombre
    $rb.Appearance = 'Button'
    $rb.FlatStyle = 'Flat'
    $rb.TextAlign = 'MiddleCenter'
    $rb.BackColor = [Drawing.Color]::White
    $rb.FlatAppearance.CheckedBackColor = Get-Color $s.Fondo
    $rb.Font = New-Object Drawing.Font('Segoe UI', 10, [Drawing.FontStyle]::Bold)
    $rb.Add_Click({ Show-Sitio $this.Tag })
    $botonesSitio += $rb
    $x += 120
}

$lblUrls = Add-Control $pnlDescargas 'Label' 15 58 830 20 '' 'Top, Left, Right'
$txtUrls = Add-Control $pnlDescargas 'TextBox' 15 80 830 80 '' 'Top, Left, Right'
$txtUrls.AcceptsReturn = $true

[void](Add-Control $pnlDescargas 'Label' 15 170 160 20 'Calidad' 'Top, Left')
$cmbCalidad = Add-Control $pnlDescargas 'ComboBox' 15 192 170 26 '' 'Top, Left'
$cmbCalidad.DropDownStyle = 'DropDownList'
foreach ($q in $script:calidades.Keys) { [void]$cmbCalidad.Items.Add($q) }
$cmbCalidad.SelectedIndex = 0

[void](Add-Control $pnlDescargas 'Label' 200 170 90 20 'A la vez' 'Top, Left')
$numMax = Add-Control $pnlDescargas 'NumericUpDown' 200 192 60 26 '' 'Top, Left'
$numMax.Minimum = 1
$numMax.Maximum = 4
$numMax.Value = 2

[void](Add-Control $pnlDescargas 'Label' 275 170 200 20 'Guardar en' 'Top, Left')
$txtCarpeta = Add-Control $pnlDescargas 'TextBox' 275 192 380 26 ([Environment]::GetFolderPath('MyVideos')) 'Top, Left, Right'
$txtCarpeta.ReadOnly = $true
$btnCarpeta = Add-Control $pnlDescargas 'Button' 665 190 80 28 'Cambiar' 'Top, Right'
$btnAbrir = Add-Control $pnlDescargas 'Button' 755 190 90 28 'Abrir' 'Top, Right'

$btnDescargar = Add-Control $pnlDescargas 'Button' 15 232 130 34 'Descargar' 'Top, Left'
$btnCancelar = Add-Control $pnlDescargas 'Button' 155 232 160 34 'Cancelar selección' 'Top, Left'
$btnReintentar = Add-Control $pnlDescargas 'Button' 325 232 160 34 'Reintentar selección' 'Top, Left'
$btnQuitar = Add-Control $pnlDescargas 'Button' 685 232 160 34 'Quitar terminadas' 'Top, Right'

$grid = Add-Control $pnlDescargas 'DataGridView' 15 278 830 218 '' 'Top, Bottom, Left, Right'
$grid.AllowUserToAddRows = $false
$grid.AllowUserToDeleteRows = $false
$grid.AllowUserToResizeRows = $false
$grid.ReadOnly = $true
$grid.RowHeadersVisible = $false
$grid.RowTemplate.Height = 26
$grid.SelectionMode = 'FullRowSelect'
$grid.BackgroundColor = [Drawing.Color]::White
$grid.ColumnHeadersHeightSizeMode = 'AutoSize'
$columnas = @(@('Numero', '#', 36), @('Sitio', 'Sitio', 70), @('Video', 'Vídeo', 0), @('Estado', 'Estado', 115), @('Progreso', 'Progreso', 150), @('Velocidad', 'Velocidad', 95), @('Queda', 'Queda', 70))
foreach ($c in $columnas) {
    $col = New-Object Windows.Forms.DataGridViewTextBoxColumn
    $col.Name = $c[0]
    $col.HeaderText = $c[1]
    $col.SortMode = 'NotSortable'
    if ($c[2] -eq 0) { $col.AutoSizeMode = 'Fill' } else { $col.Width = $c[2] }
    [void]$grid.Columns.Add($col)
}
# Evita el parpadeo al actualizar las barras.
[Windows.Forms.DataGridView].GetProperty('DoubleBuffered', [Reflection.BindingFlags]'Instance, NonPublic').SetValue($grid, $true, $null)

$lblEstado = Add-Control $pnlDescargas 'Label' 15 504 830 22 'Pega los enlaces y pulsa Descargar.' 'Bottom, Left, Right'
$txtLog = Add-Control $pnlDescargas 'TextBox' 15 528 830 97 '' 'Bottom, Left, Right'
$txtLog.ReadOnly = $true

function Show-Sitio([string]$nombre) {
    $s = $script:sitios[$nombre]
    $script:sitioActual = $s
    foreach ($rb in $botonesSitio) {
        $activo = $rb.Tag -eq $nombre
        $rb.Checked = $activo
        $rb.ForeColor = if ($activo) { [Drawing.Color]::FromName($script:sitios[$rb.Tag].Letra) } else { [Drawing.Color]::Black }
    }
    $lblUrls.Text = "Enlaces de $nombre, uno por línea. Por ejemplo: $($s.Ejemplo)"
    $form.Text = "Descargador de vídeos a mp4 - $nombre"
    $pnlInicio.Visible = $false
    $pnlDescargas.Visible = $true
    [void]$txtUrls.Focus()
}

$timer = New-Object Windows.Forms.Timer
$timer.Interval = 150

$btnDescargar.Add_Click({ Add-Enlaces })
$btnCancelar.Add_Click({ foreach ($fila in @($grid.SelectedRows)) { Stop-Descarga $fila.Tag } })
$btnReintentar.Add_Click({ Restart-Seleccionadas })
$btnQuitar.Add_Click({ Remove-Terminadas })
$timer.Add_Tick({ Update-Cola })
$btnAbrir.Add_Click({
    if (Test-Path -LiteralPath $txtCarpeta.Text) { Start-Process explorer.exe -ArgumentList "`"$($txtCarpeta.Text)`"" }
})
$btnCarpeta.Add_Click({
    $dlg = New-Object Windows.Forms.FolderBrowserDialog
    $dlg.SelectedPath = $txtCarpeta.Text
    if ($dlg.ShowDialog($form) -eq 'OK') { $txtCarpeta.Text = $dlg.SelectedPath }
    $dlg.Dispose()
})
$grid.Add_CellPainting({
    param($origen, $e)
    if ($e.RowIndex -lt 0 -or $grid.Columns[$e.ColumnIndex].Name -ne 'Progreso') { return }
    $pct = [double]$e.Value
    $r = $e.CellBounds
    $e.PaintBackground($r, $true)
    $zona = New-Object Drawing.Rectangle(($r.X + 4), ($r.Y + 4), ($r.Width - 9), ($r.Height - 9))
    $e.Graphics.FillRectangle([Drawing.Brushes]::Gainsboro, $zona)
    $e.Graphics.FillRectangle([Drawing.Brushes]::LightGreen, $zona.X, $zona.Y, [int]($zona.Width * $pct / 100), $zona.Height)
    [Windows.Forms.TextRenderer]::DrawText($e.Graphics, ('{0:N0}%' -f $pct), $e.CellStyle.Font, $r, [Drawing.Color]::Black, [Windows.Forms.TextFormatFlags]'HorizontalCenter, VerticalCenter')
    $e.Handled = $true
})
$form.Add_FormClosing({
    param($origen, $e)
    $n = @(Get-PorEstado 'Descargando').Count
    if ($n -gt 0 -and $e.CloseReason -eq 'UserClosing') {
        $r = [Windows.Forms.MessageBox]::Show("Hay $n en curso. ¿Cerrar y cancelarlas?", 'Descargas en curso', 'YesNo', 'Question')
        if ($r -ne 'Yes') { $e.Cancel = $true; return }
    }
    $timer.Stop()
    foreach ($d in @(Get-PorEstado 'Descargando')) { Stop-Descarga $d }
})

$timer.Start()
[void]$form.ShowDialog()
