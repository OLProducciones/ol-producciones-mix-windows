using System;
namespace OlMix {
    // Biquad con las fórmulas clásicas de RBJ (las mismas que usan los ecualizadores de los programas de DJ),
    // implementado desde cero para Ol Producciones Mix.
    internal class Biq {
        public double b0, b1, b2, a1, a2;
        public double z1, z2;
        public float Procesar(float x) {
            double y = b0 * x + z1;
            z1 = b1 * x - a1 * y + z2;
            z2 = b2 * x - a2 * y;
            return (float)y;
        }
        public void CopiarCoeffsDe(Biq o) { b0 = o.b0; b1 = o.b1; b2 = o.b2; a1 = o.a1; a2 = o.a2; }
        private static Biq Normalizar(double b0, double b1, double b2, double a0, double a1, double a2) {
            Biq q = new Biq();
            q.b0 = b0 / a0; q.b1 = b1 / a0; q.b2 = b2 / a0; q.a1 = a1 / a0; q.a2 = a2 / a0;
            return q;
        }
        public static Biq LowShelf(double fs, double f0, double db) {
            double A = Math.Pow(10, db / 40.0);
            double w0 = 2 * Math.PI * f0 / fs;
            double cw = Math.Cos(w0);
            double alpha = Math.Sin(w0) / 2 * Math.Sqrt(2);
            double sa = 2 * Math.Sqrt(A) * alpha;
            return Normalizar(
                A * ((A + 1) - (A - 1) * cw + sa),
                2 * A * ((A - 1) - (A + 1) * cw),
                A * ((A + 1) - (A - 1) * cw - sa),
                (A + 1) + (A - 1) * cw + sa,
                -2 * ((A - 1) + (A + 1) * cw),
                (A + 1) + (A - 1) * cw - sa);
        }
        public static Biq HighShelf(double fs, double f0, double db) {
            double A = Math.Pow(10, db / 40.0);
            double w0 = 2 * Math.PI * f0 / fs;
            double cw = Math.Cos(w0);
            double alpha = Math.Sin(w0) / 2 * Math.Sqrt(2);
            double sa = 2 * Math.Sqrt(A) * alpha;
            return Normalizar(
                A * ((A + 1) + (A - 1) * cw + sa),
                -2 * A * ((A - 1) + (A + 1) * cw),
                A * ((A + 1) + (A - 1) * cw - sa),
                (A + 1) - (A - 1) * cw + sa,
                2 * ((A - 1) - (A + 1) * cw),
                (A + 1) - (A - 1) * cw - sa);
        }
        public static Biq Peaking(double fs, double f0, double q, double db) {
            double A = Math.Pow(10, db / 40.0);
            double w0 = 2 * Math.PI * f0 / fs;
            double cw = Math.Cos(w0);
            double alpha = Math.Sin(w0) / (2 * q);
            return Normalizar(
                1 + alpha * A,
                -2 * cw,
                1 - alpha * A,
                1 + alpha / A,
                -2 * cw,
                1 - alpha / A);
        }
        public static Biq LowPass(double fs, double f0, double q) {
            double w0 = 2 * Math.PI * f0 / fs;
            double cw = Math.Cos(w0);
            double alpha = Math.Sin(w0) / (2 * q);
            return Normalizar(
                (1 - cw) / 2,
                1 - cw,
                (1 - cw) / 2,
                1 + alpha,
                -2 * cw,
                1 - alpha);
        }
        public static Biq HighPass(double fs, double f0, double q) {
            double w0 = 2 * Math.PI * f0 / fs;
            double cw = Math.Cos(w0);
            double alpha = Math.Sin(w0) / (2 * q);
            return Normalizar(
                (1 + cw) / 2,
                -(1 + cw),
                (1 + cw) / 2,
                1 + alpha,
                -2 * cw,
                1 - alpha);
        }
    }

