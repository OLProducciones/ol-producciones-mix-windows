# Busca la última versión de Ol Producciones Mix para Windows y la instala sola, sin preguntas.
# Consulta ligera: lee un archivo JSON crudo del repositorio (no gasta el límite de la API de GitHub).
param([switch]$Manual)
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}
$JsonUrl = 'https://raw.githubusercontent.com/OLProducciones/ol-producciones-mix-windows/main/version-windows.json'
$Dir = $PSScriptRoot
$Version = '1.0'
try { $Version = (Get-Content (Join-Path $Dir 'version.txt') -Raw).Trim() } catch {}

function EsMasNueva($tag, $actual) {
    $a = ($tag -replace '[^0-9.]', '') -split '\.'
    $b = ($actual -replace '[^0-9.]', '') -split '\.'
    for ($i = 0; $i -lt 4; $i++) {
        $x = if ($i -lt $a.Count) { [int]$a[$i] } else { 0 }
        $y = if ($i -lt $b.Count) { [int]$b[$i] } else { 0 }
        if ($x -ne $y) { return $x -gt $y }
    }
    return $false
}

if (-not $Manual) {
    try { $da = (Get-Content (Join-Path $Dir 'desarrollador-avanzado.txt') -Raw).Trim(); if ($da -eq '0') { exit 0 } } catch {}
}

# No actualizar si el programa está en uso (mezclando o grabando): la marca la escribe
# el Mix cada 15 segundos mientras suena; si es vieja, no cuenta.
$marca = Join-Path $env:TEMP 'OlProduccionesMix-en-uso.txt'
if (-not $Manual -and (Test-Path $marca)) {
    try {
        $edad = (Get-Date) - (Get-Item $marca).LastWriteTime
        if ($edad.TotalSeconds -lt 90) { exit 0 }
    } catch {}
}

try {
    $info = Invoke-RestMethod -Uri $JsonUrl -Headers @{ 'User-Agent' = 'OlProduccionesMix'; 'Cache-Control' = 'no-cache' } -TimeoutSec 15
    $tag = [string]$info.version
    if (-not (EsMasNueva $tag $Version)) {
        if ($Manual) {
            Add-Type -AssemblyName System.Windows.Forms
            [void][System.Windows.Forms.MessageBox]::Show("Ya tienes la última versión, la $Version.", 'Ol Producciones Mix', 'OK', 'Information')
        }
        exit 0
    }
    $url = [string]$info.url
    if (-not $url) { exit 0 }
    try { (New-Object -ComObject SAPI.SpVoice).Speak("Ol Producciones Mix encontró la versión nueva $tag y la está descargando. Cuando termine, el programa se cerrará un momento y volverá a abrir solo, ya actualizado.", 0) | Out-Null } catch {}
    $destino = Join-Path $env:TEMP ([IO.Path]::GetFileName($url))
    Invoke-WebRequest -Uri $url -OutFile $destino -TimeoutSec 300
    if ($info.sha256) {
        $real = (Get-FileHash -Algorithm SHA256 $destino).Hash.ToLower()
        if ($real -ne ([string]$info.sha256).ToLower()) { exit 0 }
    }
    try { (New-Object -ComObject SAPI.SpVoice).Speak("Descarga lista. El Mix se cierra un momento para actualizarse y vuelve a abrir solo. No apagues la computadora.", 0) | Out-Null } catch {}
    Start-Process -FilePath $destino -WindowStyle Hidden
} catch {
    if ($Manual) {
        Add-Type -AssemblyName System.Windows.Forms
        [void][System.Windows.Forms.MessageBox]::Show('No se pudo buscar actualizaciones. Revisa tu conexión a internet.', 'Ol Producciones Mix', 'OK', 'Error')
    }
}
