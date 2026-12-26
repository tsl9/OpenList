//go:build !tesla

package handles

import "github.com/gin-gonic/gin"

// TeslaThumb only exists in the tesla build; it is never routed here.
func TeslaThumb(c *gin.Context) { c.Status(404) }

// TeslaBackup only exists in the tesla build; it is never routed here.
func TeslaBackup(c *gin.Context) { c.Status(404) }
