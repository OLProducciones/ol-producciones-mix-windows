using System;
namespace OlMix {
    // Flanger por plato: línea de retardo modulada por un oscilador lento (LFO), hecha desde cero.
    public class FlangerProvider : NAudio.Wave.ISampleProvider {
        private readonly NAudio.Wave.ISampleProvider src;
        private readonly float[] buf;
        private readonly int len;
        private readonly float profundidad, feedback, mix;
        private int pos;
        private double fase;
        private readonly double pasoLfo;
        private bool dirty;
        public volatile bool Activo;
        public FlangerProvider(NAudio.Wave.ISampleProvider s, int retardoMax, float prof, float fb, float mixLevel, double lfoHz) {
            src = s; len = retardoMax < 2 ? 2 : retardoMax;
            buf = new float[len]; pos = 0;
            profundidad = prof; feedback = fb; mix = mixLevel;
            pasoLfo = 2 * Math.PI * lfoHz / s.WaveFormat.SampleRate;
            fase = 0;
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
                fase += pasoLfo;
                if (fase > 2 * Math.PI) fase -= 2 * Math.PI;
                float lfo = (float)((Math.Sin(fase) + 1.0) * 0.5);
                int retardo = 1 + (int)(lfo * profundidad * (len - 2));
                int atras = pos - retardo;
                if (atras < 0) atras += len;
                float eco = buf[atras];
                float x = buffer[offset + i];
                buf[pos] = x + eco * feedback;
                float y = x + eco * mix;
                if (y > 1f) y = 1f; else if (y < -1f) y = -1f;
                buffer[offset + i] = y;
                pos = (pos + 1) % len;
            }
            return n;
        }
    }

    // Reverb por plato: tres filtros peine en paralelo más un pasa-todo, hecha desde cero.
    public class ReverbProvider : NAudio.Wave.ISampleProvider {
        private readonly NAudio.Wave.ISampleProvider src;
        private readonly float[][] cbuf;
        private readonly int[] clen;
        private readonly int[] cpos;
        private readonly float cfb = 0.72f;
        private readonly float[] abuf;
        private readonly int alen;
        private int apos;
        private readonly float ag = 0.5f;
        private readonly float rmix;
        private bool dirty;
        public volatile bool Activo;
        public ReverbProvider(NAudio.Wave.ISampleProvider s, int baseComb, float reverbMix) {
            src = s;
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
            if (!Activo) {
                if (dirty) {
                    for (int c = 0; c < 3; c++) Array.Clear(cbuf[c], 0, cbuf[c].Length);
                    Array.Clear(abuf, 0, alen);
                    dirty = false;
                }
                return n;
            }
            dirty = true;
            for (int i = 0; i < n; i++) {
                float x = buffer[offset + i];
                float r = 0f;
                for (int c = 0; c < 3; c++) {
                    float cv = cbuf[c][cpos[c]];
                    cbuf[c][cpos[c]] = x + cv * cfb;
                    cpos[c] = (cpos[c] + 1) % clen[c];
                    r += cv;
                }
                r /= 3f;
                float av = abuf[apos];
                abuf[apos] = r + av * ag;
                apos = (apos + 1) % alen;
                float rev = av - ag * r;
                float y = x * (1f - rmix) + (x + rev) * rmix;
                if (y > 1f) y = 1f; else if (y < -1f) y = -1f;
                buffer[offset + i] = y;
            }
            return n;
        }
    }
}
