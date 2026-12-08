using System;
using System.IO;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
namespace OlMix {
    // Encoder de radio por internet (Icecast o Shoutcast), estilo RadioBOSS: tantos como se quiera.
    // Toma la mezcla desde Difusion (cada Emisora tiene su propia cola) y la envia en MP3 con LAME.
    public class Emisora {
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

        public volatile string Estado = "parada";
        public volatile bool Encendida;
        volatile bool parar;
        Thread hilo;
        Difusion.Cola cola;
        string dirDll, servidor, montaje, usuario, clave, tipo, nombre, genero, urlWeb;
        int puerto, kbps;

        public string Conectar(string dir, string srv, int port, string mount, string user, string pass, string tipoSrv, string nom, string gen, string url, int br) {
            if (Encendida) return "ya está conectada";
            dirDll = dir; servidor = srv; puerto = port; montaje = mount; usuario = user; clave = pass;
            tipo = (tipoSrv ?? "").ToLower(); nombre = nom; genero = gen; urlWeb = url; kbps = br;
            parar = false;
            cola = Difusion.Registrar();
            hilo = new Thread(Trabajar);
            hilo.IsBackground = true;
            hilo.Start();
            return "";
        }
        public void Parar() {
            parar = true;
            Encendida = false;
            try { if (hilo != null) hilo.Join(2000); } catch { }
            if (cola != null) Difusion.Quitar(cola);
            cola = null;
            Estado = "parada";
        }
        void Trabajar() {
            IntPtr m = IntPtr.Zero;
            try {
                string dll = Path.Combine(dirDll, IntPtr.Size == 8 ? "libmp3lame.64.dll" : "libmp3lame.32.dll");
                if (!File.Exists(dll)) { Estado = "falta " + Path.GetFileName(dll); Encendida = false; return; }
                m = LoadLibraryW(dll);
                if (m == IntPtr.Zero) { Estado = "Windows no pudo cargar libmp3lame"; Encendida = false; return; }
                FInit init = Fn<FInit>(m, "lame_init");
                FSetInt setRate = Fn<FSetInt>(m, "lame_set_in_samplerate");
                FSetInt setCh = Fn<FSetInt>(m, "lame_set_num_channels");
                FSetInt setBr = Fn<FSetInt>(m, "lame_set_brate");
                FSetInt setQ = Fn<FSetInt>(m, "lame_set_quality");
                FInitParams initP = Fn<FInitParams>(m, "lame_init_params");
                FEncode enc = Fn<FEncode>(m, "lame_encode_buffer_interleaved");
                FClose close = Fn<FClose>(m, "lame_close");
                while (!parar) {
                    TcpClient cli = null;
                    IntPtr g = IntPtr.Zero;
                    try {
                        Estado = "conectando con " + servidor;
                        cli = new TcpClient();
                        cli.SendTimeout = 8000; cli.ReceiveTimeout = 8000; cli.NoDelay = true;
                        cli.Connect(servidor, puerto);
                        NetworkStream ns = cli.GetStream();
                        string errorSaludo = Saludar(ns);
                        if (errorSaludo != "") { Estado = errorSaludo; try { cli.Close(); } catch { } cli = null; Thread.Sleep(10000); continue; }
                        g = init();
                        if (g == IntPtr.Zero) { Estado = "lame_init falló"; break; }
                        setRate(g, 44100); setCh(g, 2); setBr(g, kbps); setQ(g, 5);
                        if (initP(g) < 0) { Estado = "lame_init_params falló"; break; }
                        Encendida = true;
                        Estado = "al aire";
                        float[] f = new float[1152 * 2];
                        short[] pcm = new short[1152 * 2];
                        byte[] outb = new byte[1152 * 2 + 7200];
                        while (!parar) {
                            int disp;
                            lock (cola.q) disp = cola.q.Count;
                            if (disp < f.Length) { Thread.Sleep(8); continue; }
                            lock (cola.q) { for (int i = 0; i < f.Length; i++) f[i] = cola.q.Dequeue(); }
                            for (int i = 0; i < f.Length; i++) {
                                float v = f[i];
                                if (v > 1f) v = 1f; else if (v < -1f) v = -1f;
                                pcm[i] = (short)(v * 32767f);
                            }
                            int n = enc(g, pcm, 1152, outb, outb.Length);
                            if (n > 0) { ns.Write(outb, 0, n); ns.Flush(); }
                        }
                    } catch (Exception ex) {
                        if (!parar) { Estado = "se cayó (" + ex.Message + "), reconectando"; Thread.Sleep(10000); }
                    } finally {
                        Encendida = false;
                        try { if (g != IntPtr.Zero) close(g); } catch { }
                        try { if (cli != null) cli.Close(); } catch { }
                    }
                }
            } catch (Exception ex) { Estado = "error: " + ex.Message; }
            Encendida = false;
            if (!parar) Estado = Estado; // conserva el motivo
        }
        string Saludar(NetworkStream ns) {
            string cab;
            if (tipo == "shoutcast") {
                cab = clave + "\r\n";
                byte[] b = Encoding.ASCII.GetBytes(cab);
                ns.Write(b, 0, b.Length); ns.Flush();
                string r = LeerLinea(ns);
                if (r == null || r.IndexOf("OK2") < 0) return "el servidor Shoutcast no aceptó la contraseña";
                string icy = "icy-name:" + nombre + "\r\nicy-genre:" + genero + "\r\nicy-url:" + urlWeb + "\r\nicy-pub:0\r\nicy-br:" + kbps + "\r\ncontent-type:audio/mpeg\r\n\r\n";
                byte[] b2 = Encoding.UTF8.GetBytes(icy);
                ns.Write(b2, 0, b2.Length); ns.Flush();
                return "";
            }
            string mont = montaje == "" ? "/radio" : montaje;
            if (!mont.StartsWith("/")) mont = "/" + mont;
            string auth = Convert.ToBase64String(Encoding.UTF8.GetBytes((usuario == "" ? "source" : usuario) + ":" + clave));
            cab = "SOURCE " + mont + " HTTP/1.0\r\n" +
                  "Host: " + servidor + ":" + puerto + "\r\n" +
                  "Authorization: Basic " + auth + "\r\n" +
                  "User-Agent: OlProduccionesMix\r\n" +
                  "Content-Type: audio/mpeg\r\n" +
                  "ice-name: " + nombre + "\r\n" +
                  "ice-genre: " + genero + "\r\n" +
                  "ice-url: " + urlWeb + "\r\n" +
                  "ice-public: 0\r\n" +
                  "ice-bitrate: " + kbps + "\r\n" +
                  "ice-description: Ol Producciones Mix\r\n\r\n";
            byte[] cb = Encoding.UTF8.GetBytes(cab);
            ns.Write(cb, 0, cb.Length); ns.Flush();
            string resp = LeerLinea(ns);
            if (resp == null) return "el servidor no contestó";
            if (resp.IndexOf("200") < 0) return "el servidor rechazó la conexión: " + resp;
            return "";
        }
        string LeerLinea(NetworkStream ns) {
            try {
                StringBuilder sb = new StringBuilder();
                byte[] one = new byte[1];
                DateTime t0 = DateTime.UtcNow;
                while ((DateTime.UtcNow - t0).TotalSeconds < 8) {
                    if (!ns.DataAvailable) { Thread.Sleep(60); continue; }
                    int le = ns.Read(one, 0, 1);
                    if (le <= 0) break;
                    if (one[0] == 10) break;
                    if (one[0] != 13) sb.Append((char)one[0]);
                }
                return sb.ToString();
            } catch { return null; }
        }
    }
}
