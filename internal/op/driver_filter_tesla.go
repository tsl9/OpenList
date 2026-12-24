//go:build tesla

package op

// A few driver packages are still linked into the lean Tesla build because
// other packages reference their types (offline download, search). They are
// not part of the supported set, so keep them out of the driver registry.
var hiddenDrivers = map[string]bool{
	"OpenList":             true,
	"PikPak":               true,
	"GuangYaPan":           true,
	"ThunderX":             true,
	"ThunderXExpert":       true,
	"ThunderBrowser":       true,
	"ThunderBrowserExpert": true,
}

func driverHidden(name string) bool { return hiddenDrivers[name] }
