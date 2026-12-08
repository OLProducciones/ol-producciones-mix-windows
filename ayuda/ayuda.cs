using System;
using System.Collections.Generic;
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
            if (rate < 0.02f) rate = 0.02f; else if (rate > 2f) rate = 2f;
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
namespace OlMix {
    // Difusion: copias independientes de la mezcla para los encoders de radio.
    // Cada Emisora registra su propia cola; los Tap empujan aqui cuando hay oyentes.
    public static class Difusion {
        public static volatile bool HayOyentes;
        public static object Lk = new object();
        public class Cola { public Queue<float> q = new Queue<float>(); }
        public static List<Cola> Colas = new List<Cola>();
        public static Cola Registrar() { Cola c = new Cola(); lock (Lk) { Colas.Add(c); HayOyentes = true; } return c; }
        public static void Quitar(Cola c) { lock (Lk) { Colas.Remove(c); if (Colas.Count == 0) HayOyentes = false; } }
        public static void Empujar(float l, float r) {
            lock (Lk) {
                foreach (Cola c in Colas) {
                    lock (c.q) { if (c.q.Count < 44100 * 2 * 30) { c.q.Enqueue(l); c.q.Enqueue(r); } }
                }
            }
        }
        public static void Vaciar() { lock (Lk) { foreach (Cola c in Colas) lock (c.q) c.q.Clear(); } }
    }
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
        private double faseD;
        private float prevDL, prevDR;
        public volatile bool NoGrabar;
        public volatile bool NoDifundir;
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
            if (n > 0 && ch > 0 && !NoGrabar) {
                if (Grabador.Activo) Copiar(buffer, offset, n);
                if (Difusion.HayOyentes && !NoDifundir) CopiarDif(buffer, offset, n);
            }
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
        private void CopiarDif(float[] b, int off, int n) {
            int frames = n / ch;
            if (frames < 1) return;
            double paso = sr / 44100.0;
            for (int j = 0; ; j++) {
                double p = faseD + j * paso;
                int i0 = (int)Math.Floor(p);
                if (i0 + 1 >= frames) { faseD = p - frames; break; }
                double fr = p - i0;
                float l0, r0;
                if (i0 < 0) { l0 = prevDL; r0 = prevDR; }
                else { l0 = b[off + i0 * ch]; r0 = ch > 1 ? b[off + i0 * ch + 1] : l0; }
                float l1 = b[off + (i0 + 1) * ch];
                float r1 = ch > 1 ? b[off + (i0 + 1) * ch + 1] : l1;
                Difusion.Empujar((float)(l0 + (l1 - l0) * fr), (float)(r0 + (r1 - r0) * fr));
            }
            prevDL = b[off + (frames - 1) * ch];
            prevDR = ch > 1 ? b[off + (frames - 1) * ch + 1] : prevDL;
        }
    }
}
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