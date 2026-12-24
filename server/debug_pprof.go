//go:build !tesla

package server

import (
	"net/http"
	_ "net/http/pprof"

	"github.com/gin-gonic/gin"
)

func _pprof(g *gin.RouterGroup) {
	g.Any("/*name", gin.WrapH(http.DefaultServeMux))
}
