using System;
namespace OlMix {
    // Quita-voz en vivo (stems sencillo, propio): separa el centro del estéreo (donde suele ir la voz)
    // de los lados. Modo 0 normal, 1 sin voz (karaoke), 2 solo voz. Sin librerías externas.
    public class VozProvider : NAudio.Wave.ISampleProvider {
        private readonly NAudio.Wave.ISampleProvider src;
        private readonly int ch;
        public volatile int Modo = 0;

        public VozProvider(NAudio.Wave.ISampleProvider s) { src = s; ch = s.WaveFormat.Channels; }

        public NAudio.Wave.WaveFormat WaveFormat { get { return src.WaveFormat; } }

        public int Read(float[] buffer, int offset, int count) {
            int n = src.Read(buffer, offset, count);
            if (Modo == 0 || ch != 2) return n;
            for (int i = offset; i + 1 < offset + n; i += 2) {
                float l = buffer[i], r = buffer[i + 1];
                float centro = (l + r) * 0.5f;
                float lado = (l - r) * 0.5f;
                if (Modo == 1) {
                    // Sin voz: deja los lados y un poquito del centro para que no quede hueco el bajo
                    float c = centro * 0.15f;
                    buffer[i] = lado + c;
                    buffer[i + 1] = -lado + c;
                } else {
                    // Solo voz: deja el centro en los dos lados
                    buffer[i] = centro;
                    buffer[i + 1] = centro;
                }
            }
            return n;
        }
    }
}
