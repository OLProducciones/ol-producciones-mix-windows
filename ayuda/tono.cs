using System;
using System.Collections.Generic;
namespace OlMix {
    // Detección de tono musical (key) desde cero: cromagrama con filtros de Goertzel
    // y perfiles de Krumhansl-Schmuckler para mayor y menor. Sin librerías externas.
    public static class Tono {
        private static readonly string[] NotasEs = { "Do", "Do sostenido", "Re", "Re sostenido", "Mi", "Fa", "Fa sostenido", "Sol", "Sol sostenido", "La", "La sostenido", "Si" };
        // Camelot: índice = pitch class (0=C ... 11=B). Mayor->número B, menor->número A.
        private static readonly int[] CamelotMayor = { 8, 3, 10, 5, 12, 7, 2, 9, 4, 11, 6, 1 };
        private static readonly int[] CamelotMenor = { 5, 12, 7, 2, 9, 4, 11, 6, 1, 8, 3, 10 };
        // Perfiles Krumhansl-Schmuckler
        private static readonly double[] PerfilMayor = { 6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88 };
        private static readonly double[] PerfilMenor = { 6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17 };

        // Analiza un archivo de audio y devuelve "La menor (8A)" etc. Devuelve "" si no se puede.
        public static string Analizar(string ruta) {
            try {
                using (var lector = new NAudio.Wave.MediaFoundationReader(ruta)) {
                    NAudio.Wave.ISampleProvider prov = new NAudio.Wave.SampleProviders.WaveToSampleProvider(lector);
                    int sr = prov.WaveFormat.SampleRate;
                    int ch = prov.WaveFormat.Channels;
                    // Mezcla a mono y diezma hacia ~11025 Hz
                    int diez = Math.Max(1, sr / 11025);
                    int srEf = sr / diez;
                    // Ventanas de 8192 muestras efectivas (~0.74 s), salto de la mitad, máximo ~3 min de análisis
                    int ventana = 8192, salto = 4096;
                    double[] croma = new double[12];
                    float[] buf = new float[(ventana + salto) * ch * diez];
                    var mono = new List<double>(srEf * 180);
                    int leido;
                    long total = 0, maximo = (long)srEf * 180;
                    // Lee todo el audio diezmado a mono (hasta 3 min desde el inicio)
                    var cola = new Queue<double>();
                    int muestrasPorFrame = ch * diez;
                    float[] tmp = new float[4096 * muestrasPorFrame];
                    while (total < maximo && (leido = prov.Read(tmp, 0, tmp.Length)) > 0) {
                        for (int i = 0; i + muestrasPorFrame <= leido && total < maximo; i += muestrasPorFrame) {
                            double m = 0;
                            for (int c = 0; c < ch; c++) m += tmp[i + c * diez];
                            cola.Enqueue(m / ch);
                            total++;
                        }
                    }
                    if (cola.Count < ventana * 2) return "";
                    var datos = cola.ToArray();
                    // Frecuencias de las notas: octavas 2 a 5 (C2 ~65 Hz a B5 ~988 Hz)
                    var freqs = new List<double>();
                    var pcs = new List<int>();
                    for (int oct = 2; oct <= 5; oct++)
                        for (int pc = 0; pc < 12; pc++) {
                            double midi = 12 * (oct + 1) + pc;
                            double f = 440.0 * Math.Pow(2, (midi - 69) / 12.0);
                            if (f < srEf / 2.2) { freqs.Add(f); pcs.Add(pc); }
                        }
                    int nVentanas = (datos.Length - ventana) / salto;
                    for (int v = 0; v < nVentanas; v++) {
                        int baseIdx = v * salto;
                        // Energía de la ventana: salta silencios
                        double energia = 0;
                        for (int i = 0; i < ventana; i += 8) energia += datos[baseIdx + i] * datos[baseIdx + i];
                        if (energia < 1e-6) continue;
                        for (int k = 0; k < freqs.Count; k++) {
                            double mag = Goertzel(datos, baseIdx, ventana, freqs[k], srEf);
                            croma[pcs[k]] += mag;
                        }
                    }
                    double suma = 0;
                    for (int i = 0; i < 12; i++) suma += croma[i];
                    if (suma <= 0) return "";
                    // Correlación con los 24 perfiles
                    double mejor = double.NegativeInfinity;
                    int mejorPc = 0; bool mejorMenor = false;
                    for (int pc = 0; pc < 12; pc++) {
                        double cMay = Correlacion(croma, PerfilMayor, pc);
                        double cMen = Correlacion(croma, PerfilMenor, pc);
                        if (cMay > mejor) { mejor = cMay; mejorPc = pc; mejorMenor = false; }
                        if (cMen > mejor) { mejor = cMen; mejorPc = pc; mejorMenor = true; }
                    }
                    string nombre = NotasEs[mejorPc] + (mejorMenor ? " menor" : " mayor");
                    int cam = mejorMenor ? CamelotMenor[mejorPc] : CamelotMayor[mejorPc];
                    return nombre + " (" + cam + (mejorMenor ? "A" : "B") + ")";
                }
            } catch { return ""; }
        }

