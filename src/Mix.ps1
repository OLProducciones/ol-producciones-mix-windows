# Ol Producciones Mix para Windows. Creado por Osvaldo Luis Ortiz Martínez.
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$Nombre = 'Ol Producciones Mix'
$Dir = $PSScriptRoot
# Carpeta de datos compartida con la versión nueva (C++): las dos leen y escriben lo mismo
$DirDatos = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'Ol Producciones Mix'
try { New-Item -ItemType Directory -Force -Path $DirDatos | Out-Null } catch {}
foreach ($f in @('historial-musica.txt','niveles.txt','tonos.txt','hotcues.txt','bpm.txt')) {
    try {
        $viejo = Join-Path $Dir $f
        $nuevo = Join-Path $DirDatos $f
        if (-not (Test-Path $nuevo) -and (Test-Path $viejo)) { Copy-Item -Path $viejo -Destination $nuevo -Force }
    } catch {}
}
try {
    if (-not (Test-Path (Join-Path $DirDatos 'Listas')) -and (Test-Path (Join-Path $Dir 'Listas'))) {
        Copy-Item -Path (Join-Path $Dir 'Listas') -Destination $DirDatos -Recurse -Force
    }
} catch {}
$Version = '1.21'
try { $Version = (Get-Content (Join-Path $Dir 'version.txt') -Raw).Trim() } catch {}

# Voz propia SOLO de respaldo (instrucción de Osvaldo, 7 dic 2026): con NVDA en marcha todo lo lee NVDA y el programa no habla (antes la voz propia se duplicaba con NVDA). El respaldo suena únicamente si NVDA no está abierto.
$voz = $null
try { Add-Type -AssemblyName System.Speech; $voz = New-Object System.Speech.Synthesis.SpeechSynthesizer } catch {}
$nvdaOk = $false
try {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace OlMix {
    public static class NvdaApi {
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern IntPtr LoadLibrary(string ruta);
        [DllImport("nvdaControllerClient.dll", CharSet = CharSet.Unicode)]
        public static extern uint nvdaController_testIfRunning();
        [DllImport("nvdaControllerClient.dll", CharSet = CharSet.Unicode)]
        public static extern uint nvdaController_speakText(string texto);
        [DllImport("nvdaControllerClient.dll", CharSet = CharSet.Unicode)]
        public static extern uint nvdaController_cancelSpeech();
    }
}
'@
    $arq = if ([Environment]::Is64BitProcess) { 'x64' } else { 'x86' }
    $dllNvda = Join-Path (Join-Path (Join-Path $Dir 'NVDA') $arq) 'nvdaControllerClient.dll'
    if (Test-Path $dllNvda) {
        if ([OlMix.NvdaApi]::LoadLibrary($dllNvda) -ne [IntPtr]::Zero) { $nvdaOk = $true }
    }
} catch {}
function NvdaActiva {
    if ($nvdaOk) {
        try { if ([OlMix.NvdaApi]::nvdaController_testIfRunning() -eq 0) { return $true } } catch {}
    }
    try { if (Get-Process nvda -ErrorAction Stop) { return $true } } catch {}
    return $false
}
function Decir($t) {
    if (NvdaActiva) {
        if ($nvdaOk) {
            try {
                [void][OlMix.NvdaApi]::nvdaController_cancelSpeech()
                [void][OlMix.NvdaApi]::nvdaController_speakText([string]$t)
            } catch {}
        }
        return
    }
    if ($voz) { try { $voz.SpeakAsyncCancelAll(); $voz.SpeakAsync($t) | Out-Null } catch {} }
}

# NAudio: motor de mezcla, eco, micrófono y grabación (si no carga, la app sigue con WMP sin esas funciones)
$naudioOk = $false
try {
    Add-Type -Path (Join-Path $Dir 'NAudio.Core.dll')
    Add-Type -Path (Join-Path $Dir 'NAudio.Wasapi.dll')
    $naudioOk = $true
} catch {}
# Piezas en C# ya compiladas (eco, velocidad, grabación, ritmos); si la DLL falta, se compilan al abrir como antes
$ayudaCargada = $false
if ($naudioOk) {
    try { Add-Type -Path (Join-Path $Dir 'OlMixAyuda.dll'); $ayudaCargada = $true } catch {}
}
$script:cap = $null
$script:writer = $null
$syncGrab = New-Object object
$carpetaGrabacion = ''
try { $carpetaGrabacion = (Get-Content (Join-Path $Dir 'carpeta-grabacion.txt') -Raw -Encoding UTF8).Trim() } catch {}
if ($carpetaGrabacion -and -not (Test-Path $carpetaGrabacion)) { $carpetaGrabacion = '' }

# Eco suave (se compila al abrir; si falla, todo suena normal sin eco)
$ecoOk = $ayudaCargada
$eqOk = $ayudaCargada
$lazoOk = $ayudaCargada
if ($naudioOk -and -not $ayudaCargada) {
    $cs = @'
using System;
namespace OlMix {
    public class VozFxProvider : NAudio.Wave.ISampleProvider {
        private readonly NAudio.Wave.ISampleProvider src;
        private readonly float[] ebuf; private readonly int elen; private readonly float efb, emix;
        private int epos;
        private readonly float[][] cbuf; private readonly int[] clen; private readonly int[] cpos;
        private readonly float cfb = 0.72f;
        private readonly float[] abuf; private readonly int alen; private int apos; private readonly float ag = 0.5f;
        private readonly float rmix;
        public VozFxProvider(NAudio.Wave.ISampleProvider s, int delaySamples, float echoFb, float echoMix, int baseComb, float reverbMix) {
            src = s; elen = delaySamples < 1 ? 1 : delaySamples; efb = echoFb; emix = echoMix;
            ebuf = new float[elen]; epos = 0;
            clen = new int[] { baseComb, (int)(baseComb * 1.25), (int)(baseComb * 1.38) };
            cbuf = new float[3][]; cpos = new int[3];
            for (int i = 0; i < 3; i++) { cbuf[i] = new float[clen[i] < 1 ? 1 : clen[i]]; cpos[i] = 0; }
            alen = (int)(baseComb * 0.37) < 1 ? 1 : (int)(baseComb * 0.37);
            abuf = new float[alen]; apos = 0;
            rmix = reverbMix;
        }
        public NAudio.Wave.WaveFormat WaveFormat { get { return src.WaveFormat; } }
        public int Read(float[] buffer, int offset, int count) {
            int n = src.Read(buffer, offset, count);
            for (int i = 0; i < n; i++) {
                float x = buffer[offset + i];
                float eco = ebuf[epos];
                ebuf[epos] = x + eco * efb;
                epos = (epos + 1) % elen;
                float xe = x * (1f - emix) + (x + eco) * emix;
                float r = 0f;
                for (int c = 0; c < 3; c++) {
                    float cv = cbuf[c][cpos[c]];
                    cbuf[c][cpos[c]] = xe + cv * cfb;
                    cpos[c] = (cpos[c] + 1) % clen[c];
                    r += cv;
                }
                r /= 3f;
                float av = abuf[apos];
                abuf[apos] = r + av * ag;
                apos = (apos + 1) % alen;
                float rev = av - ag * r;
                buffer[offset + i] = xe * (1f - rmix) + (xe + rev) * rmix;
            }
            return n;
        }
    }
    public class EcoProvider : NAudio.Wave.ISampleProvider {
        private readonly NAudio.Wave.ISampleProvider src;
        private readonly float[] buf;
        private readonly int len;
        private readonly float fb, mix;
        private int pos;
        private bool dirty;
        public volatile bool Activo;
        public EcoProvider(NAudio.Wave.ISampleProvider s, int delaySamples, float feedback, float mixLevel) {
            src = s; len = delaySamples < 1 ? 1 : delaySamples; fb = feedback; mix = mixLevel;
            buf = new float[len]; pos = 0;
        }
        public NAudio.Wave.WaveFormat WaveFormat { get { return src.WaveFormat; } }
        public int Read(float[] buffer, int offset, int count) {
            int n = src.Read(buffer, offset, count);
            if (!Activo) {
                if (dirty) { Array.Clear(buf, 0, len); dirty = false; }
                return n;
            }
            dirty = true;
            for (int i = 0; i < n; i++) {
                float eco = buf[pos];
                float x = buffer[offset + i];
                buf[pos] = x + eco * fb;
                float y = x + eco * mix;
                if (y > 1f) y = 1f; else if (y < -1f) y = -1f;
                buffer[offset + i] = y;
                pos = (pos + 1) % len;
            }
            return n;
        }
    }
}
'@
    try {
        Add-Type -TypeDefinition $cs -ReferencedAssemblies (Join-Path $Dir 'NAudio.Core.dll')
        $ecoOk = $true
    } catch {}
}

$velOk = $ayudaCargada
if ($naudioOk -and -not $ayudaCargada) {
    $cs2 = @'
using System;
namespace OlMix {
    public class VelocidadProvider : NAudio.Wave.ISampleProvider {
        private readonly NAudio.Wave.ISampleProvider src;
        private readonly int ch;
        private readonly float[] buf;
        private readonly int cap;
        private int bufFrames;
        private double pos;
        private bool eof;
        public volatile float Rate = 1f;
        public VelocidadProvider(NAudio.Wave.ISampleProvider s) {
            src = s; ch = s.WaveFormat.Channels; cap = 8192;
            buf = new float[cap * ch]; bufFrames = 0; pos = 0; eof = false;
        }
        public NAudio.Wave.WaveFormat WaveFormat { get { return src.WaveFormat; } }
        private void Fill() {
            int drop = (int)pos;
            if (drop > 0) {
                int keep = bufFrames - drop;
                if (keep > 0) Array.Copy(buf, drop * ch, buf, 0, keep * ch); else keep = 0;
                bufFrames = keep; pos -= drop;
            }
            int space = (cap - bufFrames) * ch;
            if (space > 0) {
                int n = src.Read(buf, bufFrames * ch, space);
                if (n <= 0) eof = true; else bufFrames += n / ch;
            }
        }
        public int Read(float[] buffer, int offset, int count) {
            int frames = count / ch;
            int done = 0;
            float rate = Rate;
            if (rate < 0.5f) rate = 0.5f; else if (rate > 2f) rate = 2f;
            for (int f = 0; f < frames; f++) {
                while (((int)pos + 1) >= bufFrames && !eof) Fill();
                if (((int)pos + 1) >= bufFrames) break;
                int i0 = (int)pos;
                float fr = (float)(pos - i0);
                for (int c = 0; c < ch; c++) {
                    float a = buf[i0 * ch + c];
                    float b = buf[(i0 + 1) * ch + c];
                    buffer[offset + done * ch + c] = a + (b - a) * fr;
                }
                done++;
                pos += rate;
            }
            return done * ch;
        }
    }
    public static class Bpm {
        public static double Detect(NAudio.Wave.ISampleProvider sp) {
            int ch = sp.WaveFormat.Channels;
            int sr = sp.WaveFormat.SampleRate;
            int maxFrames = sr * 75;
            int hop = sr / 200;
            if (hop < 1) hop = 1;
            float[] tmp = new float[hop * ch];
            System.Collections.Generic.List<double> env = new System.Collections.Generic.List<double>();
            int total = 0;
            while (total < maxFrames) {
                int got = 0;
                while (got < tmp.Length) {
                    int n = sp.Read(tmp, got, tmp.Length - got);
                    if (n <= 0) break;
                    got += n;
                }
                if (got < tmp.Length) break;
                double e = 0;
                for (int i = 0; i < hop; i++) {
                    double m = 0;
                    for (int c = 0; c < ch; c++) m += tmp[i * ch + c];
                    m /= ch;
                    e += m * m;
                }
                env.Add(Math.Sqrt(e / hop));
                total += hop;
            }
            if (env.Count < 1000) return 0;
            int N = env.Count - 1;
            double[] on = new double[N];
            double mean = 0;
            for (int i = 1; i < env.Count; i++) {
                double d = env[i] - env[i - 1];
                on[i - 1] = d > 0 ? d : 0;
                mean += on[i - 1];
            }
            mean /= N;
            for (int i = 0; i < N; i++) on[i] -= mean;
            int lo = (int)(12000.0 / 180.0);
            int hi = (int)(12000.0 / 70.0);
            int maxLag = hi * 4 + 2;
            if (maxLag >= N - 10) return 0;
            double[] a = new double[maxLag + 2];
            for (int l = lo - 1; l <= maxLag; l++) {
                double s = 0;
                for (int i = 0; i < N - l; i++) s += on[i] * on[i + l];
                a[l] = s / (N - l);
            }
            int best = -1; double bs = double.MinValue;
            for (int l = lo; l <= hi; l++) {
                double sc = a[l] + a[2 * l] + a[3 * l] + a[4 * l];
                if (sc > bs) { bs = sc; best = l; }
            }
            if (best < 0) return 0;
            double y0 = a[best - 1], y1 = a[best], y2 = a[best + 1];
            double dd = y0 - 2 * y1 + y2;
            double off = dd != 0 ? 0.5 * (y0 - y2) / dd : 0;
            double bpm = 12000.0 / (best + off);
            while (bpm < 80) bpm *= 2;
            while (bpm >= 160) bpm /= 2;
            return Math.Round(bpm, 1);
        }
    }
}
'@
    try {
        Add-Type -TypeDefinition $cs2 -ReferencedAssemblies (Join-Path $Dir 'NAudio.Core.dll')
        $velOk = $true
    } catch {}
}

# Grabación de la mezcla: solo el audio del propio programa (platos, ritmos, efectos y micrófono), sin la voz del lector de pantalla
$tapOk = $ayudaCargada
if ($naudioOk -and -not $ayudaCargada) {
    $cs4 = @'
using System;
using System.Collections.Generic;
namespace OlMix {
    public static class Grabador {
        public static volatile bool Activo;
        internal static object Lk = new object();
        internal static List<Tap> Taps = new List<Tap>();
        public static void Registrar(Tap t) { lock (Lk) { Taps.Add(t); } }
        public static void Vaciar() { lock (Lk) { foreach (Tap t in Taps) t.Limpiar(); } }
        public static byte[] MezclarPcm(int frames) {
            int n = frames * 2;
            float[] o = new float[n];
            int ahora = Environment.TickCount;
            lock (Lk) {
                for (int k = Taps.Count - 1; k >= 0; k--) {
                    Tap t = Taps[k];
                    if (unchecked(ahora - t.Ultimo) > 5000 && t.Pendiente() == 0) { Taps.RemoveAt(k); continue; }
                    t.Sacar(o, n);
                }
            }
            byte[] bytes = new byte[n * 2];
            for (int i = 0; i < n; i++) {
                float v = o[i];
                if (v > 1f) v = 1f;
                if (v < -1f) v = -1f;
                short sh = (short)(v * 32767f);
                bytes[i * 2] = (byte)(sh & 0xff);
                bytes[i * 2 + 1] = (byte)((sh >> 8) & 0xff);
            }
            return bytes;
        }
    }
    public class Tap : NAudio.Wave.ISampleProvider {
        private NAudio.Wave.ISampleProvider src;
        private Queue<float> cola = new Queue<float>();
        private double fase;
        private float prevL, prevR;
        private int ch, sr;
        public int Ultimo;
        public Tap(NAudio.Wave.ISampleProvider origen) {
            src = origen;
            ch = origen.WaveFormat.Channels;
            sr = origen.WaveFormat.SampleRate;
            Ultimo = Environment.TickCount;
        }
        public NAudio.Wave.WaveFormat WaveFormat { get { return src.WaveFormat; } }
        public int Pendiente() { lock (cola) { return cola.Count; } }
        public void Limpiar() { lock (cola) { cola.Clear(); } fase = 0; }
        public void Sacar(float[] o, int n) {
            lock (cola) {
                for (int i = 0; i < n && cola.Count > 0; i++) o[i] += cola.Dequeue();
            }
        }
        public int Read(float[] buffer, int offset, int count) {
            int n = src.Read(buffer, offset, count);
            Ultimo = Environment.TickCount;
            if (Grabador.Activo && n > 0 && ch > 0) Copiar(buffer, offset, n);
            return n;
        }
        private void Copiar(float[] b, int off, int n) {
            int frames = n / ch;
            if (frames < 1) return;
            double paso = sr / 44100.0;
            lock (cola) {
                if (cola.Count > 44100 * 2 * 20) return;
                for (int j = 0; ; j++) {
                    double p = fase + j * paso;
                    int i0 = (int)Math.Floor(p);
                    if (i0 + 1 >= frames) { fase = p - frames; break; }
                    double fr = p - i0;
                    float l0, r0;
                    if (i0 < 0) { l0 = prevL; r0 = prevR; }
                    else { l0 = b[off + i0 * ch]; r0 = ch > 1 ? b[off + i0 * ch + 1] : l0; }
                    float l1 = b[off + (i0 + 1) * ch];
                    float r1 = ch > 1 ? b[off + (i0 + 1) * ch + 1] : l1;
                    cola.Enqueue((float)(l0 + (l1 - l0) * fr));
                    cola.Enqueue((float)(r0 + (r1 - r0) * fr));
                }
                prevL = b[off + (frames - 1) * ch];
                prevR = ch > 1 ? b[off + (frames - 1) * ch + 1] : prevL;
            }
        }
    }
}
'@
    try {
        Add-Type -TypeDefinition $cs4 -ReferencedAssemblies (Join-Path $Dir 'NAudio.Core.dll')
        $tapOk = $true
    } catch {}
}
$script:masterVol = 100
$script:volMic = 100
$script:masters = New-Object System.Collections.ArrayList
function Tapear($prov) {
    try {
        $mv = New-Object NAudio.Wave.SampleProviders.VolumeSampleProvider($prov)
        $mv.Volume = $script:masterVol / 100.0
        [void]$script:masters.Add($mv)
        $prov = $mv
    } catch {}
    if ($tapOk) {
        try { $t = New-Object OlMix.Tap($prov); [OlMix.Grabador]::Registrar($t); return $t } catch {}
    }
    return $prov
}
$script:salidaCanalesOk = $ayudaCargada
$script:devMasterId = ''; $script:parMaster = 0
$script:devAudifId = ''; $script:parAudif = 0
$script:devMicId = ''; $script:canalMic = 0
try {
    $ld = Get-Content (Join-Path $Dir 'dispositivos.txt') -Encoding UTF8
    if ($ld.Count -ge 6) {
        $script:devMasterId = "$($ld[0])".Trim(); $script:parMaster = [int]"$($ld[1])".Trim()
        $script:devAudifId = "$($ld[2])".Trim(); $script:parAudif = [int]"$($ld[3])".Trim()
        $script:devMicId = "$($ld[4])".Trim(); $script:canalMic = [int]"$($ld[5])".Trim()
    }
} catch {}
function GuardarDispositivos {
    try { Set-Content -Path (Join-Path $Dir 'dispositivos.txt') -Value @($script:devMasterId, $script:parMaster, $script:devAudifId, $script:parAudif, $script:devMicId, $script:canalMic) -Encoding UTF8 } catch {}
}
$script:fxOuts = New-Object System.Collections.ArrayList
$script:ultimoErrorAudio = ''
function RegistroAudio($t) {
    try { Add-Content -Path (Join-Path $env:TEMP 'OlProduccionesMix-audio.log') -Value ("{0} {1}" -f (Get-Date -Format 's'), $t) } catch {}
}
function CrearSalida($prov) { return (CrearSalidaEn $script:devMasterId $script:parMaster $prov) }
function CrearSalidaEn($devId, $par, $prov) {
    if ($devId) {
        try {
            $en = New-Object NAudio.CoreAudioApi.MMDeviceEnumerator
            $dev = $en.GetDevice($devId)
            if ($par -gt 0 -and $script:salidaCanalesOk) {
                $err = ''
                $o2 = [OlMix.SalidaCanales]::Crear($devId, $par, $prov, [ref]$err)
                if ($o2 -ne $null) { return ,$o2 }
                RegistroAudio ("Salida por canales fallo: $err; uso el modo normal")
            }
            $o = New-Object NAudio.Wave.WasapiOut($dev, ([NAudio.CoreAudioApi.AudioClientShareMode]::Shared), $true, 100)
            try { $o.Init($prov) }
            catch {
                try { $o.Dispose() } catch {}
                $o = New-Object NAudio.Wave.WasapiOut($dev, ([NAudio.CoreAudioApi.AudioClientShareMode]::Shared), $true, 100)
                $o.Init((New-Object NAudio.Wave.SampleProviders.SampleToWaveProvider($prov)))
            }
            return ,$o
        } catch { RegistroAudio ("Dispositivo elegido no disponible, uso el predeterminado: " + $_.Exception.Message) }
    }
    $o = New-Object NAudio.Wave.WasapiOut
    try { $o.Init($prov) }
    catch {
        RegistroAudio ("Init directo fallo: " + $_.Exception.Message)
        try { $o.Dispose() } catch {}
        $o = New-Object NAudio.Wave.WasapiOut
        $o.Init((New-Object NAudio.Wave.SampleProviders.SampleToWaveProvider($prov)))
    }
    return ,$o
}
function TocarFxNaudio($ruta) {
    if (-not $tapOk) { return $false }
    try {
        foreach ($f in @($script:fxOuts)) {
            if ($f.O.PlaybackState -eq 'Stopped') {
                try { $f.O.Dispose() } catch {}
                try { $f.R.Dispose() } catch {}
                [void]$script:fxOuts.Remove($f)
            }
        }
        $rd = New-Object NAudio.Wave.WaveFileReader($ruta)
        $sp = [NAudio.Wave.WaveExtensionMethods]::ToSampleProvider($rd)
        $o = CrearSalida (Tapear $sp)
        $o.Play()
        [void]$script:fxOuts.Add(@{ O = $o; R = $rd; Archivo = $ruta })
        return $true
    } catch { $script:ultimoErrorAudio = $_.Exception.Message; RegistroAudio ("Efecto " + $ruta + ": " + $_.Exception.Message); return $false }
}
function PararFx($ruta) {
    $parado = $false
    foreach ($f in @($script:fxOuts)) {
        if ($f.Archivo -eq $ruta) {
            try { $f.O.Stop() } catch {}
            try { $f.O.Dispose() } catch {}
            try { $f.R.Dispose() } catch {}
            [void]$script:fxOuts.Remove($f)
            $parado = $true
        }
    }
    if ($script:fxWmpArchivo -eq $ruta) {
        try { $reproductorFx.Stop() } catch {}
        $script:fxWmpArchivo = ''
        $parado = $true
    }
    return $parado
}

# Ritmos (pads musicales): lazos de percusión que suenan encima de las canciones
$lazoOk = $ayudaCargada
if ($naudioOk -and -not $ayudaCargada) {
    $cs3 = @'
using System;
using System.Collections.Generic;
namespace OlMix {
    public class LazoProvider : NAudio.Wave.ISampleProvider {
        private float[] datos;
        private int pos;
        private NAudio.Wave.WaveFormat fmt;
        public LazoProvider(string ruta) {
            using (NAudio.Wave.WaveFileReader r = new NAudio.Wave.WaveFileReader(ruta)) {
                NAudio.Wave.ISampleProvider sp = NAudio.Wave.WaveExtensionMethods.ToSampleProvider(r);
                fmt = sp.WaveFormat;
                List<float> l = new List<float>();
                float[] buf = new float[8192];
                int n;
                while ((n = sp.Read(buf, 0, buf.Length)) > 0) {
                    for (int i = 0; i < n; i++) l.Add(buf[i]);
                }
                datos = l.ToArray();
            }
        }
        public NAudio.Wave.WaveFormat WaveFormat { get { return fmt; } }
        public int Read(float[] buffer, int offset, int count) {
            if (datos.Length == 0) return 0;
            for (int i = 0; i < count; i++) {
                buffer[offset + i] = datos[pos];
                pos++;
                if (pos >= datos.Length) pos = 0;
            }
            return count;
        }
    }
}
'@
    try {
        Add-Type -TypeDefinition $cs3 -ReferencedAssemblies (Join-Path $Dir 'NAudio.Core.dll')
        $lazoOk = $true
    } catch {}
}

$pads = @(
    @{ Nombre = 'Tambores'; Archivo = 'ritmo-tambores.wav' },
    @{ Nombre = 'Güiro de merengue'; Archivo = 'ritmo-guiro.wav' },
    @{ Nombre = 'Merengue con bombo'; Archivo = 'ritmo-merengue-bombo.wav' },
    @{ Nombre = 'Cumbia'; Archivo = 'ritmo-cumbia.wav' },
    @{ Nombre = 'Bachata'; Archivo = 'ritmo-bachata.wav' },
    @{ Nombre = 'Salsa'; Archivo = 'ritmo-salsa.wav' },
    @{ Nombre = 'Reguetón'; Archivo = 'ritmo-regueton.wav' },
    @{ Nombre = 'Electrónica'; Archivo = 'ritmo-electronica.wav' },
    @{ Nombre = 'Congas'; Archivo = 'ritmo-congas.wav' },
    @{ Nombre = 'House'; Archivo = 'ritmo-house.wav' }
)
$fxPagina = @(
    @{ Nombre = 'Sirena de discoteca'; Archivo = 'sirena.wav' },
    @{ Nombre = 'Aplausos'; Archivo = 'aplausos.wav' },
    @{ Nombre = 'Risa del público'; Archivo = 'risa.wav' },
    @{ Nombre = 'Corneta reggaetón'; Archivo = 'corneta.wav' },
    @{ Nombre = 'Bajo'; Archivo = 'bajo.wav' },
    @{ Nombre = 'Campana'; Archivo = 'campana.wav' },
    @{ Nombre = 'Flanger'; Archivo = 'flanger.wav' },
    @{ Nombre = 'Láser'; Archivo = 'laser.wav' },
    @{ Nombre = 'Silbato'; Archivo = 'silbato.wav' },
    @{ Nombre = 'Trompeta'; Archivo = 'trompeta.wav' }
)
$script:paginaActual = 0
$nombrePaginas = @('pads de ritmo', 'efectos')

$script:salidasRitmo = @{}

function ParaRitmo($clave) {
    try {
        if ($script:salidasRitmo.ContainsKey($clave)) {
            $o = $script:salidasRitmo[$clave]
            try { $o.Stop() } catch {}
            try { $o.Dispose() } catch {}
            $script:salidasRitmo.Remove($clave)
            return $true
        }
    } catch {}
    return $false
}
function ArrancaRitmo($clave, $archivo) {
    $ruta = Join-Path (Join-Path $Dir 'Pads') $archivo
    if (-not (Test-Path $ruta)) { $script:ultimoErrorAudio = 'no encuentro el archivo ' + $archivo; RegistroAudio ("Falta " + $ruta); return $false }
    try {
        $lazo = New-Object OlMix.LazoPlatoProvider($ruta)
        $o = CrearSalida (Tapear $lazo)
        $o.Play()
        $script:salidasRitmo[$clave] = $o
        return $true
    } catch { $script:ultimoErrorAudio = $_.Exception.Message; RegistroAudio ("Pad " + $ruta + ": " + $_.Exception.Message); return $false }
}
function AlternarPad($indice) {
    if (-not $lazoOk) { EstablecerEstado 'Los pads no están disponibles en esta computadora.'; return }
    $pd = $pads[$indice]
    $clave = "pad$indice"
    if (ParaRitmo $clave) { EstablecerEstado ("Pad " + $pd.Nombre + " apagado."); return }
    if (ArrancaRitmo $clave $pd.Archivo) { EstablecerEstado ("Pad " + $pd.Nombre + " encendido. Se repite hasta que lo apagues con la misma tecla.") }
    else { EstablecerEstado ("No se pudo encender el pad " + $pd.Nombre + ". Motivo: " + $script:ultimoErrorAudio) }
}
function TocarItem($indice) {
    if ($script:paginaActual -eq 0) { AlternarPad $indice; return }
    $fx = $fxPagina[$indice]
    TocarArchivoFx $fx.Archivo $fx.Nombre
}
function CambiarPagina {
    $script:paginaActual = 1 - $script:paginaActual
    if ($script:paginaActual -eq 0) { $nombres = ($pads | ForEach-Object { $_.Nombre }) -join ', ' }
    else { $nombres = ($fxPagina | ForEach-Object { $_.Nombre }) -join ', ' }
    EstablecerEstado ("Página " + ($script:paginaActual + 1) + ": " + $nombrePaginas[$script:paginaActual] + ". Teclas 1 a 9 y 0: " + $nombres + ". Control K cambia de página.")
}
function ApagarRitmos {
    foreach ($k in @($script:salidasRitmo.Keys)) { ParaRitmo $k | Out-Null }
}


$ecoMusica = $false
$ecoMic = $false
$ecoActivo = $false

# Micrófono
$micActivo = $false
$script:micCap = $null
$script:micBuf = $null
$script:micOut = $null

# Diez platos
$platos = @()
for ($i = 0; $i -lt 10; $i++) {
    $w = New-Object -ComObject WMPlayer.OCX
    $w.settings.volume = 80
    $platos += [pscustomobject]@{
        Num = $i + 1
        Modo = ''
        Wmp = $w
        Reader = $null
        Salida = $null
        Vol = $null
        Eco = $null
        Vel = $null
        Bpm = 0
        BpmArchivo = ''
        Cadena = $null
        Tap = $null
        TapLimpio = $null
        EnCue = $false
        Archivo = ''
        Sonando = $false
        VolObjetivo = 80
        FadeActivo = $false
        FadeDestino = 80
        AvisoAuto = $false
        Cue = $null
        CueEscuchando = $false
        Eq = $null
        Lazo = $null
        LazoInicio = $null
        LazoTiempos = 0
        Flan = $null
        Rev = $null
        MT = $null
        FrenoTimer = $null
        FrenoBase = 1.0
        FrenoFactor = 1.0
        BendBase = $null
        Avisos = @{}
        LabelArchivo = $null
        BotonPlay = $null
        Barra = $null
    }
}

$form = New-Object System.Windows.Forms.Form
$form.Text = "$Nombre - creado por Osvaldo Luis Ortiz Martínez"
$form.Width = 760; $form.Height = 820; $form.StartPosition = 'CenterScreen'
$form.Font = New-Object System.Drawing.Font('Segoe UI', 12)
$form.KeyPreview = $true

$estado = New-Object System.Windows.Forms.Label
$estado.Dock = 'Top'; $estado.Height = 40; $estado.TextAlign = 'MiddleCenter'
$estado.AccessibleName = 'Estado'
$estado.Text = 'Inicializando. Conectándose a Ol Producciones Mix. Espera un momento.'
function EstablecerEstado($t) { $estado.Text = $t; Decir $t }

$panel = New-Object System.Windows.Forms.FlowLayoutPanel
$panel.Dock = 'Fill'; $panel.FlowDirection = 'TopDown'; $panel.WrapContents = $false
$panel.AutoScroll = $true; $panel.Padding = '10,4,10,10'
$form.Controls.Add($panel)
$form.Controls.Add($estado)

function NombreCorto($ruta) {
    if ([string]::IsNullOrWhiteSpace($ruta)) { return 'sin música' }
    return [IO.Path]::GetFileName($ruta)
}

function LiberarPlato($pl) {
    try { if ($pl.Salida) { $pl.Salida.Stop(); $pl.Salida.Dispose() } } catch {}
    try { if ($pl.Reader) { $pl.Reader.Dispose() } } catch {}
    $pl.Salida = $null; $pl.Reader = $null; $pl.Vol = $null; $pl.Eco = $null; $pl.Vel = $null
    $pl.Cadena = $null; $pl.Tap = $null; $pl.TapLimpio = $null; $pl.EnCue = $false
    $pl.Modo = ''
}

function NuevaCadenaPlana($pl) {
    # Cadena minima de emergencia: lector, volumen y salida, sin efectos.
    $prov = [NAudio.Wave.WaveExtensionMethods]::ToSampleProvider($pl.Reader)
    $pl.Vol = New-Object NAudio.Wave.SampleProviders.VolumeSampleProvider($prov)
    $pl.Vol.Volume = $pl.VolObjetivo / 100.0
    return (Tapear $pl.Vol)
}
function NuevaCadena($pl) {
    try {
    $prov = [NAudio.Wave.WaveExtensionMethods]::ToSampleProvider($pl.Reader)
    $pl.Lazo = $null
    if ($lazoOk) {
        try { $pl.Lazo = New-Object OlMix.LazoPlatoProvider($prov, $pl.Reader); $prov = $pl.Lazo } catch { $pl.Lazo = $null }
    }
    $pl.Voz = $null
    if ($lazoOk) {
        try { $pl.Voz = New-Object OlMix.VozProvider($prov); $prov = $pl.Voz } catch { $pl.Voz = $null }
    }
    $pl.MT = $null
    if ($lazoOk) {
        try { $pl.MT = New-Object OlMix.MasterTempoProvider($prov); $prov = $pl.MT } catch { $pl.MT = $null }
    }
    $pl.Vel = $null
    if ($velOk) {
        try { $vel = New-Object OlMix.VelocidadProvider($prov); $pl.Vel = $vel; $prov = $vel } catch { $pl.Vel = $null }
    }
    $pl.Vol = New-Object NAudio.Wave.SampleProviders.VolumeSampleProvider($prov)
    $pl.Vol.Volume = $pl.VolObjetivo / 100.0
    $cad = $pl.Vol
    $pl.Eq = $null
    if ($eqOk) {
        try { $pl.Eq = New-Object OlMix.EqTresBandas($cad); $cad = $pl.Eq } catch { $pl.Eq = $null }
    }
    $pl.Flan = $null
    $pl.Rev = $null
    if ($eqOk) {
        try {
            $wfF = $cad.WaveFormat
            $fl = New-Object OlMix.FlangerProvider($cad, [int](0.012 * $wfF.SampleRate) * $wfF.Channels, 0.8, 0.4, 0.6, 0.6)
            $fl.Activo = $false
            $pl.Flan = $fl
            $cad = $fl
            $rv = New-Object OlMix.ReverbProvider($cad, [int](0.04 * $wfF.SampleRate), 0.45)
            $rv.Activo = $false
            $pl.Rev = $rv
            $cad = $rv
        } catch { $pl.Flan = $null; $pl.Rev = $null }
    }
    $pl.TapLimpio = $null
    if ($difusion) {
        try {
            $tl = New-Object OlMix.Tap($cad)
            $tl.NoDifundir = [bool]$script:emisionProcesada
            $pl.TapLimpio = $tl
            $cad = $tl
        } catch { RegistroAudio ("Tap limpio fallo: " + $_.Exception.Message) }
    }
    $pl.Eco = $null
    if ($ecoOk) {
        $wf = $cad.WaveFormat
        $retardo = [int](0.32 * $wf.SampleRate) * $wf.Channels
        $eco = New-Object OlMix.EcoProvider($cad, $retardo, 0.55, 0.75)
        $eco.Activo = [bool]$ecoMusica
        $pl.Eco = $eco
        $cad = $eco
    }
    $final = Tapear $cad
    $pl.Tap = $null
    try {
        if ($final -is [OlMix.Tap]) {
            $pl.Tap = $final
            $pl.Tap.NoDifundir = (-not $script:emisionProcesada)
        }
    } catch {}
    return $final
    } catch {
        # Si cualquier efecto rompe la cadena, el plato suena igual con la cadena minima.
        RegistroAudio ("NuevaCadena fallo, usando cadena minima: " + $_.Exception.Message)
        try { return (NuevaCadenaPlana $pl) } catch { return $null }
    }
}

