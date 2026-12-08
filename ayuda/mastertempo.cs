using System;
namespace OlMix {
    // Master tempo (keylock): cambia la velocidad de la canción SIN cambiar el tono,
    // con SOLA (overlap-add sincronizado por correlación), hecho desde cero.
    public class MasterTempoProvider : NAudio.Wave.ISampleProvider {
        private readonly NAudio.Wave.ISampleProvider src;
        private readonly int ch;
        private readonly int sr;
        private readonly int frame;
        private readonly int hopOut;
        private readonly int search;
        private float[] inBuf;
        private int inLen, inPos;
        private double inAdvance;
        private float[] prev;
        private bool tienePrev;
        private float[] outBuf;
        private int outLen, outPos;
        private bool eof;
        public volatile float Tempo = 1f;
        public volatile bool Activo = false;

        public MasterTempoProvider(NAudio.Wave.ISampleProvider s) {
            src = s; ch = s.WaveFormat.Channels; sr = s.WaveFormat.SampleRate;
            frame = (int)(sr * 0.04);
            hopOut = frame / 2;
            search = (int)(sr * 0.012);
            inBuf = new float[(frame * 2 + search * 2 + hopOut * 4 + 8192) * ch];
            prev = new float[frame * ch];
            outBuf = new float[hopOut * 2 * ch];
            inLen = 0; inPos = 0; outLen = 0; outPos = 0; inAdvance = 0; tienePrev = false; eof = false;
        }

        public NAudio.Wave.WaveFormat WaveFormat { get { return src.WaveFormat; } }

        private void Reiniciar() {
            inLen = 0; inPos = 0; outLen = 0; outPos = 0; inAdvance = 0; tienePrev = false; eof = false;
        }

        private void Llenar() {
            if (inPos > 0) {
                int quedan = inLen - inPos;
                if (quedan > 0) Array.Copy(inBuf, inPos * ch, inBuf, 0, quedan * ch);
                inLen = quedan; inPos = 0;
            }
            while (inBuf.Length - inLen * ch >= 4096 * ch && !eof) {
                int n = src.Read(inBuf, inLen * ch, 4096 * ch);
                if (n <= 0) { eof = true; break; }
                inLen += n / ch;
            }
        }

        private void ProducirHop() {
            float tempo = Tempo;
            if (tempo < 0.5f) tempo = 0.5f; else if (tempo > 2f) tempo = 2f;
            int necesario = frame + search + (int)(hopOut * tempo) + 1;
            while (inLen - inPos < necesario && !eof) Llenar();
            int disp = inLen - inPos;
            if (disp <= 0) return;

            // Al final de la canción, si ya no alcanza para una ventana completa, saca lo que queda tal cual.
            if (disp < frame) {
                AsegurarSalida(disp);
                Array.Copy(inBuf, inPos * ch, outBuf, outLen * ch, disp * ch);
                outLen += disp;
                inPos += disp;
                return;
            }

            int kMin = -Math.Min(search, inPos);
            int mejorK = 0;
            if (tienePrev) {
                double mejor = double.NegativeInfinity;
                int overlap = hopOut;
                for (int k = kMin; k <= search; k += 2) {
                    double corr = 0;
                    int baseIn = (inPos + k) * ch;
                    for (int i = 0; i < overlap; i += 4) {
                        corr += inBuf[baseIn + i * ch] * prev[(hopOut + i) * ch];
                    }
                    if (corr > mejor) { mejor = corr; mejorK = k; }
                }
            }

            int segBase = (inPos + mejorK) * ch;
            AsegurarSalida(hopOut);
            for (int i = 0; i < hopOut; i++) {
                double t = (double)i / hopOut;
                for (int c = 0; c < ch; c++) {
                    float s2 = inBuf[segBase + i * ch + c];
                    float p = tienePrev ? prev[(hopOut + i) * ch + c] : 0f;
                    outBuf[outLen * ch + i * ch + c] = (float)(p * (1 - t) + s2 * t);
                }
            }
            outLen += hopOut;
            Array.Copy(inBuf, segBase, prev, 0, frame * ch);
            tienePrev = true;

            inAdvance += hopOut * tempo;
            int adv = (int)inAdvance;
            inAdvance -= adv;
            inPos += adv;
        }

        private void AsegurarSalida(int n) {
            if ((outLen + n) * ch > outBuf.Length) {
                float[] nuevo = new float[(outLen + n) * ch * 2];
                if (outLen - outPos > 0) Array.Copy(outBuf, outPos * ch, nuevo, 0, (outLen - outPos) * ch);
                outLen -= outPos; outPos = 0;
                outBuf = nuevo;
            }
        }

        public int Read(float[] buffer, int offset, int count) {
            if (!Activo) {
                Reiniciar();
                return src.Read(buffer, offset, count);
            }
            int framesQuiero = count / ch;
            while (outLen - outPos < framesQuiero) {
                int antes = inPos;
                ProducirHop();
                if (outLen - outPos >= framesQuiero) break;
                if (eof && inPos >= inLen) break;
                if (eof && inPos == antes && outLen - outPos < framesQuiero) {
                    // nada nuevo que producir
                    if (inLen - inPos <= 0) break;
                }
            }
            int frames = Math.Min(framesQuiero, outLen - outPos);
            if (frames > 0) {
                Array.Copy(outBuf, outPos * ch, buffer, offset, frames * ch);
                outPos += frames;
                if (outPos == outLen) { outPos = 0; outLen = 0; }
            }
            return frames * ch;
        }
    }
}
