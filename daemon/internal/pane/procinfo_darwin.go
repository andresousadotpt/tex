package pane

/*
#include <libproc.h>
#include <string.h>

static int tex_pid_cwd(int pid, char *buf, int len) {
	struct proc_vnodepathinfo vpi;
	int r = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vpi, sizeof(vpi));
	if (r <= 0) return -1;
	strlcpy(buf, vpi.pvi_cdir.vip_path, len);
	return 0;
}
*/
import "C"

import (
	"os"
	"unsafe"

	"golang.org/x/sys/unix"
)

// processCwd returns pid's current working directory via proc_pidinfo.
func processCwd(pid int) string {
	if pid <= 0 {
		return ""
	}
	buf := make([]byte, C.MAXPATHLEN)
	if C.tex_pid_cwd(C.int(pid), (*C.char)(unsafe.Pointer(&buf[0])), C.int(len(buf))) != 0 {
		return ""
	}
	return C.GoString((*C.char)(unsafe.Pointer(&buf[0])))
}

// processName returns pid's short command name.
func processName(pid int) string {
	if pid <= 0 {
		return ""
	}
	buf := make([]byte, 256)
	n := C.proc_name(C.int(pid), unsafe.Pointer(&buf[0]), C.uint32_t(len(buf)))
	if n <= 0 {
		return ""
	}
	return string(buf[:n])
}

// foregroundPgrp returns the foreground process group of the pty.
func foregroundPgrp(f *os.File) int {
	if f == nil {
		return 0
	}
	pg, err := unix.IoctlGetInt(int(f.Fd()), unix.TIOCGPGRP)
	if err != nil {
		return 0
	}
	return pg
}
