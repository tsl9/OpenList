//go:build tesla

package offline_download

// Offline-download backends of the lean Tesla build: plain HTTP plus the
// cloud-side downloaders of the drives that are compiled in.
import (
	_ "github.com/OpenListTeam/OpenList/v4/internal/offline_download/115"
	_ "github.com/OpenListTeam/OpenList/v4/internal/offline_download/115_open"
	_ "github.com/OpenListTeam/OpenList/v4/internal/offline_download/123"
	_ "github.com/OpenListTeam/OpenList/v4/internal/offline_download/123_open"
	_ "github.com/OpenListTeam/OpenList/v4/internal/offline_download/http"
	_ "github.com/OpenListTeam/OpenList/v4/internal/offline_download/thunder"
)
