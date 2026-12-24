//go:build tesla

package scraper

// The lean Tesla build ships without the PDF renderer (and its embedded
// fonts); PDF covers fall back to the first embedded JPEG.
func renderPDFFirstPage([]byte) []byte { return nil }