function PrepararPlato($pl, $ruta) {
    LiberarPlato $pl
    $ext = [IO.Path]::GetExtension($ruta).ToLower()
    if ($naudioOk -and ($ext -eq '.mp3' -or $ext -eq '.wav')) {
        try {
            if ($ext -eq '.mp3') { $pl.Reader = New-Object NAudio.Wave.MediaFoundationReader($ruta) }
            else { $pl.Reader = New-Object NAudio.Wave.WaveFileReader($ruta) }
            $pl.Cadena = NuevaCadena $pl
            $pl.Salida = CrearSalida $pl.Cadena
            $pl.Modo = 'naudio'
            return $true
        } catch {
            LiberarPlato $pl
        }
    }
    if ($naudioOk -and ($ext -eq '.m4a' -or $ext -eq '.aac' -or $ext -eq '.wma' -or $ext -eq '.flac')) {
        try {
            $pl.Reader = New-Object NAudio.Wave.MediaFoundationReader($ruta)
            $pl.Cadena = NuevaCadena $pl
            $pl.Salida = CrearSalida $pl.Cadena
            $pl.Modo = 'naudio'
            return $true
        } catch {
            LiberarPlato $pl
        }
    }
    try {
        try { $pl.Wmp.settings.autoStart = $false } catch {}
        try { $pl.Wmp.settings.rate = 1.0 } catch {}
        $pl.Wmp.URL = $ruta
        try { $pl.Wmp.controls.stop() } catch {}
        $pl.Modo = 'wmp'
        return $true
    } catch { return $false }
}

function PonerVolumen($pl, $v) {
    if ($pl.Modo -eq 'naudio' -and $pl.Vol) { try { $pl.Vol.Volume = $v / 100.0 } catch {} }
    else { try { $pl.Wmp.settings.volume = [int]$v } catch {} }
}

function TomarVolumen($pl) {
    if ($pl.Modo -eq 'naudio' -and $pl.Vol) { try { return [int]($pl.Vol.Volume * 100) } catch { return $pl.VolObjetivo } }
    try { return [int]$pl.Wmp.settings.volume } catch { return $pl.VolObjetivo }
}

function DuracionPlato($pl) {
    if ($pl.Modo -eq 'naudio' -and $pl.Reader) { try { return $pl.Reader.TotalTime.TotalSeconds } catch { return 0 } }
    try { return $pl.Wmp.currentMedia.duration } catch { return 0 }
}

function PosicionPlato($pl) {
    if ($pl.Modo -eq 'naudio' -and $pl.Reader) { try { return $pl.Reader.CurrentTime.TotalSeconds } catch { return 0 } }
    try { return $pl.Wmp.controls.currentPosition } catch { return 0 }
}

function IrAPosicion($pl, $seg) {
    if ($pl.Modo -eq 'naudio' -and $pl.Reader) {
        try { $pl.Reader.CurrentTime = [TimeSpan]::FromSeconds([double]$seg) } catch {}
        if ($pl.Lazo -ne $null) { try { $pl.Lazo.Sincronizar() } catch {} }
    }
    else { try { $pl.Wmp.controls.currentPosition = [double]$seg } catch {} }
}

function ReproducirPlato($pl, $respetarCue = $true) {
    if ($pl.Modo -eq 'naudio' -and $pl.Salida) {
        try {
            if ($respetarCue -and $pl.Cue -ne $null) { IrAPosicion $pl ([double]$pl.Cue) }
            $pl.Salida.Play()
        } catch {
            # Si el motor de audio falla en esta computadora, el plato sigue sonando con el reproductor de Windows Media
            $mot = $_.Exception.Message
            try { Add-Content -Path (Join-Path $env:TEMP 'OlProduccionesMix-audio.log') -Value ("{0} Reproducir plato {1} con NAudio fallo: {2}" -f (Get-Date -Format s), $pl.Num, $mot) } catch {}
            $pos = 0; try { $pos = $pl.Reader.CurrentTime.TotalSeconds } catch {}
            LiberarPlato $pl
            $pl.Modo = 'wmp'
            $pl.Wmp.URL = $pl.Archivo
            $pl.Wmp.controls.play()
            try { $pl.Wmp.controls.currentPosition = [double]$(if ($respetarCue -and $pl.Cue -ne $null) { $pl.Cue } else { $pos }) } catch {}
        }
    } else {
        $pl.Wmp.controls.play()
        if ($respetarCue -and $pl.Cue -ne $null) { try { $pl.Wmp.controls.currentPosition = [double]$pl.Cue } catch {} }
    }
}

function PausarPlato($pl) {
    if ($pl.Modo -eq 'naudio' -and $pl.Salida) { try { $pl.Salida.Pause() } catch {} }
    else { try { $pl.Wmp.controls.pause() } catch {} }
}

function PararPlato($pl) {
    if ($pl.Modo -eq 'naudio' -and $pl.Salida) { try { $pl.Salida.Stop() } catch {} }
    else { try { $pl.Wmp.controls.stop() } catch {} }
}

function CargarArchivoEnPlato($pl, $ruta) {
    if (PrepararPlato $pl $ruta) {
        $pl.Archivo = $ruta
        $pl.Sonando = $false
        $pl.AvisoAuto = $false
        $pl.Cue = $null
        $pl.CueEscuchando = $false
        $pl.LazoInicio = $null
        $pl.LazoTiempos = 0
        $pl.Tono = ''
        VolumenParejo $pl $ruta
        AnalizarTonoAsync $pl $ruta
        $pl.LabelArchivo.Text = "Plato $($pl.Num): " + (NombreCorto $pl.Archivo)
        $pl.BotonPlay.Text = "Reproducir plato $($pl.Num)"
        RegistrarHistorial $ruta
        EstablecerEstado ("Plato $($pl.Num) cargado con " + (NombreCorto $pl.Archivo) + ". No suena todavía. Pulsa Intro o la tecla Q para reproducir.")
        return $true
    }
    EstablecerEstado "No se pudo cargar ese archivo en el plato $($pl.Num)."
    return $false
}

function CargarEnPlato($pl) {
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = "Elige la música para el plato $($pl.Num)"
    if ($script:carpetaMusica -and (Test-Path $script:carpetaMusica)) { $dlg.InitialDirectory = $script:carpetaMusica }
    $dlg.Filter = 'Música|*.mp3;*.wav;*.wma;*.m4a;*.aac;*.flac|Todos los archivos|*.*'
    if ($dlg.ShowDialog() -eq 'OK') {
        if (CargarArchivoEnPlato $pl $dlg.FileName) { try { $pl.BotonPlay.Focus() | Out-Null } catch {} }
    }
}

function FundirHacia($pl) {
    if ([string]::IsNullOrWhiteSpace($pl.Archivo)) { EstablecerEstado "El plato $($pl.Num) no tiene música. Primero carga un archivo."; return }
    $refB = PlatoReferencia $pl
    if (-not $script:fundidos) {
        $fallo = ''
        foreach ($q in $platos) {
            try {
                $q.FadeActivo = $false
                if ($q.Num -eq $pl.Num) {
                    PonerVolumen $q $q.VolObjetivo
                    if (-not $q.Sonando) {
                        ReproducirPlato $q
                        $q.Sonando = $true; $q.BotonPlay.Text = "Pausar plato $($q.Num)"
                    }
                } elseif ($q.Sonando) {
                    PausarPlato $q
                    $q.Sonando = $false; $q.BotonPlay.Text = "Reproducir plato $($q.Num)"
                    PonerVolumen $q $q.VolObjetivo
                }
            } catch { if ($q.Num -eq $pl.Num) { $fallo = $_.Exception.Message } }
        }
        try { $timerFade.Stop() } catch {}
        if ($fallo) { EstablecerEstado "No pude reproducir el plato $($pl.Num) ($fallo). Intenta con Intro sobre ese plato."; return }
        EstablecerEstado "Fundidos apagados: suena el plato $($pl.Num) y los demás se pausan al instante, sin bajar poco a poco."
        if ($refB) { IgualarBpmNuevo $refB $pl }
        return
    }
    $fallo = ''
    foreach ($q in $platos) {
        try {
            $q.FadeActivo = $true
            if ($q.Num -eq $pl.Num) {
                $q.FadeDestino = $q.VolObjetivo
                if (-not $q.Sonando) {
                    ReproducirPlato $q
                    $q.Sonando = $true; $q.BotonPlay.Text = "Pausar plato $($q.Num)"
                }
            } else {
                $q.FadeDestino = 0
            }
        } catch {
            $q.FadeActivo = $false
            if ($q.Num -eq $pl.Num) { $fallo = $_.Exception.Message }
        }
    }
    try { $timerFade.Start() } catch {}
    if ($fallo) { EstablecerEstado "No pude reproducir el plato $($pl.Num) ($fallo). Intenta con Intro sobre ese plato."; return }
    EstablecerEstado "Fundido hacia el plato $($pl.Num). Los demás platos bajan poco a poco."
    if ($refB) { IgualarBpmNuevo $refB $pl }
}

# Preescucha (cue): manda el plato a los audífonos sin sacarlo por el máster ni a la grabación
function AlternarCue($pl) {
    if ($pl.Modo -ne 'naudio' -or -not $pl.Cadena) { EstablecerEstado "La preescucha sirve con el motor de audio del programa (MP3 o WAV) en el plato $($pl.Num)."; return }
    if (-not $script:devAudifId) { EstablecerEstado 'Primero elige el dispositivo de audífonos en la configuración (Control más O), sección Dispositivos.'; return }
    $estaba = $pl.Sonando
    try {
        if ($pl.Salida) { $pl.Salida.Stop(); $pl.Salida.Dispose(); $pl.Salida = $null }
        if ($pl.EnCue) {
            $pl.Salida = CrearSalida $pl.Cadena
            if ($pl.Tap) { $pl.Tap.NoGrabar = $false }
            if ($pl.TapLimpio) { $pl.TapLimpio.NoGrabar = $false }
            $pl.EnCue = $false
            if ($estaba) { $pl.Salida.Play() }
            EstablecerEstado "El plato $($pl.Num) vuelve al máster."
        } else {
            $pl.Salida = CrearSalidaEn $script:devAudifId $script:parAudif $pl.Cadena
            if ($pl.Tap) { $pl.Tap.NoGrabar = $true }
            if ($pl.TapLimpio) { $pl.TapLimpio.NoGrabar = $true }
            $pl.EnCue = $true
            if ($estaba) { $pl.Salida.Play() }
            EstablecerEstado "El plato $($pl.Num) suena en los audífonos, en preescucha. No sale por el máster ni entra a la grabación. Tecla C otra vez para volver al máster."
        }
    } catch { EstablecerEstado "No pude cambiar la salida del plato $($pl.Num) ($($_.Exception.Message))." }
}

# Punto y coma: cruza el volumen entre platos, de 10 en 10 por ciento (del plato actual al siguiente con música)
$script:cruzDesde = 0; $script:cruzHasta = 0; $script:cruzPos = 0
function CruzarPlatos {
    $con = @($platos | Where-Object { -not [string]::IsNullOrWhiteSpace($_.Archivo) })
    if ($con.Count -lt 2) { EstablecerEstado 'Carga música en al menos dos platos para cruzar el volumen.'; return }
    if ($script:cruzPos -le 0 -or $script:cruzPos -ge 100) {
        $desde = PlatoDesdeFoco
        if ($desde -eq $null -or [string]::IsNullOrWhiteSpace($desde.Archivo)) { $desde = $null; foreach ($q in $platos) { if ($q.Sonando) { $desde = $q; break } } }
        if ($desde -eq $null) { $desde = $con[0] }
        $hasta = SiguientePlatoConMusica $desde.Num
        if ($hasta -eq $null -or $hasta.Num -eq $desde.Num) { EstablecerEstado "Solo el plato $($desde.Num) tiene música. Carga otra canción."; return }
        $script:cruzDesde = $desde.Num; $script:cruzHasta = $hasta.Num; $script:cruzPos = 0
    }
    $script:cruzPos += 10
    if ($script:cruzPos -gt 100) { $script:cruzPos = 100 }
    $d = $platos[$script:cruzDesde - 1]; $h = $platos[$script:cruzHasta - 1]
    $d.FadeActivo = $false; $h.FadeActivo = $false
    PonerVolumen $d ([int]($d.VolObjetivo * (100 - $script:cruzPos) / 100))
    PonerVolumen $h ([int]($h.VolObjetivo * $script:cruzPos / 100))
    if (-not $h.Sonando) { try { ReproducirPlato $h; $h.Sonando = $true; $h.BotonPlay.Text = "Pausar plato $($h.Num)" } catch {} }
    if ($script:cruzPos -ge 100) {
        if ($d.Sonando) { PausarPlato $d; $d.Sonando = $false; $d.BotonPlay.Text = "Reproducir plato $($d.Num)" }
        PonerVolumen $d $d.VolObjetivo
        $script:cruzPos = 0
        EstablecerEstado "Mezcla lista: suena el plato $($h.Num) a todo volumen y el plato $($d.Num) se pausó."
        return
    }
    EstablecerEstado "Cruzando volumen: plato $($script:cruzDesde) al $(100 - $script:cruzPos) por ciento, plato $($script:cruzHasta) al $($script:cruzPos) por ciento. Otra vez punto y coma para seguir."
}

# Retroceso baja y la tecla de avance sube la velocidad de la canción que suena, para igualar el BPM a oído
function AjustarTempo($dirT) {
    $pl = PlatoDesdeFoco
    if ($pl -eq $null -or -not $pl.Sonando) { $pl = $null; foreach ($q in $platos) { if ($q.Sonando) { $pl = $q; break } } }
    if ($pl -eq $null) { EstablecerEstado 'No hay ninguna canción sonando para ajustar su velocidad.'; return }
    $actual = LeerVelocidad $pl
    $nueva = [math]::Round(($actual * 100 + $dirT), 0) / 100.0
    if ($nueva -lt 0.8) { $nueva = 0.8 }
    if ($nueva -gt 1.25) { $nueva = 1.25 }
    PonerVelocidad $pl $nueva
    EstablecerEstado "Velocidad del plato $($pl.Num): $([int]($nueva * 100)) por ciento. Control Alt Mayúscula B vuelve a la velocidad normal."
}

function MezclaManual {
    # Mezcla manual: arranca el siguiente plato con música SIN bajar ni pausar ningún otro. Los volúmenes los manejas tú.
    try {
        $actual = 0
        for ($k = $platos.Count - 1; $k -ge 0; $k--) { if ($platos[$k].Sonando) { $actual = $k + 1; break } }
        $sig = SiguientePlatoConMusica $actual
        if ($sig -and $sig.Num -ne $actual) {
            if (-not $sig.Sonando) {
                ReproducirPlato $sig
                $sig.Sonando = $true; $sig.AvisoAuto = $false; $sig.BotonPlay.Text = "Pausar plato $($sig.Num)"
            }
            EstablecerEstado "Mezcla manual: suena el plato $($sig.Num) junto con los demás. Ningún volumen cambió; usa la barra de volumen de cada plato."
            if ($actual -ge 1) { IgualarBpmNuevo $platos[$actual - 1] $sig }
        }
        elseif ($sig) { EstablecerEstado "Solo el plato $($sig.Num) tiene música. Carga otra canción en otro plato para mezclar." }
        else { EstablecerEstado 'No hay ningún plato con música para mezclar.' }
    } catch { EstablecerEstado "No pude arrancar el siguiente plato ($($_.Exception.Message)). Usa Intro en cada plato." }
}

function SiguientePlatoConMusica($desde) {
    for ($k = 1; $k -le $platos.Count; $k++) {
        $idx = ($desde + $k - 1) % $platos.Count
        if (-not [string]::IsNullOrWhiteSpace($platos[$idx].Archivo)) { return $platos[$idx] }
    }
    return $null
}

function PlatoDesdeFoco {
    $c = $form.ActiveControl
    while ($c -ne $null) {
        if ($c -is [System.Windows.Forms.GroupBox] -and $c.Tag -ne $null) { return $c.Tag }
        $c = $c.Parent
    }
    return $null
}

# Interfaz de los platos
foreach ($p in $platos) {
    $n = $p.Num
    $grupo = New-Object System.Windows.Forms.GroupBox
    $grupo.Text = "Plato $n"
    $grupo.Width = 700; $grupo.Height = 224
    $grupo.AccessibleName = "Plato $n"
    $grupo.Tag = $p

    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Left = 12; $lbl.Top = 22; $lbl.Width = 670; $lbl.Height = 22
    $lbl.Text = "Plato $n, sin música cargada."
    $lbl.AccessibleName = "Archivo del plato $n"
    $p.LabelArchivo = $lbl
    $grupo.Controls.Add($lbl)

    $bCargar = New-Object System.Windows.Forms.Button
    $bCargar.Text = "Cargar música en plato $n"
    $bCargar.AccessibleName = "Cargar música en plato $n, o barra espaciadora"
    $bCargar.Left = 12; $bCargar.Top = 50; $bCargar.Width = 210; $bCargar.Height = 40
    $bCargar.Tag = $p
    $bCargar.Add_Click({ param($s, $e) CargarEnPlato $s.Tag })
    $grupo.Controls.Add($bCargar)

    $bPlay = New-Object System.Windows.Forms.Button
    $bPlay.Text = "Reproducir plato $n"
    $bPlay.AccessibleName = "Reproducir o pausar plato $n, tecla Control Shift $n"
    $bPlay.Left = 234; $bPlay.Top = 50; $bPlay.Width = 170; $bPlay.Height = 40
    $bPlay.Tag = $p
    $bPlay.Add_Click({
        param($s, $e)
        $pl = $s.Tag
        if ([string]::IsNullOrWhiteSpace($pl.Archivo)) { EstablecerEstado "El plato $($pl.Num) no tiene música. Primero carga un archivo."; return }
        try {
            if ($pl.Sonando) {
                PausarPlato $pl
                $pl.Sonando = $false
                $s.Text = "Reproducir plato $($pl.Num)"
                EstablecerEstado "Plato $($pl.Num) en pausa."
            } else {
                ReproducirPlato $pl
                $pl.Sonando = $true
                $pl.AvisoAuto = $false
                $s.Text = "Pausar plato $($pl.Num)"
                EstablecerEstado "Sonando plato $($pl.Num), " + (NombreCorto $pl.Archivo)
            }
        } catch { EstablecerEstado "No se pudo reproducir el plato $($pl.Num)." }
    })
    $p.BotonPlay = $bPlay
    $grupo.Controls.Add($bPlay)

    $lblVol = New-Object System.Windows.Forms.Label
    $lblVol.Text = "Volumen plato $n"
    $lblVol.Left = 416; $lblVol.Top = 52; $lblVol.Width = 130; $lblVol.Height = 20
    $grupo.Controls.Add($lblVol)

    $barra = New-Object System.Windows.Forms.TrackBar
    $barra.Left = 416; $barra.Top = 72; $barra.Width = 170; $barra.Height = 40
    $barra.Minimum = 0; $barra.Maximum = 100; $barra.Value = 80; $barra.TickFrequency = 20
    $barra.AccessibleName = "Volumen del plato $n"
    $barra.Tag = $p
    $barra.Add_ValueChanged({
        param($s, $e)
        $pl = $s.Tag
        $pl.VolObjetivo = $s.Value
        if (-not $pl.FadeActivo) { PonerVolumen $pl $s.Value }
    })
    $barra.Add_KeyUp({
        param($s, $e)
        if ($e.KeyCode -eq 'Left' -or $e.KeyCode -eq 'Right' -or $e.KeyCode -eq 'Up' -or $e.KeyCode -eq 'Down') {
            EstablecerEstado "Volumen plato $($s.Tag.Num), $($s.Value) de 100."
        }
    })
    $p.Barra = $barra
    $grupo.Controls.Add($barra)

    $bFundir = New-Object System.Windows.Forms.Button
    $bFundir.Text = "Fundir a plato $n"
    $bFundir.AccessibleName = "Fundido cruzado hacia el plato $n, tecla F$n"
    $bFundir.Left = 596; $bFundir.Top = 50; $bFundir.Width = 95; $bFundir.Height = 40
    $bFundir.Tag = $p
    $bFundir.Add_Click({ param($s, $e) FundirHacia $s.Tag })
    $grupo.Controls.Add($bFundir)

    $bCue = New-Object System.Windows.Forms.Button
    $bCue.Text = "Preescucha plato $n"
    $bCue.AccessibleName = "Escuchar el plato $n en los audífonos (preescucha), tecla C. Otra vez para volver al máster"
    $bCue.Left = 12; $bCue.Top = 116; $bCue.Width = 250; $bCue.Height = 36
    $bCue.Tag = $p
    $bCue.Add_Click({ param($s, $e) AlternarCue $s.Tag })
    $grupo.Controls.Add($bCue)

    $bandasEq = @(@('Graves', 'graves'), @('Medios', 'medios'), @('Agudos', 'agudos'), @('Filtro', 'filtro'))
    $xEq = 12
    foreach ($bd in $bandasEq) {
        $lblE = New-Object System.Windows.Forms.Label
        $lblE.Text = "$($bd[0]) plato $n"
        $lblE.Left = $xEq; $lblE.Top = 160; $lblE.Width = 160; $lblE.Height = 18
        $grupo.Controls.Add($lblE)
        $tb = New-Object System.Windows.Forms.TrackBar
        $tb.Left = $xEq; $tb.Top = 178; $tb.Width = 160; $tb.Height = 40
        $tb.Minimum = -12; $tb.Maximum = 12; $tb.Value = 0; $tb.TickFrequency = 6
        if ($bd[1] -eq 'filtro') {
            $tb.AccessibleName = "Filtro del plato $n: negativo corta agudos, positivo corta graves, cero apagado"
        } else {
            $tb.AccessibleName = "$($bd[0]) del plato $n, de menos 12 a más 12 decibelios"
        }
        $tb.Tag = @($p, $bd[1])
        $tb.Add_ValueChanged({
            param($s2, $e2)
            $par = $s2.Tag
            PonerEq $par[0] $par[1] $s2.Value
        })
        $tb.Add_KeyUp({
            param($s2, $e2)
            if ($e2.KeyCode -eq 'Left' -or $e2.KeyCode -eq 'Right' -or $e2.KeyCode -eq 'Up' -or $e2.KeyCode -eq 'Down') {
                $par = $s2.Tag
                EstablecerEstado ($par[1] + " plato " + $par[0].Num + ", " + $s2.Value + ".")
            }
        })
        $grupo.Controls.Add($tb)
        $xEq += 172
    }
    $panel.Controls.Add($grupo)
}

# Fundido: ajusta volúmenes cada 100 ms durante unos 5 segundos
$timerFade = New-Object System.Windows.Forms.Timer
$timerFade.Interval = 100
$timerFade.Add_Tick({
    $activo = $false
    foreach ($q in $platos) {
        if (-not $q.FadeActivo) { continue }
        $activo = $true
        $v = TomarVolumen $q
        $d = [int]$q.FadeDestino
        if ($v -lt $d) { $v = [Math]::Min($d, $v + 2) }
        elseif ($v -gt $d) { $v = [Math]::Max($d, $v - 2) }
        PonerVolumen $q $v
        if ($v -eq $d) {
            $q.FadeActivo = $false
            if ($d -eq 0 -and $q.Sonando) {
                PausarPlato $q
                $q.Sonando = $false
                $q.BotonPlay.Text = "Reproducir plato $($q.Num)"
                PonerVolumen $q $q.VolObjetivo
            }
        }
    }
    if (-not $activo) { $timerFade.Stop() }
})

# Automix
$automix = $false

# Fundidos opcionales: apagados, mezclar no baja nada poco a poco; el plato elegido suena al instante y los demás se pausan
$script:fundidos = $true
try { $ff = (Get-Content (Join-Path $Dir 'fundidos.txt') -Raw).Trim(); if ($ff -eq '0') { $script:fundidos = $false } } catch {}
# Igualación automática de BPM al mezclar: el plato que entra toma el ritmo del que está sonando
$script:bpmAuto = $true
try { $bb = (Get-Content (Join-Path $Dir 'bpm-auto.txt') -Raw).Trim(); if ($bb -eq '0') { $script:bpmAuto = $false } } catch {}

function AlternarFundidos {
    $script:fundidos = -not $script:fundidos
    try { Set-Content -Path (Join-Path $Dir 'fundidos.txt') -Value $(if ($script:fundidos) { '1' } else { '0' }) -Encoding UTF8 } catch {}
    try { if ($script:chkFund) { $script:chkFund.Checked = $script:fundidos } } catch {}
    if ($script:fundidos) {
        EstablecerEstado 'Fundidos encendidos. Con F1 a F4, Control Shift F1 a F6 y el automix, los demás platos bajan poco a poco.'
    } else {
        foreach ($q in $platos) { if ($q.FadeActivo) { $q.FadeActivo = $false; PonerVolumen $q $q.VolObjetivo } }
        try { $timerFade.Stop() } catch {}
        EstablecerEstado 'Fundidos apagados. Al mezclar nadie baja poco a poco: el plato elegido suena al instante con su volumen y los demás se pausan. Las mezclas siguen normales y los volúmenes los manejas tú.'
    }
}
function AlternarBpmAuto {
    $script:bpmAuto = -not $script:bpmAuto
    try { Set-Content -Path (Join-Path $Dir 'bpm-auto.txt') -Value $(if ($script:bpmAuto) { '1' } else { '0' }) -Encoding UTF8 } catch {}
    try { if ($script:chkBpmAuto) { $script:chkBpmAuto.Checked = $script:bpmAuto } } catch {}
    if ($script:bpmAuto) { EstablecerEstado 'BPM automático encendido. Al mezclar, la canción que entra toma el ritmo de la que está sonando.' }
    else { EstablecerEstado 'BPM automático apagado. Puedes igualar a mano con Control Alt B.' }
}

# Iguala el BPM del plato que entra ($nuevo) al del plato que ya suena ($ref). Se usa al mezclar si el BPM automático está encendido.
function IgualarBpmNuevo($ref, $nuevo) {
    if (-not $script:bpmAuto) { return }
    if ($ref -eq $null -or $nuevo -eq $null) { return }
    if ($ref.Num -eq $nuevo.Num) { return }
    if ($script:bpmOcupado) { return }
    if (-not $velOk) { return }
    $script:bpmOcupado = $true
    try {
        EstablecerEstado "Igualando el ritmo del plato $($nuevo.Num) al del plato $($ref.Num). Espera un momento."
        $bref = ObtenerBpm $ref
        $bn = ObtenerBpm $nuevo
        if ($bref -le 0 -or $bn -le 0) { EstablecerEstado 'BPM automático no disponible para estas canciones; la mezcla sigue sonando normal.'; return }
        PonerVelocidad $ref 1.0
        $mejor = $bref / $bn
        foreach ($c in @(($bref / $bn), ($bref * 2 / $bn), ($bref / 2 / $bn))) {
            if ([math]::Abs([math]::Log($c)) -lt [math]::Abs([math]::Log($mejor))) { $mejor = $c }
        }
        if ($mejor -lt 0.8 -or $mejor -gt 1.25) { PonerVelocidad $nuevo 1.0; EstablecerEstado "Los ritmos son muy distintos; el plato $($nuevo.Num) sigue a su velocidad normal."; return }
        PonerVelocidad $nuevo $mejor
        EstablecerEstado "BPM igualados: el plato $($nuevo.Num) va a $([math]::Round($bn * $mejor)) por minuto, como el plato $($ref.Num). El ritmo es aproximado."
    } catch { EstablecerEstado 'No pude igualar el BPM automáticamente; la mezcla sigue sonando normal.' }
    finally { $script:bpmOcupado = $false }
}

# Busca el primer plato sonando distinto de $excepto, para usarlo de referencia de ritmo
function PlatoReferencia($excepto) {
    foreach ($q in $platos) { if ($q.Sonando -and $q.Num -ne $excepto.Num) { return $q } }
    return $null
}
# Lista del automix: una cola de canciones que va cargando sola en los platos libres
$script:amLista = @()
$script:amIdx = 0

$timerAuto = New-Object System.Windows.Forms.Timer
$timerAuto.Interval = 1000
$timerAuto.Add_Tick({
    if (-not $automix) { return }
    foreach ($q in $platos) {
        if (-not $q.Sonando -or $q.AvisoAuto) { continue }
        $dur = DuracionPlato $q
        $pos = PosicionPlato $q
        if ($dur -gt 10 -and ($dur - $pos) -le 6) {
            $q.AvisoAuto = $true
            $sig = SiguientePlatoConMusica ($q.Num)
            if (($sig -eq $null -or $sig.Num -eq $q.Num) -and $script:amIdx -lt $script:amLista.Count) {
                $libre = $null
                foreach ($w in $platos) {
                    if ($w.Num -ne $q.Num -and -not $w.Sonando -and [string]::IsNullOrWhiteSpace($w.Archivo)) { $libre = $w; break }
                }
                if ($libre -eq $null) {
                    foreach ($w in $platos) { if ($w.Num -ne $q.Num -and -not $w.Sonando) { $libre = $w; break } }
                }
                if ($libre -ne $null) {
                    $ruta = $script:amLista[$script:amIdx]
                    $script:amIdx++
                    if (CargarArchivoEnPlato $libre $ruta) { $sig = $libre }
                }
            }
            if ($sig -and $sig.Num -ne $q.Num) {
                if ($script:fundidos) { EstablecerEstado "Automix: fundiendo del plato $($q.Num) al plato $($sig.Num)." }
                else { EstablecerEstado "Automix: pasando del plato $($q.Num) al plato $($sig.Num), sin fundido." }
                FundirHacia $sig
            }
        }
    }
})
$timerAuto.Start()

# Avisos hablados del tiempo que le queda a cada canción: a los 5 minutos, 1 minuto, 30 y 10 segundos, con una campanita antes
$numPalabra = @{ 1 = 'uno'; 2 = 'dos'; 3 = 'tres'; 4 = 'cuatro' }
$umbrales = @(300, 60, 30, 10)
$reproductorAviso = New-Object System.Media.SoundPlayer
$script:textoAviso = ''
$timerCampana = New-Object System.Windows.Forms.Timer
$timerCampana.Interval = 550
$timerCampana.Add_Tick({
    $timerCampana.Stop()
    if ($script:textoAviso) { $t0 = $script:textoAviso; $script:textoAviso = ''; EstablecerEstado $t0 }
})
function AvisarRestante($pl, $umbral) {
    $n = $numPalabra[[int]$pl.Num]
    if ($umbral -eq 300) { $t = "Al plato $n le quedan 5 minutos." }
    elseif ($umbral -eq 60) { $t = "Al plato $n le queda 1 minuto." }
    else { $t = "Al plato $n le quedan $umbral segundos." }
    $script:textoAviso = $t
    $campana = Join-Path (Join-Path $Dir 'Efectos') 'campanita.wav'
    $sono = $false
    if (Test-Path $campana) {
        try { $reproductorAviso.SoundLocation = $campana; $reproductorAviso.Play(); $sono = $true } catch {}
    }
    $estado.Text = $t
    if ($sono) { $timerCampana.Stop(); $timerCampana.Start() }
    else { $script:textoAviso = ''; Decir $t }
}
$timerRestante = New-Object System.Windows.Forms.Timer
$timerRestante.Interval = 700
$timerRestante.Add_Tick({
    foreach ($q in $platos) {
        if (-not $q.Sonando) { continue }
        $dur = DuracionPlato $q
        if ($dur -le 15) { continue }
        $rem = $dur - (PosicionPlato $q)
        if (-not $q.Avisos) { $q.Avisos = @{} }
        foreach ($u in $umbrales) {
            if ($rem -gt ($u + 2)) { $q.Avisos[$u] = $false; continue }
            if ($rem -le $u -and $rem -gt ($u - 4) -and -not $q.Avisos[$u]) {
                foreach ($u2 in $umbrales) { if ($u2 -ge $u) { $q.Avisos[$u2] = $true } }
                if ($dur -gt ($u + 5)) { AvisarRestante $q $u }
                break
            }
        }
    }
})
$timerRestante.Start()

# Bancos de samples
$bancos = @(
    @{ Nombre = 'Fiesta'; Items = @(
        @{ Nombre = 'Trompeta'; Archivo = 'trompeta.wav' },
        @{ Nombre = 'Tambor'; Archivo = 'tambor.wav' },
        @{ Nombre = 'Silbato'; Archivo = 'silbato.wav' },
        @{ Nombre = 'Campana'; Archivo = 'campana.wav' }
    ) },
    @{ Nombre = 'Discoteca'; Items = @(
        @{ Nombre = 'Flanger'; Archivo = 'flanger.wav' },
        @{ Nombre = 'Sirena'; Archivo = 'sirena.wav' },
        @{ Nombre = 'Láser'; Archivo = 'laser.wav' },
        @{ Nombre = 'Bajo'; Archivo = 'bajo.wav' }
    ) },
    @{ Nombre = 'DJ Obi'; Items = @(
        @{ Nombre = 'Aplausos'; Archivo = 'aplausos.wav' },
        @{ Nombre = 'Sirena de discoteca'; Archivo = 'sirena.wav' },
        @{ Nombre = 'Corneta reggaeton'; Archivo = 'corneta.wav' },
        @{ Nombre = 'Risa del público'; Archivo = 'risa.wav' }
    ) }
)
$bancoActual = 0
$reproductorFx = New-Object System.Media.SoundPlayer
function TocarSample($k) {
    $banco = $bancos[$bancoActual]
    if ($k -ge $banco.Items.Count) { return }
    $fx = $banco.Items[$k]
    $ruta = Join-Path (Join-Path $Dir 'Efectos') $fx.Archivo
    if (-not (Test-Path $ruta)) { EstablecerEstado "No encontré el sample $($fx.Nombre)."; return }
    try {
        if (-not (TocarFxNaudio $ruta)) { $reproductorFx.SoundLocation = $ruta; $reproductorFx.Play() }
        EstablecerEstado "Sample $($fx.Nombre), banco $($banco.Nombre)."
    } catch { EstablecerEstado "No se pudo tocar el sample $($fx.Nombre)." }
}

