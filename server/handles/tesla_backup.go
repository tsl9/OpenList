//go:build tesla

package handles

import (
	"net/http"
	"os"
	"path/filepath"
	"strings"

	"github.com/OpenListTeam/OpenList/v4/cmd/flags"
	"github.com/OpenListTeam/OpenList/v4/internal/db"
	"github.com/OpenListTeam/OpenList/v4/server/common"
	"github.com/gin-gonic/gin"
)

// TeslaBackup writes a consistent snapshot of the SQLite database to a file:
// POST /api/tesla/backup {"path": "/abs/path/snapshot.db"}
//
// The companion service uses it to mirror the configuration to the USB stick.
// Copying data.db directly would race with the write-ahead log; VACUUM INTO
// produces a complete, self-contained database instead. The target must be a
// .db file next to the data directory, so this cannot write anywhere else.
func TeslaBackup(c *gin.Context) {
	var req struct {
		Path string `json:"path"`
	}
	if err := c.ShouldBindJSON(&req); err != nil {
		common.ErrorResp(c, err, http.StatusBadRequest)
		return
	}
	target := filepath.Clean(req.Path)
	root := filepath.Dir(filepath.Clean(flags.DataDir))
	if !filepath.IsAbs(target) || filepath.Ext(target) != ".db" || !strings.HasPrefix(target, root+string(filepath.Separator)) {
		common.ErrorStrResp(c, "backup target must be a .db file inside "+root, http.StatusBadRequest)
		return
	}
	// VACUUM INTO refuses to overwrite
	if err := os.Remove(target); err != nil && !os.IsNotExist(err) {
		common.ErrorResp(c, err, http.StatusInternalServerError)
		return
	}
	if err := db.GetDb().Exec("VACUUM INTO ?", target).Error; err != nil {
		common.ErrorResp(c, err, http.StatusInternalServerError)
		return
	}
	st, err := os.Stat(target)
	if err != nil {
		common.ErrorResp(c, err, http.StatusInternalServerError)
		return
	}
	common.SuccessResp(c, gin.H{"path": target, "size": st.Size()})
}
