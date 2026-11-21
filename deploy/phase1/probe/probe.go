// Static syscall probe for the OpenShell sandbox runtime (linux/amd64).
// Build with: CGO_ENABLED=0 go build -o probe-static probe.go
package main

import (
	"fmt"
	"syscall"
	"unsafe"
)

const (
	sysGetrandom = 318 // x86_64
	sysOpenat    = 257
	sysIoctl     = 16
	sysSocket    = 41
	sysFork      = 57
	sysClone3    = 435
	sysExecveat  = 322
	atFDCWD      = ^uintptr(99)
	atEmptyPath  = 0x1000
	tiocSptlck   = 0x40045431
	tiocGptn     = 0x80045430
)

func report(name string, r1 uintptr, e syscall.Errno) {
	fmt.Printf("%-28s ret=%d errno=%d (%v)\n", name, int64(r1), int(e), e)
}

func main() {
	buf := make([]byte, 16)
	r, _, e := syscall.Syscall(sysGetrandom, uintptr(unsafe.Pointer(&buf[0])), uintptr(len(buf)), 0)
	report("getrandom", r, e)

	urandom, _ := syscall.BytePtrFromString("/dev/urandom")
	fd, _, e := syscall.Syscall6(sysOpenat, atFDCWD, uintptr(unsafe.Pointer(urandom)), uintptr(syscall.O_RDONLY), 0, 0, 0)
	report("openat /dev/urandom", fd, e)
	if int(fd) >= 0 {
		var b [8]byte
		r, _, e = syscall.Syscall(syscall.SYS_READ, fd, uintptr(unsafe.Pointer(&b[0])), uintptr(len(b)))
		report("read /dev/urandom", r, e)
		_ = syscall.Close(int(fd))
	}

	ptmx, _ := syscall.BytePtrFromString("/dev/ptmx")
	fd, _, e = syscall.Syscall6(sysOpenat, atFDCWD, uintptr(unsafe.Pointer(ptmx)), uintptr(syscall.O_RDWR|syscall.O_NOCTTY), 0, 0, 0)
	report("openat /dev/ptmx", fd, e)
	if int(fd) >= 0 {
		var unlock int32
		r, _, e = syscall.Syscall(sysIoctl, fd, uintptr(tiocSptlck), uintptr(unsafe.Pointer(&unlock)))
		report("ioctl TIOCSPTLCK", r, e)
		var n int32
		r, _, e = syscall.Syscall(sysIoctl, fd, uintptr(tiocGptn), uintptr(unsafe.Pointer(&n)))
		report("ioctl TIOCGPTN", r, e)
		_ = syscall.Close(int(fd))
	}

	fd, _, e = syscall.Syscall(sysSocket, uintptr(syscall.AF_UNIX), uintptr(syscall.SOCK_STREAM), 0)
	report("socket AF_UNIX", fd, e)
	if int(fd) >= 0 {
		_ = syscall.Close(int(fd))
	}
	fd, _, e = syscall.Syscall(sysSocket, uintptr(syscall.AF_INET), uintptr(syscall.SOCK_STREAM), 0)
	report("socket AF_INET", fd, e)
	if int(fd) >= 0 {
		_ = syscall.Close(int(fd))
	}

	pid, _, e := syscall.RawSyscall(sysFork, 0, 0, 0)
	report("fork", pid, e)
	if pid == 0 {
		syscall.Exit(0)
	}

	r, _, e = syscall.Syscall(sysClone3, 0, 0, 0)
	report("clone3", r, e)

	empty, _ := syscall.BytePtrFromString("")
	r, _, e = syscall.Syscall6(sysExecveat, ^uintptr(0), uintptr(unsafe.Pointer(empty)), 0, 0, uintptr(atEmptyPath), 0)
	report("execveat+AT_EMPTY", r, e)
}