$script:fxWmpArchivo = ''
function TocarArchivoFx($archivo, $nombreFx) {
    $ruta = Join-Path (Join-Path $Dir 'Efectos') $archivo
    if (-not (Test-Path $ruta)) { EstablecerEstado "No encontré el efecto $nombreFx."; return }
    if (PararFx $ruta) { EstablecerEstado "Efecto $nombreFx detenido."; return }
    try {
        if (-not (TocarFxNaudio $ruta)) { $reproductorFx.SoundLocation = $ruta; $reproductorFx.Play(); $script:fxWmpArchivo = $ruta }
        EstablecerEstado "Efecto $nombreFx. Pulsa la misma tecla para detenerlo."
    } catch { EstablecerEstado "No se pudo tocar el efecto $nombreFx." }
}

$grupoFx = New-Object System.Windows.Forms.GroupBox
$grupoFx.Text = 'Bancos de samples'
$grupoFx.Width = 700; $grupoFx.Height = 118
$grupoFx.AccessibleName = 'Bancos de samples'

$bBanco = New-Object System.Windows.Forms.Button
$bBanco.Text = 'Banco: Fiesta'
$bBanco.AccessibleName = 'Cambiar de banco de samples, tecla F9. Banco actual: Fiesta'
$bBanco.Left = 12; $bBanco.Top = 22; $bBanco.Width = 670; $bBanco.Height = 32
$grupoFx.Controls.Add($bBanco)

$botonesSample = @()
$x = 12
for ($k = 0; $k -lt 4; $k++) {
    $bFx = New-Object System.Windows.Forms.Button
    $bFx.Text = $bancos[0].Items[$k].Nombre
    $bFx.AccessibleName = "Sample $($bancos[0].Items[$k].Nombre), tecla F$($k+5)"
    $bFx.Left = $x; $bFx.Top = 62; $bFx.Width = 160; $bFx.Height = 36
    $bFx.Tag = $k
    $bFx.Add_Click({ param($s, $e) TocarSample ([int]$s.Tag) })
    $grupoFx.Controls.Add($bFx)
    $botonesSample += $bFx
    $x += 172
}

function CambiarBanco {
    $script:bancoActual = ($script:bancoActual + 1) % $bancos.Count
    $banco = $bancos[$script:bancoActual]
    $bBanco.Text = "Banco: $($banco.Nombre)"
    $bBanco.AccessibleName = "Cambiar de banco de samples, tecla F9. Banco actual: $($banco.Nombre)"
    for ($k = 0; $k -lt 4; $k++) {
        $botonesSample[$k].Text = $banco.Items[$k].Nombre
        $botonesSample[$k].AccessibleName = "Sample $($banco.Items[$k].Nombre), tecla F$($k+5)"
    }
    EstablecerEstado "Banco $($banco.Nombre). Samples: " + (($banco.Items | ForEach-Object { $_.Nombre }) -join ', ') + "."
}
$bBanco.Add_Click({ CambiarBanco })
$panel.Controls.Add($grupoFx)

# Configuración: micrófono
$conf = New-Object System.Windows.Forms.GroupBox
$conf.Text = 'Configuración'
$conf.Width = 700; $conf.Height = 196
$conf.AccessibleName = 'Configuración'

function ApagarMic {
    try { if ($script:micCap) { $script:micCap.Stop() } } catch {}
    try { if ($script:micOut) { $script:micOut.Stop(); $script:micOut.Dispose() } } catch {}
    $script:micCap = $null; $script:micOut = $null; $script:micBuf = $null
    $script:micActivo = $false
}
function MotivoMic($m) {
    $t = "$m"
    if ($t -match '8889000A|DEVICE_IN_USE|in use|ocupad') { return 'el micrófono está ocupado por otro programa; ciérralo e inténtalo otra vez' }
    if ($t -match '80070005|Access|denied|acceso') { return 'Windows no da permiso al micrófono; actívalo en Configuración, Privacidad, Micrófono' }
    if ($t -match '80070490|NOTFOUND|not found|no se encuentra|No hay') { return 'no se encontró ningún micrófono conectado' }
    return $t
}
function PrenderMic {
    if (-not $naudioOk) { EstablecerEstado 'El micrófono no está disponible en esta computadora.'; return }
    $motivo = ''
    $mc = $null
    try {
        $mc = New-Object OlMix.MicCapture
        $r = $mc.Start($script:devMicId)
        if ($r) {
            RegistroAudio ("Microfono por defecto fallo: " + $r)
            $motivo = $r
            # Probar cada micrófono activo por separado
            $ok = $false
            try {
                $en = New-Object NAudio.CoreAudioApi.MMDeviceEnumerator
                $lista = $en.EnumerateAudioEndPoints([NAudio.CoreAudioApi.DataFlow]::Capture, [NAudio.CoreAudioApi.DeviceState]::Active)
                if ($lista.Count -eq 0) { $motivo = 'no se encontró ningún micrófono conectado' }
                foreach ($d in $lista) {
                    $mc.Stop()
                    $mc = New-Object OlMix.MicCapture
                    $r2 = $mc.Start($d.ID)
                    if (-not $r2) { $ok = $true; break }
                    RegistroAudio ("Microfono " + $d.FriendlyName + " fallo: " + $r2)
                    $motivo = $r2
                }
            } catch { RegistroAudio ("Enumerar micrófonos fallo: " + $_.Exception.Message) }
            if (-not $ok) { throw $motivo }
        }
        $script:micCap = $mc
        $script:micBuf = $mc.Buf
        $prov = [NAudio.Wave.WaveExtensionMethods]::ToSampleProvider($script:micBuf)
        if ($script:canalMic -gt 0 -and $ayudaCargada) {
            try { $prov = New-Object OlMix.SelectorCanalMicProvider($prov, $script:canalMic) } catch { RegistroAudio ("Selector canal mic fallo: " + $_.Exception.Message) }
        }
        $script:micVolProv = $null
        try {
            $script:micVolProv = New-Object NAudio.Wave.SampleProviders.VolumeSampleProvider($prov)
            $script:micVolProv.Volume = $script:volMic / 100.0
            $prov = $script:micVolProv
        } catch { $script:micVolProv = $null }
        $script:micEco = $null
        if ($ecoOk) {
            try {
                $wf2 = $prov.WaveFormat
                $ret2 = [int](0.32 * $wf2.SampleRate) * $wf2.Channels
                $script:micEco = New-Object OlMix.EcoProvider($prov, $ret2, 0.55, 0.75)
                $script:micEco.Activo = [bool]$script:ecoMic
                $prov = $script:micEco
            } catch { $script:micEco = $null; RegistroAudio ("Eco mic fallo: " + $_.Exception.Message) }
        }
        $script:micOut = CrearSalida (Tapear $prov)
        $script:micOut.Play()
        $script:micActivo = $true
        if ($script:ecoMic -and $script:micEco) { EstablecerEstado 'Micrófono encendido, con eco.' }
        else { EstablecerEstado 'Micrófono encendido. Se escucha por los altavoces; usa auriculares para evitar acople.' }
    } catch {
        $msg = $_.Exception.Message
        if ($motivo) { $msg = $motivo }
        RegistroAudio ("No se pudo encender el micrófono: " + $msg)
        try { if ($mc) { $mc.Stop() } } catch {}
        ApagarMic
        EstablecerEstado ('No se pudo encender el micrófono: ' + (MotivoMic $msg) + '. Detalle guardado en OlProduccionesMix-audio.log, en la carpeta temporal.')
    }
}
function AlternarMic {
    if ($micActivo) { ApagarMic; EstablecerEstado 'Micrófono apagado.' }
    else { PrenderMic }
}

$bMic = New-Object System.Windows.Forms.Button
$bMic.Text = 'Encender el micrófono'
$bMic.AccessibleName = 'Encender o apagar el micrófono, tecla I'
$bMic.Left = 12; $bMic.Top = 22; $bMic.Width = 250; $bMic.Height = 36
$bMic.Add_Click({ AlternarMic })
$conf.Controls.Add($bMic)

function PonerMaster($v) {
    $v = [int][Math]::Max(0, [Math]::Min(100, $v))
    $script:masterVol = $v
    foreach ($m in @($script:masters)) { try { $m.Volume = $v / 100.0 } catch {} }
    try { if ($script:tbMaster -and $script:tbMaster.Value -ne $v) { $script:tbMaster.Value = $v } } catch {}
}
function PonerVolMic($v) {
    $v = [int][Math]::Max(0, [Math]::Min(100, $v))
    $script:volMic = $v
    try { if ($script:micVolProv) { $script:micVolProv.Volume = $v / 100.0 } } catch {}
    try { if ($script:tbMic -and $script:tbMic.Value -ne $v) { $script:tbMic.Value = $v } } catch {}
}
$script:tbMic = $null; $script:tbMaster = $null
function AbrirConfigAudio {
    AbrirConfiguracion $grupoVol
}
$grupoVol = New-Object System.Windows.Forms.GroupBox
$grupoVol.Text = 'Volumen del micrófono y volumen maestro'
$grupoVol.Width = 700; $grupoVol.Height = 200
$grupoVol.AccessibleName = 'Volumen del micrófono y volumen maestro'
$defsVol = @(
    @{ T = 'Volumen del micrófono'; Top = 22; Que = 'mic' },
    @{ T = 'Volumen maestro, afecta todo lo que suena'; Top = 105; Que = 'master' }
)
foreach ($d in $defsVol) {
    $l = New-Object System.Windows.Forms.Label; $l.Text = $d.T; $l.Left = 12; $l.Top = $d.Top; $l.Width = 670; $l.Height = 20
    $t = New-Object System.Windows.Forms.TrackBar; $t.Left = 12; $t.Top = $d.Top + 24; $t.Width = 670; $t.Height = 45
    $t.Minimum = 0; $t.Maximum = 100; $t.SmallChange = 5; $t.LargeChange = 10; $t.TickFrequency = 10
    $t.AccessibleName = $d.T + '. Flechas arriba y abajo para cambiarlo, de 0 a 100.'
    $t.Tag = $d.Que
    if ($d.Que -eq 'mic') { $t.Value = [int]$script:volMic; $script:tbMic = $t } else { $t.Value = [int]$script:masterVol; $script:tbMaster = $t }
    $t.Add_ValueChanged({ param($s5, $e5) try { if ($s5.Tag -eq 'mic') { PonerVolMic $s5.Value } else { PonerMaster $s5.Value } } catch {} })
    $grupoVol.Controls.Add($l); $grupoVol.Controls.Add($t)
}
$bAudioCfg = New-Object System.Windows.Forms.Button
$bAudioCfg.Text = 'Mic y master'
$bAudioCfg.AccessibleName = 'Configuración del micrófono y del volumen maestro, tecla Control Alt V'
$bAudioCfg.Left = 536; $bAudioCfg.Top = 22; $bAudioCfg.Width = 150; $bAudioCfg.Height = 36
$bAudioCfg.Add_Click({ AbrirConfigAudio })
$conf.Controls.Add($bAudioCfg)

$bEco = New-Object System.Windows.Forms.Button
$bEco.Text = 'Eco de la voz'
$bEco.AccessibleName = 'Eco de la voz del micrófono, tecla Control F1 o Mayúsculas 5'
$bEco.Left = 274; $bEco.Top = 22; $bEco.Width = 250; $bEco.Height = 36
$bEco.Add_Click({ AlternarEcoMic })
$conf.Controls.Add($bEco)
$bEcoM = New-Object System.Windows.Forms.Button
$bEcoM.Text = 'Eco de las canciones'
$bEcoM.AccessibleName = 'Eco de las canciones, tecla Control F2 o Mayúsculas 2'
$bEcoM.Left = 12; $bEcoM.Top = 64; $bEcoM.Width = 220; $bEcoM.Height = 36
$bEcoM.Add_Click({ AlternarEcoMusica })
$conf.Controls.Add($bEcoM)

$script:chkFund = New-Object System.Windows.Forms.CheckBox
$script:chkFund.Text = 'Fundidos al mezclar'
$script:chkFund.AccessibleName = 'Fundidos al mezclar, tecla Control Alt F. Encendidos: los demás platos bajan poco a poco. Apagados: nadie baja poco a poco; el plato elegido suena al instante y los demás se pausan.'
$script:chkFund.Left = 12; $script:chkFund.Top = 110; $script:chkFund.Width = 330; $script:chkFund.Height = 32
$script:chkFund.Checked = $script:fundidos
$script:chkFund.Add_Click({ if ($script:chkFund.Checked -ne $script:fundidos) { AlternarFundidos } })
$conf.Controls.Add($script:chkFund)

$script:chkBpmAuto = New-Object System.Windows.Forms.CheckBox
$script:chkBpmAuto.Text = 'BPM automático al mezclar'
$script:chkBpmAuto.AccessibleName = 'BPM automático al mezclar, tecla Control Alt S. Encendido: la canción que entra toma el ritmo de la que está sonando, como en los programas de DJ.'
$script:chkBpmAuto.Left = 356; $script:chkBpmAuto.Top = 110; $script:chkBpmAuto.Width = 330; $script:chkBpmAuto.Height = 32
$script:chkBpmAuto.Checked = $script:bpmAuto
$script:chkBpmAuto.Add_Click({ if ($script:chkBpmAuto.Checked -ne $script:bpmAuto) { AlternarBpmAuto } })
$conf.Controls.Add($script:chkBpmAuto)

$script:devAvanzado = $true
try { $da = (Get-Content (Join-Path $Dir 'desarrollador-avanzado.txt') -Raw -Encoding UTF8).Trim(); if ($da -eq '0') { $script:devAvanzado = $false } } catch {}
$chkDev = New-Object System.Windows.Forms.CheckBox
$chkDev.Text = 'Desarrollador avanzado (actualizaciones automáticas)'
$chkDev.AccessibleName = 'Desarrollador avanzado. Marcada: el programa busca e instala actualizaciones solo, cada 90 minutos, aunque esté cerrado. Sin marcar: ya no se actualiza solo y solo se actualiza a mano con el botón Buscar actualización. Espacio para cambiar.'
$chkDev.Left = 12; $chkDev.Top = 152; $chkDev.Width = 670; $chkDev.Height = 32
$chkDev.Checked = [bool]$script:devAvanzado
$chkDev.Add_Click({
    $script:devAvanzado = $chkDev.Checked
    try { ([int]$script:devAvanzado).ToString() | Set-Content (Join-Path $Dir 'desarrollador-avanzado.txt') -Encoding UTF8 } catch {}
    if ($script:devAvanzado) { EstablecerEstado 'Desarrollador avanzado activado: el programa se actualiza solo cada una hora a una hora y media, aunque esté cerrado.' }
    else { EstablecerEstado 'Desarrollador avanzado desactivado: el programa ya no se actualiza solo. Actualízalo a mano con el botón Buscar actualización.' }
})
$conf.Controls.Add($chkDev)

$panel.Controls.Add($conf)

# Botones generales: sección Sistema dentro de la configuración
$gen = New-Object System.Windows.Forms.GroupBox
$gen.Text = 'Sistema'
$gen.Width = 700; $gen.Height = 160
$gen.AccessibleName = 'Sistema'
$grupoGrab = New-Object System.Windows.Forms.GroupBox
$grupoGrab.Text = 'Grabación'
$grupoGrab.Width = 700; $grupoGrab.Height = 72
$grupoGrab.AccessibleName = 'Grabación de la mezcla'

$bStopAll = New-Object System.Windows.Forms.Button
$bStopAll.Text = 'Parar todos los platos'
$bStopAll.AccessibleName = 'Parar todos los platos'
$bStopAll.Left = 12; $bStopAll.Top = 22; $bStopAll.Width = 210; $bStopAll.Height = 36
$bStopAll.Add_Click({
    foreach ($q in $platos) {
        PararPlato $q
        $q.Sonando = $false; $q.FadeActivo = $false
        $q.BotonPlay.Text = "Reproducir plato $($q.Num)"
    }
    EstablecerEstado 'Todos los platos parados.'
})
$gen.Controls.Add($bStopAll)

$bUpd = New-Object System.Windows.Forms.Button
$bUpd.Text = 'Buscar actualización'
$bUpd.AccessibleName = 'Buscar actualización de la aplicación'
$bUpd.Left = 234; $bUpd.Top = 22; $bUpd.Width = 200; $bUpd.Height = 36
$bUpd.Add_Click({
    EstablecerEstado 'Buscando actualización...'
    & (Join-Path $Dir 'Comprobar-Actualizacion.ps1') -Manual
})
$gen.Controls.Add($bUpd)

$bAbout = New-Object System.Windows.Forms.Button
$bAbout.Text = 'Acerca de y licencia'
$bAbout.AccessibleName = 'Acerca de y licencia'
$bAbout.Left = 446; $bAbout.Top = 22; $bAbout.Width = 200; $bAbout.Height = 36
$bAbout.Add_Click({
    $lic = ''
    try { $lic = Get-Content (Join-Path $Dir 'LICENCIA.txt') -Raw -Encoding UTF8 } catch {}
    $lf = New-Object System.Windows.Forms.Form
    $lf.Text = "Acerca de $Nombre"; $lf.Width = 720; $lf.Height = 600; $lf.StartPosition = 'CenterScreen'
    $tb = New-Object System.Windows.Forms.TextBox
    $tb.Multiline = $true; $tb.ReadOnly = $true; $tb.ScrollBars = 'Vertical'; $tb.Dock = 'Fill'
    $tb.AccessibleName = 'Acerca de y licencia'
    $ayuda = "Atajos de teclado: Barra espaciadora, cargar música en el plato donde estás. Teclas 1 a 9 y 0 suenan los pads de la página actual, y Control K cambia de página. Página 1, pads de ritmo que suenan encima de tus canciones y se apagan con la misma tecla: 1 tambores, 2 güiro de merengue, 3 merengue con bombo, 4 cumbia, 5 bachata, 6 salsa, 7 reguetón, 8 electrónica, 9 congas y 0 house. Página 2, efectos: 1 sirena de discoteca, 2 aplausos, 3 risa del público, 4 corneta reggaetón, 5 bajo, 6 campana, 7 flanger, 8 láser, 9 silbato y 0 trompeta; al darle otra vez a la misma tecla, el efecto se detiene rápido. Control más Shift más 1 a 9 y 0, reproducir o pausar los platos 1 a 10. F1 a F4, fundido hacia los platos 1 a 4, y Control más Shift más F1 a F6, fundido hacia los platos 5 a 10. F9, cambiar de banco de samples. F5 a F8, disparar los samples del banco actual. Intro, reproducir el plato donde estás cuando ya tiene música cargada. Control más M, mezcla manual: arranca el siguiente plato con música sin bajar los demás, y tú manejas los volúmenes. Control más Alt más F, encender o apagar los fundidos: apagados, al mezclar nadie baja poco a poco, el plato elegido suena al instante y los demás se pausan, y las mezclas siguen normales. Control más Alt más V, configuración del micrófono y del volumen maestro; Control más Alt más flecha arriba o abajo cambia el maestro, y con Mayúscula el micrófono. Control más Shift más M, encender o apagar el automix. En la biblioteca (tecla L), el botón Automix con esta lista deja las canciones que estás viendo en cola y el automix las va tocando solas, una tras otra, cargándolas en los platos libres. R, empezar o parar la grabación de la mezcla, que graba solo el audio del programa y no la voz del lector de pantalla (la primera vez eliges la carpeta; al parar se convierte sola al formato elegido). G, cambiar el formato de las grabaciones: MP3, M4A, WMA o WAV. H, abrir la lista de comandos. F, abrir la configuración en los samples del banco actual: con Tabulador recorres los samples, con Intro tocas el que elijas y con Escape cierras la configuración. Q, cue de DJ como en los programas profesionales: si el plato está sonando, la Q pausa y vuelve al punto de cue; si está en pausa, mantén la Q para escuchar desde el cue y suéltala para volver; si no hay cue, se fija donde estás. Con la coma y el punto mueves el cue de a poquito hasta dar en el golpe. Cada plato tiene su ecualizador de graves, medios y agudos y un filtro, en las barras debajo de cada plato, manejadas con las flechas. La Z marca el inicio de un lazo y la X marca el final y lo enciende; otra vez X lo apaga. Y con Shift más Z tienes el lazo automático de los programas profesionales: 4 tiempos exactos siguiendo el ritmo, otra vez 8, otra vez 16, y otra vez lo apaga. Con un lazo sonando, Shift más coma lo hace la mitad y Shift más punto el doble. Efectos del plato donde estás: V enciende o apaga el flanger, B el reverb, y mantener la N frena la canción como tornamesa parándose; al soltar la N arranca de nuevo. La W abre la onda de la canción del plato donde estás: se ve el dibujo del sonido y con las flechas te mueves de a 5 segundos con la posición hablada. Para clavar la mezcla en el golpe (beat-lock), mantén la A para empujar el plato poquito más rápido o la D poquito más lento, y suelta para volver a su velocidad. La K enciende o apaga el keylock del plato donde estás: con keylock, al cambiar la velocidad el tono no cambia, la voz no se hace ni ardilla ni monstruo. La T te dice el tono de la canción del plato donde estás (por ejemplo, La menor, 8A) y con qué tonos combina bien para mezclar; el programa lo calcula solo al cargar la canción y lo recuerda. Con la U quitas la voz del plato donde estás para hacer karaoke en vivo (sin voz, solo voz, y completa otra vez). Con la E saltas 4 tiempos adelante y con Shift más E, 4 tiempos atrás, usando el ritmo de la canción. La S te dice cuánto falta de la canción del plato donde estás. Mantén la Y para hablar por encima: la música se baja sola mientras hablas y vuelve a subir al soltar, como en la radio. Mientras grabas con la R, el programa guarda aparte un archivo con la lista de canciones y el minuto en que entró cada una. En el menú Archivo, Exportar historial del set guarda en Documentos la lista de lo que sonó hoy, con la hora de cada canción. Si no sabes el ritmo de una canción, dale a la J cuatro veces o más siguiendo el golpe y el Mix lo calcula y lo pone en el plato donde estás. La M te dice qué está sonando ahora, cuánto le queda a cada canción y en qué tono está. Y si quieres repetir la que acaba de sonar, Alt más R la vuelve a cargar en el plato donde estás. Y el volumen es parejo solo: el Mix mide qué tan fuerte viene cada canción y ajusta el volumen del plato para que ninguna suene más bajita ni más fuerte que las demás. Alt más 1 a 8 salta a un hot cue del plato donde estás; Alt más Shift más 1 a 8 fija ese hot cue, y se guarda solo para cada canción. I, encender o apagar el micrófono. Control más F1, eco, reverb y delay suave para la voz del micrófono. Shift más 2, eco claro solo para las canciones, se oye un rebote cada tercio de segundo. Shift más 5, el mismo eco claro pero solo para el micrófono. Control más Alt más B, igualar los BPM de los platos con música, y con Mayúscula añadida vuelve a la velocidad normal. Control más Alt más S, encender o apagar la igualación automática de BPM al mezclar: encendida, la canción que entra toma el ritmo de la que está sonando, estilo Virtual DJ. Avisos del tiempo: cuando a la canción de un plato le quedan 5 minutos, 1 minuto, 30 segundos y 10 segundos, suena una campanita y dice, por ejemplo, Al plato uno le quedan 5 minutos. L, abrir la biblioteca de música: busca por nombre escribiendo, con Intro cargas la canción elegida en el plato donde estás, y tiene listas de reproducción propias e historial de lo que sonó. P, packs de música libre para mezclar: eliges el género y se descarga a tu carpeta Documentos. C, preescucha: el plato donde estás suena en los audífonos, sin salir por el máster ni entrar a la grabación; otra vez C vuelve al máster. Punto y coma, cruzar el volumen entre platos de 10 en 10 por ciento: baja el plato que suena y sube el siguiente con música, hasta dejar solo el nuevo. Retroceso baja la velocidad de la canción y la tecla de avance la sube, para igualar el BPM a oído; Control Alt Mayúscula B vuelve a la velocidad normal. Control más O abre la ventana de configuración, que se recorre con Tabulador y se cierra con Escape. Ahí están los volúmenes del micrófono y del máster y las secciones: Dispositivos, para elegir los altavoces del máster con sus canales, los audífonos de la preescucha y el micrófono con su canal; Controladora, para conectar una controladora MIDI de DJ y asignar sus botones y perillas con Aprender; Encoders, para transmitir por internet con los encoders que quieras, estilo RadioBOSS, en MP3 por Icecast o Shoutcast, cada uno con su servidor, puerto, punto de montaje, usuario y contraseña, que se ve completa; Samples, con el banco y sus botones; Sistema, con las opciones generales; y Grabación, con el botón para grabar la mezcla y su formato. La barra de menús clásica se abre con la tecla Alt y se recorre con las flechas: menús Archivo, Configuración y Ayuda. En el menú Ayuda está la guía Capturar el audio del Mix en OBS, para grabar o transmitir la mezcla. En la sección Encoders de la configuración, la casilla Emitir con procesamiento decide si a los encoders va la mezcla tal como suena, con eco y efectos, o la mezcla limpia. En la configuración, la casilla Desarrollador avanzado deja activadas las actualizaciones automáticas, cada una hora a una hora y media. Y ahora son diez platos: Control más Shift más 1 a 9 y 0 los reproducen o pausan, F1 a F4 funden hacia los platos 1 a 4 y Control más Shift más F1 a F6 hacia los platos 5 a 10."
    $tb.Text = "$Nombre para Windows, versión $Version.`r`nCreado por Osvaldo Luis Ortiz Martínez.`r`n$ayuda`r`n`r`n$lic"
    $tb.Select(0,0)
    $bc = New-Object System.Windows.Forms.Button; $bc.Text = 'Cerrar'; $bc.DialogResult = 'OK'; $bc.Dock = 'Bottom'; $bc.Height = 40
    $lf.Controls.Add($tb); $lf.Controls.Add($bc); $lf.AcceptButton = $bc
    [void]$lf.ShowDialog()
})
$gen.Controls.Add($bAbout)


# Menú de comandos: lista accesible con todos los atajos (flechas para recorrer, Escape para cerrar)
function MostrarComandos {
    $cmds = @(
        'Barra espaciadora: cargar música en el plato donde estás',
        'Teclas 1 a 9 y 0: suenan los pads de la página actual',
        'Control K: cambiar de página (pads y efectos juntos por página)',
        'Página 1, pads de ritmo (suenan encima de las canciones, se apagan con la misma tecla): 1 tambores, 2 güiro de merengue, 3 merengue con bombo, 4 cumbia, 5 bachata, 6 salsa, 7 reguetón, 8 electrónica, 9 congas, 0 house',
        'Página 2, efectos (otra vez la misma tecla y se detienen rápido): 1 sirena de discoteca, 2 aplausos, 3 risa del público, 4 corneta reggaetón, 5 bajo, 6 campana, 7 flanger, 8 láser, 9 silbato, 0 trompeta',
        'Control más Shift más 1 a 9 y 0: reproducir o pausar los platos 1 a 10',
        'F1 a F4: fundido cruzado hacia los platos 1 a 4; Control más Shift más F1 a F6: fundido hacia los platos 5 a 10',
        'Control más M: mezcla manual, arranca el siguiente plato con música sin bajar los demás',
        'Control más Shift más M: encender o apagar el automix',
        'Automix con lista: en la biblioteca (L), el botón Automix con esta lista pone las canciones en cola para que suenen solas una tras otra',
        'Intro: reproducir el plato donde estás cuando ya tiene música cargada (la música no suena sola al cargarla)',
        'Q: cue de DJ, mantén para escuchar desde el cue y suelta para volver; si el plato suena, la Q pausa y vuelve al cue',
        'Coma y punto: ajuste fino del cue, de a 0.05 segundos, para clavarlo en el golpe',
        'Z y X: lazos en el plato donde estás; Z marca el inicio, X marca el final y enciende el lazo, X otra vez lo apaga',
        'V y B: flanger y reverb del plato donde estás, se encienden y apagan con la misma tecla',
        'N: mantén para frenar la canción como tornamesa; al soltar, arranca de nuevo',
        'A y D: mantén para empujar el plato poquito más rápido o más lento y clavar la mezcla en el golpe; al soltar vuelve a su velocidad',
        'K: keylock del plato donde estás; cambia la velocidad sin cambiar el tono de la canción',
        'T: te dice el tono de la canción del plato y con qué tonos combina para mezclar sin que choque',
        'Shift más Z: lazo automático de 4, 8 o 16 tiempos siguiendo el ritmo; otra vez lo apaga',
        'Con un lazo sonando: Shift más coma lo hace la mitad, Shift más punto el doble',
        'U: quita la voz del plato para karaoke en vivo; otra vez deja solo la voz; otra vez vuelve la canción completa',
        'E: salta 4 tiempos adelante; con Shift, 4 tiempos atrás',
        'S: te dice cuánto falta de la canción del plato donde estás',
        'J: marca el ritmo a golpes; dale 4 veces o más siguiendo la música y el Mix calcula los BPM',
        'M: te dice qué está sonando ahora, cuánto le queda a cada canción y en qué tono está',
        'Alt más R: vuelve a cargar la última canción que sonó en el plato donde estás',
        'Y: mantén para hablar por encima; la música se baja sola mientras hablas',
        'Menú Archivo, Exportar historial del set: guarda en Documentos lo que sonó hoy con la hora de cada canción',
        'W: ver la onda de la canción del plato donde estás; con las flechas te mueves de a 5 segundos y el lector dice la posición',
        'Ecualizador por plato: debajo de cada plato hay barras de graves, medios, agudos y filtro, se mueven con las flechas',
        'Alt más 1 a 8: salta al hot cue del plato donde estás; Alt más Shift más 1 a 8: fija el hot cue, se guarda por canción',
        'F: ir a los efectos (samples del banco actual)',
        'F5, F6, F7 o F8: disparar el sample 1, 2, 3 o 4 del banco',
        'F9: cambiar de banco de samples, Fiesta, Discoteca o DJ Obi (aplausos, sirena de discoteca, corneta reggaeton y risa del público)',
        'Shift más 2: eco claro solo para las canciones, encender o apagar',
        'Shift más 5: eco claro solo para el micrófono, encender o apagar',
        'Avisos hablados del tiempo: a cada canción que suena le avisa, con una campanita antes, cuando le quedan 5 minutos, 1 minuto, 30 segundos y 10 segundos, diciendo el número del plato',
        'Control más Alt más V: abrir la configuración del micrófono y del volumen maestro',
        'Control más Alt más flecha arriba o abajo: subir o bajar el volumen maestro; con Mayúscula, el del micrófono',
        'Control más M: mezcla manual, arranca el siguiente plato con música sin bajar los demás; los volúmenes los manejas tú',
        'Control más Alt más F: encender o apagar los fundidos (apagados, al mezclar nadie baja poco a poco y las mezclas siguen normales)',
        'Control más Alt más B: igualar los BPM de los platos con música (Control Alt Mayúscula B vuelve a la velocidad normal)',
        'Control más Alt más S: encender o apagar la igualación automática de BPM al mezclar (la canción que entra toma el ritmo de la que suena)',
        'L: biblioteca de música, con buscador, listas de reproducción e historial; Intro carga la canción elegida en el plato donde estás',
        'P: packs de música libre (bachata, cumbia, electrónica, merengue, reguetón, salsa), se descargan a Documentos',
        'I: encender o apagar el micrófono',
        'Control más F1, o Mayúsculas 5: eco de la voz del micrófono; Control más F2, o Mayúsculas 2: eco de las canciones. El aviso confirma si queda encendido o apagado',
        'R: empezar o parar la grabación de la mezcla; graba solo el audio del programa (platos, pads, efectos y micrófono), sin la voz del lector de pantalla',
        'G: cambiar el formato de grabación, MP3, M4A, WMA o WAV',
        'H: abrir esta lista de comandos',
        'Tabulador: recorrer los botones. Parar todos los platos, Buscar actualización, Acerca de y licencia, Lista de comandos',
        'C: preescucha del plato donde estás, suena en los audífonos sin salir por el máster; otra vez C vuelve',
        'Punto y coma: cruzar el volumen entre platos de 10 en 10 por ciento, del plato que suena al siguiente con música',
        'Retroceso: bajar la velocidad de la canción que suena; tecla de avance: subirla (para igualar el BPM a oído; Control Alt Mayúscula B vuelve a la normal)',
        'Control más O: abrir la configuración (Escape la cierra). Sección Dispositivos: altavoces del máster con sus canales, audífonos de la preescucha y micrófono con su canal',
        'Configuración, sección Encoders: encoders ilimitados para transmitir por internet en MP3 por Icecast o Shoutcast; Intro en la lista conecta o desconecta. La casilla Emitir con procesamiento decide si sale la mezcla tal como suena o limpia, sin eco ni efectos',
        'Configuración: la casilla Desarrollador avanzado deja activadas las actualizaciones automáticas, cada una hora a una hora y media',
        'Tecla Alt: abrir la barra de menús clásica (Archivo, Configuración, Ayuda); flechas para moverse, Intro para elegir, Escape para cerrar',
        'Configuración, sección Controladora: conectar una controladora MIDI de DJ y asignar sus botones y perillas con Aprender',
        'La ventana principal son los platos directo, sin pestañas: Tabulador pasa de un plato al siguiente',
        'Las teclas de letras y números no funcionan mientras escribes en un cuadro de texto',
        'Escape: cerrar esta lista'
    )
    $cf = New-Object System.Windows.Forms.Form
    $cf.Text = 'Lista de comandos'; $cf.Width = 720; $cf.Height = 560; $cf.StartPosition = 'CenterScreen'
    $cf.KeyPreview = $true
    $lb = New-Object System.Windows.Forms.ListBox
    $lb.Dock = 'Fill'; $lb.Font = New-Object System.Drawing.Font('Segoe UI', 13)
    $lb.AccessibleName = 'Lista de comandos. Usa las flechas arriba y abajo para recorrerla. Escape para cerrar.'
    foreach ($c in $cmds) { [void]$lb.Items.Add($c) }
    $lb.SelectedIndex = 0
    $bc = New-Object System.Windows.Forms.Button; $bc.Text = 'Cerrar'; $bc.AccessibleName = 'Cerrar la lista de comandos'; $bc.DialogResult = 'OK'; $bc.Dock = 'Bottom'; $bc.Height = 40
    $cf.Controls.Add($lb); $cf.Controls.Add($bc)
    $cf.CancelButton = $bc
    $cf.Add_Shown({ $lb.Focus() })
    [void]$cf.ShowDialog()
}

