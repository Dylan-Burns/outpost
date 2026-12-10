package server

import (
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"net/http"
	"time"

	"github.com/Dylan-Burns/outpost/node/internal/state"
)

// In the Apple app the node runs inside the app, on the device of the one
// person who uses it. There is no setup code, password or sign-in. The app
// makes two random tokens each time it starts and hands each to one of its
// web views as a cookie: the owner's to the dashboard, the reader's to the
// view that shows archive pages. Archive pages run their own scripts, so
// they never hold the owner's.
const (
	ownerCookie  = "outpost_owner"
	readerCookie = "outpost_reader"
)

// embedded reports whether the node runs inside the Apple app.
func (s *Server) embedded() bool { return s.OwnerToken != "" }

// carries reports whether the request has a cookie of that name with exactly
// that value.
func carries(r *http.Request, name, want string) bool {
	if want == "" {
		return false
	}
	ok := false
	for _, c := range r.Cookies() {
		if c.Name == name && subtle.ConstantTimeCompare([]byte(c.Value), []byte(want)) == 1 {
			ok = true
		}
	}
	return ok
}

// ownerSession is the session of the person holding the device. Its CSRF
// token is derived from the owner token, so it is as secret and lasts as
// long.
func (s *Server) ownerSession() state.Session {
	sum := sha256.Sum256([]byte("csrf:" + s.OwnerToken))
	now := time.Now()
	return state.Session{CSRF: base64.RawURLEncoding.EncodeToString(sum[:]), Created: now, Expires: now.Add(sessionLife)}
}

// isReader reports whether the request comes from the app's reader view.
func (s *Server) isReader(r *http.Request) bool {
	return s.embedded() && carries(r, readerCookie, s.ReaderToken)
}

// account wraps the handlers for claiming, signing in and passwords, none
// of which exist inside the app.
func (s *Server) account(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if s.embedded() {
			writeErr(w, http.StatusNotFound, "not used on this device")
			return
		}
		next(w, r)
	}
}
