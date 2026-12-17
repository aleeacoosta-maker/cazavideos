# Descarga vídeos de Yandex en mp4, varios a la vez.
# Admite el buscador de vídeos de Yandex, Dzen y enlaces públicos de Yandex Disk.
# Necesita yt-dlp.exe en esta misma carpeta.
#
# Cómo funciona: cada enlace es una "descarga" de la lista $script:descargas.
# Un temporizador lee lo que escribe cada yt-dlp, actualiza su fila y, cuando
# queda un hueco libre, arranca la siguiente de la cola.

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Net.Http

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$script:http = New-Object Net.Http.HttpClient
$script:http.Timeout = [TimeSpan]::FromSeconds(25)
[void]$script:http.DefaultRequestHeaders.TryAddWithoutValidation('User-Agent', 'Mozilla/5.0 (Windows NT 10.0) WindowsPowerShell/5.1')

$script:ytDlp = Join-Path $PSScriptRoot 'yt-dlp.exe'
$script:descargas = New-Object 'Collections.Generic.List[object]'
$script:contador = 0

# Los primeros nombres (ultra...mobile) son las calidades de ok.ru, donde están
# muchos vídeos del buscador; las demás webs indican la altura en píxeles.
$script:calidades = [ordered]@{
    'La mejor disponible' = 'ultra/quad/full/hd/sd/low/lowest/mobile/b[ext=mp4]/b'
    'Hasta 1080p'         = 'full/hd/sd/low/lowest/mobile/b[ext=mp4][height<=1080]/b[ext=mp4][height<=?1080]'
    'Hasta 720p'          = 'hd/sd/low/lowest/mobile/b[ext=mp4][height<=720]/b[ext=mp4][height<=?720]'
    'Hasta 480p'          = 'sd/low/lowest/mobile/b[ext=mp4][height<=480]/b[ext=mp4][height<=?480]'
    'Hasta 360p'          = 'low/lowest/mobile/b[ext=mp4][height<=360]/b[ext=mp4][height<=?360]'
}

# --- Enlaces y argumentos ---

