//go:build linux

package tesla

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"sync"
	"syscall"
	"time"

	log "github.com/sirupsen/logrus"
	"golang.org/x/sys/unix"
)

const (
	netnsDir      = "/var/run/netns"
	autoPattern   = "chromium*"
	watchInterval = 3 * time.Second
)

type nsID struct{ dev, ino uint64 }

type attached struct {
	id nsID
	l  net.Listener
}

type watcher struct {
	srv   *http.Server
	port  int
	spec  string
	state string

	mu      sync.Mutex
	live    map[string]*attached // netns path -> listener
	stopped bool
	lastErr map[string]string
}

// AttachNetns makes srv also accept connections on 127.0.0.1:port inside the
// network namespaces selected by OPENLIST_TESLA_NETNS. Namespaces are polled,
// so ones that appear (or are re-created) later are picked up automatically.
func AttachNetns(srv *http.Server, port int) {
	spec := strings.TrimSpace(os.Getenv(EnvNetns))
	if spec == "" || srv == nil || port <= 0 {
		return
	}
	w := &watcher{
		srv:     srv,
		port:    port,
		spec:    spec,
		state:   strings.TrimSpace(os.Getenv(EnvState)),
		live:    map[string]*attached{},
		lastErr: map[string]string{},
	}
	srv.RegisterOnShutdown(w.stop)
	log.Infof("tesla: exposing HTTP server on 127.0.0.1:%d inside network namespaces (%s)", port, spec)
	go w.run()
}

func (w *watcher) run() {
	for {
		w.mu.Lock()
		if w.stopped {
			w.mu.Unlock()
			return
		}
		changed := w.refresh()
		w.mu.Unlock()
		if changed {
			w.writeState()
		}
		time.Sleep(watchInterval)
	}
}

func (w *watcher) stop() {
	w.mu.Lock()
	w.stopped = true
	for p, a := range w.live {
		_ = a.l.Close()
		delete(w.live, p)
	}
	w.mu.Unlock()
	if w.state != "" {
		_ = os.Remove(w.state)
	}
}

func (w *watcher) candidates() []string {
	var out []string
	for _, item := range strings.Split(w.spec, ",") {
		item = strings.TrimSpace(item)
		switch {
		case item == "":
		case item == "auto":
			m, _ := filepath.Glob(filepath.Join(netnsDir, autoPattern))
			out = append(out, m...)
		case strings.HasPrefix(item, "/"):
			out = append(out, item)
		default:
			out = append(out, filepath.Join(netnsDir, item))
		}
	}
	sort.Strings(out)
	return out
}

func statNS(path string) (nsID, error) {
	var st unix.Stat_t
	if err := unix.Stat(path, &st); err != nil {
		return nsID{}, err
	}
	return nsID{dev: uint64(st.Dev), ino: st.Ino}, nil
}

// refresh reconciles listeners with the namespaces currently present.
// Must be called with w.mu held. Reports whether anything changed.
func (w *watcher) refresh() bool {
	changed := false
	self, _ := statNS("/proc/self/ns/net")
	seen := map[string]bool{}
	for _, p := range w.candidates() {
		id, err := statNS(p)
		if err != nil || id == self {
			continue
		}
		seen[p] = true
		if cur, ok := w.live[p]; ok {
			if cur.id == id {
				continue
			}
			// namespace was re-created under the same name
			_ = cur.l.Close()
			delete(w.live, p)
			changed = true
		}
		l, err := listenInNetns(p, fmt.Sprintf("127.0.0.1:%d", w.port))
		if err != nil {
			if w.lastErr[p] != err.Error() {
				w.lastErr[p] = err.Error()
				log.Warnf("tesla: cannot listen in netns %s: %v", p, err)
				changed = true
			}
			continue
		}
		delete(w.lastErr, p)
		w.live[p] = &attached{id: id, l: l}
		changed = true
		log.Infof("tesla: listening on %s inside netns %s", l.Addr(), p)
		go w.serve(p, l)
	}
	for p, a := range w.live {
		if !seen[p] {
			_ = a.l.Close()
			delete(w.live, p)
			changed = true
			log.Infof("tesla: netns %s is gone, listener closed", p)
		}
	}
	return changed
}

