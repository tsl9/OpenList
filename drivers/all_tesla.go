//go:build tesla

package drivers

// Storage drivers compiled into the lean Tesla build: local disk (USB sticks)
// plus the mainstream mainland-China cloud drives and third-party Emby
// servers. Add or remove a line here
// to change what the in-car build supports.
import (
	_ "github.com/OpenListTeam/OpenList/v4/drivers/115"
	_ "github.com/OpenListTeam/OpenList/v4/drivers/115_open"
	_ "github.com/OpenListTeam/OpenList/v4/drivers/123_open"
	_ "github.com/OpenListTeam/OpenList/v4/drivers/139"
	_ "github.com/OpenListTeam/OpenList/v4/drivers/189"
	_ "github.com/OpenListTeam/OpenList/v4/drivers/189pc"
	_ "github.com/OpenListTeam/OpenList/v4/drivers/aliyundrive_open"
	_ "github.com/OpenListTeam/OpenList/v4/drivers/baidu_netdisk"
	_ "github.com/OpenListTeam/OpenList/v4/drivers/emby"
	_ "github.com/OpenListTeam/OpenList/v4/drivers/local"
	_ "github.com/OpenListTeam/OpenList/v4/drivers/quark_open"
	_ "github.com/OpenListTeam/OpenList/v4/drivers/quark_uc"
	_ "github.com/OpenListTeam/OpenList/v4/drivers/thunder"
	_ "github.com/OpenListTeam/OpenList/v4/drivers/weiyun"
)

// All is a placeholder so that the package can be imported for its side effects.
func All() {}
