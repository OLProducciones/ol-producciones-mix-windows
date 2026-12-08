using System;
using System.IO;
using System.Runtime.InteropServices;
namespace OlMix {
    // Codificador MP3 con libmp3lame (LAME, LGPL) que viaja junto al programa: no depende de Windows.
    public static class Mp3Enc {
        [DllImport("kernel32", SetLastError = true, CharSet = CharSet.Unicode)] static extern IntPtr LoadLibraryW(string f);
        [DllImport("kernel32", CharSet = CharSet.Ansi)] static extern IntPtr GetProcAddress(IntPtr m, string n);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate IntPtr FInit();
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int FSetInt(IntPtr g, int v);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int FInitParams(IntPtr g);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int FEncode(IntPtr g, short[] pcm, int n, byte[] buf, int size);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int FFlush(IntPtr g, byte[] buf, int size);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int FClose(IntPtr g);
        static T Fn<T>(IntPtr m, string n) where T : class {
            IntPtr p = GetProcAddress(m, n);
            if (p == IntPtr.Zero) throw new Exception("falta " + n + " en libmp3lame");
            return (T)(object)Marshal.GetDelegateForFunctionPointer(p, typeof(T));
        }
        // Devuelve "" si todo salió bien, o el motivo del fallo.
        public static string Encode(string dir, string wav, string mp3, int kbps) {
            try {
                string dll = Path.Combine(dir, IntPtr.Size == 8 ? "libmp3lame.64.dll" : "libmp3lame.32.dll");
                if (!File.Exists(dll)) return "no está " + Path.GetFileName(dll);
                IntPtr m = LoadLibraryW(dll);
                if (m == IntPtr.Zero) return "Windows no pudo cargar " + Path.GetFileName(dll) + " (error " + Marshal.GetLastWin32Error() + ")";
                FInit init = Fn<FInit>(m, "lame_init");
                FSetInt setRate = Fn<FSetInt>(m, "lame_set_in_samplerate");
                FSetInt setCh = Fn<FSetInt>(m, "lame_set_num_channels");
                FSetInt setBr = Fn<FSetInt>(m, "lame_set_brate");
                FSetInt setQ = Fn<FSetInt>(m, "lame_set_quality");
                FInitParams initP = Fn<FInitParams>(m, "lame_init_params");
                FEncode enc = Fn<FEncode>(m, "lame_encode_buffer_interleaved");
                FFlush flush = Fn<FFlush>(m, "lame_encode_flush");
                FClose close = Fn<FClose>(m, "lame_close");
                using (NAudio.Wave.WaveFileReader r = new NAudio.Wave.WaveFileReader(wav)) {
                    NAudio.Wave.ISampleProvider sp = NAudio.Wave.WaveExtensionMethods.ToSampleProvider(r);
                    int ch = sp.WaveFormat.Channels;
                    if (ch < 1 || ch > 2) return "la grabación tiene " + ch + " canales";
                    IntPtr g = init();
                    if (g == IntPtr.Zero) return "lame_init falló";
                    try {
                        setRate(g, sp.WaveFormat.SampleRate); setCh(g, 2); setBr(g, kbps); setQ(g, 5);
                        int ip = initP(g);
                        if (ip < 0) return "lame_init_params falló (" + ip + ")";
                        float[] fb = new float[4096 * ch];
                        short[] pcm = new short[4096 * 2];
                        byte[] outb = new byte[(int)(1.25 * 4096 + 7200) + 4096];
                        using (FileStream fs = new FileStream(mp3, FileMode.Create, FileAccess.Write)) {
                            while (true) {
                                int got = sp.Read(fb, 0, fb.Length);
                                if (got <= 0) break;
                                int frames = got / ch;
                                for (int i = 0; i < frames; i++) {
                                    float l = fb[i * ch], rr = ch == 2 ? fb[i * ch + 1] : l;
                                    if (l > 1f) l = 1f; else if (l < -1f) l = -1f;
                                    if (rr > 1f) rr = 1f; else if (rr < -1f) rr = -1f;
                                    pcm[i * 2] = (short)(l * 32767f); pcm[i * 2 + 1] = (short)(rr * 32767f);
                                }
                                int n = enc(g, pcm, frames, outb, outb.Length);
                                if (n < 0) return "lame_encode falló (" + n + ")";
                                if (n > 0) fs.Write(outb, 0, n);
                            }
                            int f = flush(g, outb, outb.Length);
                            if (f > 0) fs.Write(outb, 0, f);
                        }
                    } finally { close(g); }
                }
                FileInfo fi = new FileInfo(mp3);
                return fi.Exists && fi.Length > 1024 ? "" : "el MP3 quedó vacío";
            } catch (Exception e) { return e.GetType().Name + ": " + e.Message; }
        }
    }
}