$bCmd = New-Object System.Windows.Forms.Button
$bCmd.Text = 'Lista de comandos (H)'
$bCmd.AccessibleName = 'Lista de comandos, tecla H'
$bCmd.Left = 12; $bCmd.Top = 68; $bCmd.Width = 210; $bCmd.Height = 36
$bCmd.Add_Click({ MostrarComandos })
$gen.Controls.Add($bCmd)

$bPacks = New-Object System.Windows.Forms.Button
$bPacks.Text = 'Packs de música (P)'
$bPacks.AccessibleName = 'Packs de música libre para mezclar, tecla P. Cumbia, bachata, salsa, merengue, reguetón y electrónica'
$bPacks.Left = 12; $bPacks.Top = 112; $bPacks.Width = 210; $bPacks.Height = 36
$bPacks.Add_Click({ MostrarPacks })
$gen.Controls.Add($bPacks)

# Formato de las grabaciones: mp3, m4a, wma o wav (se convierte al parar, usando Windows, sin programas extra)
$formatos = @('mp3', 'm4a', 'wma', 'wav')
$nombresFormato = @{ mp3 = 'MP3'; m4a = 'M4A (AAC)'; wma = 'WMA'; wav = 'WAV' }
$formatoGrab = 'mp3'
try { $f0 = (Get-Content (Join-Path $Dir 'formato-grabacion.txt') -Raw -Encoding UTF8).Trim().ToLower(); if ($formatos -contains $f0) { $formatoGrab = $f0 } } catch {}
$script:archivoGrab = ''
$script:convPs = $null
$script:convHandle = $null
$script:convDestino = ''

function IniciarConversion($wav) {
    if ($formatoGrab -eq 'wav' -or -not (Test-Path $wav)) { EstablecerEstado ("Grabación guardada. Archivo " + [IO.Path]::GetFileName($wav) + " en " + (Split-Path $wav) + "."); return }
    $fmt = $formatoGrab
    $script:convDestino = [IO.Path]::ChangeExtension($wav, $fmt)
    EstablecerEstado ("Guardando. Convirtiendo a " + $nombresFormato[$fmt] + ", espera un momento.")
    try {
        $ps = [powershell]::Create()
        [void]$ps.AddScript({
            param($dir, $wav, $fmt)
            try {
                $motivo = ''
                $out = [IO.Path]::ChangeExtension($wav, $fmt)
                if ($fmt -eq 'mp3') {
                    try {
                        $mLame = [OlMix.Mp3Enc]::Encode($dir, $wav, $out, 192)
                        if ($mLame -eq '') { Remove-Item $wav -Force -ErrorAction SilentlyContinue; return 'ok' }
                        $motivo = 'LAME: ' + $mLame
                    } catch { $motivo = 'LAME no disponible: ' + $_.Exception.Message }
                }
                try {
                    $core = [Reflection.Assembly]::LoadFrom((Join-Path $dir 'NAudio.Core.dll'))
                    $was = [Reflection.Assembly]::LoadFrom((Join-Path $dir 'NAudio.Wasapi.dll'))
                    $api = $was.GetTypes() | Where-Object { $_.Name -eq 'MediaFoundationApi' } | Select-Object -First 1
                    $enc = $was.GetTypes() | Where-Object { $_.Name -eq 'MediaFoundationEncoder' } | Select-Object -First 1
                    $api.GetMethod('Startup').Invoke($null, @()) | Out-Null
                    $r = New-Object NAudio.Wave.WaveFileReader($wav)
                    $sp = [NAudio.Wave.WaveExtensionMethods]::ToSampleProvider($r)
                    $rs = New-Object NAudio.Wave.SampleProviders.WdlResamplingSampleProvider($sp, 44100)
                    $p16 = New-Object NAudio.Wave.SampleProviders.SampleToWaveProvider16($rs)
                    $metodo = @{ mp3 = 'EncodeToMp3'; m4a = 'EncodeToAac'; wma = 'EncodeToWma' }[$fmt]
                    $enc.GetMethod($metodo, [Type[]]@([NAudio.Wave.IWaveProvider], [string], [int])).Invoke($null, @($p16, $out, 192000)) | Out-Null
                    $r.Dispose()
                    if ((Test-Path $out) -and (Get-Item $out).Length -gt 1024) { Remove-Item $wav -Force -ErrorAction SilentlyContinue; return 'ok' }
                    return 'error: Windows no escribió el archivo. ' + $motivo
                } catch {
                    $m = $_.Exception.Message
                    if ($_.Exception.InnerException) { $m = $_.Exception.InnerException.Message }
                    return 'error: ' + $m + '. ' + $motivo
                }
            } catch { return 'error: ' + $_.Exception.Message }
        }).AddArgument($Dir).AddArgument($wav).AddArgument($fmt)
        $script:convPs = $ps
        $script:convWav = $wav
        $script:convHandle = $ps.BeginInvoke()
        $timerConv.Start()
    } catch {
        EstablecerEstado ("No se pudo convertir. La grabación quedó en WAV: " + [IO.Path]::GetFileName($wav))
    }
}
$timerConv = New-Object System.Windows.Forms.Timer
$timerConv.Interval = 1000
$timerConv.Add_Tick({
    if ($script:convHandle -and $script:convHandle.IsCompleted) {
        $timerConv.Stop()
        $res = ''
        try { $res = ($script:convPs.EndInvoke($script:convHandle) | Select-Object -First 1) } catch {}
        try { $script:convPs.Dispose() } catch {}
        $script:convHandle = $null
        if ($res -eq 'ok') { EstablecerEstado ("Grabación guardada. Archivo " + [IO.Path]::GetFileName($script:convDestino) + " en " + (Split-Path $script:convDestino) + ". Ya puedes compartirla.") }
        else {
            try { Add-Content -Path (Join-Path $env:TEMP 'OlProduccionesMix-audio.log') -Value ("{0} Conversion {1}: {2}" -f (Get-Date -Format s), $script:convDestino, $res) } catch {}
            EstablecerEstado ("No se pudo convertir a ese formato. Motivo: " + $res + " Grabación guardada en WAV: " + [IO.Path]::GetFileName($script:convWav) + ". Cambia el formato con la tecla G.")
        }
    }
})
function CambiarFormato {
    $i = [Array]::IndexOf($formatos, $script:formatoGrab)
    $script:formatoGrab = $formatos[($i + 1) % $formatos.Count]
    try { Set-Content -Path (Join-Path $Dir 'formato-grabacion.txt') -Value $script:formatoGrab -Encoding UTF8 } catch {}
    $bFormato.Text = "Formato de grabación: " + $nombresFormato[$script:formatoGrab]
    $bFormato.AccessibleName = "Cambiar el formato de las grabaciones, tecla G. Formato actual: " + $nombresFormato[$script:formatoGrab]
    EstablecerEstado ("Las grabaciones se guardarán en " + $nombresFormato[$script:formatoGrab] + ".")
}

$bGrabar = New-Object System.Windows.Forms.Button
$bGrabar.Text = 'Grabar la mezcla'
$bGrabar.AccessibleName = 'Grabar la mezcla, tecla R'
$bGrabar.Left = 12; $bGrabar.Top = 22; $bGrabar.Width = 210; $bGrabar.Height = 36
$script:grabando = $false
$script:grabSw = $null
$script:grabFrames = 0
$timerGrab = New-Object System.Windows.Forms.Timer
$timerGrab.Interval = 50
$timerGrab.Add_Tick({
    try {
        if (-not $script:grabando -or -not $script:writer) { return }
        $falta = [long]($script:grabSw.Elapsed.TotalSeconds * 44100) - $script:grabFrames
        if ($falta -gt 0) {
            $bytes = [OlMix.Grabador]::MezclarPcm([int]$falta)
            $script:writer.Write($bytes, 0, $bytes.Length)
            $script:grabFrames += $falta
        }
    } catch {}
})
$bGrabar.Add_Click({
    if ($script:grabando) {
        try {
            $timerGrab.Stop()
            $falta = [long]($script:grabSw.Elapsed.TotalSeconds * 44100) - $script:grabFrames
            if ($falta -gt 0) { $bytes = [OlMix.Grabador]::MezclarPcm([int]$falta); $script:writer.Write($bytes, 0, $bytes.Length) }
            [OlMix.Grabador]::Activo = $false
            $script:grabando = $false
            try { $script:writer.Dispose() } catch {}
            $script:writer = $null
            $bGrabar.Text = 'Grabar la mezcla'
            EstablecerEstado 'Guardando.'
            IniciarConversion $script:archivoGrab
        } catch { EstablecerEstado 'No se pudo parar la grabación.' }
        return
    }
    if ($script:cap -ne $null) {
        try {
            $script:cap.StopRecording()
            Start-Sleep -Milliseconds 300
            [System.Threading.Monitor]::Enter($syncGrab)
            try { if ($script:writer) { $script:writer.Dispose() } } catch {} finally { [System.Threading.Monitor]::Exit($syncGrab) }
            $script:cap.Dispose()
            $script:cap = $null; $script:writer = $null
            $bGrabar.Text = 'Grabar la mezcla'
            EstablecerEstado 'Guardando.'
            IniciarConversion $script:archivoGrab
        } catch { EstablecerEstado 'No se pudo parar la grabación.' }
        return
    }
    if (-not $naudioOk) { EstablecerEstado 'La grabación no está disponible en esta computadora. Lo demás funciona igual.'; return }
    if (-not $carpetaGrabacion) {
        $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
        $dlg.Description = 'Elige la carpeta donde se guardarán tus mezclas grabadas'
        if ($dlg.ShowDialog() -ne 'OK' -or [string]::IsNullOrWhiteSpace($dlg.SelectedPath)) { return }
        $carpetaGrabacion = $dlg.SelectedPath
        try { Set-Content -Path (Join-Path $Dir 'carpeta-grabacion.txt') -Value $carpetaGrabacion -Encoding UTF8 } catch {}
        EstablecerEstado "Carpeta elegida: $carpetaGrabacion. De ahora en adelante, con la R grabas directo ahí."
    }
    $script:archivoGrab = Join-Path $carpetaGrabacion ('mezcla-' + (Get-Date -Format 'yyyy-MM-dd-HHmmss') + '.wav')
    if ($tapOk) {
        try {
            $script:writer = New-Object NAudio.Wave.WaveFileWriter($script:archivoGrab, (New-Object NAudio.Wave.WaveFormat(44100, 16, 2)))
            [OlMix.Grabador]::Vaciar()
            [OlMix.Grabador]::Activo = $true
            $script:grabSw = [System.Diagnostics.Stopwatch]::StartNew()
            $script:grabFrames = 0
            $script:grabando = $true
            $timerGrab.Start()
            $bGrabar.Text = 'Parar la grabación'
            $sinGrab = @($platos | Where-Object { $_.Archivo -and $_.Modo -ne 'naudio' }).Count
            if ($sinGrab -gt 0) { EstablecerEstado 'Grabando la mezcla, solo el audio del programa, sin la voz del lector de pantalla. Algún plato usa un formato que no se graba, prueba con MP3 o WAV. Pulsa R para parar.' }
            else { EstablecerEstado 'Grabando la mezcla, solo el audio del programa, sin la voz del lector de pantalla. Pulsa R para parar.' }
        } catch {
            $script:grabando = $false; [OlMix.Grabador]::Activo = $false; $script:writer = $null
            EstablecerEstado 'No se pudo empezar la grabación.'
        }
        return
    }
    try {
        $script:cap = New-Object NAudio.Wave.WasapiLoopbackCapture
        $script:writer = New-Object NAudio.Wave.WaveFileWriter($script:archivoGrab, $script:cap.WaveFormat)
        $script:cap.add_DataAvailable({
            param($s3, $e3)
            [System.Threading.Monitor]::Enter($syncGrab)
            try { if ($script:writer) { $script:writer.Write($e3.Buffer, 0, $e3.BytesRecorded) } } catch {} finally { [System.Threading.Monitor]::Exit($syncGrab) }
        })
        $script:cap.StartRecording()
        $bGrabar.Text = 'Parar la grabación'
        EstablecerEstado 'Grabando la mezcla. En esta computadora se graba todo lo que suene, incluida la voz del lector de pantalla. Pulsa R para parar.'
    } catch {
        $script:cap = $null; $script:writer = $null
        EstablecerEstado 'No se pudo empezar la grabación.'
    }
})
$grupoGrab.Controls.Add($bGrabar)

$bFormato = New-Object System.Windows.Forms.Button
$bFormato.Text = 'Formato de grabación: ' + $nombresFormato[$formatoGrab]
$bFormato.AccessibleName = 'Cambiar el formato de las grabaciones, tecla G. Formato actual: ' + $nombresFormato[$formatoGrab]
$bFormato.Left = 234; $bFormato.Top = 22; $bFormato.Width = 412; $bFormato.Height = 36
$bFormato.Add_Click({ CambiarFormato })
$grupoGrab.Controls.Add($bFormato)
$panel.Controls.Add($gen)

# ================= Sección Dispositivos de la configuración: máster, audífonos (preescucha) y micrófono =================
$grupoDis = New-Object System.Windows.Forms.GroupBox
$grupoDis.Text = 'Dispositivos de audio'
$grupoDis.Width = 700; $grupoDis.Height = 560
$grupoDis.AccessibleName = 'Dispositivos de audio'

function ListarDispositivos($flujo) {
    $l = @(@{ Id = ''; Nombre = 'Predeterminado de Windows' })
    if ($naudioOk) {
        try {
            $en = New-Object NAudio.CoreAudioApi.MMDeviceEnumerator
            foreach ($d in $en.EnumerateAudioEndPoints($flujo, [NAudio.CoreAudioApi.DeviceState]::Active)) {
                $l += @{ Id = $d.ID; Nombre = $d.FriendlyName }
            }
        } catch {}
    }
    return $l
}

function AgregarSelectorDev($titulo, $tituloCanal, $opcionesCanal, $top, $flujo) {
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $titulo; $l.Left = 12; $l.Top = $top; $l.Width = 670; $l.Height = 22
    $cb = New-Object System.Windows.Forms.ComboBox
    $cb.Left = 12; $cb.Top = ($top + 24); $cb.Width = 670; $cb.Height = 30
    $cb.DropDownStyle = 'DropDownList'
    $cb.AccessibleName = $titulo + '. Usa las flechas para elegir.'
    $devs = ListarDispositivos $flujo
    foreach ($d in $devs) { [void]$cb.Items.Add($d.Nombre) }
    $cb.Tag = $devs
    $cb.SelectedIndex = 0
    $grupoDis.Controls.Add($l); $grupoDis.Controls.Add($cb)
    $l2 = New-Object System.Windows.Forms.Label
    $l2.Text = $tituloCanal; $l2.Left = 12; $l2.Top = ($top + 60); $l2.Width = 670; $l2.Height = 22
    $cb2 = New-Object System.Windows.Forms.ComboBox
    $cb2.Left = 12; $cb2.Top = ($top + 84); $cb2.Width = 670; $cb2.Height = 30
    $cb2.DropDownStyle = 'DropDownList'
    $cb2.AccessibleName = $tituloCanal
    foreach ($o in $opcionesCanal) { [void]$cb2.Items.Add($o) }
    $cb2.SelectedIndex = 0
    $grupoDis.Controls.Add($l2); $grupoDis.Controls.Add($cb2)
    return @{ Dev = $cb; Canal = $cb2 }
}

$nombresParCanales = @('Canales 1 y 2 (normal)', 'Canales 3 y 4', 'Canales 5 y 6', 'Canales 7 y 8')
$nombresCanalMic = @('Los dos canales (normal)', 'Solo el canal 1', 'Solo el canal 2')

$selMaster = AgregarSelectorDev 'Altavoces o tarjeta del máster (por donde sale la mezcla)' 'Par de canales del máster (en tarjetas de varios canales)' $nombresParCanales 12 ([NAudio.CoreAudioApi.DataFlow]::Render)
$selAudif = AgregarSelectorDev 'Audífonos para la preescucha (tecla C en cada plato)' 'Par de canales de los audífonos' $nombresParCanales 132 ([NAudio.CoreAudioApi.DataFlow]::Render)
$selMic = AgregarSelectorDev 'Micrófono' 'Canal del micrófono (si tu tarjeta tiene varios)' $nombresCanalMic 252 ([NAudio.CoreAudioApi.DataFlow]::Capture)

$notaDis = New-Object System.Windows.Forms.Label
$notaDis.Text = 'Los cambios del máster y de los audífonos valen para la próxima canción o al reiniciar el programa. Los pares de canales 3 y 4 en adelante piden una tarjeta de sonido de varios canales. La preescucha manda el plato a los audífonos sin sacarlo por el máster ni meterlo a la grabación.'
$notaDis.Left = 12; $notaDis.Top = 378; $notaDis.Width = 670; $notaDis.Height = 90
$grupoDis.Controls.Add($notaDis)

function IndiceDeDispositivo($combo, $id) {
    $devs = $combo.Tag
    for ($i = 0; $i -lt $devs.Count; $i++) { if ($devs[$i].Id -eq $id) { return $i } }
    return 0
}
$selMaster.Dev.SelectedIndex = IndiceDeDispositivo $selMaster.Dev $script:devMasterId
$selMaster.Canal.SelectedIndex = $script:parMaster
$selAudif.Dev.SelectedIndex = IndiceDeDispositivo $selAudif.Dev $script:devAudifId
$selAudif.Canal.SelectedIndex = $script:parAudif
$selMic.Dev.SelectedIndex = IndiceDeDispositivo $selMic.Dev $script:devMicId
$selMic.Canal.SelectedIndex = $script:canalMic

$selMaster.Dev.Add_SelectedIndexChanged({
    $i = $selMaster.Dev.SelectedIndex; if ($i -lt 0) { return }
    $script:devMasterId = $selMaster.Dev.Tag[$i].Id
    GuardarDispositivos
    EstablecerEstado ('Máster por ' + $selMaster.Dev.Text + '. Vale para la próxima canción o al reiniciar.')
})
$selMaster.Canal.Add_SelectedIndexChanged({
    $i = $selMaster.Canal.SelectedIndex; if ($i -lt 0) { return }
    $script:parMaster = $i
    GuardarDispositivos
    if ($i -gt 0 -and -not $script:salidaCanalesOk) { EstablecerEstado 'Los pares de canales extra piden la versión completa del programa.' }
    else { EstablecerEstado ('Máster por los ' + $nombresParCanales[$i] + '.') }
})
$selAudif.Dev.Add_SelectedIndexChanged({
    $i = $selAudif.Dev.SelectedIndex; if ($i -lt 0) { return }
    $script:devAudifId = $selAudif.Dev.Tag[$i].Id
    GuardarDispositivos
    EstablecerEstado ('Preescucha por ' + $selAudif.Dev.Text + '. Pulsa C sobre un plato para escucharlo ahí.')
})
$selAudif.Canal.Add_SelectedIndexChanged({
    $i = $selAudif.Canal.SelectedIndex; if ($i -lt 0) { return }
    $script:parAudif = $i
    GuardarDispositivos
    if ($i -gt 0 -and -not $script:salidaCanalesOk) { EstablecerEstado 'Los pares de canales extra piden la versión completa del programa.' }
    else { EstablecerEstado ('Audífonos por los ' + $nombresParCanales[$i] + '.') }
})
$selMic.Dev.Add_SelectedIndexChanged({
    $i = $selMic.Dev.SelectedIndex; if ($i -lt 0) { return }
    $script:devMicId = $selMic.Dev.Tag[$i].Id
    GuardarDispositivos
    EstablecerEstado ('Micrófono: ' + $selMic.Dev.Text + '. Vale la próxima vez que enciendas el micrófono.')
})
$selMic.Canal.Add_SelectedIndexChanged({
    $i = $selMic.Canal.SelectedIndex; if ($i -lt 0) { return }
    $script:canalMic = $i
    GuardarDispositivos
    EstablecerEstado ('Canal del micrófono: ' + $nombresCanalMic[$i] + '. Vale la próxima vez que enciendas el micrófono.')
})
$panel.Controls.Add($grupoDis)

# ================= Sección Encoders de la configuración: encoders ilimitados (Icecast y Shoutcast, MP3) =================
$grupoRadio = New-Object System.Windows.Forms.GroupBox
$grupoRadio.Text = 'Encoders de radio por internet'
$grupoRadio.Width = 700; $grupoRadio.Height = 560
$grupoRadio.AccessibleName = 'Encoders de radio por internet'

$script:emisionProcesada = $true
try { $ep = (Get-Content (Join-Path $Dir 'emision-procesada.txt') -Raw -Encoding UTF8).Trim(); if ($ep -eq '0') { $script:emisionProcesada = $false } } catch {}

$script:encoders = New-Object System.Collections.ArrayList
try {
    $ej = Get-Content (Join-Path $Dir 'encoders.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($o in @($ej)) {
        [void]$script:encoders.Add(@{ Nombre = [string]$o.Nombre; Servidor = [string]$o.Servidor; Puerto = [int]$o.Puerto; Montaje = [string]$o.Montaje; Usuario = [string]$o.Usuario; Clave = [string]$o.Clave; Tipo = [string]$o.Tipo; Kbps = [int]$o.Kbps; Obj = $null; EstadoAnt = '' })
    }
} catch {}

function GuardarEncoders {
    $lista = @()
    foreach ($e in $script:encoders) { $lista += @{ Nombre = $e.Nombre; Servidor = $e.Servidor; Puerto = $e.Puerto; Montaje = $e.Montaje; Usuario = $e.Usuario; Clave = $e.Clave; Tipo = $e.Tipo; Kbps = $e.Kbps } }
    try { ConvertTo-Json $lista | Set-Content (Join-Path $Dir 'encoders.json') -Encoding UTF8 } catch {}
}

$notaRadio = New-Object System.Windows.Forms.Label
$notaRadio.Text = 'Transmite tu mezcla por internet, estilo RadioBOSS: agrega los encoders que quieras, cada uno con su servidor. El formato es MP3. Tu voz del lector de pantalla no sale en la transmisión.'
$notaRadio.Left = 12; $notaRadio.Top = 10; $notaRadio.Width = 670; $notaRadio.Height = 60
$grupoRadio.Controls.Add($notaRadio)

$chkProc = New-Object System.Windows.Forms.CheckBox
$chkProc.Text = 'Emitir con procesamiento (la mezcla tal como suena, con eco y efectos)'
$chkProc.AccessibleName = 'Emitir con procesamiento. Marcada: a los encoders va la mezcla tal como suena, con eco y efectos. Sin marcar: va la mezcla limpia, sin eco ni efectos. Espacio para cambiar.'
$chkProc.Left = 12; $chkProc.Top = 72; $chkProc.Width = 670; $chkProc.Height = 30
$chkProc.Checked = [bool]$script:emisionProcesada
$chkProc.Add_CheckedChanged({
    $script:emisionProcesada = $chkProc.Checked
    try { ([int]$script:emisionProcesada).ToString() | Set-Content (Join-Path $Dir 'emision-procesada.txt') -Encoding UTF8 } catch {}
    foreach ($q in $platos) {
        if ($q.Tap) { try { $q.Tap.NoDifundir = (-not $script:emisionProcesada) } catch {} }
        if ($q.TapLimpio) { try { $q.TapLimpio.NoDifundir = [bool]$script:emisionProcesada } catch {} }
    }
    if ($script:emisionProcesada) { EstablecerEstado 'Emisión con procesamiento: a los encoders va la mezcla tal como suena, con eco y efectos.' }
    else { EstablecerEstado 'Emisión sin procesamiento: a los encoders va la mezcla limpia, sin eco ni efectos. Por los altavoces se sigue oyendo igual.' }
})
$grupoRadio.Controls.Add($chkProc)

$listaEnc = New-Object System.Windows.Forms.ListBox
$listaEnc.Left = 12; $listaEnc.Top = 108; $listaEnc.Width = 670; $listaEnc.Height = 160
$listaEnc.AccessibleName = 'Lista de encoders. Con Intro conectas o desconectas el elegido.'
$grupoRadio.Controls.Add($listaEnc)

function RefrescarEncoders {
    $sel = $listaEnc.SelectedIndex
    $listaEnc.Items.Clear()
    foreach ($e in $script:encoders) {
        $estado = 'desconectado'
        if ($e.Obj -ne $null) { $estado = $e.Obj.Estado }
        [void]$listaEnc.Items.Add("$($e.Nombre). $($e.Servidor):$($e.Puerto)$($e.Montaje). $($e.Tipo), MP3 a $($e.Kbps) kilobits. Estado: $estado.")
    }
    if ($sel -ge 0 -and $sel -lt $listaEnc.Items.Count) { $listaEnc.SelectedIndex = $sel }
}

function ConectarEncoder($e) {
    if (-not $ayudaCargada) { EstablecerEstado 'Los encoders de radio piden la versión completa del programa.'; return }
    if ($e.Obj -ne $null) { try { $e.Obj.Parar() } catch {}; $e.Obj = $null; $e.EstadoAnt = ''; EstablecerEstado "Encoder $($e.Nombre) desconectado."; RefrescarEncoders; return }
    if (-not $difusion) { EstablecerEstado 'La transmisión pide el motor de audio del programa.'; return }
    try {
        $o = New-Object OlMix.Emisora
        $r = $o.Conectar($Dir, $e.Servidor, [int]$e.Puerto, $e.Montaje, $e.Usuario, $e.Clave, $e.Tipo, $e.Nombre, 'Varios', '', [int]$e.Kbps)
        if ($r) { EstablecerEstado "No pude conectar el encoder $($e.Nombre): $r"; return }
        $e.Obj = $o; $e.EstadoAnt = 'conectando'
        EstablecerEstado "Conectando el encoder $($e.Nombre) con $($e.Servidor). Espera el aviso de al aire."
    } catch { EstablecerEstado "No pude conectar el encoder $($e.Nombre) ($($_.Exception.Message))." }
    RefrescarEncoders
}

function EditarEncoder($e) {
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = 'Encoder de radio'
    $dlg.Width = 560; $dlg.Height = 560
    $dlg.StartPosition = 'CenterParent'
    $dlg.AccessibleName = 'Datos del encoder de radio'
    $campos = @(
        @{ T = 'Nombre del encoder'; V = $e.Nombre },
        @{ T = 'Dirección del servidor'; V = $e.Servidor },
        @{ T = 'Puerto'; V = [string]$e.Puerto },
        @{ T = 'Punto de montaje (por ejemplo /stream; en Shoutcast va vacío)'; V = $e.Montaje },
        @{ T = 'Usuario (en Icecast suele ser source)'; V = $e.Usuario },
        @{ T = 'Contraseña (se ve completa, sin asteriscos, para revisarla con el lector de pantalla)'; V = $e.Clave }
    )
    $cajas = @()
    $y = 10
    foreach ($c in $campos) {
        $l = New-Object System.Windows.Forms.Label
        $l.Text = $c.T; $l.Left = 10; $l.Top = $y; $l.Width = 520; $l.Height = 20
        $t = New-Object System.Windows.Forms.TextBox
        $t.Left = 10; $t.Top = ($y + 22); $t.Width = 520; $t.Height = 28
        $t.Text = $c.V
        $t.AccessibleName = $c.T
        $dlg.Controls.Add($l); $dlg.Controls.Add($t)
        $cajas += ,$t
        $y += 56
    }
    $lT = New-Object System.Windows.Forms.Label
    $lT.Text = 'Tipo de servidor'; $lT.Left = 10; $lT.Top = $y; $lT.Width = 520; $lT.Height = 20
    $cbT = New-Object System.Windows.Forms.ComboBox
    $cbT.Left = 10; $cbT.Top = ($y + 22); $cbT.Width = 520; $cbT.Height = 28
    $cbT.DropDownStyle = 'DropDownList'
    $cbT.AccessibleName = 'Tipo de servidor'
    [void]$cbT.Items.Add('Icecast'); [void]$cbT.Items.Add('Shoutcast')
    $cbT.SelectedIndex = 0
    if ($e.Tipo -eq 'Shoutcast') { $cbT.SelectedIndex = 1 }
    $dlg.Controls.Add($lT); $dlg.Controls.Add($cbT)
    $y += 56
    $lK = New-Object System.Windows.Forms.Label
    $lK.Text = 'Calidad del sonido (formato MP3)'; $lK.Left = 10; $lK.Top = $y; $lK.Width = 520; $lK.Height = 20
    $cbK = New-Object System.Windows.Forms.ComboBox
    $cbK.Left = 10; $cbK.Top = ($y + 22); $cbK.Width = 520; $cbK.Height = 28
    $cbK.DropDownStyle = 'DropDownList'
    $cbK.AccessibleName = 'Calidad del sonido en kilobits por segundo, formato MP3'
    foreach ($k in @(96, 128, 192, 320)) { [void]$cbK.Items.Add("$k kilobits por segundo") }
    $cbK.SelectedIndex = 1
    foreach ($kk in @(96, 128, 192, 320)) { if ($e.Kbps -eq $kk) { $cbK.SelectedIndex = @(96, 128, 192, 320).IndexOf($kk) } }
    $dlg.Controls.Add($lK); $dlg.Controls.Add($cbK)
    $y += 62
    $bSi = New-Object System.Windows.Forms.Button
    $bSi.Text = 'Guardar encoder'; $bSi.DialogResult = 'OK'
    $bSi.Left = 10; $bSi.Top = $y; $bSi.Width = 250; $bSi.Height = 36
    $bNo = New-Object System.Windows.Forms.Button
    $bNo.Text = 'Cancelar'; $bNo.DialogResult = 'Cancel'
    $bNo.Left = 280; $bNo.Top = $y; $bNo.Width = 250; $bNo.Height = 36
    $dlg.Controls.Add($bSi); $dlg.Controls.Add($bNo)
    $dlg.AcceptButton = $bSi; $dlg.CancelButton = $bNo
    if ($dlg.ShowDialog() -ne 'OK') { return $false }
    if ([string]::IsNullOrWhiteSpace($cajas[0].Text) -or [string]::IsNullOrWhiteSpace($cajas[1].Text)) { EstablecerEstado 'El encoder necesita al menos el nombre y la dirección del servidor.'; return $false }
    $puerto = 8000
    try { $puerto = [int]$cajas[2].Text } catch {}
    $e.Nombre = $cajas[0].Text.Trim()
    $e.Servidor = $cajas[1].Text.Trim()
    $e.Puerto = $puerto
    $montaje = $cajas[3].Text.Trim()
    if ($montaje -and -not $montaje.StartsWith('/')) { $montaje = '/' + $montaje }
    $e.Montaje = $montaje
    $e.Usuario = $cajas[4].Text.Trim()
    $e.Clave = $cajas[5].Text
    $e.Tipo = $cbT.Text
    $e.Kbps = @(96, 128, 192, 320)[$cbK.SelectedIndex]
    return $true
}

function NuevoBotonRadio($texto, $accNombre, $top, $accion) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $texto; $b.AccessibleName = $accNombre
    $b.Left = 12; $b.Top = $top; $b.Width = 670; $b.Height = 36
    $b.Add_Click($accion)
    $grupoRadio.Controls.Add($b)
    return $b
}
NuevoBotonRadio 'Agregar encoder' 'Agregar un encoder de radio nuevo' 272 {
    $e = @{ Nombre = ''; Servidor = ''; Puerto = 8000; Montaje = '/stream'; Usuario = 'source'; Clave = ''; Tipo = 'Icecast'; Kbps = 128; Obj = $null; EstadoAnt = '' }
    if (EditarEncoder $e) { [void]$script:encoders.Add($e); GuardarEncoders; RefrescarEncoders; EstablecerEstado "Encoder $($e.Nombre) agregado. Con Intro en la lista lo conectas." }
} | Out-Null
NuevoBotonRadio 'Editar el encoder elegido' 'Editar los datos del encoder elegido en la lista' 314 {
    $i = $listaEnc.SelectedIndex
    if ($i -lt 0) { EstablecerEstado 'Elige un encoder de la lista primero.'; return }
    $e = $script:encoders[$i]
    if ($e.Obj -ne $null) { EstablecerEstado 'Desconecta el encoder antes de editarlo.'; return }
    if (EditarEncoder $e) { GuardarEncoders; RefrescarEncoders; EstablecerEstado "Encoder $($e.Nombre) guardado." }
} | Out-Null
NuevoBotonRadio 'Quitar el encoder elegido' 'Quitar el encoder elegido de la lista' 356 {
    $i = $listaEnc.SelectedIndex
    if ($i -lt 0) { EstablecerEstado 'Elige un encoder de la lista primero.'; return }
    $e = $script:encoders[$i]
    if ($e.Obj -ne $null) { try { $e.Obj.Parar() } catch {} }
    $script:encoders.RemoveAt($i)
    GuardarEncoders; RefrescarEncoders
    EstablecerEstado "Encoder $($e.Nombre) quitado."
} | Out-Null
NuevoBotonRadio 'Conectar o desconectar el encoder elegido' 'Conectar o desconectar el encoder elegido. También vale Intro sobre la lista.' 398 {
    $i = $listaEnc.SelectedIndex
    if ($i -lt 0) { EstablecerEstado 'Elige un encoder de la lista primero.'; return }
    ConectarEncoder $script:encoders[$i]
} | Out-Null
NuevoBotonRadio 'Conectar todos los encoders' 'Conectar todos los encoders a la vez' 440 {
    foreach ($e in $script:encoders) { if ($e.Obj -eq $null) { ConectarEncoder $e } }
} | Out-Null

