# Busca la última versión de Ol Producciones Mix para Windows y la instala sola, sin preguntas.
param([switch]$Manual)
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}
$Repo = 'OLProducciones/ol-producciones-mix-windows'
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

try {
    $resp = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repo/releases/latest" -Headers @{ 'User-Agent' = 'OlProduccionesMix' } -TimeoutSec 15
    $tag = $resp.tag_name
    if (-not (EsMasNueva $tag $Version)) {
        if ($Manual) {
            Add-Type -AssemblyName System.Windows.Forms
            [void][System.Windows.Forms.MessageBox]::Show("Ya tienes la última versión, la $Version.", 'Ol Producciones Mix', 'OK', 'Information')
        }
        exit 0
    }
    $asset = $resp.assets | Where-Object { $_.name -like '*.exe' } | Select-Object -First 1
    if (-not $asset) { exit 0 }
    try { (New-Object -ComObject SAPI.SpVoice).Speak("Ol Producciones Mix encontró la versión nueva $($tag -replace '[^0-9.]', '') y la está descargando. Cuando termine, el programa se cerrará un momento y volverá a abrir solo, ya actualizado.", 0) | Out-Null } catch {}
    $destino = Join-Path $env:TEMP $asset.name
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $destino -TimeoutSec 300
    try { (New-Object -ComObject SAPI.SpVoice).Speak("Descarga lista. El Mix se cierra un momento para actualizarse y vuelve a abrir solo. No apagues la computadora.", 0) | Out-Null } catch {}
    Start-Process -FilePath $destino -WindowStyle Hidden
} catch {
    if ($Manual) {
        Add-Type -AssemblyName System.Windows.Forms
        [void][System.Windows.Forms.MessageBox]::Show('No se pudo buscar actualizaciones. Revisa tu conexión a internet.', 'Ol Producciones Mix', 'OK', 'Error')
    }
}
