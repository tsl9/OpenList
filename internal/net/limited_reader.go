//go:build !tesla

package net

import (
	"io"

	"github.com/rclone/rclone/lib/readers"
)

func newLimitedReadCloser(rc io.ReadCloser, limit int64) io.ReadCloser {
	return readers.NewLimitedReadCloser(rc, limit)
}
