package main

import (
	"embed"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"
	"unicode/utf16"
	"unsafe"
)

//go:embed all:payload
var payload embed.FS

var AppName = "app"
var Title = "Instalador"
var Task = "app actualizacion"
var Icon = ""

var (
	user32      = syscall.NewLazyDLL("user32.dll")
	pMsgBox     = user32.NewProc("MessageBoxW")
	pFindWindow = user32.NewProc("FindWindowW")
	pPostMsg    = user32.NewProc("PostMessageW")
	logp        string
)

func u16(s string) *uint16 { p, _ := syscall.UTF16PtrFromString(s); return p }

func box(text, title string, flags uintptr) {
	pMsgBox.Call(0, uintptr(unsafe.Pointer(u16(text))), uintptr(unsafe.Pointer(u16(title))), flags|0x10000|0x40000)
}

func logf(f string, a ...interface{}) {
	h, err := os.OpenFile(logp, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644)
	if err == nil {
		fmt.Fprintf(h, "%s %s\n", time.Now().Format("2006-01-02T15:04:05"), fmt.Sprintf(f, a...))
		h.Close()
	}
}

func run(name string, args ...string) error {
	c := exec.Command(name, args...)
	c.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: 0x08000000}
	out, err := c.CombinedOutput()
	if err != nil {
		logf("%s fallo: %v %s", name, err, strings.TrimSpace(string(out)))
	}
	return err
}

func writeVBS(path, text string) error {
	u := utf16.Encode([]rune(text))
	b := []byte{0xFF, 0xFE}
	for _, v := range u {
		b = append(b, byte(v), byte(v>>8))
	}
	return os.WriteFile(path, b, 0o644)
}

