//go:build !tesla

package bootstrap

import (
	"gorm.io/driver/mysql"
	"gorm.io/driver/postgres"
	"gorm.io/gorm"
)

func openMySQL(dsn string, cfg *gorm.Config) (*gorm.DB, error) {
	return gorm.Open(mysql.Open(dsn), cfg)
}

func openPostgres(dsn string, cfg *gorm.Config) (*gorm.DB, error) {
	return gorm.Open(postgres.Open(dsn), cfg)
}
