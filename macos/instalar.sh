#!/bin/bash
# Instala Cazavídeos en un Mac: baja con Homebrew los programas que necesita y crea la
# aplicación en la carpeta Aplicaciones de tu usuario. Se puede repetir para actualizar.
#
# La aplicación se crea aquí mismo, en tu Mac, así que macOS no la bloquea como a las que
# se bajan de internet sin firmar.
set -euo pipefail
aqui="$(cd "$(dirname "$0")" && pwd)"

parar() { printf '\n%s\n' "$1" >&2; exit 1; }

[ "$(uname -s)" = Darwin ] || parar 'Este instalador es para macOS. En Windows usa Descargador.bat.'
[ "$(uname -m)" = arm64 ] || parar 'Este instalador es para los Mac con chip de Apple (M1 o posterior). Homebrew ya no ofrece estos programas listos para los Mac con Intel.'
version="$(sw_vers -productVersion)"
[ "${version%%.*}" -ge 15 ] || parar "Hace falta macOS 15 o posterior, y este Mac tiene macOS $version."

brew="$(command -v brew || true)"
[ -n "$brew" ] || brew=/opt/homebrew/bin/brew
[ -x "$brew" ] || parar 'Falta Homebrew. Instálalo siguiendo los pasos de https://brew.sh y vuelve a ejecutar esto.'

echo 'Instalando yt-dlp, ffmpeg, deno y Python. La primera vez puede tardar unos minutos.'
"$brew" install yt-dlp ffmpeg deno python-tk

app="$HOME/Applications/Cazavídeos.app"
echo "Creando $app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$aqui/cazavideos.py" "$aqui/nucleo.py" "$aqui/icono.png" "$app/Contents/Resources/"

# LSArchitecturePriority evita que macOS pida instalar Rosetta por ser un script.
cat > "$app/Contents/Info.plist" <<'FIN'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Cazavídeos</string>
    <key>CFBundleDisplayName</key><string>Cazavídeos</string>
    <key>CFBundleIdentifier</key><string>local.cazavideos</string>
    <key>CFBundleExecutable</key><string>cazavideos</string>
    <key>CFBundleIconFile</key><string>icono</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>LSArchitecturePriority</key><array><string>arm64</string></array>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
FIN

# Busca el Python de Homebrew al abrir, para que siga funcionando cuando se actualice.
cat > "$app/Contents/MacOS/cazavideos" <<'FIN'
#!/bin/bash
recursos="$(cd "$(dirname "$0")/../Resources" && pwd)"
for python in /opt/homebrew/bin/python3 /opt/homebrew/bin/python3.[0-9]*; do
    if [ -x "$python" ] && "$python" -c 'import tkinter' 2>/dev/null; then
        exec "$python" "$recursos/cazavideos.py"
    fi
done
osascript -e 'display alert "Cazavídeos no encuentra Python" message "Vuelve a ejecutar instalar.sh."'
exit 1
FIN
chmod +x "$app/Contents/MacOS/cazavideos"

iconos="$(mktemp -d)/icono.iconset"
mkdir "$iconos"
for lado in 16 32 128; do
    sips -z "$lado" "$lado" "$aqui/icono.png" --out "$iconos/icon_${lado}x${lado}.png" >/dev/null
    sips -z $((lado * 2)) $((lado * 2)) "$aqui/icono.png" --out "$iconos/icon_${lado}x${lado}@2x.png" >/dev/null
done
cp "$aqui/icono.png" "$iconos/icon_256x256.png"
iconutil -c icns "$iconos" -o "$app/Contents/Resources/icono.icns"
rm -rf "$(dirname "$iconos")"

printf '\nListo. Cazavídeos está en la carpeta Aplicaciones de tu usuario.\nPara abrirlo: open "%s"\n' "$app"
