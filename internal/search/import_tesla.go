//go:build tesla

package search

// The lean Tesla build only keeps the built-in database index.
import (
	_ "github.com/OpenListTeam/OpenList/v4/internal/search/db"
	_ "github.com/OpenListTeam/OpenList/v4/internal/search/db_non_full_text"
)