$listaEnc.Add_KeyDown({
    param($s, $e)
    if ($e.KeyCode -eq 'Return') {
        $e.SuppressKeyPress = $true
        $i = $listaEnc.SelectedIndex
        if ($i -ge 0) { ConectarEncoder $script:encoders[$i] }
    }
})

$timerRadio = New-Object System.Windows.Forms.Timer
$timerRadio.Interval = 1000
$timerRadio.Add_Tick({
    $cambio = $false
    foreach ($e in $script:encoders) {
        if ($e.Obj -eq $null) { continue }
        $est = ''
        try { $est = [string]$e.Obj.Estado } catch { continue }
        if ($est -eq $e.EstadoAnt) { continue }
        $e.EstadoAnt = $est
        $cambio = $true
        if ($est -eq 'al aire') { EstablecerEstado "Encoder $($e.Nombre) al aire. Ya estás transmitiendo por internet." }
        elseif ($est -eq 'se cayo') { EstablecerEstado "El encoder $($e.Nombre) se cayó. Reconectando solo, espera." }
        elseif ($est -eq 'falta') { EstablecerEstado "El encoder $($e.Nombre) no puede transmitir: falta el codificador de MP3. Reinstala el programa." }
        elseif ($est -eq 'error') { EstablecerEstado "Error en el encoder $($e.Nombre). Revisa sus datos." }
    }
    if ($cambio) { RefrescarEncoders }
})
$timerRadio.Start()
$panel.Controls.Add($grupoRadio)

# ================= Sección Controladora de la configuración: conectar una controladora MIDI de DJ y asignar sus botones =================
$grupoMidi = New-Object System.Windows.Forms.GroupBox
$grupoMidi.Text = 'Controladora MIDI de DJ'
$grupoMidi.Width = 700; $grupoMidi.Height = 560
$grupoMidi.AccessibleName = 'Controladora MIDI de DJ'

$script:midiOn = $false
$script:midiAprender = ''
$script:midiMapa = @{}
try {
    foreach ($ln in (Get-Content (Join-Path $Dir 'midi-mapa.txt') -Encoding UTF8)) {
        $partes = $ln -split '\|'
        if ($partes.Count -eq 4) { $script:midiMapa[($partes[1] + $partes[2] + ':' + $partes[3])] = $partes[0] }
    }
} catch {}

$script:midiAcciones = @(
    @{ Id = 'play1'; Nombre = 'Reproducir o pausar el plato 1'; Tipo = 'boton' },
    @{ Id = 'play2'; Nombre = 'Reproducir o pausar el plato 2'; Tipo = 'boton' },
    @{ Id = 'play3'; Nombre = 'Reproducir o pausar el plato 3'; Tipo = 'boton' },
    @{ Id = 'play4'; Nombre = 'Reproducir o pausar el plato 4'; Tipo = 'boton' },
    @{ Id = 'play5'; Nombre = 'Reproducir o pausar el plato 5'; Tipo = 'boton' },
    @{ Id = 'play6'; Nombre = 'Reproducir o pausar el plato 6'; Tipo = 'boton' },
    @{ Id = 'play7'; Nombre = 'Reproducir o pausar el plato 7'; Tipo = 'boton' },
    @{ Id = 'play8'; Nombre = 'Reproducir o pausar el plato 8'; Tipo = 'boton' },
    @{ Id = 'play9'; Nombre = 'Reproducir o pausar el plato 9'; Tipo = 'boton' },
    @{ Id = 'play10'; Nombre = 'Reproducir o pausar el plato 10'; Tipo = 'boton' },
    @{ Id = 'fundir1'; Nombre = 'Fundido hacia el plato 1'; Tipo = 'boton' },
    @{ Id = 'fundir2'; Nombre = 'Fundido hacia el plato 2'; Tipo = 'boton' },
    @{ Id = 'fundir3'; Nombre = 'Fundido hacia el plato 3'; Tipo = 'boton' },
    @{ Id = 'fundir4'; Nombre = 'Fundido hacia el plato 4'; Tipo = 'boton' },
    @{ Id = 'fundir5'; Nombre = 'Fundido hacia el plato 5'; Tipo = 'boton' },
    @{ Id = 'fundir6'; Nombre = 'Fundido hacia el plato 6'; Tipo = 'boton' },
    @{ Id = 'fundir7'; Nombre = 'Fundido hacia el plato 7'; Tipo = 'boton' },
    @{ Id = 'fundir8'; Nombre = 'Fundido hacia el plato 8'; Tipo = 'boton' },
    @{ Id = 'fundir9'; Nombre = 'Fundido hacia el plato 9'; Tipo = 'boton' },
    @{ Id = 'fundir10'; Nombre = 'Fundido hacia el plato 10'; Tipo = 'boton' },
    @{ Id = 'cue1'; Nombre = 'Preescucha del plato 1 en los audífonos'; Tipo = 'boton' },
    @{ Id = 'cue2'; Nombre = 'Preescucha del plato 2 en los audífonos'; Tipo = 'boton' },
    @{ Id = 'cue3'; Nombre = 'Preescucha del plato 3 en los audífonos'; Tipo = 'boton' },
    @{ Id = 'cue4'; Nombre = 'Preescucha del plato 4 en los audífonos'; Tipo = 'boton' },
    @{ Id = 'cue5'; Nombre = 'Preescucha del plato 5 en los audífonos'; Tipo = 'boton' },
    @{ Id = 'cue6'; Nombre = 'Preescucha del plato 6 en los audífonos'; Tipo = 'boton' },
    @{ Id = 'cue7'; Nombre = 'Preescucha del plato 7 en los audífonos'; Tipo = 'boton' },
    @{ Id = 'cue8'; Nombre = 'Preescucha del plato 8 en los audífonos'; Tipo = 'boton' },
    @{ Id = 'cue9'; Nombre = 'Preescucha del plato 9 en los audífonos'; Tipo = 'boton' },
    @{ Id = 'cue10'; Nombre = 'Preescucha del plato 10 en los audífonos'; Tipo = 'boton' },
    @{ Id = 'mezcla'; Nombre = 'Mezcla manual al siguiente plato'; Tipo = 'boton' },
    @{ Id = 'automix'; Nombre = 'Encender o apagar el automix'; Tipo = 'boton' },
    @{ Id = 'mic'; Nombre = 'Encender o apagar el micrófono'; Tipo = 'boton' },
    @{ Id = 'grabar'; Nombre = 'Empezar o parar la grabación'; Tipo = 'boton' },
    @{ Id = 'ecovoz'; Nombre = 'Eco de la voz'; Tipo = 'boton' },
    @{ Id = 'ecocanciones'; Nombre = 'Eco de las canciones'; Tipo = 'boton' },
    @{ Id = 'pad1'; Nombre = 'Pad de ritmo 1'; Tipo = 'boton' },
    @{ Id = 'pad2'; Nombre = 'Pad de ritmo 2'; Tipo = 'boton' },
    @{ Id = 'pad3'; Nombre = 'Pad de ritmo 3'; Tipo = 'boton' },
    @{ Id = 'pad4'; Nombre = 'Pad de ritmo 4'; Tipo = 'boton' },
    @{ Id = 'pad5'; Nombre = 'Pad de ritmo 5'; Tipo = 'boton' },
    @{ Id = 'pad6'; Nombre = 'Pad de ritmo 6'; Tipo = 'boton' },
    @{ Id = 'pad7'; Nombre = 'Pad de ritmo 7'; Tipo = 'boton' },
    @{ Id = 'pad8'; Nombre = 'Pad de ritmo 8'; Tipo = 'boton' },
    @{ Id = 'pad9'; Nombre = 'Pad de ritmo 9'; Tipo = 'boton' },
    @{ Id = 'pad10'; Nombre = 'Pad de ritmo 10'; Tipo = 'boton' },
    @{ Id = 'sample1'; Nombre = 'Sample 1 del banco actual'; Tipo = 'boton' },
    @{ Id = 'sample2'; Nombre = 'Sample 2 del banco actual'; Tipo = 'boton' },
    @{ Id = 'sample3'; Nombre = 'Sample 3 del banco actual'; Tipo = 'boton' },
    @{ Id = 'sample4'; Nombre = 'Sample 4 del banco actual'; Tipo = 'boton' },
    @{ Id = 'master'; Nombre = 'Volumen maestro (perilla)'; Tipo = 'valor' },
    @{ Id = 'volmic'; Nombre = 'Volumen del micrófono (perilla)'; Tipo = 'valor' },
    @{ Id = 'volplato1'; Nombre = 'Volumen del plato 1 (perilla)'; Tipo = 'valor' },
    @{ Id = 'volplato2'; Nombre = 'Volumen del plato 2 (perilla)'; Tipo = 'valor' },
    @{ Id = 'volplato3'; Nombre = 'Volumen del plato 3 (perilla)'; Tipo = 'valor' },
    @{ Id = 'volplato4'; Nombre = 'Volumen del plato 4 (perilla)'; Tipo = 'valor' },
    @{ Id = 'volplato5'; Nombre = 'Volumen del plato 5 (perilla)'; Tipo = 'valor' },
    @{ Id = 'volplato6'; Nombre = 'Volumen del plato 6 (perilla)'; Tipo = 'valor' },
    @{ Id = 'volplato7'; Nombre = 'Volumen del plato 7 (perilla)'; Tipo = 'valor' },
    @{ Id = 'volplato8'; Nombre = 'Volumen del plato 8 (perilla)'; Tipo = 'valor' },
    @{ Id = 'volplato9'; Nombre = 'Volumen del plato 9 (perilla)'; Tipo = 'valor' },
    @{ Id = 'volplato10'; Nombre = 'Volumen del plato 10 (perilla)'; Tipo = 'valor' },
    @{ Id = 'cuedj1'; Nombre = 'Cue de DJ del plato 1, mantén para escuchar y suelta para volver'; Tipo = 'boton' },
    @{ Id = 'cuedj2'; Nombre = 'Cue de DJ del plato 2, mantén para escuchar y suelta para volver'; Tipo = 'boton' },
    @{ Id = 'cuedj3'; Nombre = 'Cue de DJ del plato 3, mantén para escuchar y suelta para volver'; Tipo = 'boton' },
    @{ Id = 'cuedj4'; Nombre = 'Cue de DJ del plato 4, mantén para escuchar y suelta para volver'; Tipo = 'boton' },
    @{ Id = 'cuedj5'; Nombre = 'Cue de DJ del plato 5, mantén para escuchar y suelta para volver'; Tipo = 'boton' },
    @{ Id = 'cuedj6'; Nombre = 'Cue de DJ del plato 6, mantén para escuchar y suelta para volver'; Tipo = 'boton' },
    @{ Id = 'cuedj7'; Nombre = 'Cue de DJ del plato 7, mantén para escuchar y suelta para volver'; Tipo = 'boton' },
    @{ Id = 'cuedj8'; Nombre = 'Cue de DJ del plato 8, mantén para escuchar y suelta para volver'; Tipo = 'boton' },
    @{ Id = 'cuedj9'; Nombre = 'Cue de DJ del plato 9, mantén para escuchar y suelta para volver'; Tipo = 'boton' },
    @{ Id = 'cuedj10'; Nombre = 'Cue de DJ del plato 10, mantén para escuchar y suelta para volver'; Tipo = 'boton' },
    @{ Id = 'eqgraves1'; Nombre = 'Graves del plato 1 (perilla)'; Tipo = 'valor' },
    @{ Id = 'eqgraves2'; Nombre = 'Graves del plato 2 (perilla)'; Tipo = 'valor' },
    @{ Id = 'eqmedios1'; Nombre = 'Medios del plato 1 (perilla)'; Tipo = 'valor' },
    @{ Id = 'eqmedios2'; Nombre = 'Medios del plato 2 (perilla)'; Tipo = 'valor' },
    @{ Id = 'eqagudos1'; Nombre = 'Agudos del plato 1 (perilla)'; Tipo = 'valor' },
    @{ Id = 'eqagudos2'; Nombre = 'Agudos del plato 2 (perilla)'; Tipo = 'valor' }
)

function GuardarMidi {
    $lineas = @()
    foreach ($k in $script:midiMapa.Keys) {
        $tipo = $k.Substring(0, 1)
        $resto = $k.Substring(1) -split ':'
        $lineas += ($script:midiMapa[$k] + '|' + $tipo + '|' + $resto[0] + '|' + $resto[1])
    }
    try { $lineas | Set-Content (Join-Path $Dir 'midi-mapa.txt') -Encoding UTF8 } catch {}
}

function EjecutarAccionMidi($acc, $valor) {
    try {
        if ($acc -match '^play(\d{1,2})$') { $platos[[int]$Matches[1] - 1].BotonPlay.PerformClick(); return }
        if ($acc -match '^fundir(\d{1,2})$') { FundirHacia $platos[[int]$Matches[1] - 1]; return }
        if ($acc -match '^cue(\d{1,2})$') { AlternarCue $platos[[int]$Matches[1] - 1]; return }
        if ($acc -match '^cuedj(\d{1,2})_off$') { TerminarEscuchaCue $platos[[int]$Matches[1] - 1]; return }
        if ($acc -match '^cuedj(\d{1,2})$') {
            $pl = $platos[[int]$Matches[1] - 1]
            if ($pl.Sonando -and -not $pl.CueEscuchando) {
                PausarPlato $pl
                $pl.Sonando = $false
                $pl.BotonPlay.Text = "Reproducir plato $($pl.Num)"
                if ($pl.Cue -ne $null) { IrAPosicion $pl ([double]$pl.Cue) }
            } else { EmpezarEscuchaCue $pl }
            return
        }
        if ($acc -match '^eq(graves|medios|agudos)(\d{1,2})$') {
            $db = [int][Math]::Round($valor / 127.0 * 24 - 12)
            PonerEq $platos[[int]$Matches[2] - 1] $Matches[1] $db
            return
        }
        if ($acc -match '^pad(\d+)$') { TocarItem ([int]$Matches[1] - 1); return }
        if ($acc -match '^sample(\d)$') { TocarSample ([int]$Matches[1] - 1); return }
        if ($acc -match '^volplato(\d{1,2})$') { $pl = $platos[[int]$Matches[1] - 1]; $v = [int]($valor / 127.0 * 100); try { if ($v -gt $pl.Barra.Maximum) { $v = $pl.Barra.Maximum }; if ($v -lt $pl.Barra.Minimum) { $v = $pl.Barra.Minimum }; $pl.Barra.Value = $v } catch {}; return }
        switch ($acc) {
            'mezcla' { MezclaManual }
            'automix' {
                $script:automix = -not $script:automix
                if ($script:automix) { EstablecerEstado 'Automix encendido.' } else { EstablecerEstado 'Automix apagado.' }
            }
            'mic' { AlternarMic }
            'grabar' { $bGrabar.PerformClick() }
            'ecovoz' { $bEco.PerformClick() }
            'ecocanciones' { $bEcoM.PerformClick() }
            'master' { PonerMaster ([int]($valor / 127.0 * 100)) }
            'volmic' { PonerVolMic ([int]($valor / 127.0 * 100)) }
        }
    } catch {}
}

# Perfiles de fábrica de controladoras, con los números MIDI documentados públicamente de cada modelo.
# Ninguna controladora está aquí para probarla: todos los perfiles van marcados como sin probar en el aparato real.
$script:midiPerfiles = @(
    @{ Nombre = 'Pioneer DDJ (400, FLX4, 200 y SB)'; Coincide = @('ddj'); Lineas = @(
        'play1|N|0|11', 'play2|N|1|11', 'play3|N|2|11', 'play4|N|3|11',
        'cuedj1|N|0|12', 'cuedj2|N|1|12', 'cuedj3|N|2|12', 'cuedj4|N|3|12',
        'cue1|N|0|84', 'cue2|N|1|84',
        'volplato1|C|0|19', 'volplato2|C|1|19',
        'eqagudos1|C|0|7', 'eqmedios1|C|0|11', 'eqgraves1|C|0|15',
        'eqagudos2|C|1|7', 'eqmedios2|C|1|11', 'eqgraves2|C|1|15'
    ) },
    @{ Nombre = 'Numark Party Mix y Mixtrack'; Coincide = @('party mix', 'mixtrack'); Lineas = @(
        'play1|N|0|0', 'play2|N|1|0',
        'cuedj1|N|0|1', 'cuedj2|N|1|1',
        'cue1|N|0|27', 'cue2|N|1|27',
        'volplato1|C|0|28', 'volplato2|C|1|28',
        'eqagudos1|C|0|24', 'eqgraves1|C|0|25',
        'eqagudos2|C|1|24', 'eqgraves2|C|1|25',
        'pad1|N|4|20', 'pad2|N|4|21', 'pad3|N|4|22', 'pad4|N|4|23',
        'pad5|N|5|20', 'pad6|N|5|21', 'pad7|N|5|22', 'pad8|N|5|23'
    ) },
    @{ Nombre = 'Hercules DJControl Inpulse (200 y 300)'; Coincide = @('inpulse', 'djcontrol'); Lineas = @(
        'play1|N|1|7', 'play2|N|2|7',
        'cuedj1|N|1|6', 'cuedj2|N|2|6',
        'cue1|N|1|12', 'cue2|N|2|12',
        'volplato1|C|1|0', 'volplato2|C|2|0'
    ) },
    @{ Nombre = 'Denon MC (4000 y familia)'; Coincide = @('mc4000', 'mc 4000', 'mc2000', 'denon'); Lineas = @(
        'play1|N|0|0', 'play2|N|1|0',
        'cuedj1|N|0|1', 'cuedj2|N|1|1',
        'cue1|N|0|27', 'cue2|N|1|27',
        'volplato1|C|0|28', 'volplato2|C|1|28'
    ) },
    @{ Nombre = 'Reloop (Mixage y familia)'; Coincide = @('reloop', 'mixage', 'beatmix', 'ready', 'buddy'); Lineas = @(
        'cuedj1|N|0|11', 'cuedj2|N|0|25',
        'cue1|N|0|14', 'cue2|N|0|28',
        'volplato1|C|0|56', 'volplato2|C|0|62'
    ) }
)

function PerfilParaDispositivo($nombreDev) {
    $nd = $nombreDev.ToLower()
    foreach ($pf in $script:midiPerfiles) {
        foreach ($co in $pf.Coincide) { if ($nd.Contains($co)) { return $pf } }
    }
    return $null
}

function CargarPerfilMidi($pf) {
    $script:midiMapa.Clear()
    foreach ($ln in $pf.Lineas) {
        $partes = $ln -split '\|'
        if ($partes.Count -eq 4) { $script:midiMapa[($partes[1] + $partes[2] + ':' + $partes[3])] = $partes[0] }
    }
    GuardarMidi; RefrescarMidi
    EstablecerEstado ("Perfil de fábrica cargado: " + $pf.Nombre + ". Sin probar en el aparato real; con Aprender puedes cambiar lo que no quede bien.")
}

$notaMidi = New-Object System.Windows.Forms.Label
$notaMidi.Text = 'Conecta tu controladora de DJ por USB, elígela aquí y asigna sus botones y perillas: eliges una acción de la lista, pulsas Aprender y tocas el botón o perilla de la controladora.'
$notaMidi.Left = 12; $notaMidi.Top = 10; $notaMidi.Width = 670; $notaMidi.Height = 56
$grupoMidi.Controls.Add($notaMidi)

$lMidiDev = New-Object System.Windows.Forms.Label
$lMidiDev.Text = 'Controladora MIDI'; $lMidiDev.Left = 12; $lMidiDev.Top = 70; $lMidiDev.Width = 670; $lMidiDev.Height = 20
$cbMidi = New-Object System.Windows.Forms.ComboBox
$cbMidi.Left = 12; $cbMidi.Top = 92; $cbMidi.Width = 670; $cbMidi.Height = 30
$cbMidi.DropDownStyle = 'DropDownList'
$cbMidi.AccessibleName = 'Controladora MIDI. Usa las flechas para elegir.'
[void]$cbMidi.Items.Add('Todas las controladoras (cualquiera que toques)')
if ($ayudaCargada) { try { foreach ($n in [OlMix.MidiEscucha]::Dispositivos()) { [void]$cbMidi.Items.Add($n) } } catch {} }
$cbMidi.SelectedIndex = 0
if ($cbMidi.Items.Count -eq 2) { $cbMidi.SelectedIndex = 1 }
$grupoMidi.Controls.Add($lMidiDev); $grupoMidi.Controls.Add($cbMidi)

$bMidiCon = New-Object System.Windows.Forms.Button
$bMidiCon.Text = 'Conectar la controladora'
$bMidiCon.AccessibleName = 'Conectar la controladora MIDI elegida'
$bMidiCon.Left = 12; $bMidiCon.Top = 130; $bMidiCon.Width = 670; $bMidiCon.Height = 36
$bMidiCon.Add_Click({
    if (-not $ayudaCargada) { EstablecerEstado 'La controladora MIDI pide la versión completa del programa.'; return }
    if ($script:midiOn) {
        try { [OlMix.MidiEscucha]::Cerrar() } catch {}
        $script:midiOn = $false
        $bMidiCon.Text = 'Conectar la controladora'
        EstablecerEstado 'Controladora desconectada.'
        return
    }
    $r = [OlMix.MidiEscucha]::Abrir($cbMidi.SelectedIndex - 1)
    if ($r) { EstablecerEstado "No pude abrir la controladora: $r"; return }
    $script:midiOn = $true
    $bMidiCon.Text = 'Desconectar la controladora'
    $pfAuto = $null
    if ($cbMidi.SelectedIndex -gt 0) { $pfAuto = PerfilParaDispositivo ([string]$cbMidi.SelectedItem) }
    if ($pfAuto -ne $null) {
        if ($script:midiMapa.Count -eq 0) {
            CargarPerfilMidi $pfAuto
        } else {
            EstablecerEstado ("Controladora conectada. Tiene perfil de fábrica (" + $pfAuto.Nombre + ", sin probar en el aparato real): cárgalo con el botón Cargar perfil de fábrica, o sigue con tus asignaciones de Aprender.")
        }
    } else {
        EstablecerEstado 'Controladora conectada. Elige una acción de la lista, pulsa Aprender y toca un botón o perilla de la controladora para asignarlo.'
    }
})
$grupoMidi.Controls.Add($bMidiCon)

$listaMidi = New-Object System.Windows.Forms.ListBox
$listaMidi.Left = 12; $listaMidi.Top = 176; $listaMidi.Width = 670; $listaMidi.Height = 180
$listaMidi.AccessibleName = 'Acciones que puedes asignar a la controladora'
$grupoMidi.Controls.Add($listaMidi)

function RefrescarMidi {
    $sel = $listaMidi.SelectedIndex
    $listaMidi.Items.Clear()
    foreach ($a in $script:midiAcciones) {
        $asig = 'sin asignar'
        foreach ($k in $script:midiMapa.Keys) {
            if ($script:midiMapa[$k] -eq $a.Id) {
                $tipo = 'nota'; if ($k.StartsWith('C')) { $tipo = 'perilla' }
                $resto = $k.Substring(1) -split ':'
                $asig = "$tipo $($resto[1]) en el canal $([int]$resto[0] + 1)"
            }
        }
        [void]$listaMidi.Items.Add("$($a.Nombre). $asig.")
    }
    if ($sel -ge 0 -and $sel -lt $listaMidi.Items.Count) { $listaMidi.SelectedIndex = $sel }
}
RefrescarMidi

$bMidiAprender = New-Object System.Windows.Forms.Button
$bMidiAprender.Text = 'Aprender'
$bMidiAprender.AccessibleName = 'Aprender: asigna a la acción elegida el próximo botón o perilla que toques en la controladora'
$bMidiAprender.Left = 12; $bMidiAprender.Top = 366; $bMidiAprender.Width = 320; $bMidiAprender.Height = 36
$bMidiAprender.Add_Click({
    $i = $listaMidi.SelectedIndex
    if ($i -lt 0) { EstablecerEstado 'Elige una acción de la lista primero.'; return }
    if (-not $script:midiOn) { EstablecerEstado 'Conecta la controladora primero.'; return }
    $script:midiAprender = $script:midiAcciones[$i].Id
    EstablecerEstado "Aprendiendo: toca el botón o perilla de la controladora que quieras para $($script:midiAcciones[$i].Nombre)."
})
$grupoMidi.Controls.Add($bMidiAprender)

$bMidiQuitar = New-Object System.Windows.Forms.Button
$bMidiQuitar.Text = 'Quitar asignación'
$bMidiQuitar.AccessibleName = 'Quitar la asignación de la acción elegida'
$bMidiQuitar.Left = 362; $bMidiQuitar.Top = 366; $bMidiQuitar.Width = 320; $bMidiQuitar.Height = 36
$bMidiPerfil = New-Object System.Windows.Forms.Button
$bMidiPerfil.Text = 'Cargar perfil de fábrica'
$bMidiPerfil.AccessibleName = 'Cargar el perfil de fábrica de la controladora elegida, si tiene. Reemplaza las asignaciones actuales.'
$bMidiPerfil.Left = 12; $bMidiPerfil.Top = 412; $bMidiPerfil.Width = 670; $bMidiPerfil.Height = 36
$bMidiPerfil.Add_Click({
    if ($cbMidi.SelectedIndex -le 0) { EstablecerEstado 'Elige tu controladora en la lista de arriba primero.'; return }
    $pf = PerfilParaDispositivo ([string]$cbMidi.SelectedItem)
    if ($pf -eq $null) { EstablecerEstado 'Esa controladora no tiene perfil de fábrica. Usa Aprender para asignar sus botones y perillas.'; return }
    CargarPerfilMidi $pf
})
$grupoMidi.Controls.Add($bMidiPerfil)
$bMidiQuitar.Add_Click({
    $i = $listaMidi.SelectedIndex
    if ($i -lt 0) { EstablecerEstado 'Elige una acción de la lista primero.'; return }
    $id = $script:midiAcciones[$i].Id
    $quitar = @()
    foreach ($k in $script:midiMapa.Keys) { if ($script:midiMapa[$k] -eq $id) { $quitar += $k } }
    foreach ($k in $quitar) { $script:midiMapa.Remove($k) }
    GuardarMidi; RefrescarMidi
    EstablecerEstado "Asignación quitada de $($script:midiAcciones[$i].Nombre)."
})
$grupoMidi.Controls.Add($bMidiQuitar)

$timerMidi = New-Object System.Windows.Forms.Timer
$timerMidi.Interval = 50
$timerMidi.Add_Tick({
    if (-not $script:midiOn) { return }
    try {
        $m = 0
        while ([OlMix.MidiEscucha]::IntentarSacar([ref]$m)) {
            $st = $m -band 0xF0; $canal = $m -band 0x0F
            $d1 = ($m -shr 8) -band 0xFF; $d2 = ($m -shr 16) -band 0xFF
            if (($st -eq 0x90 -and $d2 -eq 0) -or $st -eq 0x80) {
                $claveOff = 'N' + [string]$canal + ':' + [string]$d1
                if ($script:midiMapa.ContainsKey($claveOff) -and $script:midiMapa[$claveOff] -match '^cuedj\d{1,2}$') {
                    EjecutarAccionMidi ($script:midiMapa[$claveOff] + '_off') 0
                }
                continue
            }
            if ($st -ne 0x90 -and $st -ne 0xB0) { continue }
            $tipo = 'N'; if ($st -eq 0xB0) { $tipo = 'C' }
            $claveM = ($tipo + [string]$canal + ':' + [string]$d1)
            if ($script:midiAprender) {
                $vieja = ''
                foreach ($k in $script:midiMapa.Keys) { if ($script:midiMapa[$k] -eq $script:midiAprender) { $vieja = $k } }
                if ($vieja) { $script:midiMapa.Remove($vieja) }
                $script:midiMapa[$claveM] = $script:midiAprender
                $nombreA = $script:midiAprender
                foreach ($a in $script:midiAcciones) { if ($a.Id -eq $script:midiAprender) { $nombreA = $a.Nombre } }
                $script:midiAprender = ''
                GuardarMidi; RefrescarMidi
                EstablecerEstado "Listo: ese control ahora maneja $nombreA."
                continue
            }
            if ($script:midiMapa.ContainsKey($claveM)) { EjecutarAccionMidi $script:midiMapa[$claveM] $d2 }
        }
    } catch {}
})
$timerMidi.Start()
$panel.Controls.Add($grupoMidi)

# Ventana principal: los platos directo, sin pestañas, recorridos con Tabulador. Todo lo de configuración va en un cuadro aparte que se abre con Control+O y se cierra con Escape.
$dlgConf = New-Object System.Windows.Forms.Form
$dlgConf.Text = 'Configuración'
$dlgConf.AccessibleName = 'Configuración. Tabulador para recorrer las opciones y Escape para cerrar.'
$dlgConf.Width = 780; $dlgConf.Height = 720
$dlgConf.StartPosition = 'CenterParent'
$dlgConf.KeyPreview = $true
$flowConf = New-Object System.Windows.Forms.FlowLayoutPanel
$flowConf.Dock = 'Fill'; $flowConf.FlowDirection = 'TopDown'; $flowConf.WrapContents = $false; $flowConf.AutoScroll = $true; $flowConf.Padding = '10,8,10,10'
$dlgConf.Controls.Add($flowConf)
$dlgConf.Add_KeyDown({ param($s3, $e3) if ($e3.KeyCode -eq 'Escape') { $e3.SuppressKeyPress = $true; $dlgConf.Close() } })
$script:confFoco = $null
$script:confAbierta = $false
$dlgConf.Add_VisibleChanged({
    try {
        if ($dlgConf.Visible -and $script:confFoco -ne $null) {
            $flowConf.ScrollControlIntoView($script:confFoco)
            $destino = $null
            foreach ($ct in $script:confFoco.Controls) { if ($ct.TabStop) { $destino = $ct; break } }
            if ($destino -ne $null) { $destino.Focus() | Out-Null } else { $script:confFoco.Focus() | Out-Null }
            $script:confFoco = $null
        }
    } catch {}
})
function AbrirConfiguracion($grupo) {
    # Si la marca quedó pegada de un error anterior y la ventana no está, se limpia sola.
    if ($script:confAbierta -and -not $dlgConf.Visible) { $script:confAbierta = $false }
    if ($script:confAbierta) { return }
    $script:confAbierta = $true
    $script:confFoco = $grupo
    EstablecerEstado 'Configuración. Tabulador para recorrer las opciones y Escape para cerrar.'
    try {
        [void]$dlgConf.ShowDialog($form)
    } catch {
        EstablecerEstado ('No pude abrir la configuración: ' + $_.Exception.Message)
    } finally {
        $script:confAbierta = $false
    }
    EstablecerEstado 'Configuración cerrada.'
}
$grupoTeclas = New-Object System.Windows.Forms.GroupBox
$grupoTeclas.Text = 'Teclas'
$grupoTeclas.Width = 700; $grupoTeclas.Height = 72
$grupoTeclas.AccessibleName = 'Mapa de teclas'
$cbMapa = New-Object System.Windows.Forms.ComboBox
$cbMapa.DropDownStyle = 'DropDownList'
$cbMapa.Left = 12; $cbMapa.Top = 28; $cbMapa.Width = 660
[void]$cbMapa.Items.Add('Mix de siempre')
[void]$cbMapa.Items.Add('Ana Lucía: A a J cargan en los platos 1 a 10, barra espaciadora es cue, como Virtual DJ')
$cbMapa.AccessibleName = 'Mapa de teclas. Mix de siempre, o Ana Lucía, con las letras A a J para cargar en los platos 1 a 10. La barra espaciadora no cambia.'
$cbMapa.SelectedIndex = $(if ($script:mapaTeclas -eq 'ana') { 1 } else { 0 })
$cbMapa.Add_SelectedIndexChanged({
    if ($cbMapa.SelectedIndex -eq 1) { $script:mapaTeclas = 'ana' } else { $script:mapaTeclas = 'siempre' }
    try { Set-Content -Path $script:rutaMapa -Value $script:mapaTeclas -Encoding UTF8 } catch {}
    if ($script:mapaTeclas -eq 'ana') { EstablecerEstado 'Mapa de Ana Lucía activo. Letras A a J cargan en los platos 1 a 10, la barra espaciadora es el cue y el resto de teclas sigue a Virtual DJ.' } else { EstablecerEstado 'Mapa de siempre activo.' }
})
$grupoTeclas.Controls.Add($cbMapa)
# Orden dentro de la configuración: volúmenes y casillas, Dispositivos, Controladora, Encoders, Samples, Sistema y Grabación
foreach ($c in @($grupoVol, $conf, $grupoDis, $grupoMidi, $grupoRadio, $grupoFx, $grupoTeclas, $gen, $grupoGrab)) {
    if ($c -ne $null) { $flowConf.Controls.Add($c) }
}
$form.Controls.Remove($panel)
$form.Controls.Add($panel)
$panel.SendToBack()
$panel.AccessibleName = 'Platos. Tabulador para pasar de un plato al siguiente.'

# Eco para las canciones
function AlternarEcoMic {
    if (-not $ecoOk) { EstablecerEstado 'El eco del micrófono no está disponible en esta computadora.'; return }
    $script:ecoMic = -not $script:ecoMic
    if ($script:micEco) { try { $script:micEco.Activo = [bool]$script:ecoMic } catch {} }
    if ($script:ecoMic) {
        if ($micActivo) { EstablecerEstado 'Eco del micrófono encendido. Se oye un rebote claro cada tercio de segundo.' }
        else { EstablecerEstado 'Eco del micrófono encendido. Se oirá cuando enciendas el micrófono con la tecla I.' }
    }
    else { EstablecerEstado 'Eco del micrófono apagado.' }
}
function AlternarEcoMusica {
    if (-not $ecoOk) { EstablecerEstado 'El eco de las canciones no está disponible en esta computadora.'; return }
    $script:ecoMusica = -not $script:ecoMusica
    foreach ($q in $platos) {
        if ($q.Eco) { try { $q.Eco.Activo = [bool]$script:ecoMusica } catch {} }
    }
    $sinEco = @($platos | Where-Object { $_.Archivo -and $_.Modo -ne 'naudio' }).Count
    if ($ecoMusica) {
        if ($sinEco -gt 0) { EstablecerEstado 'Eco de las canciones encendido. Algún plato usa un formato sin eco, prueba con MP3 o WAV.' }
        else { EstablecerEstado 'Eco de las canciones encendido. Se oye un rebote claro cada tercio de segundo.' }
    }
    else { EstablecerEstado 'Eco de las canciones apagado.' }
}

