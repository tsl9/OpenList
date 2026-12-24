//go:build tesla

package net

import "io"

// newLimitedReadCloser is a dependency-free stand-in for rclone's
// readers.NewLimitedReadCloser: reads at most limit bytes (all if negative).
func newLimitedReadCloser(rc io.ReadCloser, limit int64) io.ReadCloser {
	if limit < 0 {
		return rc
	}
	return &limitedReadCloser{Reader: io.LimitReader(rc, limit), Closer: rc}
}

type limitedReadCloser struct {
	io.Reader
	io.Closer
}
