//go:build tesla

package handles

import "github.com/gin-gonic/gin"

// Passkeys do not exist in the lean Tesla build (it has no login at all).
// The handlers are never routed; they only keep the shared router compiling.
func BeginAuthnLogin(c *gin.Context)         { c.Status(404) }
func FinishAuthnLogin(c *gin.Context)        { c.Status(404) }
func BeginAuthnRegistration(c *gin.Context)  { c.Status(404) }
func FinishAuthnRegistration(c *gin.Context) { c.Status(404) }
func DeleteAuthnLogin(c *gin.Context)        { c.Status(404) }
func GetAuthnCredentials(c *gin.Context)     { c.Status(404) }
