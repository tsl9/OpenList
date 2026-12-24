//go:build !tesla

package tesla

// Lean is true in the slimmed-down in-car build (`go build -tags tesla`).
const Lean = false