    // Ecualizador de tres bandas (graves, medios, agudos) más filtro de un knob por plato,
    // equivalente propio al EQ de los programas de DJ.
    public class EqTresBandas : NAudio.Wave.ISampleProvider {
        private readonly NAudio.Wave.ISampleProvider src;
        private readonly int ch;
        private readonly Biq[] low, mid, high, flt;
        private double gravesDb, mediosDb, agudosDb, filtro;
        private readonly object candado = new object();
        public EqTresBandas(NAudio.Wave.ISampleProvider s) {
            src = s; ch = s.WaveFormat.Channels;
            low = new Biq[ch]; mid = new Biq[ch]; high = new Biq[ch]; flt = new Biq[ch];
            for (int c = 0; c < ch; c++) { low[c] = new Biq(); mid[c] = new Biq(); high[c] = new Biq(); flt[c] = new Biq(); }
            gravesDb = 0; mediosDb = 0; agudosDb = 0; filtro = 0;
            Recalcular();
        }
        public NAudio.Wave.WaveFormat WaveFormat { get { return src.WaveFormat; } }
        public double GravesDb { get { return gravesDb; } set { gravesDb = LimitarDb(value); Recalcular(); } }
        public double MediosDb { get { return mediosDb; } set { mediosDb = LimitarDb(value); Recalcular(); } }
        public double AgudosDb { get { return agudosDb; } set { agudosDb = LimitarDb(value); Recalcular(); } }
        public double Filtro { get { return filtro; } set { filtro = value < -1 ? -1 : (value > 1 ? 1 : value); Recalcular(); } }
        private static double LimitarDb(double v) { return v < -12 ? -12 : (v > 12 ? 12 : v); }
        private void Recalcular() {
            double fs = WaveFormat.SampleRate;
            Biq l = Biq.LowShelf(fs, 200, gravesDb);
            Biq m = Biq.Peaking(fs, 1000, 0.9, mediosDb);
            Biq h = Biq.HighShelf(fs, 4000, agudosDb);
            Biq f;
            if (filtro < -0.02) {
                double fc = 20000.0 * Math.Pow(80.0 / 20000.0, -filtro);
                f = Biq.LowPass(fs, fc, 0.707);
            } else if (filtro > 0.02) {
                double fc = 20.0 * Math.Pow(8000.0 / 20.0, filtro);
                f = Biq.HighPass(fs, fc, 0.707);
            } else {
                f = null;
            }
            lock (candado) {
                for (int c = 0; c < ch; c++) {
                    low[c].CopiarCoeffsDe(l); mid[c].CopiarCoeffsDe(m); high[c].CopiarCoeffsDe(h);
                    if (f != null) flt[c].CopiarCoeffsDe(f); else { flt[c].b0 = 1; flt[c].b1 = 0; flt[c].b2 = 0; flt[c].a1 = 0; flt[c].a2 = 0; }
                }
            }
        }
        public int Read(float[] buffer, int offset, int count) {
            int n = src.Read(buffer, offset, count);
            bool neutro = (gravesDb == 0 && mediosDb == 0 && agudosDb == 0 && filtro > -0.02 && filtro < 0.02);
            if (neutro) return n;
            lock (candado) {
                for (int i = 0; i < n; i++) {
                    int c = i % ch;
                    float x = buffer[offset + i];
                    x = low[c].Procesar(x);
                    x = mid[c].Procesar(x);
                    x = high[c].Procesar(x);
                    x = flt[c].Procesar(x);
                    if (x > 1f) x = 1f; else if (x < -1f) x = -1f;
                    buffer[offset + i] = x;
                }
            }
            return n;
        }
    }

    // Lazos (loops) por plato: repite un tramo de la canción marcando inicio y final.
    // Va pegado al lector, antes de cualquier efecto, para que el salto sea exacto.
    public class LazoPlatoProvider : NAudio.Wave.ISampleProvider {
        private readonly NAudio.Wave.ISampleProvider src;
        private readonly NAudio.Wave.WaveStream lector;
        private readonly int ch;
        private long pos;
        public volatile bool Activo;
        public long InicioFrames;
        public long FinFrames;
        public LazoPlatoProvider(NAudio.Wave.ISampleProvider s, NAudio.Wave.WaveStream l) {
            src = s; lector = l; ch = s.WaveFormat.Channels;
            pos = 0; Activo = false; InicioFrames = 0; FinFrames = 0;
        }
        public NAudio.Wave.WaveFormat WaveFormat { get { return src.WaveFormat; } }
        public void Sincronizar() {
            if (lector == null) return;
            try { pos = (long)(lector.CurrentTime.TotalSeconds * WaveFormat.SampleRate); } catch {}
        }
        public int Read(float[] buffer, int offset, int count) {
            int total = 0;
            while (total < count) {
                if (Activo && FinFrames > InicioFrames && pos >= FinFrames && lector != null) {
                    try {
                        lector.CurrentTime = TimeSpan.FromSeconds((double)InicioFrames / WaveFormat.SampleRate);
                        pos = InicioFrames;
                    } catch { Activo = false; }
                }
                int want = count - total;
                if (Activo && FinFrames > InicioFrames) {
                    long left = (FinFrames - pos) * ch;
                    if (left <= 0) continue;
                    if (want > left) want = (int)left;
                }
                int n = src.Read(buffer, offset + total, want);
                if (n <= 0) break;
                pos += n / ch;
                total += n;
            }
            return total;
        }
    }
}
