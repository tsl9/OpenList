//go:build !tesla

package thunder

import (
	"context"

	"github.com/OpenListTeam/OpenList/v4/internal/driver"
	"github.com/OpenListTeam/OpenList/v4/internal/model"
	"github.com/aws/aws-sdk-go/aws"
	"github.com/aws/aws-sdk-go/aws/credentials"
	"github.com/aws/aws-sdk-go/aws/session"
	"github.com/aws/aws-sdk-go/service/s3/s3manager"
)

func uploadResumable(ctx context.Context, param resumableParams, file model.FileStreamer, up driver.UpdateProgress) error {
	s, err := session.NewSession(&aws.Config{
		Credentials: credentials.NewStaticCredentials(param.AccessKeyID, param.AccessKeySecret, param.SecurityToken),
		Region:      aws.String("xunlei"),
		Endpoint:    aws.String(param.Endpoint),
	})
	if err != nil {
		return err
	}
	uploader := s3manager.NewUploader(s)
	if file.GetSize() > s3manager.MaxUploadParts*s3manager.DefaultUploadPartSize {
		uploader.PartSize = file.GetSize() / (s3manager.MaxUploadParts - 1)
	}
	_, err = uploader.UploadWithContext(ctx, &s3manager.UploadInput{
		Bucket:  aws.String(param.Bucket),
		Key:     aws.String(param.Key),
		Expires: aws.Time(param.Expiration),
		Body: driver.NewLimitedUploadStream(ctx, &driver.ReaderUpdatingProgress{
			Reader:         file,
			UpdateProgress: up,
		}),
	})
	return err
}
