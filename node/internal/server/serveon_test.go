package server

import (
	"context"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// The Apple app opens the listeners itself (on ports it chooses, and again
// after the app has been in the background), and hands them to the server.
func TestServeOnUsesListeners(t *testing.T) {
	e := newEnv(t)
	dash, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	lib, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() { done <- e.s.ServeOn(ctx, dash, lib) }()
	resp, err := http.Get("http://" + dash.Addr().String() + "/api/status")
	if err != nil {
		t.Fatal(err)
	}
	b, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != 200 || len(b) == 0 {
		t.Fatalf("status on the given listener: %d %s", resp.StatusCode, b)
	}
	cancel()
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("ServeOn returned %v after cancel", err)
		}
	case <-time.After(6 * time.Second):
		t.Fatal("ServeOn did not return after cancel")
	}
	if _, err := net.DialTimeout("tcp", dash.Addr().String(), time.Second); err == nil {
		t.Fatal("the dashboard listener is still open after ServeOn returned")
	}
}

// A client that stops reading a long download does not keep the server
// running after ServeOn returns (the Apple app suspending mid-download).
func TestServeOnClosesStuckConnections(t *testing.T) {
	e := newEnv(t)
	big := make([]byte, 160<<20)
	if err := os.WriteFile(filepath.Join(e.s.MapsDir, "world.pmtiles"), big, 0o644); err != nil {
		t.Fatal(err)
	}
	dash, _ := net.Listen("tcp", "127.0.0.1:0")
	lib, _ := net.Listen("tcp", "127.0.0.1:0")
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() { done <- e.s.ServeOn(ctx, dash, lib) }()
	conn, err := net.Dial("tcp", dash.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	fmt.Fprintf(conn, "GET /maps/files/world.pmtiles HTTP/1.1\r\nHost: x\r\n\r\n")
	time.Sleep(300 * time.Millisecond) // the server is now blocked writing to a client that does not read
	cancel()
	select {
	case <-done:
	case <-time.After(8 * time.Second):
		t.Fatal("ServeOn did not return")
	}
	// The stuck connection must have been closed: what arrives is what was
	// already buffered, far less than the whole file, and then the end.
	conn.SetReadDeadline(time.Now().Add(20 * time.Second))
	n, err := io.Copy(io.Discard, conn)
	if err != nil {
		t.Fatalf("reading the stuck connection: %v", err)
	}
	if n >= int64(len(big)) {
		t.Fatalf("the whole file (%d bytes) was still sent after ServeOn returned", n)
	}
}
