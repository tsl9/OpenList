//go:build tesla

package cmd

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"os/exec"
	"strings"
	"time"

	"github.com/OpenListTeam/OpenList/v4/internal/tesla"
	"github.com/spf13/cobra"
)

// teslaBridgeCmd provides the host-command bridge that the manager WebApp uses,
// for installs that do NOT run PlaidBox. It mimics the subset of the PlaidBox
// Host Bridge the manager UI relies on (POST /api/v2/bridge/exec and /theme),
// so the same index.html drives the service with or without PlaidBox.
//
// It is reachable only from the car itself: it listens on 127.0.0.1 in the host
// network namespace and inside every Chromium WebApp namespace (so the manager
// page, which runs in its own namespace, can reach it). Unlike PlaidBox's bridge
// it never runs an arbitrary command — only subcommands of the packaged
// backend/helper.sh — which is all the manager UI ever asks for.
var (
	bridgePort    int
	bridgeHelper  string
	bridgeTheme   string
	bridgeTimeout int
	bridgeWatch   int
)

var teslaBridgeCmd = &cobra.Command{
	Use:    "tesla-bridge",
	Short:  "Host-command bridge for the Tesla manager WebApp (no PlaidBox)",
	Hidden: true,
	Run: func(cmd *cobra.Command, args []string) {
		if bridgeHelper == "" {
			fmt.Fprintln(os.Stderr, "tesla-bridge: --helper is required")
			os.Exit(2)
		}
		mux := http.NewServeMux()
		mux.HandleFunc("/api/v2/bridge/exec", bridgeExec)
		mux.HandleFunc("/api/v2/bridge/theme", bridgeThemeHandler)
		mux.HandleFunc("/ping", func(w http.ResponseWriter, _ *http.Request) {
			_, _ = w.Write([]byte("pong"))
		})
		srv := &http.Server{Handler: withCORS(mux)}
		tesla.AttachNetns(srv, bridgePort)
		if bridgeWatch > 0 {
			// Keep the companion service alive independently of it: this process
			// is detached (setsid), so it survives the service being killed and
			// brings it back. helper ensure is a no-op when the user stopped it.
			go func() {
				for {
					time.Sleep(time.Duration(bridgeWatch) * time.Second)
					c := exec.Command("/bin/bash", bridgeHelper, "ensure")
					c.Stdin = nil
					_ = c.Run()
				}
			}()
		}
		addr := fmt.Sprintf("127.0.0.1:%d", bridgePort)
		fmt.Printf("tesla-bridge listening on %s (helper=%s)\n", addr, bridgeHelper)
		srv.Addr = addr
		if err := srv.ListenAndServe(); err != nil {
			fmt.Fprintf(os.Stderr, "tesla-bridge: %v\n", err)
			os.Exit(1)
		}
	},
}

func init() {
	RootCmd.AddCommand(teslaBridgeCmd)
	teslaBridgeCmd.Flags().IntVar(&bridgePort, "port", 5245, "port to listen on (host + every Chromium netns)")
	teslaBridgeCmd.Flags().StringVar(&bridgeHelper, "helper", "", "path to backend/helper.sh")
	teslaBridgeCmd.Flags().StringVar(&bridgeTheme, "theme", "auto", "fallback UI theme when the car bus is unavailable: auto|day|night")
	teslaBridgeCmd.Flags().IntVar(&bridgeTimeout, "timeout", 12, "helper command timeout in seconds")
	teslaBridgeCmd.Flags().IntVar(&bridgeWatch, "watch", 0, "if >0, every N seconds run `helper ensure` to keep the service up (0 disables)")
}

type bridgeExecReq struct {
	HelperArgs string `json:"helper_args"`
}

// The manager page runs on the car's static-http port and calls this bridge on
// another port, so every request is cross-origin and the browser sends a
// preflight. Answer it and tag every response.
func withCORS(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("Access-Control-Allow-Origin", "*")
		h.Set("Access-Control-Allow-Methods", "POST, GET, OPTIONS")
		h.Set("Access-Control-Allow-Headers", "Content-Type")
		h.Set("Access-Control-Max-Age", "600")
		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		next.ServeHTTP(w, r)
	})
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Access-Control-Allow-Origin", "*")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func bridgeExec(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, 405, map[string]any{"ok": false, "message": "POST only"})
		return
	}
	var req bridgeExecReq
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeJSON(w, 400, map[string]any{"ok": false, "message": "bad request"})
		return
	}
	// Only the packaged helper, and only as separate arguments: the request
	// never reaches a shell, so there is nothing to inject into.
	fields := strings.Fields(strings.TrimSpace(req.HelperArgs))
	if len(fields) == 0 {
		writeJSON(w, 400, map[string]any{"ok": false, "message": "empty command"})
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Duration(bridgeTimeout)*time.Second)
	defer cancel()
	c := exec.CommandContext(ctx, "/bin/bash", append([]string{bridgeHelper}, fields...)...)
	c.Stdin = nil
	out, err := c.CombinedOutput()
	code := 0
	if err != nil {
		if ee, ok := err.(*exec.ExitError); ok {
			code = ee.ExitCode()
		} else {
			code = 1
		}
	}
	writeJSON(w, 200, map[string]any{
		"ok":        code == 0,
		"uid":       os.Getuid(),
		"exit_code": code,
		"stdout":    strings.TrimRight(string(out), "\n"),
	})
}

func bridgeThemeHandler(w http.ResponseWriter, _ *http.Request) {
	eff := bridgeTheme
	if eff != "day" && eff != "night" {
		eff = "night"
	}
	writeJSON(w, 200, map[string]any{
		"ok":       true,
		"ui_theme": map[string]any{"mode": bridgeTheme, "effective_theme": eff},
	})
}