func (w *watcher) serve(path string, l net.Listener) {
	err := w.srv.Serve(l)
	if err != nil && !errors.Is(err, http.ErrServerClosed) && !errors.Is(err, net.ErrClosed) {
		log.Warnf("tesla: serving in netns %s stopped: %v", path, err)
	}
	w.mu.Lock()
	if cur, ok := w.live[path]; ok && cur.l == l {
		delete(w.live, path)
	}
	w.mu.Unlock()
}

type stateFile struct {
	PID       int               `json:"pid"`
	Port      int               `json:"port"`
	BaseURL   string            `json:"base_url"`
	Netns     []string          `json:"netns"`
	Errors    map[string]string `json:"errors,omitempty"`
	UpdatedAt int64             `json:"updated_at"`
}

func (w *watcher) writeState() {
	if w.state == "" {
		return
	}
	w.mu.Lock()
	if w.stopped {
		w.mu.Unlock()
		return
	}
	st := stateFile{
		PID:       os.Getpid(),
		Port:      w.port,
		BaseURL:   fmt.Sprintf("http://127.0.0.1:%d", w.port),
		Netns:     []string{},
		Errors:    map[string]string{},
		UpdatedAt: time.Now().Unix(),
	}
	for p := range w.live {
		st.Netns = append(st.Netns, filepath.Base(p))
	}
	for p, e := range w.lastErr {
		st.Errors[filepath.Base(p)] = e
	}
	w.mu.Unlock()
	sort.Strings(st.Netns)
	data, err := json.Marshal(st)
	if err != nil {
		return
	}
	tmp := fmt.Sprintf("%s.tmp.%d", w.state, os.Getpid())
	if err := os.WriteFile(tmp, append(data, '\n'), 0o644); err != nil {
		log.Warnf("tesla: cannot write state file: %v", err)
		return
	}
	_ = os.Rename(tmp, w.state)
}

// listenInNetns creates a TCP listener whose socket lives in the network
// namespace at nsPath. A socket keeps the namespace it was created in, so the
// calling thread only has to be inside the namespace for the socket() call.
func listenInNetns(nsPath, addr string) (net.Listener, error) {
	type result struct {
		l   net.Listener
		err error
	}
	ch := make(chan result, 1)
	go func() {
		// The namespace switch is per-thread: pin this goroutine to its
		// thread and only release the thread once it is back home. If the
		// way back fails the goroutine exits while still locked, which
		// makes the runtime discard the tainted thread.
		runtime.LockOSThread()
		orig, err := os.Open(fmt.Sprintf("/proc/self/task/%d/ns/net", unix.Gettid()))
		if err != nil {
			runtime.UnlockOSThread()
			ch <- result{nil, err}
			return
		}
		defer orig.Close()
		target, err := os.Open(nsPath)
		if err != nil {
			runtime.UnlockOSThread()
			ch <- result{nil, err}
			return
		}
		defer target.Close()
		if err := unix.Setns(int(target.Fd()), unix.CLONE_NEWNET); err != nil {
			runtime.UnlockOSThread()
			ch <- result{nil, fmt.Errorf("setns: %w", err)}
			return
		}
		lc := net.ListenConfig{Control: func(_, _ string, c syscall.RawConn) error {
			var serr error
			if err := c.Control(func(fd uintptr) {
				serr = unix.SetsockoptInt(int(fd), unix.SOL_SOCKET, unix.SO_REUSEADDR, 1)
			}); err != nil {
				return err
			}
			return serr
		}}
		l, lerr := lc.Listen(context.Background(), "tcp4", addr)
		if err := unix.Setns(int(orig.Fd()), unix.CLONE_NEWNET); err == nil {
			runtime.UnlockOSThread()
		} else {
			log.Errorf("tesla: cannot return to original netns, retiring thread: %v", err)
		}
		ch <- result{l, lerr}
	}()
	r := <-ch
	return r.l, r.err
}
