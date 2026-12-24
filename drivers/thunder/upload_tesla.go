//go:build tesla

package thunder

import (
	"context"

	"github.com/OpenListTeam/OpenList/v4/internal/driver"
	"github.com/OpenListTeam/OpenList/v4/internal/errs"
	"github.com/OpenListTeam/OpenList/v4/internal/model"
)

// The lean Tesla build leaves out the S3 SDK, so uploading new (not instantly
// transferable) files to Thunder is not available there.
func uploadResumable(context.Context, resumableParams, model.FileStreamer, driver.UpdateProgress) error {
	return errs.NotSupport
}