        private static double Goertzel(double[] x, int off, int n, double freq, int sr) {
            double w = 2.0 * Math.PI * freq / sr;
            double cw = Math.Cos(w), c = 2.0 * cw;
            double s0 = 0, s1 = 0, s2 = 0;
            for (int i = 0; i < n; i++) {
                s0 = x[off + i] + c * s1 - s2;
                s2 = s1; s1 = s0;
            }
            return Math.Sqrt(Math.Max(0, s1 * s1 + s2 * s2 - c * s1 * s2)) / n;
        }

        private static double Correlacion(double[] croma, double[] perfil, int rot) {
            double mx = 0, my = 0;
            for (int i = 0; i < 12; i++) { mx += croma[i]; my += perfil[i]; }
            mx /= 12; my /= 12;
            double num = 0, dx = 0, dy = 0;
            for (int i = 0; i < 12; i++) {
                double a = croma[(i + rot) % 12] - mx;
                double b = perfil[i] - my;
                num += a * b; dx += a * a; dy += b * b;
            }
            if (dx <= 0 || dy <= 0) return 0;
            return num / Math.Sqrt(dx * dy);
        }

        // Sugerencia de mezcla armónica: tonos que combinan bien con el dado (texto Camelot "8A"/"8B")
        public static string Compatibles(string camelot) {
            if (string.IsNullOrEmpty(camelot) || camelot.Length < 2) return "";
            char letra = camelot[camelot.Length - 1];
            int num;
            if (!int.TryParse(camelot.Substring(0, camelot.Length - 1), out num)) return "";
            int arriba = num % 12 + 1;
            int abajo = (num + 10) % 12 + 1;
            char otra = letra == 'A' ? 'B' : 'A';
            return camelot + ", " + arriba + letra + ", " + abajo + letra + " y " + num + otra;
        }
    }
}
namespace OlMix {
    // Nivel medio de una canción (RMS en dB) para que todas suenen parejo. Propio, sin librerías.
    public static class Nivel {
        // Devuelve el RMS en dBFS (típico: -25 a -6). Devuelve -999 si no se puede.
        public static double Analizar(string ruta) {
            try {
                using (var lector = new NAudio.Wave.MediaFoundationReader(ruta)) {
                    NAudio.Wave.ISampleProvider prov = new NAudio.Wave.SampleProviders.WaveToSampleProvider(lector);
                    int ch = prov.WaveFormat.Channels;
                    float[] buf = new float[16384 * ch];
                    double suma = 0; long n = 0;
                    int leido;
                    long maximo = (long)prov.WaveFormat.SampleRate * 120 * ch; // hasta 2 min bastan para medir
                    while (n < maximo && (leido = prov.Read(buf, 0, buf.Length)) > 0) {
                        for (int i = 0; i < leido; i++) { double v = buf[i]; suma += v * v; }
                        n += leido;
                    }
                    if (n == 0) return -999;
                    double rms = System.Math.Sqrt(suma / n);
                    if (rms <= 0) return -999;
                    return 20.0 * System.Math.Log10(rms);
                }
            } catch { return -999; }
        }
    }
}
