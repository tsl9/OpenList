//go:build tesla

package server

import "github.com/gin-gonic/gin"

func _pprof(*gin.RouterGroup) {}
