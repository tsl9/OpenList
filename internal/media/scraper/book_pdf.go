//go:build !tesla

package scraper

import (
	"bytes"
	"errors"
	"image/jpeg"
	"time"

	"github.com/go-pdfkit/reader"
	"github.com/go-pdfkit/render"
)

// renderPDFFirstPage 用 go-pdfkit/render 渲染 PDF 第 1 页并缩放到封面尺寸。
//
// MaxPixels 限制页面输出像素，MaxDuration 只约束渲染阶段。
// reader.Open 的内部解压仍缺少硬预算，并发上限不能代替单任务资源限制。
var pdfRenderSem = make(chan struct{}, 2)

func renderPDFFirstPage(data []byte) []byte {
	pdfRenderSem <- struct{}{}
	defer func() { <-pdfRenderSem }()
	doc, err := reader.Open(data)
	if err != nil || doc.PageCount() < 1 {
		return nil
	}
	img, err := render.Page(doc, 1, render.Options{
		Scale:       1, // 72 DPI 足够当封面，后面再缩到 300px
		MaxPixels:   20_000_000,
		MaxDuration: 8 * time.Second,
	})
	// ErrTimedOut 会返回「画了一半」的图，仍然可用；其他错误放弃
	if img == nil || (err != nil && !errors.Is(err, render.ErrTimedOut)) {
		return nil
	}
	thumb := boundedCoverThumbnail(img.ToNRGBA())
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, thumb, &jpeg.Options{Quality: 80}); err != nil {
		return nil
	}
	return buf.Bytes()
}
