package middlewares

import (
	"github.com/OpenListTeam/OpenList/v4/internal/conf"
	"github.com/OpenListTeam/OpenList/v4/internal/op"
	"github.com/OpenListTeam/OpenList/v4/internal/tesla"
	"github.com/OpenListTeam/OpenList/v4/server/common"
	"github.com/gin-gonic/gin"
)

// leanAdmin implements the lean Tesla build's access model: the server is
// only reachable from the car itself (loopback), so there are no accounts to
// log into and every request runs as the built-in admin.
// It reports whether it handled the request.
func leanAdmin(c *gin.Context) bool {
	if !tesla.Lean {
		return false
	}
	admin, err := op.GetAdmin()
	if err != nil {
		common.ErrorResp(c, err, 500)
		c.Abort()
		return true
	}
	common.GinAppendValues(c, conf.UserKey, admin)
	c.Next()
	return true
}