func main() {
	logp = filepath.Join(os.TempDir(), AppName+"-instalacion.log")
	inst := Title + " - instalando"
	go box("Instalando "+Title+". Espera unos segundos, se abrirá solo al terminar.", inst, 0x40)
	time.Sleep(300 * time.Millisecond)
	cerrar := func() {
		h, _, _ := pFindWindow.Call(0, uintptr(unsafe.Pointer(u16(inst))))
		if h != 0 {
			pPostMsg.Call(h, 0x0010, 0, 0)
		}
		time.Sleep(300 * time.Millisecond)
	}
	fallo := func(m string) {
		logf("ERROR: %s", m)
		cerrar()
		box("No se pudo instalar "+Title+". "+m+" Registro: "+logp, Title+" - error", 0x10)
		os.Exit(1)
	}
	logf("Inicio instalador nativo de %s", Title)

	// Carpeta de destino, con alternativas
	cands := []string{}
	if v := os.Getenv("LOCALAPPDATA"); v != "" {
		cands = append(cands, filepath.Join(v, "Programs", Title))
	}
	if v := os.Getenv("APPDATA"); v != "" {
		cands = append(cands, filepath.Join(v, Title))
	}
	if v := os.Getenv("USERPROFILE"); v != "" {
		cands = append(cands, filepath.Join(v, Title))
	}
	cands = append(cands, filepath.Join(os.TempDir(), Title))
	dest := ""
	var lastErr error
	for _, c := range cands {
		if e := os.MkdirAll(c, 0o755); e != nil {
			lastErr = e
			logf("No se pudo crear %s: %v", c, e)
			continue
		}
		t := filepath.Join(c, ".prueba")
		if e := os.WriteFile(t, []byte("x"), 0o644); e != nil {
			lastErr = e
			logf("No se puede escribir en %s: %v", c, e)
			continue
		}
		os.Remove(t)
		dest = c
		break
	}
	if dest == "" {
		fallo(fmt.Sprintf("No se pudo escribir en ninguna carpeta (%v).", lastErr))
	}
	logf("Destino %s", dest)
	_, errPrev := os.Stat(filepath.Join(dest, "Lanzar.vbs"))
	esActualizacion := errPrev == nil

	// Avisar en voz alta ANTES de cerrar la app: en una actualización automática el
	// programa se cierra de repente, y sin aviso parece que se dañó.
	if esActualizacion {
		run("powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command",
			"(New-Object -ComObject SAPI.SpVoice).Speak('El Mix se cierra un momento para actualizarse y vuelve a abrir solo. No apagues la computadora.', 0) | Out-Null")
	}
	// Cerrar la app si esta abierta (si no, Windows bloquea NAudio.Core.dll y otros archivos)
	if esActualizacion {
		ps := "Get-CimInstance Win32_Process | Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -and ($_.CommandLine -like '*Mix.ps1*' -or $_.CommandLine -like '*Lanzar.vbs*') -and $_.CommandLine -like '*" + strings.ReplaceAll(filepath.Base(dest), "'", "''") + "*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }"
		run("powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", ps)
		time.Sleep(1500 * time.Millisecond)
		logf("App cerrada antes de actualizar (si estaba abierta)")
	}

	// Copiar archivos
	n := 0
	err := fs.WalkDir(payload, "payload", func(p string, d fs.DirEntry, e error) error {
		if e != nil {
			return e
		}
		rel, _ := filepath.Rel("payload", p)
		if rel == "." || strings.EqualFold(rel, "Instalar.ps1") {
			return nil
		}
		dst := filepath.Join(dest, rel)
		if d.IsDir() {
			return os.MkdirAll(dst, 0o755)
		}
		b, e := payload.ReadFile(p)
		if e != nil {
			return fmt.Errorf("leer %s: %v", rel, e)
		}
		var e2 error
		for i := 0; i < 6; i++ {
			if e2 = os.WriteFile(dst, b, 0o644); e2 == nil {
				break
			}
			time.Sleep(1 * time.Second)
		}
		if e2 != nil {
			return fmt.Errorf("copiar %s a %s: %v", rel, dest, e2)
		}
		n++
		return nil
	})
	if err != nil {
		fallo("Falló la copia de archivos: " + err.Error())
	}
	logf("Copiados %d archivos", n)

	// Accesos directos (con wscript, sin PowerShell)
	prog := filepath.Join(os.Getenv("APPDATA"), "Microsoft", "Windows", "Start Menu", "Programs", Title)
	desk := filepath.Join(os.Getenv("USERPROFILE"), "Desktop")
	if v := os.Getenv("OneDrive"); v != "" {
		if _, e := os.Stat(filepath.Join(v, "Desktop")); e == nil {
			desk = filepath.Join(v, "Desktop")
		}
	}
	os.MkdirAll(prog, 0o755)
	q := func(s string) string { return strings.ReplaceAll(s, `"`, `""`) }
	icon := ""
	if Icon != "" {
		icon = filepath.Join(dest, Icon)
	}
	vb := "On Error Resume Next\r\nSet sh = CreateObject(\"WScript.Shell\")\r\n"
	for _, r := range []string{filepath.Join(prog, Title+".lnk"), filepath.Join(desk, Title+".lnk")} {
		vb += fmt.Sprintf("Set a = sh.CreateShortcut(\"%s\")\r\na.TargetPath = \"wscript.exe\"\r\na.Arguments = \"\"\"%s\"\"\"\r\na.WorkingDirectory = \"%s\"\r\na.Description = \"%s - creado por Osvaldo Luis Ortiz Martínez\"\r\n", q(r), q(filepath.Join(dest, "Lanzar.vbs")), q(dest), q(Title))
		if icon != "" {
			vb += fmt.Sprintf("a.IconLocation = \"%s\"\r\n", q(icon))
		}
		vb += "a.Save\r\n"
	}
	vb += fmt.Sprintf("Set d = sh.CreateShortcut(\"%s\")\r\nd.TargetPath = \"powershell.exe\"\r\nd.Arguments = \"-NoProfile -ExecutionPolicy Bypass -File \"\"%s\"\"\"\r\nd.Save\r\n", q(filepath.Join(prog, "Desinstalar "+Title+".lnk")), q(filepath.Join(dest, "Desinstalar.ps1")))
	tmp, _ := os.MkdirTemp("", AppName+"-")
	vp := filepath.Join(tmp, "accesos.vbs")
	if e := writeVBS(vp, vb); e != nil {
		logf("No se pudo escribir accesos.vbs: %v", e)
	} else {
		run("wscript.exe", "//B", "//Nologo", vp)
	}
	os.RemoveAll(tmp)

	// Tarea de actualización cada 90 minutos
	cmdline := `powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "` + filepath.Join(dest, "Comprobar-Actualizacion.ps1") + `"`
	if run("schtasks.exe", "/create", "/f", "/tn", Task, "/tr", cmdline, "/sc", "minute", "/mo", "90", "/it") == nil {
		logf("Tarea programada creada")
	}

	cerrar()
	// Reabrir SIEMPRE, también al actualizar: la actualización debe dejar el programa abierto.
	c := exec.Command("wscript.exe", filepath.Join(dest, "Lanzar.vbs"))
	c.Dir = dest
	if e := c.Start(); e != nil {
		logf("No se pudo abrir la app: %v", e)
	}
	if !esActualizacion {
		box(Title+" quedó instalado en "+dest+". Se abrirá ahora. Búscalo también en el menú Inicio y en el escritorio.", Title, 0x40)
	}
}
