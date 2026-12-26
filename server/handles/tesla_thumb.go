//go:build tesla

package handles

import (
	"encoding/json"
	"io"
	"net/http"
	"strings"
	"time"

	"github.com/OpenListTeam/OpenList/v4/drivers/base"
	"github.com/OpenListTeam/OpenList/v4/internal/fs"
	"github.com/OpenListTeam/OpenList/v4/internal/model"
	"github.com/gin-gonic/gin"
)

var teslaThumbClient = &http.Client{Timeout: 20 * time.Second}

// TeslaThumb serves the thumbnail of a file or folder through the server:
// GET /api/tesla/thumb?path=/Emby/...
//
// The in-car manager cannot load remote covers itself: the request would come
// from the WebApp sandbox with the browser's own headers, while storages such
// as Emby expect the client identity configured on the storage.
func TeslaThumb(c *gin.Context) {
	p := c.Query("path")
	if p == "" {
		c.Status(http.StatusBadRequest)
		return
	}
	obj, err := fs.Get(c.Request.Context(), p, &fs.GetArgs{})
	if err != nil {
		c.Status(http.StatusNotFound)
		return
	}
	thumb, ok := model.GetThumb(obj)
	if !ok || !(strings.HasPrefix(thumb, "http://") || strings.HasPrefix(thumb, "https://")) {
		c.Status(http.StatusNotFound)
		return
	}
	req, err := http.NewRequestWithContext(c.Request.Context(), http.MethodGet, thumb, nil)
	if err != nil {
		c.Status(http.StatusBadGateway)
		return
	}
	req.Header.Set("User-Agent", teslaStorageUA(p))
	resp, err := teslaThumbClient.Do(req)
	if err != nil {
		c.Status(http.StatusBadGateway)
		return
	}
	defer resp.Body.Close()
	ct := resp.Header.Get("Content-Type")
	if resp.StatusCode != http.StatusOK || !strings.HasPrefix(ct, "image/") {
		c.Status(http.StatusNotFound)
		return
	}
	c.Header("Content-Type", ct)
	c.Header("Cache-Control", "private, max-age=86400")
	c.Status(http.StatusOK)
	_, _ = io.Copy(c.Writer, io.LimitReader(resp.Body, 8<<20))
}

// teslaStorageUA returns the User-Agent configured on the storage that owns
// path (a "user_agent" option), or the default one.
func teslaStorageUA(path string) string {
	storage, err := fs.GetStorage(path, &fs.GetStoragesArgs{})
	if err == nil {
		var add struct {
			UserAgent string `json:"user_agent"`
		}
		if json.Unmarshal([]byte(storage.GetStorage().Addition), &add) == nil {
			if ua := strings.TrimSpace(add.UserAgent); ua != "" {
				return ua
			}
		}
	}
	return base.UserAgent
}
