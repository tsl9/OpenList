// Package tesla contains the small amount of glue that lets OpenList run as a
// background service on a Tesla infotainment computer (PlaidBox L4 companion
// service).
//
// On the car every Chromium WebApp is confined to its own network namespace
// (/var/run/netns/chromium, chromium-nointernet, ...), so a daemon that only
// listens in the host namespace is invisible to them even on 127.0.0.1.
// AttachNetns makes the HTTP server additionally listen on the loopback
// interface of those namespaces, so any other in-car app can talk to OpenList
// at http://127.0.0.1:<port>.
//
// Everything here is opt-in through environment variables and is a no-op on
// other systems:
//
//	OPENLIST_TESLA_NETNS  "auto" (watch /var/run/netns/chromium*), or a comma
//	                      separated list of namespace names / absolute paths.
//	                      Empty or unset disables the feature.
//	OPENLIST_TESLA_STATE  optional path of a JSON file describing the live
//	                      listeners (consumed by the manager UI and by other
//	                      apps for service discovery).
package tesla

const (
	EnvNetns = "OPENLIST_TESLA_NETNS"
	EnvState = "OPENLIST_TESLA_STATE"
)
