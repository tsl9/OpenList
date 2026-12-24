//go:build tesla

package bootstrap

import (
	"errors"

	"gorm.io/gorm"
)

var errSQLiteOnly = errors.New("the lean Tesla build only supports the built-in sqlite3 database")

func openMySQL(string, *gorm.Config) (*gorm.DB, error)    { return nil, errSQLiteOnly }
func openPostgres(string, *gorm.Config) (*gorm.DB, error) { return nil, errSQLiteOnly }