function ConvertTo-Enlace([string]$texto) {
    # Devuelve @{ Url; Id }, o $null si no es un enlace de Yandex con vídeo.
    # Solo llevan Id los del buscador, que hay que resolver antes de descargar.
    $texto = $texto.Trim()
    if ($texto -eq '' -or $texto -match '[\s"]') { return $null }
    if ($texto -notmatch '^[a-zA-Z][a-zA-Z0-9+.-]*://') { $texto = "https://$texto" }
    $uri = $null
    if (-not [Uri]::TryCreate($texto, [UriKind]::Absolute, [ref]$uri)) { return $null }
    if ($uri.Scheme -notin 'http', 'https') { return $null }
    $sitio = $uri.Host -replace '^(www|m)\.', ''
    $paises = '(ru|com|by|kz|uz|com\.tr)'

    if ($sitio -match "^(yandex\.$paises|ya\.ru)$" -and $uri.AbsolutePath -like '/video/*') {
        if ($uri.PathAndQuery -match '/preview/(\d+)' -or $uri.PathAndQuery -match '[?&]filmId=(\d+)') {
            return [pscustomobject]@{ Url = "https://yandex.ru/video/preview/$($Matches[1])"; Id = $Matches[1] }
        }
        return $null
    }
    $esDzen = $sitio -in 'dzen.ru', 'zen.yandex.ru'
    $esDisk = $sitio -match "^(yadi\.sk|disk\.yandex\.$paises)$" -and $uri.AbsolutePath -match '^/(i/|d/|public)'
    if ($esDzen -or $esDisk) { return [pscustomobject]@{ Url = $uri.AbsoluteUri; Id = $null } }
    return $null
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

function Get-Clave([string]$url, [string]$carpeta) {
    # Lo que va tras "?" no cambia el vídeo, salvo en /public?hash=... de Disk.
    if ($url -notmatch '[?&]hash=') { $url = ($url -split '\?')[0] }
    return "$url|$($carpeta.ToLowerInvariant())"
}

function Get-Argumentos([string]$url, [string]$carpeta, [string]$formato) {
    # Una barra final escaparía la comilla de cierre ("C:\"), así que se duplica.
    $carpeta = $carpeta -replace '\\+$', '\\'
    return @(
        '--ignore-config', '--no-playlist', '--newline', '--progress',
        '--windows-filenames', '--encoding utf-8',
        "-f `"$formato`"",
        "-P `"$carpeta`"",
        # La calidad va en el nombre para no reanudar una descarga con otra calidad.
        '-o "%(title).150B [%(id)s-%(format_id)s].%(ext)s"',
        '--progress-template "download:PROG|%(progress._percent_str)s|%(progress._speed_str)s|%(progress._eta_str)s"',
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
    if ($n['Descargando']) { $partes += "$($n['Descargando']) descargando" }
    if ($n['Buscando']) { $partes += "$($n['Buscando']) buscando" }
    if ($n['En cola']) { $partes += "$($n['En cola']) en cola" }
    if ($n['Listo']) { $partes += "$($n['Listo']) terminadas" }
    if ($n['Error']) { $partes += "$($n['Error']) con error" }
    if ($n['Cancelado']) { $partes += "$($n['Cancelado']) canceladas" }
    $lblEstado.Text = if ($partes) { $partes -join ', ' } else { 'Pega los enlaces y pulsa Descargar.' }
}

# --- Acciones ---

function Add-Enlaces {
    if (-not (Test-Path -LiteralPath $script:ytDlp)) {
        [void][Windows.Forms.MessageBox]::Show("Falta yt-dlp.exe. Tiene que estar en:`n$PSScriptRoot", 'Falta un archivo', 'OK', 'Warning')
        return
    }
    $carpeta = $txtCarpeta.Text
    if (-not (Test-Path -LiteralPath $carpeta -PathType Container)) {
        [void][Windows.Forms.MessageBox]::Show('La carpeta de destino no existe. Elige otra.', 'Carpeta no válida', 'OK', 'Warning')
        return
    }

    $noValidos = @()
    foreach ($texto in ($txtUrls.Text -split '\s+')) {
        if ($texto -eq '') { continue }
        $enlace = ConvertTo-Enlace $texto
        if (-not $enlace) { $noValidos += $texto; continue }
        $url = $enlace.Url
        $clave = Get-Clave $url $carpeta
        if (Get-PorEstado 'En cola', 'Buscando', 'Descargando' | Where-Object { $_.Clave -eq $clave }) {
            Write-Registro "Ya está en la lista: $url"
            continue
        }
        $script:contador++
        $i = $grid.Rows.Add([object[]]@($script:contador, $url, '', 0.0, '', ''))
        $d = [pscustomobject]@{
            Numero = $script:contador; Url = $url; Id = $enlace.Id; Clave = $clave; Carpeta = $carpeta
            Formato = $script:calidades[[string]$cmbCalidad.SelectedItem]
            Estado = ''; Fila = $grid.Rows[$i]; Proc = $null; Lectores = $null; Tareas = $null
            Archivo = $null; Cancelado = $false; Busqueda = $null; Destino = $null
        }
        $d.Fila.Tag = $d
        $script:descargas.Add($d)
        Set-Estado $d 'En cola'
    }
    # Los enlaces no válidos se quedan arriba para poder corregirlos.
    $txtUrls.Text = $noValidos -join [Environment]::NewLine
    foreach ($x in $noValidos) { Write-Registro "No es un enlace de vídeo de Yandex: $x" }
}

function Start-Descarga($d) {
    if (-not $d.Id) { Start-YtDlp $d $d.Url; return }
    # El buscador solo enlaza vídeos de otras webs: su página dice en cuál está.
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

function Update-Busqueda($d) {
    $tarea = $d.Busqueda
    if (-not $tarea.IsCompleted) { return }
    $d.Busqueda = $null
    $destino = $null
    $motivo = 'No se pudo abrir la página de Yandex.'
    if ($tarea.Status -eq 'RanToCompletion') {
        $r = $tarea.Result
        if ($r.RequestMessage.RequestUri.AbsolutePath -like '*captcha*') {
            $motivo = 'Yandex pide un captcha. Prueba más tarde.'
        }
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
    if ($linea -match '^PROG\|\s*([\d.]+)%\|(.*)\|(.*)$') {
        $d.Fila.Cells['Progreso'].Value = [double]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture)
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
        if (Test-EsTs $d.Archivo) { Write-Registro "[$($d.Numero)] Esta web lo reparte en trozos y queda en formato TS. Si no se abre, usa VLC." }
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
$form.Text = 'Descargar de Yandex a mp4'
$form.Font = New-Object Drawing.Font('Segoe UI', 9.5)
$form.ClientSize = New-Object Drawing.Size(820, 580)
$form.MinimumSize = New-Object Drawing.Size(760, 520)
$form.StartPosition = 'CenterScreen'

function Add-Control($tipo, $x, $y, $ancho, $alto, $texto, $anclaje) {
    $c = New-Object "Windows.Forms.$tipo"
    if ($c -is [Windows.Forms.TextBox] -and $alto -gt 30) { $c.Multiline = $true; $c.ScrollBars = 'Vertical' }
    $c.SetBounds($x, $y, $ancho, $alto)
    if ($texto) { $c.Text = $texto }
    $c.Anchor = $anclaje
    $form.Controls.Add($c)
    return $c
}

[void](Add-Control 'Label' 15 12 500 20 'Enlaces de Yandex (uno por línea)' 'Top, Left')
$txtUrls = Add-Control 'TextBox' 15 34 790 80 '' 'Top, Left, Right'
$txtUrls.AcceptsReturn = $true

[void](Add-Control 'Label' 15 124 160 20 'Calidad' 'Top, Left')
$cmbCalidad = Add-Control 'ComboBox' 15 146 170 26 '' 'Top, Left'
$cmbCalidad.DropDownStyle = 'DropDownList'
foreach ($q in $script:calidades.Keys) { [void]$cmbCalidad.Items.Add($q) }
$cmbCalidad.SelectedIndex = 0

[void](Add-Control 'Label' 200 124 90 20 'A la vez' 'Top, Left')
$numMax = Add-Control 'NumericUpDown' 200 146 60 26 '' 'Top, Left'
$numMax.Minimum = 1
$numMax.Maximum = 4
$numMax.Value = 2

[void](Add-Control 'Label' 275 124 200 20 'Guardar en' 'Top, Left')
$txtCarpeta = Add-Control 'TextBox' 275 146 340 26 ([Environment]::GetFolderPath('MyVideos')) 'Top, Left, Right'
$txtCarpeta.ReadOnly = $true
$btnCarpeta = Add-Control 'Button' 625 144 80 28 'Cambiar' 'Top, Right'
$btnAbrir = Add-Control 'Button' 715 144 90 28 'Abrir' 'Top, Right'

$btnDescargar = Add-Control 'Button' 15 186 130 34 'Descargar' 'Top, Left'
$btnCancelar = Add-Control 'Button' 155 186 160 34 'Cancelar selección' 'Top, Left'
$btnReintentar = Add-Control 'Button' 325 186 160 34 'Reintentar selección' 'Top, Left'
$btnQuitar = Add-Control 'Button' 645 186 160 34 'Quitar terminadas' 'Top, Right'

$grid = Add-Control 'DataGridView' 15 232 790 206 '' 'Top, Bottom, Left, Right'
$grid.AllowUserToAddRows = $false
$grid.AllowUserToDeleteRows = $false
$grid.AllowUserToResizeRows = $false
$grid.ReadOnly = $true
$grid.RowHeadersVisible = $false
$grid.RowTemplate.Height = 26
$grid.SelectionMode = 'FullRowSelect'
$grid.BackgroundColor = [Drawing.Color]::White
$grid.ColumnHeadersHeightSizeMode = 'AutoSize'
$columnas = @(@('Numero', '#', 36), @('Video', 'Vídeo', 0), @('Estado', 'Estado', 100), @('Progreso', 'Progreso', 150), @('Velocidad', 'Velocidad', 100), @('Queda', 'Queda', 75))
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

$lblEstado = Add-Control 'Label' 15 446 790 22 'Pega los enlaces y pulsa Descargar.' 'Bottom, Left, Right'
$txtLog = Add-Control 'TextBox' 15 470 790 95 '' 'Bottom, Left, Right'
$txtLog.ReadOnly = $true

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
