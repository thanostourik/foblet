package peer

import (
	"bufio"
	"errors"
	"fmt"
	"net"
	"os"
	"strconv"
	"strings"

	"golang.org/x/sys/unix"
)

type Caller struct {
	UID, PID int
	Program  string
}

func UnixCaller(conn net.Conn) (Caller, error) {
	unixConn, ok := conn.(*net.UnixConn)
	if !ok {
		return Caller{}, errors.New("not a Unix socket connection")
	}
	raw, err := unixConn.SyscallConn()
	if err != nil {
		return Caller{}, err
	}
	var cred *unix.Ucred
	var credErr error
	if err := raw.Control(func(fd uintptr) {
		cred, credErr = unix.GetsockoptUcred(int(fd), unix.SOL_SOCKET, unix.SO_PEERCRED)
	}); err != nil {
		return Caller{}, err
	}
	if credErr != nil {
		return Caller{}, credErr
	}
	// the name cannot be read when the program has ended, or /proc is mounted with hidepid
	program, _ := os.ReadFile("/proc/" + strconv.Itoa(int(cred.Pid)) + "/comm")
	return Caller{UID: int(cred.Uid), PID: int(cred.Pid), Program: strings.TrimSuffix(string(program), "\n")}, nil
}

func LoopbackUID(conn net.Conn) (int, error) {
	client, ok := conn.RemoteAddr().(*net.TCPAddr)
	if !ok {
		return 0, errors.New("not a TCP connection")
	}
	server := conn.LocalAddr().(*net.TCPAddr)
	if client.IP.To4() == nil {
		return socketOwner("/proc/net/tcp6", procAddress(client.IP, client.Port), procAddress(server.IP, server.Port))
	}
	uid, err := socketOwner("/proc/net/tcp", procAddress(client.IP.To4(), client.Port), procAddress(server.IP.To4(), server.Port))
	if errors.Is(err, errNotListed) {
		// Java and .NET reach an IPv4 address through an IPv6 socket, which is in the IPv6 list
		return socketOwner("/proc/net/tcp6", procAddress(client.IP.To16(), client.Port), procAddress(server.IP.To16(), server.Port))
	}
	return uid, err
}

var errNotListed = errors.New("the calling socket is not in the kernel's list of TCP sockets")

func socketOwner(table, local, remote string) (int, error) {
	sockets, err := os.Open(table)
	if err != nil {
		return 0, err
	}
	defer sockets.Close()
	scanner := bufio.NewScanner(sockets)
	for scanner.Scan() {
		fields := strings.Fields(scanner.Text())
		if len(fields) > 7 && fields[1] == local && fields[2] == remote {
			return strconv.Atoi(fields[7])
		}
	}
	if err := scanner.Err(); err != nil {
		return 0, err
	}
	return 0, errNotListed
}

// /proc/net/tcp prints each 4 bytes as one number in the machine's byte order, which is
// little-endian on every platform foblet builds for
func procAddress(ip net.IP, port int) string {
	var text strings.Builder
	for word := 0; word < len(ip); word += 4 {
		fmt.Fprintf(&text, "%02X%02X%02X%02X", ip[word+3], ip[word+2], ip[word+1], ip[word])
	}
	fmt.Fprintf(&text, ":%04X", port)
	return text.String()
}