# Packs de música libre para mezclar (Creative Commons / dominio público), se descargan desde el programa
$urlPacks = 'https://github.com/OLProducciones/ol-producciones-mix-musica/releases/latest/download/'
$packs = @(
    @{ Nombre = 'Bachata'; Archivo = 'pack-bachata.zip'; Canciones = 1 },
    @{ Nombre = 'Cumbia'; Archivo = 'pack-cumbia.zip'; Canciones = 4 },
    @{ Nombre = 'Electrónica, primera parte'; Archivo = 'pack-electronica-1.zip'; Canciones = 3 },
    @{ Nombre = 'Electrónica, segunda parte'; Archivo = 'pack-electronica-2.zip'; Canciones = 3 },
    @{ Nombre = 'Merengue'; Archivo = 'pack-merengue.zip'; Canciones = 1 },
    @{ Nombre = 'Reguetón, primera parte'; Archivo = 'pack-regueton-1.zip'; Canciones = 3 },
    @{ Nombre = 'Reguetón, segunda parte'; Archivo = 'pack-regueton-2.zip'; Canciones = 3 },
    @{ Nombre = 'Salsa'; Archivo = 'pack-salsa.zip'; Canciones = 3 }
)
$carpetaPacks = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'Ol Producciones Mix\Packs de música'
$script:carpetaMusica = ''
try { $script:carpetaMusica = (Get-Content (Join-Path $Dir 'carpeta-musica.txt') -Raw -Encoding UTF8).Trim() } catch {}
if ($script:carpetaMusica -and -not (Test-Path $script:carpetaMusica)) { $script:carpetaMusica = '' }
if (-not $script:carpetaMusica -and (Test-Path $carpetaPacks)) { $script:carpetaMusica = $carpetaPacks }
$script:descargando = $false
function DescargarPack($pk) {
    if ($script:descargando) { EstablecerEstado 'Ya estoy descargando un pack. Espera a que termine.'; return }
    $script:descargando = $true
    $destino = Join-Path $carpetaPacks ($pk.Nombre -replace ',', ' -')
    $zip = Join-Path ([IO.Path]::GetTempPath()) ('olmix-' + $pk.Archivo)
    EstablecerEstado ("Descargando el pack de " + $pk.Nombre + ". Espera un momento.")
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $script:wcPack = New-Object System.Net.WebClient
        $script:wcPack.Headers.Add('User-Agent', 'OlProduccionesMix')
        $script:pkActual = $pk; $script:pkZip = $zip; $script:pkDestino = $destino
        $script:wcPack.add_DownloadFileCompleted({
            param($s3, $e3)
            $script:descargando = $false
            $p = $script:pkActual
            try {
                if ($e3.Error -or $e3.Cancelled) { throw 'descarga' }
                if (Test-Path $script:pkDestino) { Remove-Item $script:pkDestino -Recurse -Force }
                New-Item -ItemType Directory -Force -Path $script:pkDestino | Out-Null
                Add-Type -AssemblyName System.IO.Compression.FileSystem
                [IO.Compression.ZipFile]::ExtractToDirectory($script:pkZip, $script:pkDestino)
                Remove-Item $script:pkZip -Force -ErrorAction SilentlyContinue
                $script:carpetaMusica = $script:pkDestino
                try { Set-Content -Path (Join-Path $Dir 'carpeta-musica.txt') -Value $script:pkDestino -Encoding UTF8 } catch {}
                $n = @(Get-ChildItem $script:pkDestino -Filter *.mp3).Count
                $txtN = if ($n -eq 1) { '1 canción libre' } else { "$n canciones libres" }
                EstablecerEstado ("Pack " + $p.Nombre + " descargado: " + $txtN + ". Están en la carpeta " + $script:pkDestino + ". Para usarlas, pulsa la barra espaciadora en un plato y elige la canción; la carpeta se abrirá ahí. Los créditos están en el archivo CREDITOS en esa carpeta.")
            } catch {
                EstablecerEstado ("No pude descargar el pack de " + $p.Nombre + ". Revisa la conexión a internet y prueba de nuevo.")
            }
        })
        $script:wcPack.DownloadFileAsync([Uri]($urlPacks + $pk.Archivo), $zip)
    } catch {
        $script:descargando = $false
        EstablecerEstado ("No pude descargar el pack de " + $pk.Nombre + ". Revisa la conexión a internet y prueba de nuevo.")
    }
}
function MostrarPacks {
    $pf = New-Object System.Windows.Forms.Form
    $pf.Text = 'Packs de música para mezclar'; $pf.Width = 620; $pf.Height = 460; $pf.StartPosition = 'CenterScreen'
    $pf.KeyPreview = $true
    $lb2 = New-Object System.Windows.Forms.ListBox
    $lb2.Dock = 'Fill'; $lb2.Font = New-Object System.Drawing.Font('Segoe UI', 14)
    $lb2.AccessibleName = 'Packs de música libre. Usa las flechas arriba y abajo para elegir un género y pulsa Intro para descargarlo. Escape para cerrar.'
    foreach ($pk in $packs) {
        $txt = $pk.Nombre + ', ' + $pk.Canciones + $(if ($pk.Canciones -eq 1) { ' canción' } else { ' canciones' })
        [void]$lb2.Items.Add($txt)
    }
    $lb2.SelectedIndex = 0
    $bd = New-Object System.Windows.Forms.Button; $bd.Text = 'Descargar el pack elegido'; $bd.AccessibleName = 'Descargar el pack elegido'; $bd.Dock = 'Bottom'; $bd.Height = 40
    $bc2 = New-Object System.Windows.Forms.Button; $bc2.Text = 'Cerrar'; $bc2.AccessibleName = 'Cerrar los packs de música'; $bc2.DialogResult = 'OK'; $bc2.Dock = 'Bottom'; $bc2.Height = 40
    $bd.Add_Click({ if ($lb2.SelectedIndex -ge 0) { DescargarPack $packs[$lb2.SelectedIndex]; $pf.Close() } })
    $lb2.Add_KeyDown({ param($s4, $e4) if ($e4.KeyCode -eq 'Return') { $e4.SuppressKeyPress = $true; $bd.PerformClick() } })
    $pf.Controls.Add($lb2); $pf.Controls.Add($bd); $pf.Controls.Add($bc2)
    $pf.CancelButton = $bc2
    $pf.Add_Shown({ $lb2.Focus(); Decir 'Packs de música libre. Elige un género con las flechas y pulsa Intro para descargarlo.' })
    [void]$pf.ShowDialog()
}


# Igualar los BPM de los platos (Control Alt B). El BPM se calcula escuchando la canción, es aproximado.
# Calcula el BPM en un hilo aparte para que la ventana, los platos y los pads sigan respondiendo.
function CalcularBpmFondo($tipo, $archivo) {
    $ps = $null
    try {
        $ps = [powershell]::Create()
        [void]$ps.AddScript({
            param($tipo, $archivo)
            $r = $null
            try {
                $r = New-Object -TypeName $tipo -ArgumentList $archivo
                $sp = [NAudio.Wave.WaveExtensionMethods]::ToSampleProvider($r)
                return [OlMix.Bpm]::Detect($sp)
            } finally { try { if ($r) { $r.Dispose() } } catch {} }
        }).AddArgument($tipo).AddArgument($archivo)
        $ar = $ps.BeginInvoke()
        $t0 = Get-Date
        while (-not $ar.IsCompleted) {
            [System.Windows.Forms.Application]::DoEvents()
            Start-Sleep -Milliseconds 40
            if (((Get-Date) - $t0).TotalSeconds -gt 60) { try { $ps.Stop() } catch {}; throw 'tardó demasiado en analizar' }
        }
        $res = $ps.EndInvoke($ar)
        if ($ps.HadErrors -and $ps.Streams.Error.Count -gt 0) { throw $ps.Streams.Error[0].Exception.Message }
        $v = 0
        foreach ($x in $res) { $v = [double]$x }
        return $v
    } finally { try { if ($ps) { $ps.Dispose() } } catch {} }
}
function ObtenerBpm($pl) {
    if ($pl.BpmArchivo -eq $pl.Archivo -and $pl.Bpm -gt 0) { return $pl.Bpm }
    if ($script:bpmCache.ContainsKey($pl.Archivo) -and [double]$script:bpmCache[$pl.Archivo] -gt 0) {
        $pl.Bpm = [double]$script:bpmCache[$pl.Archivo]; $pl.BpmArchivo = $pl.Archivo
        return $pl.Bpm
    }
    $script:MotivoBpm = ''
    if (-not $velOk) { $script:MotivoBpm = 'el análisis de ritmo no está disponible'; return 0 }
    $ext = [IO.Path]::GetExtension($pl.Archivo).ToLower()
    $b = 0
    # NAudio.Core no trae Mp3FileReader, así que se prueba en orden: WaveFileReader (wav) y MediaFoundationReader (mp3, m4a, etc.)
    $tipos = @('NAudio.Wave.MediaFoundationReader')
    if ($ext -eq '.wav') { $tipos = @('NAudio.Wave.WaveFileReader', 'NAudio.Wave.MediaFoundationReader') }
    foreach ($t in $tipos) {
        $r = $null
        try {
            $b = [double](CalcularBpmFondo $t $pl.Archivo)
            if ($b -le 0) { $script:MotivoBpm = 'no encontré un pulso claro o la canción es muy corta' }
        } catch {
            $b = 0
            $m = $_.Exception.Message
            if ($_.Exception.InnerException) { $m = $_.Exception.InnerException.Message }
            $script:MotivoBpm = "no pude leer el archivo ($m)"
        }
        try { if ($r) { $r.Dispose() } } catch {}
        if ($b -gt 0) { break }
    }
    try { $d = Join-Path $env:TEMP 'OlProduccionesMix-audio.log'; Add-Content -Path $d -Value ("{0} BPM {1}: {2} {3}" -f (Get-Date -Format s), $pl.Archivo, $b, $script:MotivoBpm) } catch {}
    $pl.Bpm = $b; $pl.BpmArchivo = $pl.Archivo
    if ($b -gt 0) { GuardarBpmCache $pl.Archivo $b }
    return $b
}
function IgualarBpm {
    if ($script:bpmOcupado) { EstablecerEstado 'Ya estoy calculando los BPM, espera un momento.'; return }
    $script:bpmOcupado = $true
    try { IgualarBpmInterno }
    catch {
        $m = $_.Exception.Message
        try { Add-Content -Path (Join-Path $env:TEMP 'OlProduccionesMix-audio.log') -Value ("{0} IgualarBpm error: {1}" -f (Get-Date -Format s), $m) } catch {}
        EstablecerEstado "BPM no disponible para esta canción ($m). Los platos y los samples siguen funcionando."
    }
    finally { $script:bpmOcupado = $false }
}
function PonerVelocidad($pl, $v) {
    if ($pl.Modo -eq 'naudio' -and $pl.Vel) {
        if ($pl.MT -ne $null -and $pl.MT.Activo) { try { $pl.MT.Tempo = [single]$v } catch {} }
        else { try { $pl.Vel.Rate = [single]$v } catch {} }
    }
    else { try { $pl.Wmp.settings.rate = [double]$v } catch {} }
}
function LeerVelocidad($pl) {
    if ($pl.Modo -eq 'naudio' -and $pl.Vel) {
        if ($pl.MT -ne $null -and $pl.MT.Activo) { try { return [double]$pl.MT.Tempo } catch { return 1.0 } }
        try { return [double]$pl.Vel.Rate } catch { return 1.0 }
    }
    try { return [double]$pl.Wmp.settings.rate } catch { return 1.0 }
}
function IgualarBpmInterno {
    $con = @($platos | Where-Object { -not [string]::IsNullOrWhiteSpace($_.Archivo) })
    if ($con.Count -lt 2) { EstablecerEstado 'Para igualar los BPM necesito música en al menos dos platos.'; return }
    if (-not $velOk) { EstablecerEstado 'Igualar los BPM no está disponible en esta computadora.'; return }
    $ref = $null
    foreach ($q in $platos) { if ($q.Sonando -and -not [string]::IsNullOrWhiteSpace($q.Archivo)) { $ref = $q; break } }
    if ($ref -eq $null) { $f = PlatoDesdeFoco; if ($f -ne $null -and -not [string]::IsNullOrWhiteSpace($f.Archivo)) { $ref = $f } }
    if ($ref -eq $null) { $ref = $con[0] }
    EstablecerEstado 'Calculando los BPM de los platos. Espera un momento.'
    $bref = ObtenerBpm $ref
    if ($bref -le 0) { EstablecerEstado "BPM no disponible para la canción del plato $($ref.Num): $script:MotivoBpm. Los platos y los samples siguen funcionando."; return }
    PonerVelocidad $ref 1.0
    $msg = "BPM igualados a $([math]::Round($bref)) según el plato $($ref.Num)."
    foreach ($q in $con) {
        if ($q.Num -eq $ref.Num) { continue }
        $b = ObtenerBpm $q
        if ($b -le 0) { $msg += " Plato $($q.Num): BPM no disponible para esta canción ($script:MotivoBpm)."; continue }
        $mejor = $bref / $b
        foreach ($c in @(($bref / $b), ($bref * 2 / $b), ($bref / 2 / $b))) {
            if ([math]::Abs([math]::Log($c)) -lt [math]::Abs([math]::Log($mejor))) { $mejor = $c }
        }
        if ($mejor -lt 0.8 -or $mejor -gt 1.25) { PonerVelocidad $q 1.0; $msg += " Plato $($q.Num): su BPM es $([math]::Round($b)), muy distinto, lo dejo como está."; continue }
        PonerVelocidad $q $mejor
        $msg += " Plato $($q.Num): de $([math]::Round($b)) a $([math]::Round($b * $mejor))."
    }
    $msg += ' El BPM es aproximado. Control Alt Mayúscula B vuelve a la velocidad normal.'
    EstablecerEstado $msg
}
function VelocidadNormal {
    foreach ($q in $platos) { PonerVelocidad $q 1.0 }
    EstablecerEstado 'Velocidad normal en todos los platos.'
}

# Punto y coma: cruza el volumen entre platos (por KeyPress para que valga en cualquier teclado)
$form.Add_KeyPress({
    param($s, $e)
    $c = $form.ActiveControl
    if ($c -is [System.Windows.Forms.TextBox]) { return }
    if ($e.KeyChar -eq ';') { $e.Handled = $true; CruzarPlatos }
})

# Atajos de teclado
# Mapa de teclas elegido en la configuración: 'siempre' (el de siempre) o 'ana' (letras A a J cargan en los platos 1 a 10)
$script:mapaTeclas = 'siempre'
$script:rutaMapa = Join-Path $DirDatos 'mapa-teclas.txt'
try { if ((Get-Content $script:rutaMapa -Raw -ErrorAction Stop).Trim() -eq 'ana') { $script:mapaTeclas = 'ana' } } catch {}
$script:bibUltima = $null
function CargarElegidaEnPlatoLetra($letra) {
    $n = 'ABCDEFGHIJ'.IndexOf($letra) + 1
    if ($n -lt 1 -or $n -gt $platos.Count) { return }
    $pl = $platos[$n - 1]
    if ($script:bibUltima -and (Test-Path $script:bibUltima)) {
        if (CargarArchivoEnPlato $pl $script:bibUltima) { Decir ("Plato $n con " + (NombreCorto $script:bibUltima) + '.') }
    } else {
        CargarEnPlato $pl
    }
}

# Mapa de Ana Lucía: casi los mismos comandos de teclado que Virtual DJ (según su manual oficial), con la barra espaciadora como cue
# y las letras A a J para cargar. Plato izquierdo = plato 1, plato derecho = plato 2.
function PlatoParaCueAna {
    $pl = PlatoDesdeFoco
    if ($pl -eq $null -or [string]::IsNullOrWhiteSpace($pl.Archivo)) {
        $pl = $null
        foreach ($q in $platos) { if ($q.Sonando) { $pl = $q; break } }
        if ($pl -eq $null) { foreach ($q in $platos) { if (-not [string]::IsNullOrWhiteSpace($q.Archivo)) { $pl = $q; break } } }
    }
    return $pl
}
function AjustarPitchAna($pl, $delta) {
    $v = (LeerVelocidad $pl) + $delta
    if ($v -lt 0.5) { $v = 0.5 }; if ($v -gt 2.0) { $v = 2.0 }
    PonerVelocidad $pl $v
    EstablecerEstado ("Plato $($pl.Num), velocidad " + [Math]::Round(($v - 1.0) * 100, 1) + " por ciento.")
}
function ParaAnaPlato($pl) {
    PararPlato $pl
    $pl.Sonando = $false; $pl.FadeActivo = $false
    $pl.BotonPlay.Text = "Reproducir plato $($pl.Num)"
    EstablecerEstado "Plato $($pl.Num) parado."
}
function HotCueAna($pl, $slot) {
    if ([string]::IsNullOrWhiteSpace($pl.Archivo)) { EstablecerEstado "El plato $($pl.Num) no tiene música cargada."; return }
    if ($script:hotCues.ContainsKey($pl.Archivo + '|' + $slot)) { IrAHotCue $pl $slot } else { FijarHotCue $pl $slot }
}
# Devuelve $true si la tecla era del mapa de Ana (ya atendida).
function TeclaMapaAna($e) {
    $kc = [string]$e.KeyCode
    $c0 = $form.ActiveControl
    if ($c0 -is [System.Windows.Forms.TextBox] -or $c0 -is [System.Windows.Forms.ComboBox]) { return $false }
    if (-not $e.Control -and -not $e.Alt -and -not $e.Shift -and $kc -eq 'Space') {
        $pl = PlatoParaCueAna
        if ($pl -eq $null) { EstablecerEstado 'Ningún plato tiene música. Carga con las letras A a J.'; return $true }
        if (-not $pl.CueEscuchando) { EmpezarEscuchaCue $pl }
        return $true
    }
    if ($e.Alt -and -not $e.Control -and -not $e.Shift) {
        $der = $false; $acc = ''
        switch ($kc) {
            'D1' { $acc = 'play' } 'D7' { $acc = 'play'; $der = $true }
            'D2' { $acc = 'cue' } 'D8' { $acc = 'cue'; $der = $true }
            'D3' { $acc = 'stop' } 'D9' { $acc = 'stop'; $der = $true }
            'D4' { $acc = 'lazo' } 'D0' { $acc = 'lazo'; $der = $true }
            'D5' { $acc = 'mitad' } 'OemMinus' { $acc = 'mitad'; $der = $true }
            'D6' { $acc = 'doble' } 'Oemplus' { $acc = 'doble'; $der = $true }
            'Q' { $acc = 'sync' } 'U' { $acc = 'sync'; $der = $true }
            'I' { $acc = 'lento' } 'O' { $acc = 'rapido' }
            'R' { $acc = 'pmenos' } 'T' { $acc = 'pmas' } 'Y' { $acc = 'preset' }
            'P' { $acc = 'pmenos'; $der = $true } 'OemOpenBrackets' { $acc = 'pmas'; $der = $true } 'OemCloseBrackets' { $acc = 'preset'; $der = $true }
        }
        if ($acc -ne '') {
            $pl = $platos[$(if ($der) { 1 } else { 0 })]
            if ($kc -eq 'I' -or $kc -eq 'O') { $pl = $platos[$(if ($kc -eq 'O') { 1 } else { 0 })]; $acc = $(if ($kc -eq 'I') { 'lento' } else { 'rapido' }) }
            switch ($acc) {
                'play' { $pl.BotonPlay.PerformClick() }
                'cue' { if (-not $pl.CueEscuchando) { EmpezarEscuchaCue $pl } }
                'stop' { ParaAnaPlato $pl }
                'lazo' { LazoAutomatico $pl }
                'mitad' { CambiarTamanoLazo $pl 0.5 }
                'doble' { CambiarTamanoLazo $pl 2.0 }
                'sync' {
                    $otro = $platos[$(if ($der) { 0 } else { 1 })]
                    $ant = $script:bpmAuto; $script:bpmAuto = $true
                    try { IgualarBpmNuevo $otro $pl } finally { $script:bpmAuto = $ant }
                }
                'lento' { EmpezarEmpuje $pl 0.96 }
                'rapido' { EmpezarEmpuje $pl 1.04 }
                'pmenos' { AjustarPitchAna $pl -0.002 }
                'pmas' { AjustarPitchAna $pl 0.002 }
                'preset' { PonerVelocidad $pl 1.0; EstablecerEstado "Plato $($pl.Num), velocidad normal." }
            }
            return $true
        }
        $pads = @{ 'A'=@(0,1); 'S'=@(0,2); 'D'=@(0,3); 'F'=@(0,4); 'Z'=@(0,5); 'X'=@(0,6); 'C'=@(0,7); 'V'=@(0,8);
                   'J'=@(1,1); 'K'=@(1,2); 'L'=@(1,3); 'Oem1'=@(1,4); 'M'=@(1,5); 'Oemcomma'=@(1,6); 'OemPeriod'=@(1,7); 'OemQuestion'=@(1,8) }
        if ($pads.ContainsKey($kc)) { HotCueAna $platos[$pads[$kc][0]] $pads[$kc][1]; return $true }
    }
    return $false
}
$form.Add_KeyDown({
    param($s, $e)
    if ($script:mapaTeclas -eq 'ana') {
        $manejada = $false
        try { $manejada = TeclaMapaAna $e } catch { $manejada = $false }
        if ($manejada) { $e.SuppressKeyPress = $true; $e.Handled = $true; return }
    }
    if ($script:mapaTeclas -eq 'ana' -and -not $e.Control -and -not $e.Alt -and -not $e.Shift) {
        $kc = [string]$e.KeyCode
        if ($kc.Length -eq 1 -and 'ABCDEFGHIJ'.Contains($kc)) {
            $c0 = $form.ActiveControl
            if (-not ($c0 -is [System.Windows.Forms.TextBox] -or $c0 -is [System.Windows.Forms.ComboBox])) {
                $e.SuppressKeyPress = $true
                CargarElegidaEnPlatoLetra $kc
                return
            }
        }
    }
    if ($e.Control -and $e.Shift -and $e.KeyCode -eq 'M') {
        $e.SuppressKeyPress = $true
        $script:automix = -not $script:automix
        if ($script:automix) { EstablecerEstado 'Automix encendido. Al terminar cada canción, paso al siguiente plato con un fundido.' }
        else { EstablecerEstado 'Automix apagado.' }
        return
    }
    if ($e.Control -and -not $e.Shift -and -not $e.Alt -and $e.KeyCode -eq 'M') {
        $e.SuppressKeyPress = $true
        MezclaManual
        return
    }
    if ($e.Control -and $e.Alt -and $e.KeyCode -eq 'V') {
        $e.SuppressKeyPress = $true
        AbrirConfigAudio
        return
    }
    if ($e.Control -and $e.Alt -and ($e.KeyCode -eq 'Up' -or $e.KeyCode -eq 'Down')) {
        $e.SuppressKeyPress = $true
        $paso = if ($e.KeyCode -eq 'Up') { 5 } else { -5 }
        if ($e.Shift) { PonerVolMic ($script:volMic + $paso); EstablecerEstado "Volumen del micrófono $script:volMic por ciento." }
        else { PonerMaster ($script:masterVol + $paso); EstablecerEstado "Volumen maestro $script:masterVol por ciento." }
        return
    }
    if ($e.Control -and $e.Alt -and $e.KeyCode -eq 'B') {
        $e.SuppressKeyPress = $true
        if ($e.Shift) { VelocidadNormal } else { IgualarBpm }
        return
    }
    if ($e.Control -and $e.Alt -and -not $e.Shift -and $e.KeyCode -eq 'F') {
        $e.SuppressKeyPress = $true
        AlternarFundidos
        return
    }
    if ($e.Control -and $e.Alt -and -not $e.Shift -and $e.KeyCode -eq 'S') {
        $e.SuppressKeyPress = $true
        AlternarBpmAuto
        return
    }
    if ($e.Control -and -not $e.Shift -and -not $e.Alt) {
        if ($e.KeyCode -eq 'K') {
            $e.SuppressKeyPress = $true
            CambiarPagina
            return
        }
        if ($e.KeyCode -eq 'F1') {
            $e.SuppressKeyPress = $true
            $bEco.PerformClick()
            return
        }
        if ($e.KeyCode -eq 'F2') {
            $e.SuppressKeyPress = $true
            $bEcoM.PerformClick()
            return
        }
        if ($e.KeyCode -eq 'O') {
            $e.SuppressKeyPress = $true
            AbrirConfiguracion $null
            return
        }
        return
    }
    if ($e.Alt -and -not $e.Control) {
        $idxH = -1
        switch ($e.KeyCode) {
            'D1' { $idxH = 1 } 'D2' { $idxH = 2 } 'D3' { $idxH = 3 } 'D4' { $idxH = 4 }
            'D5' { $idxH = 5 } 'D6' { $idxH = 6 } 'D7' { $idxH = 7 } 'D8' { $idxH = 8 }
        }
        if ($idxH -ge 0) {
            $c = $form.ActiveControl
            if ($c -is [System.Windows.Forms.TextBox]) { return }
            $plH = PlatoDesdeFoco
            if ($plH -eq $null) { $plH = $platos[0] }
            $e.SuppressKeyPress = $true
            if ($e.Shift) { FijarHotCue $plH $idxH } else { IrAHotCue $plH $idxH }
            return
        }
        return
    }
    if ($e.Control -and $e.Shift -and -not $e.Alt) {
        $idx2 = -1
        switch ($e.KeyCode) {
            'D1' { $idx2 = 0 } 'D2' { $idx2 = 1 } 'D3' { $idx2 = 2 } 'D4' { $idx2 = 3 } 'D5' { $idx2 = 4 }
            'D6' { $idx2 = 5 } 'D7' { $idx2 = 6 } 'D8' { $idx2 = 7 } 'D9' { $idx2 = 8 } 'D0' { $idx2 = 9 }
        }
        $idxF = -1
        switch ($e.KeyCode) {
            'F1' { $idxF = 4 } 'F2' { $idxF = 5 } 'F3' { $idxF = 6 } 'F4' { $idxF = 7 } 'F5' { $idxF = 8 } 'F6' { $idxF = 9 }
        }
        if ($idxF -ge 0) {
            $e.SuppressKeyPress = $true
            FundirHacia $platos[$idxF]
            return
        }
        if ($idx2 -ge 0) {
            $e.SuppressKeyPress = $true
            $platos[$idx2].BotonPlay.PerformClick()
            return
        }
    }
    if ($e.Shift -and -not $e.Control -and -not $e.Alt) {
        switch ($e.KeyCode) {
            'D2' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                $e.SuppressKeyPress = $true
                AlternarEcoMusica
            }
            'D5' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                $e.SuppressKeyPress = $true
                AlternarEcoMic
            }
        }
        if ($e.SuppressKeyPress) { return }
    }
    if (-not $e.Control -and -not $e.Shift -and -not $e.Alt) {
        switch ($e.KeyCode) {
            'F1' { $e.SuppressKeyPress = $true; FundirHacia $platos[0] }
            'F2' { $e.SuppressKeyPress = $true; FundirHacia $platos[1] }
            'F3' { $e.SuppressKeyPress = $true; FundirHacia $platos[2] }
            'F4' { $e.SuppressKeyPress = $true; FundirHacia $platos[3] }
            'F5' { $e.SuppressKeyPress = $true; TocarSample 0 }
            'F6' { $e.SuppressKeyPress = $true; TocarSample 1 }
            'F7' { $e.SuppressKeyPress = $true; TocarSample 2 }
            'F8' { $e.SuppressKeyPress = $true; TocarSample 3 }
            'F9' { $e.SuppressKeyPress = $true; CambiarBanco }
            'Return' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.Button] -or $c -is [System.Windows.Forms.TextBox] -or $c -is [System.Windows.Forms.ListBox]) { return }
                $pl = PlatoDesdeFoco
                if ($pl -ne $null -and -not [string]::IsNullOrWhiteSpace($pl.Archivo)) {
                    $e.SuppressKeyPress = $true
                    $pl.BotonPlay.PerformClick()
                }
            }
            'D1' { $c = $form.ActiveControl; if ($c -is [System.Windows.Forms.TextBox]) { return }; $e.SuppressKeyPress = $true; TocarItem 0 }
            'D2' { $c = $form.ActiveControl; if ($c -is [System.Windows.Forms.TextBox]) { return }; $e.SuppressKeyPress = $true; TocarItem 1 }
            'D3' { $c = $form.ActiveControl; if ($c -is [System.Windows.Forms.TextBox]) { return }; $e.SuppressKeyPress = $true; TocarItem 2 }
            'D4' { $c = $form.ActiveControl; if ($c -is [System.Windows.Forms.TextBox]) { return }; $e.SuppressKeyPress = $true; TocarItem 3 }
            'D5' { $c = $form.ActiveControl; if ($c -is [System.Windows.Forms.TextBox]) { return }; $e.SuppressKeyPress = $true; TocarItem 4 }
            'D6' { $c = $form.ActiveControl; if ($c -is [System.Windows.Forms.TextBox]) { return }; $e.SuppressKeyPress = $true; TocarItem 5 }
            'D7' { $c = $form.ActiveControl; if ($c -is [System.Windows.Forms.TextBox]) { return }; $e.SuppressKeyPress = $true; TocarItem 6 }
            'D8' { $c = $form.ActiveControl; if ($c -is [System.Windows.Forms.TextBox]) { return }; $e.SuppressKeyPress = $true; TocarItem 7 }
            'D9' { $c = $form.ActiveControl; if ($c -is [System.Windows.Forms.TextBox]) { return }; $e.SuppressKeyPress = $true; TocarItem 8 }
            'D0' { $c = $form.ActiveControl; if ($c -is [System.Windows.Forms.TextBox]) { return }; $e.SuppressKeyPress = $true; TocarItem 9 }
            'S' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                $pl = PlatoDesdeFoco
                if ($pl -eq $null) { return }
                $e.SuppressKeyPress = $true
                DecirCuantoFalta $pl
            }
            'Y' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                if ($e.Shift) { return }
                $e.SuppressKeyPress = $true
                EmpezarHablar
            }
            'J' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                $e.SuppressKeyPress = $true
                TapRitmo (PlatoDesdeFoco)
            }
            'M' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                if ($e.Control) { return }
                $e.SuppressKeyPress = $true
                QueSuena
            }
            'R' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                if (-not $e.Alt) { return }
                $pl = PlatoDesdeFoco
                if ($pl -eq $null) { return }
                $e.SuppressKeyPress = $true
                RepetirUltima $pl
            }
            'U' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                $pl = PlatoDesdeFoco
                if ($pl -eq $null) { return }
                $e.SuppressKeyPress = $true
                AlternarVoz $pl
            }
            'E' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                $pl = PlatoDesdeFoco
                if ($pl -eq $null) { return }
                $e.SuppressKeyPress = $true
                if ($e.Shift) { SaltoTiempos $pl -1 } else { SaltoTiempos $pl 1 }
            }
            'K' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                $pl = PlatoDesdeFoco
                if ($pl -eq $null) { return }
                $e.SuppressKeyPress = $true
                AlternarKeylock $pl
            }
            'T' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                $pl = PlatoDesdeFoco
                if ($pl -eq $null) { return }
                $e.SuppressKeyPress = $true
                AnunciarTono $pl
            }
            'W' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                $e.SuppressKeyPress = $true
                MostrarOnda
            }
            'A' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                $pl = PlatoDesdeFoco
                if ($pl -eq $null) { return }
                $e.SuppressKeyPress = $true
                EmpezarEmpuje $pl 1.04
            }
            'D' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                $pl = PlatoDesdeFoco
                if ($pl -eq $null) { return }
                $e.SuppressKeyPress = $true
                EmpezarEmpuje $pl 0.96
            }
            'V' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                $pl = PlatoDesdeFoco
                if ($pl -eq $null) { return }
                $e.SuppressKeyPress = $true
                AlternarFlanger $pl
            }
            'B' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                $pl = PlatoDesdeFoco
                if ($pl -eq $null) { return }
                $e.SuppressKeyPress = $true
                AlternarReverb $pl
            }
            'N' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                $pl = PlatoDesdeFoco
                if ($pl -eq $null) { return }
                $e.SuppressKeyPress = $true
                EmpezarFreno $pl
            }
            'Z' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                $pl = PlatoDesdeFoco
                if ($pl -eq $null) { return }
                $e.SuppressKeyPress = $true
                if ($e.Shift) { LazoAutomatico $pl } else { MarcarLazoInicio $pl }
            }
            'X' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                $pl = PlatoDesdeFoco
                if ($pl -eq $null) { return }
                $e.SuppressKeyPress = $true
                AlternarLazoFin $pl
            }
            'L' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                $e.SuppressKeyPress = $true
                AbrirBiblioteca
            }
            'P' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                $e.SuppressKeyPress = $true
                MostrarPacks
            }
            'H' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                $e.SuppressKeyPress = $true
                MostrarComandos
            }
            'G' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                $e.SuppressKeyPress = $true
                CambiarFormato
            }
            'F' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                $e.SuppressKeyPress = $true
                AbrirConfiguracion $grupoFx
            }
            'R' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                if ($e.Alt) { return }
                $e.SuppressKeyPress = $true
                $bGrabar.PerformClick()
            }
            'I' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                $e.SuppressKeyPress = $true
                AlternarMic
            }
            'C' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                $e.SuppressKeyPress = $true
                $pl = PlatoDesdeFoco
                if ($pl -ne $null) { AlternarCue $pl } else { EstablecerEstado 'Ponte sobre un plato para su preescucha (tecla C).' }
            }
            'Back' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                $e.SuppressKeyPress = $true
                AjustarTempo -1
            }
            'BrowserBack' {
                $e.SuppressKeyPress = $true
                AjustarTempo -1
            }
            'BrowserForward' {
                $e.SuppressKeyPress = $true
                AjustarTempo 1
            }
            'Q' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                $pl = PlatoDesdeFoco
                if ($pl -eq $null -or [string]::IsNullOrWhiteSpace($pl.Archivo)) {
                    $pl = $null
                    foreach ($q in $platos) { if ($q.Sonando) { $pl = $q; break } }
                    if ($pl -eq $null) { foreach ($q in $platos) { if (-not [string]::IsNullOrWhiteSpace($q.Archivo)) { $pl = $q; break } } }
                }
                $e.SuppressKeyPress = $true
                if ($pl -eq $null) { EstablecerEstado 'Ningún plato tiene música. Primero carga un archivo.'; return }
                if ($pl.CueEscuchando) { return }
                if ($pl.Sonando) {
                    PausarPlato $pl
                    $pl.Sonando = $false
                    $pl.BotonPlay.Text = "Reproducir plato $($pl.Num)"
                    if ($pl.Cue -ne $null) {
                        IrAPosicion $pl ([double]$pl.Cue)
                        EstablecerEstado ("Plato $($pl.Num) en pausa, de vuelta en el cue, segundo " + [Math]::Round([double]$pl.Cue, 2) + ". Mantén la Q para escuchar desde ahí.")
                    } else {
                        FijarCue $pl
                        EstablecerEstado ("Plato $($pl.Num) en pausa. Cue fijado en el segundo " + [Math]::Round([double]$pl.Cue, 2) + ". Mantén la Q para escuchar desde ahí.")
                    }
                } else {
                    EmpezarEscuchaCue $pl
                }
            }
            'Oemcomma' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                $pl = PlatoDesdeFoco
                if ($pl -eq $null) { return }
                $e.SuppressKeyPress = $true
                if ($e.Shift) { CambiarTamanoLazo $pl 0.5 } else { AjustarCue $pl -0.05 }
            }
            'OemPeriod' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.TextBox]) { return }
                $pl = PlatoDesdeFoco
                if ($pl -eq $null) { return }
                $e.SuppressKeyPress = $true
                if ($e.Shift) { CambiarTamanoLazo $pl 2.0 } else { AjustarCue $pl 0.05 }
            }
            'Space' {
                $c = $form.ActiveControl
                if ($c -is [System.Windows.Forms.Button] -or $c -is [System.Windows.Forms.TextBox]) { return }
                $pl = PlatoDesdeFoco
                if ($pl -eq $null) { $pl = $platos[0] }
                $e.SuppressKeyPress = $true
                CargarEnPlato $pl
            }
        }
    }
})

