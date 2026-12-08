using System;
namespace OlMix {
    // Coloca la mezcla estéreo en el par de canales elegido de un dispositivo multicanal (modo exclusivo WASAPI).
    public class CanalProvider : NAudio.Wave.ISampleProvider {
        private NAudio.Wave.ISampleProvider src;
        private NAudio.Wave.WaveFormat fmt;
        private int canales, par;
        public CanalProvider(NAudio.Wave.ISampleProvider s, int sampleRate, int canalesTotales, int parElegido) {
            NAudio.Wave.ISampleProvider st = s;
            if (st.WaveFormat.Channels == 1) st = new NAudio.Wave.SampleProviders.MonoToStereoSampleProvider(st);
            if (st.WaveFormat.SampleRate != sampleRate) st = new NAudio.Wave.SampleProviders.WdlResamplingSampleProvider(st, sampleRate);
            src = st;
            canales = canalesTotales; par = parElegido;
            fmt = NAudio.Wave.WaveFormat.CreateIeeeFloatWaveFormat(sampleRate, canalesTotales);
        }
        public NAudio.Wave.WaveFormat WaveFormat { get { return fmt; } }
        public int Read(float[] buffer, int offset, int count) {
            int frames = count / canales;
            float[] st = new float[frames * 2];
            int n = src.Read(st, 0, st.Length);
            int fr = n / 2;
            for (int i = 0; i < frames; i++) {
                for (int c = 0; c < canales; c++) buffer[offset + i * canales + c] = 0f;
                if (i < fr) {
                    buffer[offset + i * canales + par * 2] = st[i * 2];
                    buffer[offset + i * canales + par * 2 + 1] = st[i * 2 + 1];
                }
            }
            return fr * canales;
        }
    }
    public static class SalidaCanales {
        // Crea un WasapiOut en el dispositivo y par de canales indicados. Devuelve null y el motivo si no se pudo.
        public static NAudio.Wave.WasapiOut Crear(string deviceId, int par, NAudio.Wave.ISampleProvider prov, out string error) {
            error = "";
            NAudio.Wave.WasapiOut o = null;
            try {
                var en = new NAudio.CoreAudioApi.MMDeviceEnumerator();
                var dev = en.GetDevice(deviceId);
                var mf = dev.AudioClient.MixFormat;
                int canales = mf.Channels;
                if (par * 2 + 1 >= canales) { error = "ese dispositivo solo tiene " + canales + " canales"; return null; }
                var cp = new CanalProvider(prov, mf.SampleRate, canales, par);
                o = new NAudio.Wave.WasapiOut(dev, NAudio.CoreAudioApi.AudioClientShareMode.Exclusive, false, 50);
                o.Init(new NAudio.Wave.SampleProviders.SampleToWaveProvider(cp));
                return o;
            } catch (Exception ex) {
                error = ex.GetType().Name + ": " + ex.Message;
                try { if (o != null) o.Dispose(); } catch { }
                return null;
            }
        }
    }
    // Elige el canal del micrófono: 0 = todos (estéreo), 1 = solo el 1, 2 = solo el 2 (los saca por los dos lados).
    public class SelectorCanalMicProvider : NAudio.Wave.ISampleProvider {
        private NAudio.Wave.ISampleProvider src;
        private int ch, cual;
        private NAudio.Wave.WaveFormat fmt;
        public SelectorCanalMicProvider(NAudio.Wave.ISampleProvider s, int canal) {
            src = s; ch = s.WaveFormat.Channels; cual = canal;
            fmt = NAudio.Wave.WaveFormat.CreateIeeeFloatWaveFormat(s.WaveFormat.SampleRate, 2);
        }
        public NAudio.Wave.WaveFormat WaveFormat { get { return fmt; } }
        public int Read(float[] buffer, int offset, int count) {
            int frames = count / 2;
            float[] tmp = new float[frames * ch];
            int n = src.Read(tmp, 0, tmp.Length);
            int fr = n / ch;
            for (int i = 0; i < fr; i++) {
                float l, r;
                if (cual == 1) { l = tmp[i * ch]; r = l; }
                else if (cual == 2 && ch > 1) { l = tmp[i * ch + 1]; r = l; }
                else { l = tmp[i * ch]; r = ch > 1 ? tmp[i * ch + 1] : l; }
                buffer[offset + i * 2] = l; buffer[offset + i * 2 + 1] = r;
            }
            return fr * 2;
        }
    }
}
