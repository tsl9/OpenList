//go:build tesla

package local

import (
	"bytes"
	"errors"
)

// There is no ffmpeg on the car, so the lean Tesla build has no video thumbnails.
func (d *Local) GetSnapshot(string) (*bytes.Buffer, error) {
	return nil, errors.New("video thumbnails are not available in the tesla build")
}