# ================= Biblioteca de música (tecla L): buscador, listas de reproducción e historial =================
# Función propia de Ol Producciones Mix, equivalente a la biblioteca de programas como Virtual DJ, hecha desde cero.
$script:bibIndex = @()
$script:bibRutas = @()
$script:bibListasDir = Join-Path $DirDatos 'Listas'
try { New-Item -ItemType Directory -Force -Path $script:bibListasDir | Out-Null } catch {}
$script:bibHistorial = Join-Path $DirDatos 'historial-musica.txt'

function RegistrarHistorial($ruta) {
    try { Add-Content -Path $script:bibHistorial -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm') + '|' + $ruta) -Encoding UTF8 } catch {}
    if ($script:grabando -and $script:grabSw -and $script:archivoGrab) {
        try {
            $t = $script:grabSw.Elapsed
            $marca = '{0:00}:{1:00}' -f [int]$t.TotalMinutes, $t.Seconds
            Add-Content -Path ($script:archivoGrab + '.canciones.txt') -Value ($marca + '  ' + [IO.Path]::GetFileNameWithoutExtension($ruta)) -Encoding UTF8
        } catch {}
    }
}

function RaicesBiblioteca {
    $raices = @()
    foreach ($r in @($script:carpetaMusica, $carpetaPacks, [Environment]::GetFolderPath('MyMusic'))) {
        if ($r -and (Test-Path $r) -and ($raices -notcontains $r)) { $raices += $r }
    }
    return $raices
}

function RefrescarBiblioteca {
    $archivos = @()
    foreach ($raiz in (RaicesBiblioteca)) {
        try {
            $archivos += @(Get-ChildItem -Path $raiz -Recurse -File -Include *.mp3,*.wav,*.wma,*.m4a,*.aac,*.flac -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
        } catch {}
    }
    $script:bibIndex = @($archivos | Sort-Object { ([IO.Path]::GetFileName($_)).ToLower() })
    return $script:bibIndex.Count
}

function AbrirBiblioteca {
    $pl0 = PlatoDesdeFoco
    if ($pl0 -eq $null) { $pl0 = $platos[0] }
    if ($script:bibIndex.Count -eq 0) { EstablecerEstado 'Leyendo tu biblioteca de música. Espera un momento.'; [void](RefrescarBiblioteca) }

    $d = New-Object System.Windows.Forms.Form
    $d.Text = 'Biblioteca de música de Ol Producciones Mix'
    $d.Width = 780; $d.Height = 600
    $d.StartPosition = 'CenterParent'
    $d.KeyPreview = $true

    $tb = New-Object System.Windows.Forms.TextBox
    $tb.AccessibleName = 'Buscar en la biblioteca. Escribe parte del nombre y la lista se filtra sola.'
    $tb.Left = 12; $tb.Top = 12; $tb.Width = 740
    $d.Controls.Add($tb)

    $lb = New-Object System.Windows.Forms.ListBox
    $lb.AccessibleName = 'Canciones de la biblioteca, en orden alfabético. Con las flechas eliges y con Intro cargas en el plato.'
    $lb.Left = 12; $lb.Top = 46; $lb.Width = 740; $lb.Height = 400
    $lb.HorizontalScrollbar = $true
    $d.Controls.Add($lb)

    $script:bibModo = 'biblioteca'

    $rellena = {
        param($rutas)
        $lb.Items.Clear()
        $script:bibRutas = @()
        foreach ($r in $rutas) {
            if (Test-Path $r) { [void]$lb.Items.Add((NombreCorto $r)); $script:bibRutas += $r }
        }
        if ($lb.Items.Count -gt 0) { $lb.SelectedIndex = 0 }
    }

    $aplicaFiltro = {
        $trozo = $tb.Text.Trim().ToLower()
        if ($script:bibModo -eq 'biblioteca') {
            if ($trozo -eq '') { & $rellena $script:bibIndex }
            else { & $rellena @($script:bibIndex | Where-Object { ([IO.Path]::GetFileName($_)).ToLower().Contains($trozo) }) }
        } else {
            if ($trozo -eq '') { & $rellena $script:bibBase }
            else { & $rellena @($script:bibBase | Where-Object { ([IO.Path]::GetFileName($_)).ToLower().Contains($trozo) }) }
        }
    }
    $script:bibBase = @()
    $tb.Add_TextChanged({ & $aplicaFiltro })

    $cargaElegida = {
        if ($lb.SelectedIndex -lt 0 -or $lb.SelectedIndex -ge $script:bibRutas.Count) { Decir 'No hay ninguna canción elegida.'; return }
        $ruta = $script:bibRutas[$lb.SelectedIndex]
        $d.Close()
        if (CargarArchivoEnPlato $pl0 $ruta) { try { $pl0.BotonPlay.Focus() | Out-Null } catch {} }
    }
    $lb.Add_SelectedIndexChanged({ if ($lb.SelectedIndex -ge 0 -and $lb.SelectedIndex -lt $script:bibRutas.Count) { $script:bibUltima = $script:bibRutas[$lb.SelectedIndex] } })
    $lb.Add_KeyDown({ param($s2, $e2)
        if ($e2.KeyCode -eq 'Return') { $e2.SuppressKeyPress = $true; & $cargaElegida; return }
        $kc2 = [string]$e2.KeyCode
        if ($script:mapaTeclas -eq 'ana' -and -not $e2.Control -and -not $e2.Alt -and -not $e2.Shift -and $kc2.Length -eq 1 -and 'ABCDEFGHIJ'.Contains($kc2) -and $lb.SelectedIndex -ge 0) {
            $e2.SuppressKeyPress = $true
            $script:bibUltima = $script:bibRutas[$lb.SelectedIndex]
            CargarElegidaEnPlatoLetra $kc2
        }
    })

    $bCar = New-Object System.Windows.Forms.Button
    $bCar.Text = "Cargar en el plato $($pl0.Num)"
    $bCar.AccessibleName = "Cargar la canción elegida en el plato $($pl0.Num). También vale Intro sobre la lista."
    $bCar.Left = 12; $bCar.Top = 462; $bCar.Width = 180; $bCar.Height = 36
    $bCar.Add_Click({ & $cargaElegida })
    $d.Controls.Add($bCar)

    $bAgrega = New-Object System.Windows.Forms.Button
    $bAgrega.Text = 'Agregar a una lista'
    $bAgrega.AccessibleName = 'Agregar la canción elegida a una lista de reproducción'
    $bAgrega.Left = 200; $bAgrega.Top = 462; $bAgrega.Width = 180; $bAgrega.Height = 36
    $bAgrega.Add_Click({
        if ($lb.SelectedIndex -lt 0 -or $lb.SelectedIndex -ge $script:bibRutas.Count) { Decir 'Primero elige una canción en la lista.'; return }
        $ruta = $script:bibRutas[$lb.SelectedIndex]
        $pd = New-Object System.Windows.Forms.Form
        $pd.Text = 'Agregar a una lista de reproducción'
        $pd.Width = 480; $pd.Height = 200
        $pd.StartPosition = 'CenterParent'; $pd.KeyPreview = $true
        $pt = New-Object System.Windows.Forms.TextBox
        $pt.AccessibleName = 'Nombre de la lista. Si no existe, se crea nueva.'
        $pt.Left = 12; $pt.Top = 12; $pt.Width = 440
        $pd.Controls.Add($pt)
        $pb = New-Object System.Windows.Forms.Button
        $pb.Text = 'Agregar'
        $pb.AccessibleName = 'Agregar la canción a la lista escrita'
        $pb.Left = 12; $pb.Top = 52; $pb.Width = 216; $pb.Height = 36
        $pb.Add_Click({
            $nom = $pt.Text.Trim()
            if ($nom -eq '') { Decir 'Escribe el nombre de la lista.'; return }
            foreach ($ch in [IO.Path]::GetInvalidFileNameChars()) { $nom = $nom.Replace($ch, ' ') }
            $arch = Join-Path $script:bibListasDir ($nom + '.txt')
            try {
                Add-Content -Path $arch -Value $ruta -Encoding UTF8
                Decir ("Agregada a la lista " + $pt.Text.Trim() + ".")
                $pd.Close()
            } catch { Decir 'No pude guardar la lista.' }
        })
        $pd.Controls.Add($pb)
        $pc = New-Object System.Windows.Forms.Button
        $pc.Text = 'Cancelar'
        $pc.Left = 236; $pc.Top = 52; $pc.Width = 216; $pc.Height = 36
        $pc.Add_Click({ $pd.Close() })
        $pd.Controls.Add($pc)
        $pd.Add_KeyDown({ param($s3, $e3) if ($e3.KeyCode -eq 'Escape') { $e3.SuppressKeyPress = $true; $pd.Close() } })
        $pd.Add_Shown({ $pt.Focus() })
        [void]$pd.ShowDialog($d)
    })
    $d.Controls.Add($bAgrega)

    $bListas = New-Object System.Windows.Forms.Button
    $bListas.Text = 'Listas de reproducción'
    $bListas.AccessibleName = 'Ver las listas de reproducción guardadas y abrir una'
    $bListas.Left = 388; $bListas.Top = 462; $bListas.Width = 180; $bListas.Height = 36
    $bListas.Add_Click({
        $archs = @()
        try { $archs = @(Get-ChildItem -Path $script:bibListasDir -Filter *.txt -File -ErrorAction SilentlyContinue) } catch {}
        if ($archs.Count -eq 0) { Decir 'Todavía no hay listas. Agrega canciones con el botón Agregar a una lista.'; return }
        $ld = New-Object System.Windows.Forms.Form
        $ld.Text = 'Listas de reproducción'
        $ld.Width = 520; $ld.Height = 420
        $ld.StartPosition = 'CenterParent'; $ld.KeyPreview = $true
        $ll = New-Object System.Windows.Forms.ListBox
        $ll.AccessibleName = 'Listas de reproducción guardadas. Con Intro abres la elegida.'
        $ll.Left = 12; $ll.Top = 12; $ll.Width = 480; $ll.Height = 290
        foreach ($a in $archs) { [void]$ll.Items.Add([IO.Path]::GetFileNameWithoutExtension($a.Name)) }
        $ll.SelectedIndex = 0
        $ld.Controls.Add($ll)
        $abre = {
            if ($ll.SelectedIndex -lt 0) { return }
            $arch = Join-Path $script:bibListasDir ($ll.SelectedItem + '.txt')
            try {
                $script:bibBase = @(Get-Content -Path $arch -Encoding UTF8 | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
                $script:bibModo = 'lista'
                & $aplicaFiltro
                $ld.Close()
                Decir ("Lista " + $ll.SelectedItem + " abierta con " + $lb.Items.Count + " canciones. Con Intro cargas la elegida.")
            } catch { Decir 'No pude abrir esa lista.' }
        }
        $ll.Add_KeyDown({ param($s4, $e4) if ($e4.KeyCode -eq 'Return') { $e4.SuppressKeyPress = $true; & $abre } })
        $lbA = New-Object System.Windows.Forms.Button
        $lbA.Text = 'Abrir la lista'
        $lbA.AccessibleName = 'Abrir la lista elegida. También vale Intro sobre ella.'
        $lbA.Left = 12; $lbA.Top = 316; $lbA.Width = 236; $lbA.Height = 36
        $lbA.Add_Click({ & $abre })
        $ld.Controls.Add($lbA)
        $lbC = New-Object System.Windows.Forms.Button
        $lbC.Text = 'Cerrar'
        $lbC.Left = 256; $lbC.Top = 316; $lbC.Width = 236; $lbC.Height = 36
        $lbC.Add_Click({ $ld.Close() })
        $ld.Controls.Add($lbC)
        $ld.Add_KeyDown({ param($s5, $e5) if ($e5.KeyCode -eq 'Escape') { $e5.SuppressKeyPress = $true; $ld.Close() } })
        $ld.Add_Shown({ $ll.Focus() })
        [void]$ld.ShowDialog($d)
    })
    $d.Controls.Add($bListas)

    $bHist = New-Object System.Windows.Forms.Button
    $bHist.Text = 'Historial'
    $bHist.AccessibleName = 'Ver lo que sonó últimamente, de lo más nuevo a lo más viejo'
    $bHist.Left = 576; $bHist.Top = 462; $bHist.Width = 176; $bHist.Height = 36
    $bHist.Add_Click({
        if (-not (Test-Path $script:bibHistorial)) { Decir 'Todavía no hay historial.'; return }
        try {
            $lineas = @(Get-Content -Path $script:bibHistorial -Encoding UTF8 | Where-Object { $_ -match '\|' })
            $rutas = @($lineas | ForEach-Object { ($_ -split '\|', 2)[1] })
            [array]::Reverse($rutas)
            $script:bibBase = @($rutas | Select-Object -First 300)
            $script:bibModo = 'historial'
            & $aplicaFiltro
            Decir ("Historial abierto con " + $lb.Items.Count + " canciones, de lo más nuevo a lo más viejo.")
        } catch { Decir 'No pude abrir el historial.' }
    })
    $d.Controls.Add($bHist)

    $bTodo = New-Object System.Windows.Forms.Button
    $bTodo.Text = 'Toda la biblioteca'
    $bTodo.AccessibleName = 'Volver a ver toda la biblioteca'
    $bTodo.Left = 12; $bTodo.Top = 506; $bTodo.Width = 180; $bTodo.Height = 36
    $bTodo.Add_Click({ $script:bibModo = 'biblioteca'; & $aplicaFiltro; Decir 'Mostrando toda la biblioteca.' })
    $d.Controls.Add($bTodo)

    $bAct = New-Object System.Windows.Forms.Button
    $bAct.Text = 'Actualizar biblioteca'
    $bAct.AccessibleName = 'Volver a leer las carpetas de música por si agregaste canciones nuevas'
    $bAct.Left = 200; $bAct.Top = 506; $bAct.Width = 180; $bAct.Height = 36
    $bAct.Add_Click({ $n = RefrescarBiblioteca; $script:bibModo = 'biblioteca'; & $aplicaFiltro; Decir ("Biblioteca actualizada. " + $n + " canciones.") })
    $d.Controls.Add($bAct)

    $bAm = New-Object System.Windows.Forms.Button
    $bAm.Text = 'Automix con esta lista'
    $bAm.AccessibleName = 'El automix toca sola, una tras otra, las canciones que estás viendo en este momento'
    $bAm.Left = 388; $bAm.Top = 506; $bAm.Width = 180; $bAm.Height = 36
    $bAm.Add_Click({
        if ($script:bibRutas.Count -eq 0) { Decir 'No hay canciones en la vista actual.'; return }
        $script:amLista = @($script:bibRutas)
        $script:amIdx = 0
        Decir ("Lista del automix lista con " + $script:amLista.Count + " canciones. Enciende el automix con Control más Shift más M y las va tocando solas.")
    })
    $d.Controls.Add($bAm)

    $bCer = New-Object System.Windows.Forms.Button
    $bCer.Text = 'Cerrar'
    $bCer.AccessibleName = 'Cerrar la biblioteca. También vale Escape.'
    $bCer.Left = 572; $bCer.Top = 506; $bCer.Width = 180; $bCer.Height = 36
    $bCer.Add_Click({ $d.Close() })
    $d.Controls.Add($bCer)

    $d.Add_KeyDown({ param($s6, $e6) if ($e6.KeyCode -eq 'Escape') { $e6.SuppressKeyPress = $true; $d.Close() } })
    $d.Add_Shown({
        & $aplicaFiltro
        $tb.Focus()
        Decir ("Biblioteca de música con " + $script:bibIndex.Count + " canciones. Escribe para buscar, baja con Tabulador a la lista y con Intro cargas en el plato $($pl0.Num).")
    })
    [void]$d.ShowDialog($form)
}

# ================= Cue de DJ (tecla Q) y hot cues, al estilo de los programas profesionales, hechos a nuestra manera =================
function FijarCue($pl) {
    $pl.Cue = [double](PosicionPlato $pl)
    EstablecerEstado ("Cue del plato $($pl.Num) fijado en el segundo " + [Math]::Round([double]$pl.Cue, 2) + ".")
}

function EmpezarEscuchaCue($pl) {
    if ($pl.Cue -eq $null) { FijarCue $pl }
    else {
        $pos = [double](PosicionPlato $pl)
        if ([Math]::Abs($pos - [double]$pl.Cue) -gt 0.25) { FijarCue $pl }
    }
    IrAPosicion $pl ([double]$pl.Cue)
    ReproducirPlato $pl $false
    $pl.Sonando = $true
    $pl.CueEscuchando = $true
    $pl.BotonPlay.Text = "Pausar plato $($pl.Num)"
    EstablecerEstado ("Escuchando desde el cue del plato $($pl.Num), segundo " + [Math]::Round([double]$pl.Cue, 2) + ". Suelta la Q para volver al cue.")
}

function TerminarEscuchaCue($pl) {
    if (-not $pl.CueEscuchando) { return }
    PausarPlato $pl
    $pl.Sonando = $false
    $pl.CueEscuchando = $false
    if ($pl.Cue -ne $null) { IrAPosicion $pl ([double]$pl.Cue) }
    $pl.BotonPlay.Text = "Reproducir plato $($pl.Num)"
    EstablecerEstado ("Plato $($pl.Num) en pausa, de vuelta en el cue, segundo " + [Math]::Round([double]$pl.Cue, 2) + ". Mantén la Q para escuchar otra vez.")
}

function AjustarCue($pl, $delta) {
    if ([string]::IsNullOrWhiteSpace($pl.Archivo)) { EstablecerEstado "El plato $($pl.Num) no tiene música cargada."; return }
    if ($pl.Sonando) { EstablecerEstado "Pausa el plato $($pl.Num) para ajustar el cue fino."; return }
    $base = $(if ($pl.Cue -ne $null) { [double]$pl.Cue } else { [double](PosicionPlato $pl) })
    $nuevo = [Math]::Max(0, $base + [double]$delta)
    $pl.Cue = $nuevo
    IrAPosicion $pl $nuevo
    EstablecerEstado ("Cue del plato $($pl.Num) en el segundo " + [Math]::Round($nuevo, 2) + ". Con la coma y el punto lo mueves de a poquito hasta dar en el golpe.")
}

# Hot cues: varios puntos de salto por canción, se guardan solos por archivo
$script:hotCues = @{}
$script:hotCuesArch = Join-Path $DirDatos 'hotcues.txt'
$DirSet = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'Ol Producciones Mix'
function # Detección de tono (key): caché por canción en tonos.txt; se calcula en segundo plano
$script:tonos = @{}
$script:tonosArch = Join-Path $DirDatos 'tonos.txt'
$script:niveles = @{}
$script:nivelesArch = Join-Path $DirDatos 'niveles.txt'
$script:bpmCache = @{}
$script:bpmArch = Join-Path $DirDatos 'bpm.txt'
function CargarBpmCache {
    if (Test-Path $script:bpmArch) {
        try {
            foreach ($ln in (Get-Content -Path $script:bpmArch -Encoding UTF8)) {
                $partes = $ln -split '\|', 2
                if ($partes.Count -eq 2) { $script:bpmCache[$partes[0]] = [double]$partes[1] }
            }
        } catch {}
    }
}
function GuardarBpmCache($ruta, $bpm) {
    if ($bpm -le 0) { return }
    $script:bpmCache[$ruta] = $bpm
    try { Add-Content -Path $script:bpmArch -Value ($ruta + '|' + $bpm) -Encoding UTF8 } catch {}
}
function CargarNiveles {
    if (Test-Path $script:nivelesArch) {
        try {
            foreach ($ln in (Get-Content -Path $script:nivelesArch -Encoding UTF8)) {
                $partes = $ln -split '\|', 2
                if ($partes.Count -eq 2) { $script:niveles[$partes[0]] = [double]$partes[1] }
            }
        } catch {}
    }
}
function GuardarNiveles {
    try {
        $lineas = @()
        foreach ($k in $script:niveles.Keys) { $lineas += ($k + '|' + $script:niveles[$k]) }
        Set-Content -Path $script:nivelesArch -Value $lineas -Encoding UTF8
    } catch {}
}
# Volumen automático: todas las canciones suenan parejo (objetivo -14 dB RMS)
function VolumenParejo($pl, $ruta) {
    if (-not $script:niveles.ContainsKey($ruta)) { return }
    $db = $script:niveles[$ruta]
    if ($db -lt -60) { return }
    $ganancia = [Math]::Pow(10, ((-14.0 - $db) / 20.0))
    $v = [int][Math]::Round(80 * $ganancia)
    if ($v -lt 15) { $v = 15 } elseif ($v -gt 100) { $v = 100 }
    $pl.VolObjetivo = $v
    if ($pl.Barra -ne $null) { try { $pl.Barra.Value = $v } catch {} }
    PonerVolumen $pl $v
    if ($v -ne 80) { EstablecerEstado ("Volumen del plato $($pl.Num) ajustado solo a $v de 100, para que esta canción suene pareja con las demás.") }
}
function CargarTonos {
    if (Test-Path $script:tonosArch) {
        try {
            foreach ($ln in (Get-Content -Path $script:tonosArch -Encoding UTF8)) {
                $partes = $ln -split '\|', 2
                if ($partes.Count -eq 2) { $script:tonos[$partes[0]] = $partes[1] }
            }
        } catch {}
    }
}
function GuardarTonos {
    try {
        $lineas = @()
        foreach ($k in $script:tonos.Keys) { $lineas += ($k + '|' + $script:tonos[$k]) }
        Set-Content -Path $script:tonosArch -Value $lineas -Encoding UTF8
    } catch {}
}
function AnalizarTonoAsync($pl, $ruta) {
    if ($script:tonos.ContainsKey($ruta)) { $pl.Tono = $script:tonos[$ruta]; return }
    try {
        [System.Threading.Tasks.Task]::Run([System.Action]{
            $nv = -999.0
            try { $nv = [OlMix.Nivel]::Analizar($ruta) } catch {}
            if ($nv -gt -100) {
                try {
                    $form.Invoke([System.Action]{
                        $script:niveles[$ruta] = $nv
                        GuardarNiveles
                        if ($pl.Archivo -eq $ruta) { VolumenParejo $pl $ruta }
                    }) | Out-Null
                } catch { $script:niveles[$ruta] = $nv }
            }
            $t = ''
            try { $t = [OlMix.Tono]::Analizar($ruta) } catch {}
            if ($t) {
                try {
                    $form.Invoke([System.Action]{
                        $script:tonos[$ruta] = $t
                        GuardarTonos
                        if ($pl.Archivo -eq $ruta) { $pl.Tono = $t }
                    }) | Out-Null
                } catch { $script:tonos[$ruta] = $t }
            }
        }) | Out-Null
    } catch {}
}
function AnunciarTono($pl) {
    if ([string]::IsNullOrWhiteSpace($pl.Archivo)) { EstablecerEstado "El plato $($pl.Num) no tiene música cargada."; return }
    if ([string]::IsNullOrWhiteSpace($pl.Tono)) { EstablecerEstado "Todavía estoy sacando el tono de esta canción; vuelve a pulsar la T en unos segundos."; return }
    $camelot = ''
    $m = [regex]::Match($pl.Tono, '\((\d+[AB])\)')
    if ($m.Success) { $camelot = $m.Groups[1].Value }
    $msg = "La canción del plato $($pl.Num) está en " + $pl.Tono + "."
    if ($camelot) { $msg += " Para mezclarla sin que choque, combina con " + ([OlMix.Tono]::Compatibles($camelot)) + "." }
    EstablecerEstado $msg
}

CargarBpmCache
CargarNiveles
CargarTonos
CargarHotCues {
    if (Test-Path $script:hotCuesArch) {
        try {
            foreach ($ln in (Get-Content -Path $script:hotCuesArch -Encoding UTF8)) {
                $partes = $ln -split '\|', 3
                if ($partes.Count -eq 3) { $script:hotCues[($partes[0] + '|' + $partes[1])] = [double]$partes[2] }
            }
        } catch {}
    }
}
function GuardarHotCues {
    try {
        $lineas = @()
        foreach ($k in $script:hotCues.Keys) { $lineas += ($k + '|' + $script:hotCues[$k]) }
        Set-Content -Path $script:hotCuesArch -Value $lineas -Encoding UTF8
    } catch {}
}
function FijarHotCue($pl, $slot) {
    if ([string]::IsNullOrWhiteSpace($pl.Archivo)) { EstablecerEstado "El plato $($pl.Num) no tiene música cargada."; return }
    $pos = [double](PosicionPlato $pl)
    $script:hotCues[($pl.Archivo + '|' + $slot)] = $pos
    GuardarHotCues
    EstablecerEstado ("Hot cue $slot del plato $($pl.Num) fijado en el segundo " + [Math]::Round($pos, 2) + ". Se guarda solo para esta canción.")
}
function IrAHotCue($pl, $slot) {
    if ([string]::IsNullOrWhiteSpace($pl.Archivo)) { EstablecerEstado "El plato $($pl.Num) no tiene música cargada."; return }
    $clave = $pl.Archivo + '|' + $slot
    if (-not $script:hotCues.ContainsKey($clave)) { EstablecerEstado ("El hot cue $slot de esta canción está vacío. Ponlo con Alt más Shift más $slot."); return }
    IrAPosicion $pl ([double]$script:hotCues[$clave])
    if (-not $pl.Sonando) {
        ReproducirPlato $pl $false
        $pl.Sonando = $true
        $pl.BotonPlay.Text = "Pausar plato $($pl.Num)"
    }
    EstablecerEstado ("Plato $($pl.Num) sonando desde el hot cue $slot, segundo " + [Math]::Round([double]$script:hotCues[$clave], 2) + ".")
}
CargarHotCues

# Soltar la Q termina la escucha del cue y vuelve al punto
$form.Add_KeyUp({
        if ($e.KeyCode -eq 'Y') { TerminarHablar; return }
    param($s, $e)
    if ($e.KeyCode -eq 'Q') {
        foreach ($pl in $platos) { if ($pl.CueEscuchando) { TerminarEscuchaCue $pl } }
    }
    if ($e.KeyCode -eq 'N') {
        $plN = PlatoDesdeFoco
        if ($plN -ne $null) { SoltarFreno $plN }
    }
    if ($e.KeyCode -eq 'A' -or $e.KeyCode -eq 'D') {
        $plE = PlatoDesdeFoco
        if ($plE -ne $null) { SoltarEmpuje $plE }
    }
})

# Mapa de Ana: al soltar la barra espaciadora o Alt+2 / Alt+8 el plato vuelve al cue; al soltar Alt+I / Alt+O vuelve la velocidad
$form.Add_KeyUp({
    param($s, $e)
    if ($script:mapaTeclas -ne 'ana') { return }
    $kc = [string]$e.KeyCode
    if ($kc -eq 'Space' -or $kc -eq 'D2' -or $kc -eq 'D8') {
        foreach ($q in $platos) { if ($q.CueEscuchando) { TerminarEscuchaCue $q } }
        if ($kc -eq 'Space') { $e.Handled = $true }
    }
    if ($kc -eq 'I' -or $kc -eq 'O') {
        $q2 = $platos[$(if ($kc -eq 'O') { 1 } else { 0 })]
        if ($q2.BendBase -ne $null) { SoltarEmpuje $q2 }
    }
})

# ================= Lazos (loops) por plato: Z marca el inicio, X marca el final y enciende, X otra vez apaga =================
function MarcarLazoInicio($pl) {
    if ($pl.Modo -ne 'naudio' -or $pl.Lazo -eq $null) { EstablecerEstado "Los lazos sirven con el motor de audio del programa (MP3, WAV, M4A, AAC, WMA o FLAC) en el plato $($pl.Num)."; return }
    if ([string]::IsNullOrWhiteSpace($pl.Archivo)) { EstablecerEstado "El plato $($pl.Num) no tiene música cargada."; return }
    $pl.LazoInicio = [double](PosicionPlato $pl)
    EstablecerEstado ("Inicio del lazo del plato $($pl.Num) marcado en el segundo " + [Math]::Round($pl.LazoInicio, 2) + ". Pulsa X en el final para encender el lazo.")
}

function AlternarLazoFin($pl) {
    if ($pl.Modo -ne 'naudio' -or $pl.Lazo -eq $null) { EstablecerEstado "Los lazos sirven con el motor de audio del programa (MP3, WAV, M4A, AAC, WMA o FLAC) en el plato $($pl.Num)."; return }
    if ([string]::IsNullOrWhiteSpace($pl.Archivo)) { EstablecerEstado "El plato $($pl.Num) no tiene música cargada."; return }
    if ($pl.Lazo.Activo) {
        $pl.Lazo.Activo = $false
        EstablecerEstado "Lazo del plato $($pl.Num) apagado. La canción sigue normal."
        return
    }
    if ($pl.LazoInicio -eq $null) { EstablecerEstado "Primero marca el inicio del lazo con la Z."; return }
    $fin = [double](PosicionPlato $pl)
    if ($fin -le [double]$pl.LazoInicio + 0.1) { EstablecerEstado 'El final del lazo tiene que ser después del inicio.'; return }
    $wf = $pl.Reader.WaveFormat
    $pl.Lazo.InicioFrames = [long]([double]$pl.LazoInicio * $wf.SampleRate)
    $pl.Lazo.FinFrames = [long]($fin * $wf.SampleRate)
    $pl.Lazo.Sincronizar()
    $pl.Lazo.Activo = $true
    EstablecerEstado ("Lazo del plato $($pl.Num) encendido, del segundo " + [Math]::Round([double]$pl.LazoInicio, 2) + " al " + [Math]::Round($fin, 2) + ": dura " + [Math]::Round($fin - [double]$pl.LazoInicio, 2) + " segundos. X otra vez para apagarlo.")
}

# Mitad o doble del lazo que suena (Shift coma = mitad, Shift punto = doble), estilo Traktor y Serato
function CambiarTamanoLazo($pl, $factor) {
    if ($pl.Modo -ne 'naudio' -or $pl.Lazo -eq $null -or -not $pl.Lazo.Activo) { EstablecerEstado "No hay un lazo sonando en el plato $($pl.Num). Enciende uno con Z y X, o con Shift Z."; return }
    $wf = $pl.Reader.WaveFormat
    $ini = [double]$pl.Lazo.InicioFrames / $wf.SampleRate
    $fin = [double]$pl.Lazo.FinFrames / $wf.SampleRate
    $dur = ($fin - $ini) * $factor
    if ($dur -lt 0.1) { EstablecerEstado "El lazo ya está en lo más corto."; return }
    if ($dur -gt 120) { EstablecerEstado "El lazo ya está en lo más largo."; return }
    $nuevoFin = $ini + $dur
    $pl.Lazo.FinFrames = [long]($nuevoFin * $wf.SampleRate)
    $pl.Lazo.Sincronizar()
    if ($factor -lt 1) { EstablecerEstado ("Lazo del plato $($pl.Num) a la mitad: ahora dura " + [Math]::Round($dur, 1) + " segundos.") }
    else { EstablecerEstado ("Lazo del plato $($pl.Num) al doble: ahora dura " + [Math]::Round($dur, 1) + " segundos.") }
}

# Lazo automático por tiempos (Shift Z): 4, 8 o 16 tiempos con el ritmo de la canción, estilo Serato y Virtual DJ
function LazoAutomatico($pl) {
    if ($pl.Modo -ne 'naudio' -or $pl.Lazo -eq $null) { EstablecerEstado "Los lazos sirven con el motor de audio del programa en el plato $($pl.Num)."; return }
    if ([string]::IsNullOrWhiteSpace($pl.Archivo)) { EstablecerEstado "El plato $($pl.Num) no tiene música cargada."; return }
    if ($pl.Bpm -le 0) { EstablecerEstado "No sé el ritmo de esta canción; márcalo con la J siguiendo el golpe y vuelve a intentar."; return }
    if ($pl.Lazo.Activo) {
        $pl.Lazo.Activo = $false
        EstablecerEstado "Lazo automático del plato $($pl.Num) apagado. La canción sigue normal."
        return
    }
    $tiempos = 4
    if ($pl.LazoInicio -ne $null -and $pl.LazoTiempos -gt 0) {
        $tiempos = $pl.LazoTiempos * 2
        if ($tiempos -gt 16) { $tiempos = 4 }
    }
    $dur = $tiempos * 60.0 / [double]$pl.Bpm
    $inicio = [double](PosicionPlato $pl)
    $wf = $pl.Reader.WaveFormat
    $pl.Lazo.InicioFrames = [long]($inicio * $wf.SampleRate)
    $pl.Lazo.FinFrames = [long](($inicio + $dur) * $wf.SampleRate)
    $pl.Lazo.Sincronizar()
    $pl.Lazo.Activo = $true
    $pl.LazoInicio = $inicio
    $pl.LazoTiempos = $tiempos
    EstablecerEstado ("Lazo automático de $tiempos tiempos en el plato $($pl.Num), " + [Math]::Round($dur, 1) + " segundos. Shift Z otra vez lo hace más largo (8, 16) y después lo apaga. X lo apaga directo.")
}

function PonerEq($pl, $banda, $valor) {
    if ($pl.Eq -eq $null) { return }
    try {
        switch ($banda) {
            'graves' { $pl.Eq.GravesDb = [double]$valor }
            'medios' { $pl.Eq.MediosDb = [double]$valor }
            'agudos' { $pl.Eq.AgudosDb = [double]$valor }
            'filtro' { $pl.Eq.Filtro = [double]$valor / 12.0 }
        }
    } catch {}
}

# ================= Banco de efectos por plato: flanger (V), reverb (B) y freno de tornamesa (N) =================
function AlternarFlanger($pl) {
    if ($pl.Flan -eq $null) { EstablecerEstado "El flanger sirve con el motor de audio del programa en el plato $($pl.Num)."; return }
    $pl.Flan.Activo = -not $pl.Flan.Activo
    if ($pl.Flan.Activo) { EstablecerEstado "Flanger encendido en el plato $($pl.Num). Otra vez V para apagarlo." }
    else { EstablecerEstado "Flanger apagado en el plato $($pl.Num)." }
}

function AlternarReverb($pl) {
    if ($pl.Rev -eq $null) { EstablecerEstado "El reverb sirve con el motor de audio del programa en el plato $($pl.Num)."; return }
    $pl.Rev.Activo = -not $pl.Rev.Activo
    if ($pl.Rev.Activo) { EstablecerEstado "Reverb encendido en el plato $($pl.Num). Otra vez B para apagarlo." }
    else { EstablecerEstado "Reverb apagado en el plato $($pl.Num)." }
}

function EmpezarFreno($pl) {
    if ($pl.Modo -ne 'naudio' -or $pl.Vel -eq $null) { EstablecerEstado "El freno sirve con el motor de audio del programa en el plato $($pl.Num)."; return }
    if (-not $pl.Sonando -or $pl.FrenoTimer -ne $null) { return }
    $pl.FrenoBase = LeerVelocidad $pl
    $pl.FrenoFactor = 1.0
    $t = New-Object System.Windows.Forms.Timer
    $t.Interval = 40
    $t.Tag = $pl
    $t.Add_Tick({
        param($s2, $e2)
        $pl2 = $s2.Tag
        $pl2.FrenoFactor = $pl2.FrenoFactor * 0.82
        PonerVelocidad $pl2 ($pl2.FrenoBase * $pl2.FrenoFactor)
        if ($pl2.FrenoFactor -le 0.03) {
            $s2.Stop()
            $pl2.FrenoTimer = $null
            PausarPlato $pl2
            $pl2.Sonando = $false
            $pl2.BotonPlay.Text = "Reproducir plato $($pl2.Num)"
            PonerVelocidad $pl2 $pl2.FrenoBase
            EstablecerEstado "Plato $($pl2.Num) frenado del todo, como tornamesa parada."
        }
    })
    $pl.FrenoTimer = $t
    $t.Start()
    EstablecerEstado "Frenando el plato $($pl.Num), como tornamesa. Suelta la N para que arranque de nuevo."
}

function SoltarFreno($pl) {
    if ($pl.FrenoTimer -eq $null) { return }
    $t = $pl.FrenoTimer
    $pl.FrenoTimer = $null
    $t.Stop()
    $factor0 = $pl.FrenoFactor
    $t2 = New-Object System.Windows.Forms.Timer
    $t2.Interval = 40
    $t2.Tag = @($pl, $factor0)
    $t2.Add_Tick({
        param($s3, $e3)
        $par = $s3.Tag
        $pl3 = $par[0]
        $par[1] = $par[1] * 1.22
        if ($par[1] -ge 1.0) {
            $s3.Stop()
            PonerVelocidad $pl3 $pl3.FrenoBase
            EstablecerEstado "Plato $($pl3.Num) arrancó de nuevo a su velocidad."
        } else {
            PonerVelocidad $pl3 ($pl3.FrenoBase * $par[1])
        }
    })
    $t2.Start()
}

# ================= Empuje fino del plato (pitch bend): mantén A para acelerar poquito, D para frenar poquito =================
function EmpezarEmpuje($pl, $factor) {
    if ($pl.Modo -ne 'naudio' -or $pl.Vel -eq $null) { EstablecerEstado "El empuje fino sirve con el motor de audio del programa en el plato $($pl.Num)."; return }
    if (-not $pl.Sonando -or $pl.BendBase -ne $null) { return }
    $pl.BendBase = LeerVelocidad $pl
    PonerVelocidad $pl ($pl.BendBase * $factor)
    if ($factor -gt 1) { EstablecerEstado "Empujando el plato $($pl.Num) poquito más rápido. Suelta la A para volver." }
    else { EstablecerEstado "Empujando el plato $($pl.Num) poquito más lento. Suelta la D para volver." }
}

function SoltarEmpuje($pl) {
    if ($pl.BendBase -eq $null) { return }
    PonerVelocidad $pl $pl.BendBase
    $pl.BendBase = $null
    EstablecerEstado "Plato $($pl.Num) de vuelta a su velocidad."
}

# Guía para capturar el audio del Mix en OBS (menú Ayuda)
function MostrarGuiaObs {
    $guia = @"
Capturar el audio de Ol Producciones Mix en OBS, paso a paso:

Opción recomendada, captura de audio de la aplicación (Windows 10 2004 o más nuevo):
1. En OBS, en el cuadro Fuentes, pulsa el botón más (+).
2. Elige "Captura de salida de audio de aplicación" (Application Audio Output Capture).
3. En la lista de aplicaciones elige Ol Producciones Mix y pulsa Aceptar.
4. Listo: OBS graba y transmite solo el audio del Mix, sin la voz del lector de pantalla, porque esa voz sale por otro programa.

Opción con cable virtual (sirve en cualquier Windows):
1. Instala un cable de audio virtual (por ejemplo VB-CABLE, gratis).
2. En el Mix, abre la configuración (Control más O), sección Dispositivos, y elige el cable virtual como altavoz del máster; en audífonos deja tus audífonos reales para la preescucha.
3. En OBS agrega una fuente "Dispositivo de captura de entrada de audio" y elige la salida del cable virtual.
4. Para oír tú la mezcla mientras tanto, usa la preescucha (tecla C) en tus audífonos.

Consejo: como la grabación del Mix (tecla R) graba solo el audio del programa, también puedes grabar tu mezcla directo desde el Mix sin OBS.
"@
    $d = New-Object System.Windows.Forms.Form
    $d.Text = 'Capturar el audio del Mix en OBS'
    $d.Width = 760; $d.Height = 560
    $d.StartPosition = 'CenterParent'; $d.KeyPreview = $true
    $tb = New-Object System.Windows.Forms.TextBox
    $tb.Multiline = $true; $tb.ReadOnly = $true; $tb.ScrollBars = 'Vertical'
    $tb.Dock = 'Fill'
    $tb.AccessibleName = 'Guía para capturar el audio del Mix en OBS. Se lee con las flechas.'
    $tb.Text = $guia
    $d.Controls.Add($tb)
    $d.Add_KeyDown({ param($s2, $e2) if ($e2.KeyCode -eq 'Escape') { $e2.SuppressKeyPress = $true; $d.Close() } })
    $d.Add_Shown({ $tb.Focus(); Decir 'Guía para capturar el audio del Mix en OBS. Se lee con las flechas y se cierra con Escape.' })
    [void]$d.ShowDialog($form)
}

# Onda visual de la canción del plato donde estás (tecla W), con equivalente accesible: flechas para moverse y posición hablada
$script:ondaPicos = @{}
function MostrarOnda {
    $pl = PlatoDesdeFoco
    if ($pl -eq $null) { $pl = $platos[0] }
    if ([string]::IsNullOrWhiteSpace($pl.Archivo)) { EstablecerEstado "El plato $($pl.Num) no tiene música cargada."; return }
    $dur = DuracionPlato $pl
    if ($dur -le 0) { EstablecerEstado 'No pude leer la duración de esa canción.'; return }

    $picos = $null
    if ($script:ondaPicos.ContainsKey($pl.Archivo)) { $picos = $script:ondaPicos[$pl.Archivo] }
    else {
        EstablecerEstado "Calculando la onda de " + (NombreCorto $pl.Archivo) + ". Espera un momento."
        try {
            $picos = [OlMix.Picos]::Calcular($pl.Archivo, 400)
            $script:ondaPicos[$pl.Archivo] = $picos
        } catch { EstablecerEstado 'No pude calcular la onda en esta computadora. La posición hablada sigue con las flechas igual.' }
    }

    $d = New-Object System.Windows.Forms.Form
    $d.Text = "Onda del plato $($pl.Num): " + (NombreCorto $pl.Archivo)
    $d.Width = 780; $d.Height = 300
    $d.StartPosition = 'CenterParent'
    $d.KeyPreview = $true

    $pb = New-Object System.Windows.Forms.PictureBox
    $pb.Left = 12; $pb.Top = 12; $pb.Width = 740; $pb.Height = 170
    $pb.AccessibleName = "Onda de la canción del plato $($pl.Num). Con las flechas izquierda y derecha te mueves de a 5 segundos y el lector dice la posición. Escape cierra."
    $pb.TabStop = $true
    $d.Controls.Add($pb)

    $lblP = New-Object System.Windows.Forms.Label
    $lblP.Left = 12; $lblP.Top = 190; $lblP.Width = 740; $lblP.Height = 24
    $lblP.AccessibleName = 'Posición de la canción'
    $d.Controls.Add($lblP)

    $dibuja = {
        $bmp = New-Object System.Drawing.Bitmap(740, 170)
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.Clear([System.Drawing.Color]::White)
        $lapiz = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(40, 40, 120))
        if ($picos -ne $null) {
            $nb = $picos.Count
            for ($i = 0; $i -lt $nb; $i++) {
                $h = [int]($picos[$i] * 150) + 4
                $x = [int]($i * 740.0 / $nb)
                $g.FillRectangle($lapiz, $x, (170 - $h) / 2, 2, $h)
            }
        } else {
            $g.DrawString('Onda no disponible; las flechas mueven la posición igual.', $d.Font, $lapiz, 10, 70)
        }
        $pos2 = PosicionPlato $pl
        if ($dur -gt 0) {
            $xp = [int]($pos2 / $dur * 740)
            $rojo = New-Object System.Drawing.Pen([System.Drawing.Color]::Red, 2)
            $g.DrawLine($rojo, $xp, 0, $xp, 170)
        }
        $g.Dispose()
        $pb.Image = $bmp
        $lblP.Text = "Segundo " + [Math]::Round($pos2) + " de " + [Math]::Round($dur)
    }
    & $dibuja

    $timerOnda = New-Object System.Windows.Forms.Timer
    $timerOnda.Interval = 500
    $timerOnda.Add_Tick({ & $dibuja })
    $timerOnda.Start()
    $d.Add_FormClosed({ $timerOnda.Stop() })

    $d.Add_KeyDown({
        param($s2, $e2)
        if ($e2.KeyCode -eq 'Escape') { $e2.SuppressKeyPress = $true; $d.Close(); return }
        if ($e2.KeyCode -eq 'Right') {
            $e2.SuppressKeyPress = $true
            IrAPosicion $pl ([Math]::Min($dur - 0.5, (PosicionPlato $pl) + 5))
            EstablecerEstado ("Segundo " + [Math]::Round((PosicionPlato $pl)) + " de " + [Math]::Round($dur) + ".")
            & $dibuja
        }
        if ($e2.KeyCode -eq 'Left') {
            $e2.SuppressKeyPress = $true
            IrAPosicion $pl ([Math]::Max(0, (PosicionPlato $pl) - 5))
            EstablecerEstado ("Segundo " + [Math]::Round((PosicionPlato $pl)) + " de " + [Math]::Round($dur) + ".")
            & $dibuja
        }
    })
    $d.Add_Shown({
        $pb.Focus()
        Decir ("Onda del plato $($pl.Num). Dura " + [Math]::Round($dur) + " segundos. Con las flechas te mueves de a 5 segundos por la canción y el lector dice la posición. Escape cierra.")
    })
    [void]$d.ShowDialog($form)
}

# Marcar el ritmo a golpes (tecla J): dale a la J siguiendo el golpe 4 veces o más y el Mix calcula el BPM
$script:golpesTap = @()
function TapRitmo($pl) {
    $ahora = Get-Date
    if ($script:golpesTap.Count -gt 0 -and ($ahora - $script:golpesTap[-1]).TotalSeconds -gt 2.5) { $script:golpesTap = @() }
    $script:golpesTap += $ahora
    $n = $script:golpesTap.Count
    if ($n -lt 4) { EstablecerEstado ("Golpe $n de 4. Sigue dándole a la J siguiendo el ritmo de la música."); return }
    if ($n -gt 8) { $script:golpesTap = $script:golpesTap[-8..-1] }
    $intervalos = @()
    for ($i = 1; $i -lt $script:golpesTap.Count; $i++) { $intervalos += ($script:golpesTap[$i] - $script:golpesTap[$i-1]).TotalSeconds }
    $prom = ($intervalos | Measure-Object -Average).Average
    if ($prom -le 0) { return }
    $bpm = [Math]::Round(60.0 / $prom, 1)
    if ($bpm -lt 60) { $bpm = $bpm * 2 } elseif ($bpm -gt 180) { $bpm = $bpm / 2 }
    $bpm = [Math]::Round($bpm, 1)
    if ($pl -ne $null -and -not [string]::IsNullOrWhiteSpace($pl.Archivo)) {
        $pl.Bpm = $bpm
        GuardarBpmCache $pl.Archivo $bpm
        EstablecerEstado ("Ritmo marcado: $bpm golpes por minuto, ya puesto en el plato $($pl.Num). Si quieres afinar, sigue dándole a la J.")
    } else {
        EstablecerEstado ("Ritmo marcado: $bpm golpes por minuto.")
    }
}

# Vuelve a poner la última canción que sonó (Alt R): la última del historial que no sea la que ya está en el plato
function RepetirUltima($pl) {
    if (-not (Test-Path $script:bibHistorial)) { EstablecerEstado "Todavía no hay historial de lo que sonó."; return }
    try {
        $lineas = Get-Content -Path $script:bibHistorial -Encoding UTF8
        for ($i = $lineas.Count - 1; $i -ge 0; $i--) {
            $partes = $lineas[$i] -split '\|', 2
            if ($partes.Count -eq 2) {
                $ruta = $partes[1]
                if ($ruta -ne $pl.Archivo -and (Test-Path $ruta)) {
                    if (CargarArchivoEnPlato $pl $ruta) { EstablecerEstado ("Plato $($pl.Num) con la que sonó antes: " + (NombreCorto $ruta) + ". Pulsa Intro para soltarla.") }
                    return
                }
            }
        }
        EstablecerEstado "No encontré otra canción en el historial."
    } catch { EstablecerEstado "No pude leer el historial." }
}

# Qué está sonando ahora (tecla M): resumen hablado de los platos que suenan
function QueSuena {
    $partes = @()
    foreach ($q in $platos) {
        if ($q.Sonando -and -not [string]::IsNullOrWhiteSpace($q.Archivo)) {
            $pedazo = "plato $($q.Num): " + (NombreCorto $q.Archivo)
            $dur = DuracionPlato $q
            if ($dur -gt 0) {
                $falta = [Math]::Max(0, $dur - (PosicionPlato $q))
                $pedazo += ", le quedan " + [int][Math]::Floor($falta / 60) + " minutos " + [int][Math]::Round($falta % 60) + " segundos"
            }
            if (-not [string]::IsNullOrWhiteSpace($q.Tono)) { $pedazo += ", en " + $q.Tono }
            $partes += $pedazo
        }
    }
    if ($partes.Count -eq 0) { EstablecerEstado "No suena nada ahora mismo."; return }
    EstablecerEstado ("Ahora suena " + ($partes -join '; y en el ') + ".")
}

# Cuánto falta de la canción (tecla S): tiempo restante y total hablados
function DecirCuantoFalta($pl) {
    if ([string]::IsNullOrWhiteSpace($pl.Archivo)) { EstablecerEstado "El plato $($pl.Num) no tiene música cargada."; return }
    $dur = DuracionPlato $pl
    if ($dur -le 0) { EstablecerEstado "No sé la duración de la canción del plato $($pl.Num)."; return }
    $falta = [Math]::Max(0, $dur - (PosicionPlato $pl))
    $mf = [int][Math]::Floor($falta / 60); $sf = [int][Math]::Round($falta % 60)
    $md = [int][Math]::Floor($dur / 60); $sd = [int][Math]::Round($dur % 60)
    EstablecerEstado ("Al plato $($pl.Num) le quedan $mf minutos y $sf segundos, de $md minutos y $sd segundos en total.")
}

# Modo radio / hablar encima (mantener la tecla Y): la música bajita mientras hablas
$script:hablandoVols = $null
function EmpezarHablar {
    if ($script:hablandoVols -ne $null) { return }
    $script:hablandoVols = @{}
    foreach ($q in $platos) {
        if ($q.Sonando -and -not [string]::IsNullOrWhiteSpace($q.Archivo)) {
            $v = TomarVolumen $q
            $script:hablandoVols[$q.Num] = $v
            PonerVolumen $q ([int]($v * 0.3))
        }
    }
    EstablecerEstado "Habla: la música está bajita mientras mantienes la Y. Suéltala y vuelve a subir."
}
function TerminarHablar {
    if ($script:hablandoVols -eq $null) { return }
    foreach ($q in $platos) {
        if ($script:hablandoVols.ContainsKey($q.Num)) { PonerVolumen $q ([int]$script:hablandoVols[$q.Num]) }
    }
    $script:hablandoVols = $null
    EstablecerEstado "La música volvió a su volumen."
}

# Exportar el historial del set a Documentos (menú Archivo)
function ExportarHistorialSet {
    if (-not (Test-Path $script:bibHistorial)) { EstablecerEstado "Todavía no hay historial de lo que sonó."; return }
    try {
        $hoy = Get-Date -Format 'yyyy-MM-dd'
        $lineas = Get-Content -Path $script:bibHistorial -Encoding UTF8 | Where-Object { $_ -like "$hoy*" }
        if (-not $lineas -or $lineas.Count -eq 0) { EstablecerEstado "Hoy no ha sonado nada todavía."; return }
        if (-not (Test-Path $DirSet)) { New-Item -ItemType Directory -Path $DirSet -Force | Out-Null }
        $destino = Join-Path $DirSet ("historial-set-" + (Get-Date -Format 'yyyyMMdd-HHmm') + ".txt")
        $salida = @("Historial del set del $hoy, Ol Producciones Mix", "")
        foreach ($ln in $lineas) {
            $partes = $ln -split '\|', 2
            if ($partes.Count -eq 2) { $salida += ($partes[0].Substring(11) + "  " + [IO.Path]::GetFileNameWithoutExtension($partes[1])) }
        }
        Set-Content -Path $destino -Value $salida -Encoding UTF8
        EstablecerEstado ("Historial del set guardado en " + $destino + ", con " + $lineas.Count + " canciones.")
    } catch { EstablecerEstado "No se pudo guardar el historial del set." }
}

# Quita la voz en vivo (tecla U): normal, sin voz para karaoke, o solo voz. Tecnología propia, sin complementos.
function AlternarVoz($pl) {
    if ($pl.Modo -ne 'naudio' -or $pl.Voz -eq $null) { EstablecerEstado "Quitar la voz sirve con el motor de audio del programa en el plato $($pl.Num)."; return }
    $m = ($pl.Voz.Modo + 1) % 3
    $pl.Voz.Modo = $m
    if ($m -eq 1) { EstablecerEstado "Plato $($pl.Num) sin voz: modo karaoke. Funciona mejor en canciones con la voz al centro. Pulsa la U otra vez para escuchar solo la voz." }
    elseif ($m -eq 2) { EstablecerEstado "Plato $($pl.Num): solo la voz. Pulsa la U otra vez para volver a la canción completa." }
    else { EstablecerEstado "Plato $($pl.Num): canción completa otra vez." }
}

# Salto de 4 tiempos (tecla E adelante, Shift E atrás): usa el BPM de la canción cargada
function SaltoTiempos($pl, $dir) {
    if ([string]::IsNullOrWhiteSpace($pl.Archivo)) { EstablecerEstado "El plato $($pl.Num) no tiene música cargada."; return }
    if ($pl.Bpm -le 0) { EstablecerEstado "No sé el ritmo de esta canción todavía; no puedo saltar por tiempos. Usa las flechas para moverte."; return }
    $salto = 4 * 60.0 / [double]$pl.Bpm * $dir
    $nueva = [Math]::Max(0, (PosicionPlato $pl) + $salto)
    IrAPosicion $pl $nueva
    $donde = 'adelante'; if ($dir -lt 0) { $donde = 'atrás' }
    EstablecerEstado ("Salté 4 tiempos " + $donde + " en el plato $($pl.Num). Segundo " + [Math]::Round((PosicionPlato $pl)) + ".")
}

# Keylock (master tempo): cambia la velocidad sin cambiar el tono de la canción, tecla K
function AlternarKeylock($pl) {
    if ($pl.Modo -ne 'naudio' -or $pl.MT -eq $null) { EstablecerEstado "El keylock sirve con el motor de audio del programa en el plato $($pl.Num)."; return }
    if ($pl.MT.Activo) {
        $r = [double]$pl.MT.Tempo
        $pl.MT.Activo = $false
        PonerVelocidad $pl $r
        EstablecerEstado "Keylock apagado en el plato $($pl.Num). Si cambias la velocidad, el tono cambia, como tornamesa."
    } else {
        $r = LeerVelocidad $pl
        try { $pl.Vel.Rate = 1.0 } catch {}
        $pl.MT.Tempo = [single]$r
        $pl.MT.Activo = $true
        EstablecerEstado "Keylock encendido en el plato $($pl.Num): cambia la velocidad y la voz no se hace ni ardilla ni monstruo."
    }
}

# Comprobación automática de actualizaciones cada 90 minutos mientras la app está abierta
$timerUso = New-Object System.Windows.Forms.Timer
$timerUso.Interval = 15000
$timerUso.Add_Tick({
    $ocupado = $false
    foreach ($q in $platos) { if ($q.Sonando -and -not $q.Pausado) { $ocupado = $true; break } }
    if (-not $ocupado -and $script:grabando) { $ocupado = $true }
    $marca = Join-Path $env:TEMP 'OlProduccionesMix-en-uso.txt'
    try {
        if ($ocupado) { (Get-Date).ToString('o') | Set-Content -Path $marca -Encoding ASCII }
        elseif (Test-Path $marca) { Remove-Item $marca -Force -ErrorAction SilentlyContinue }
    } catch {}
})
$timerUso.Start()

$timerUpd = New-Object System.Windows.Forms.Timer
$timerUpd.Interval = (Get-Random -Minimum 3600000 -Maximum 5400000)
$timerUpd.Add_Tick({ $timerUpd.Interval = (Get-Random -Minimum 3600000 -Maximum 5400000); Start-Process powershell.exe -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', "`"$($Dir)\Comprobar-Actualizacion.ps1`"" -WindowStyle Hidden })
$timerUpd.Start()

$primero = New-Object System.Windows.Forms.Timer
$primero.Interval = 6000
$primero.Add_Tick({
    $primero.Stop()
    Start-Process powershell.exe -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', "`"$($Dir)\Comprobar-Actualizacion.ps1`"" -WindowStyle Hidden
})
$restoBienvenida = 'Diez platos listos. Pulsa la barra espaciadora para cargar música. Control Alt V abre la configuración del micrófono y del volumen maestro.'
$tBienvenida = New-Object System.Windows.Forms.Timer
$tBienvenida.Interval = 3700
$tBienvenida.Add_Tick({
    $tBienvenida.Stop()
    Decir "O ele Producciones Mix conectado."
})
$tConecta = New-Object System.Windows.Forms.Timer
$tConecta.Interval = 2500
$tConecta.Add_Tick({
    $tConecta.Stop()
    # Sin audio de bienvenida (pedido del jefe, 8 dic 2026): al abrir solo habla el lector de pantalla.
    $vBien = ''
    try { $vBien = (Get-Content (Join-Path $Dir 'version.txt') -Raw).Trim() } catch {}
    Decir "Iniciando O ele Producciones Mix."
    $estado.Text = "Iniciando $Nombre. $restoBienvenida"
    $tBienvenida.Start()
})
$form.Add_Shown({
    EstablecerEstado 'Conectándose a Ol Producciones Mix. Espera un momento.'
    $tConecta.Start()
    $primero.Start()
})

# Barra de menús clásica: se abre con Alt, se recorre con las flechas, Intro elige, Escape cierra; NVDA la lee nativa
$menu = New-Object System.Windows.Forms.MenuStrip
$menu.AccessibleName = 'Menú principal'

$mArc = New-Object System.Windows.Forms.ToolStripMenuItem('&Archivo')
$miBib = New-Object System.Windows.Forms.ToolStripMenuItem('&Biblioteca de música')
$miBib.ShortcutKeyDisplayString = 'L'
$miBib.Add_Click({ AbrirBiblioteca })
[void]$mArc.DropDownItems.Add($miBib)
$miExp = New-Object System.Windows.Forms.ToolStripMenuItem('&Exportar historial del set')
$miExp.Add_Click({ ExportarHistorialSet })
[void]$mArc.DropDownItems.Add($miExp)
$miSalir = New-Object System.Windows.Forms.ToolStripMenuItem('&Salir')
$miSalir.ShortcutKeyDisplayString = 'Alt F4'
$miSalir.Add_Click({ $form.Close() })
[void]$mArc.DropDownItems.Add($miSalir)
[void]$menu.Items.Add($mArc)

$mCon = New-Object System.Windows.Forms.ToolStripMenuItem('&Configuración')
$miAbrirConf = New-Object System.Windows.Forms.ToolStripMenuItem('&Abrir la configuración')
$miAbrirConf.ShortcutKeyDisplayString = 'Control O'
$miAbrirConf.Add_Click({ AbrirConfiguracion $null })
[void]$mCon.DropDownItems.Add($miAbrirConf)
$miVol = New-Object System.Windows.Forms.ToolStripMenuItem('&Volúmenes del micrófono y del máster')
$miVol.ShortcutKeyDisplayString = 'Control Alt V'
$miVol.Add_Click({ AbrirConfigAudio })
[void]$mCon.DropDownItems.Add($miVol)
$miDis = New-Object System.Windows.Forms.ToolStripMenuItem('&Dispositivos de audio (máster, audífonos y micrófono)')
$miDis.Add_Click({ AbrirConfiguracion $grupoDis })
[void]$mCon.DropDownItems.Add($miDis)
$miMidi = New-Object System.Windows.Forms.ToolStripMenuItem('Controladora &MIDI de DJ')
$miMidi.Add_Click({ AbrirConfiguracion $grupoMidi })
[void]$mCon.DropDownItems.Add($miMidi)
$miEnc = New-Object System.Windows.Forms.ToolStripMenuItem('&Encoders de radio por internet')
$miEnc.Add_Click({ AbrirConfiguracion $grupoRadio })
[void]$mCon.DropDownItems.Add($miEnc)
$miFor = New-Object System.Windows.Forms.ToolStripMenuItem('&Formato de las grabaciones')
$miFor.ShortcutKeyDisplayString = 'G'
$miFor.Add_Click({ CambiarFormato })
[void]$mCon.DropDownItems.Add($miFor)
$miUpd = New-Object System.Windows.Forms.ToolStripMenuItem('&Buscar actualización')
$miUpd.Add_Click({ $bUpd.PerformClick() })
[void]$mCon.DropDownItems.Add($miUpd)
[void]$menu.Items.Add($mCon)

$mAyu = New-Object System.Windows.Forms.ToolStripMenuItem('A&yuda')
$miCmd = New-Object System.Windows.Forms.ToolStripMenuItem('&Lista de comandos')
$miCmd.ShortcutKeyDisplayString = 'H'
$miCmd.Add_Click({ MostrarComandos })
[void]$mAyu.DropDownItems.Add($miCmd)
$miObs = New-Object System.Windows.Forms.ToolStripMenuItem('&Capturar el audio del Mix en OBS')
$miObs.Add_Click({ MostrarGuiaObs })
[void]$mAyu.DropDownItems.Add($miObs)
$miAbo = New-Object System.Windows.Forms.ToolStripMenuItem('&Acerca de y licencia')
$miAbo.Add_Click({ $bAbout.PerformClick() })
[void]$mAyu.DropDownItems.Add($miAbo)
[void]$menu.Items.Add($mAyu)

$form.MainMenuStrip = $menu
$form.Controls.Add($menu)

# Barra de herramientas visual con iconos dibujados por el programa (sirve igual para quien ve y para quien usa lector de pantalla)
function CrearIcono($tipo) {
    $bmp = New-Object System.Drawing.Bitmap(24, 24)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'
    $g.Clear([System.Drawing.Color]::Transparent)
    $pluma = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(30, 30, 30))
    $acento = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(180, 30, 60))
    switch ($tipo) {
        'disco' {
            $g.FillEllipse($pluma, 2, 2, 20, 20)
            $g.FillEllipse((New-Object System.Drawing.SolidBrush([System.Drawing.Color]::White)), 9, 9, 6, 6)
        }
        'nota' {
            $g.FillEllipse($pluma, 3, 15, 7, 6)
            $g.FillRectangle($pluma, 9, 4, 3, 14)
            $g.FillRectangle($acento, 9, 4, 10, 4)
        }
        'mic' {
            $g.FillRectangle($pluma, 9, 3, 6, 11)
            $g.DrawArc((New-Object System.Drawing.Pen($pluma, 2)), 6, 8, 12, 10, 0, 180)
            $g.FillRectangle($pluma, 11, 18, 2, 4)
        }
        'rec' { $g.FillEllipse($acento, 4, 4, 16, 16) }
        'play' {
            $pts = @((New-Object System.Drawing.Point(6, 4)), (New-Object System.Drawing.Point(20, 12)), (New-Object System.Drawing.Point(6, 20)))
            $g.FillPolygon($pluma, [System.Drawing.Point[]]$pts)
        }
        'lista' {
            $g.FillRectangle($pluma, 4, 5, 16, 3)
            $g.FillRectangle($pluma, 4, 11, 16, 3)
            $g.FillRectangle($pluma, 4, 17, 16, 3)
        }
    }
    $g.Dispose()
    return $bmp
}

$barra2 = New-Object System.Windows.Forms.ToolStrip
$barra2.Dock = 'Top'
$barra2.ImageScalingSize = New-Object System.Drawing.Size(24, 24)
$itemsBarra = @(
    @('lista', 'Biblioteca de música, tecla L', { AbrirBiblioteca }),
    @('disco', 'Packs de música libre, tecla P', { MostrarPacks }),
    @('nota', 'Ver la onda de la canción del plato donde estás, tecla W', { MostrarOnda }),
    @('rec', 'Empezar o parar la grabación de la mezcla, tecla R', { $bGrabar.PerformClick() }),
    @('play', 'Encender o apagar el automix, Control más Shift más M', {
        $script:automix = -not $script:automix
        if ($script:automix) { EstablecerEstado 'Automix encendido. Al terminar cada canción, paso al siguiente plato con un fundido.' }
        else { EstablecerEstado 'Automix apagado.' }
    }),
    @('mic', 'Encender o apagar el micrófono, tecla I', { AlternarMic })
)
foreach ($it in $itemsBarra) {
    $bi = New-Object System.Windows.Forms.ToolStripButton
    $bi.Image = CrearIcono $it[0]
    $bi.Text = $it[1]
    $bi.AccessibleName = $it[1]
    $bi.DisplayStyle = 'Image'
    $accion = $it[2]
    $bi.Add_Click({ & $accion }.GetNewClosure())
    [void]$barra2.Items.Add($bi)
}
$form.Controls.Add($barra2)

function CerrarConLimite([scriptblock]$paso) {
    # Cada paso de limpieza corre aparte con un limite de 3 segundos: si un driver de audio
    # se queda pegado, la ventana cierra igual y el paso pegado se abandona.
    try {
        $t = [System.Threading.Tasks.Task]::Run($paso)
        [void]$t.Wait(3000)
    } catch {}
}
$form.Add_FormClosing({
    CerrarConLimite { ApagarMic }
    CerrarConLimite { ApagarRitmos }
    CerrarConLimite { foreach ($q in $platos) { PararPlato $q } }
    CerrarConLimite { foreach ($q in $platos) { LiberarPlato $q } }
    CerrarConLimite { if ($script:cap) { $script:cap.StopRecording(); $script:cap.Dispose() } }
    CerrarConLimite { if ($script:writer) { $script:writer.Dispose() } }
    try { $timerGrab.Stop() } catch {}
    try { $timerRestante.Stop(); $timerUpd.Stop(); $timerFade.Stop(); $timerAuto.Stop(); $timerConv.Stop() } catch {}
    try { $timerRadio.Stop(); $timerMidi.Stop() } catch {}
    CerrarConLimite { foreach ($e in $script:encoders) { if ($e.Obj -ne $null) { $e.Obj.Parar() } } }
    CerrarConLimite { if ($ayudaCargada) { [OlMix.MidiEscucha]::Cerrar() } }
})

[void]$form.ShowDialog()
foreach ($q in $platos) { try { [Runtime.InteropServices.Marshal]::ReleaseComObject($q.Wmp) | Out-Null } catch {} }
# Cierra el proceso por completo: sin esto, una tarea de analisis de BPM o tono que haya
# quedado pegada en segundo plano dejaba el programa abierto aunque la ventana ya no se viera.
try { [Environment]::Exit(0) } catch {}
