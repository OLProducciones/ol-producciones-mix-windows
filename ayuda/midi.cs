using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
namespace OlMix {
    // Entrada MIDI por winmm: abre la controladora y encola los mensajes; el programa los saca con un temporizador.
    public static class MidiEscucha {
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct MIDIINCAPS {
            public short wMid, wPid;
            public uint vDriver;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string szPname;
            public uint dwSupport;
        }
        delegate void MidiInProc(IntPtr h, uint msg, IntPtr inst, IntPtr p1, IntPtr p2);
        [DllImport("winmm.dll")] static extern uint midiInGetNumDevs();
        [DllImport("winmm.dll", CharSet = CharSet.Unicode)] static extern uint midiInGetDevCaps(UIntPtr id, ref MIDIINCAPS caps, uint size);
        [DllImport("winmm.dll")] static extern uint midiInOpen(out IntPtr h, UIntPtr id, MidiInProc cb, IntPtr inst, uint flags);
        [DllImport("winmm.dll")] static extern uint midiInStart(IntPtr h);
        [DllImport("winmm.dll")] static extern uint midiInStop(IntPtr h);
        [DllImport("winmm.dll")] static extern uint midiInClose(IntPtr h);
        const uint MIM_DATA = 0x3C1;
        const uint CALLBACK_FUNCTION = 0x30000;
        static List<IntPtr> manejos = new List<IntPtr>();
        static MidiInProc cb;
        static Queue<int> cola = new Queue<int>();
        public static string Error = "";
        static MidiEscucha() { cb = new MidiInProc(Recibe); }
        static void Recibe(IntPtr h, uint msg, IntPtr inst, IntPtr p1, IntPtr p2) {
            if (msg != MIM_DATA) return;
            try { lock (cola) { if (cola.Count < 4096) cola.Enqueue(p1.ToInt32()); } } catch { }
        }
        public static string[] Dispositivos() {
            List<string> l = new List<string>();
            uint n = midiInGetNumDevs();
            for (uint i = 0; i < n; i++) {
                MIDIINCAPS c = new MIDIINCAPS();
                if (midiInGetDevCaps((UIntPtr)i, ref c, (uint)Marshal.SizeOf(c)) == 0) l.Add(i + "|" + c.szPname);
            }
            return l.ToArray();
        }
        // indice -1 = abrir todas las controladoras
        public static string Abrir(int indice) {
            Cerrar();
            Error = "";
            uint n = midiInGetNumDevs();
            if (n == 0) { Error = "no se encontró ninguna controladora MIDI"; return Error; }
            List<uint> ids = new List<uint>();
            if (indice < 0) { for (uint i = 0; i < n; i++) ids.Add(i); }
            else if (indice < n) ids.Add((uint)indice);
            else { Error = "esa controladora ya no está conectada"; return Error; }
            foreach (uint i in ids) {
                IntPtr h;
                uint r = midiInOpen(out h, (UIntPtr)i, cb, IntPtr.Zero, CALLBACK_FUNCTION);
                if (r != 0) { Error = "Windows no pudo abrir la controladora (error " + r + ")"; continue; }
                midiInStart(h);
                manejos.Add(h);
            }
            if (manejos.Count == 0) { if (Error == "") Error = "no se pudo abrir la controladora"; return Error; }
            return "";
        }
        public static void Cerrar() {
            foreach (IntPtr h in manejos) { try { midiInStop(h); midiInClose(h); } catch { } }
            manejos.Clear();
            lock (cola) cola.Clear();
        }
        // Saca el siguiente mensaje: byte0=estado, byte1=dato1, byte2=dato2
        public static bool IntentarSacar(out int msg) {
            lock (cola) { if (cola.Count > 0) { msg = cola.Dequeue(); return true; } }
            msg = 0; return false;
        }
    }
}
