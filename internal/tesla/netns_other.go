//go:build !linux

package tesla

import "net/http"

// AttachNetns is only meaningful on Linux.
func AttachNetns(srv *http.Server, port int) {}
