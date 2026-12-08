using System;
namespace OlMix {
    // Captura del micrófono con WASAPI. El manejador de datos es código compilado (no un scriptblock de PowerShell,
    // que no puede ejecutarse en el hilo de audio) y el fallo se devuelve como texto con el motivo.
    public class MicCapture {
        NAudio.CoreAudioApi.WasapiCapture cap;
        public NAudio.Wave.BufferedWaveProvider Buf;
        public string Error = "";
        public NAudio.Wave.WaveFormat Formato { get { return cap == null ? null : cap.WaveFormat; } }
        public string Start(string deviceId) {
            try {
                if (string.IsNullOrEmpty(deviceId)) cap = new NAudio.CoreAudioApi.WasapiCapture();
                else {
                    var en = new NAudio.CoreAudioApi.MMDeviceEnumerator();
                    cap = new NAudio.CoreAudioApi.WasapiCapture(en.GetDevice(deviceId));
                }
                Buf = new NAudio.Wave.BufferedWaveProvider(cap.WaveFormat);
                Buf.DiscardOnBufferOverflow = true;
                Buf.BufferDuration = TimeSpan.FromSeconds(1);
                cap.DataAvailable += delegate (object s, NAudio.Wave.WaveInEventArgs e) {
                    try { Buf.AddSamples(e.Buffer, 0, e.BytesRecorded); } catch { }
                };
                cap.RecordingStopped += delegate (object s, NAudio.Wave.StoppedEventArgs e) {
                    if (e.Exception != null) Error = e.Exception.Message;
                };
                cap.StartRecording();
                return "";
            } catch (Exception ex) {
                return ex.GetType().Name + ": " + ex.Message;
            }
        }
        public void Stop() {
            try { if (cap != null) { cap.StopRecording(); } } catch { }
            try { if (cap != null) { cap.Dispose(); } } catch { }
            cap = null;
        }
    }
}
