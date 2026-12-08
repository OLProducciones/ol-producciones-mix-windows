using System;
namespace OlMix {
    // Picos de volumen por tramo para dibujar la onda de la canción, hecho desde cero.
    public static class Picos {
        public static float[] Calcular(string ruta, int n) {
            using (NAudio.Wave.MediaFoundationReader r = new NAudio.Wave.MediaFoundationReader(ruta)) {
                NAudio.Wave.ISampleProvider sp = NAudio.Wave.WaveExtensionMethods.ToSampleProvider(r);
                long totalMuestras = r.Length / 4;
                int porTramo = (int)Math.Max(1, totalMuestras / n);
                float[] res = new float[n];
                float[] buf = new float[8192];
                int idx = 0, cnt = 0;
                float max = 0;
                int leidos;
                while ((leidos = sp.Read(buf, 0, buf.Length)) > 0 && idx < n) {
                    for (int i = 0; i < leidos; i++) {
                        float a = buf[i];
                        if (a < 0) a = -a;
                        if (a > max) max = a;
                        cnt++;
                        if (cnt >= porTramo) {
                            res[idx] = max;
                            idx++;
                            cnt = 0;
                            max = 0;
                        }
                    }
                }
                return res;
            }
        }
    }
}
