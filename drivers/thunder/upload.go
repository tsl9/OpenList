package thunder

import "time"

// resumableParams mirrors UploadTaskResponse.Resumable.Params.
type resumableParams struct {
	AccessKeyID     string
	AccessKeySecret string
	Bucket          string
	Endpoint        string
	Expiration      time.Time
	Key             string
	SecurityToken   string
}
