package server

import (
	"context"
	"io"
	"net"
	"net/http"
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
