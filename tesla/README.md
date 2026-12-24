# OpenList for Tesla（车机精简版）

把 OpenList 做成特斯拉车机上的**后台常驻网盘服务** + **触屏管理面板**，以
[PlaidBox](https://github.com/jiahao2333/PlaidBox) 的 L4 应用包（`.tpkg.tar.gz`）形式安装。

> 需要车机已有合法的 root 权限并已安装 PlaidBox（≥ 2.9.0）。本项目不提供任何获取 root 的方法。
> **目前只在 PC 上用模拟环境验证过，尚未在实车上测试。**

## 它是什么

| 部分 | 位置 | 说明 |
| --- | --- | --- |
| 后台服务 | `app/openlist.server/service/run` | PlaidBox 伴生服务。守护 OpenList 进程，崩溃自动拉起，写心跳和服务发现文件 |
| 精简版 OpenList | `go build -tags tesla` | 见下方「精简了什么」 |
| 管理面板 | `app/openlist.server/http/index.html` | 底栏图标打开的 WebApp：启停 / 重启、改端口、添加 / 编辑 / 启停 / 删除存储、一键挂载 U 盘、从 U 盘导入存储配置、浏览文件、看日志 |
| 特权脚本 | `app/openlist.server/backend/helper.sh` | 管理面板通过 PlaidBox Host Bridge 调用；同时接入顶栏「快捷开关」 |

### 精简了什么（相对官方 OpenList）

- **存储驱动**：只保留本地磁盘（U 盘）和国内网盘：115 / 115 Open、123 Open、139 移动云盘、
  天翼云盘（189 / 189PC）、阿里云盘 Open、百度网盘、夸克 / UC / 夸克 Open、迅雷、微云。
  想增删，改 [`drivers/all_tesla.go`](../drivers/all_tesla.go) 一个文件即可。
- **没有登录和密码保护**：所有请求都以内置管理员身份执行，不需要账号、令牌；通行密钥（WebAuthn）、
  SSO、LDAP、两步验证、用户管理等接口都不注册。
- **只允许车机本机访问**：强制只监听 `127.0.0.1`（配置文件和环境变量都改不了），HTTPS / HTTP3 / Unix Socket 关闭。
- **去掉 WebDAV、S3、FTP、SFTP** 服务端，以及媒体库、Emby / Subsonic 接口、转码、分享、压缩包浏览、MCP。
- **不内嵌官方网页前端**（约 70 MB）：存储的增删改都在管理面板里完成，表单按各驱动自己的字段定义自动生成。
- **去掉的零散功能**：迅雷上传新文件（秒传仍可用）、本地视频截图缩略图、PDF 封面渲染、
  MySQL / PostgreSQL、命令行里的 `storage` 交互界面和 `crypt` 工具、pprof 调试接口。
- **依赖瘦身**：gin 框架自带但用不到的 HTTP/3、BSON、YAML、TOML、ProtoBuf、msgpack 编解码在编译时换成空壳
  （[`overlay/gen.py`](overlay/gen.py)，不改仓库的 `go.mod`）；编译时关闭内联。

体积：二进制 163 MB → **25 MB**，安装包 57 MB → **约 9 MB**。

剩下的 25 MB 里，纯 Go 的 SQLite 引擎约占 6 MB，其余主要是 Go 运行时、TLS / HTTP 协议栈和 gin / gorm 框架；
只用这几样写一个空程序就有 22 MB，所以再靠删功能已经压不下去多少。

> 网盘的 `refresh_token` / `cookie` 很长，在车机屏幕上输入不方便。推荐在电脑上的 OpenList 里配好存储，
> 在“备份 & 恢复”导出备份 `.json`（不超过 96 KB），放到 U 盘根目录，然后在管理面板“存储 → 从 U 盘导入”。

### 特斯拉环境适配

- 车机每个 Chromium WebApp 都在独立的网络命名空间里（`/var/run/netns/chromium*`），访问不到宿主机的
  `127.0.0.1`。服务会额外在这些命名空间的回环地址上监听同一个端口（[`internal/tesla`](../internal/tesla)），
  并持续轮询，命名空间重建后自动重新挂上。
- `/opt/games/usr` 是 `noexec`：启动时把二进制复制到内存盘 `/run/appstore/services/openlist.server/` 再执行
  （会占用约 25 MB 内存盘）。
- 纯静态、`GOAMD64=v1` 编译，AMD（infoz）和 Intel（ice）车机通用，不依赖车机 glibc。
- 数据（数据库、配置）在 `/opt/games/var/Plugin.openlist.server/data`，重启和 OTA 后保留。

## 给其他车机程序调用

服务默认在 `http://127.0.0.1:5244`，车机内任何程序（宿主机进程、其他 WebApp）都能直接请求，
接口就是 [OpenList 官方 API](https://doc.oplist.org/)，不用带 `Authorization`：

```js
// 列目录
const r = await fetch("http://127.0.0.1:5244/api/fs/list", {
  method: "POST",
  headers: { "Content-Type": "application/json" },
  body: JSON.stringify({ path: "/" }),
});
const { data } = await r.json();

// 取文件直链，交给 <video>/<audio>
const f = await (await fetch("http://127.0.0.1:5244/api/fs/get", {
  method: "POST",
  headers: { "Content-Type": "application/json" },
  body: JSON.stringify({ path: "/USB/movie.mp4" }),
})).json();
video.src = f.data.raw_url;
```

端口可以在管理面板里改。宿主机上的程序可以读服务发现文件拿到当前端口：

```sh
cat /run/appstore/services/openlist.server/endpoint.json
# {"pid":1234,"port":5244,"base_url":"http://127.0.0.1:5244","netns":["chromium","chromium-nointernet"],...}
```

文件存在即表示服务在线。跨域（CORS）默认全部放行。

## 构建

需要 Go（版本见根目录 `go.mod`）、Python 3、`git`。

```bash
tesla/build.sh
```

产物在 `tesla/out/openlist.server-<版本>.tpkg.tar.gz`。脚本用 `-tags tesla` 编译静态二进制，
再用 PlaidBox SDK 打包（自动克隆到 `tesla/.cache`，也可以用 `PLAIDBOX_SDK=/path/to/tesla_app_sdk.py` 指定）。
要给自己的软件源签名，加 `SIGN_KEY=~/plaidbox-keys/myrepo.key`。

也可以在 GitHub Actions 里手动运行 **Tesla package** 工作流，或推送 `tesla-v*` 标签自动发版。

## 安装到车机

手机扫码：PlaidBox 商店「源库 → 开启 120 秒手机扫码投送」，上传 tpkg，安装时授权 **L4**。

或者用 SSH：

```bash
scp -O tesla/out/openlist.server-1.0.0.tpkg.tar.gz root@<车机IP>:/tmp/
```

```bash
ssh root@<车机IP> '/bin/bash /opt/games/usr/appstore/bin/appstore-ctl.sh install-archive /tmp/openlist.server-1.0.0.tpkg.tar.gz L4'
```

```bash
ssh root@<车机IP> '/bin/bash /opt/games/usr/appstore/bin/appstore-ctl.sh reload-ui'
```

最后一步在 P 挡执行，用来刷新底栏图标。装好后服务自动启动，以后随 PlaidBox 开机自启；
在管理面板点「停止」或在顶栏开关里关掉后，重启也不会再启动。

排错日志：`/var/log/appstore-svc-openlist.server.log`（管理面板「日志」页同样内容）。

## 在电脑上调试

不需要车机，模拟 PlaidBox 的静态托管和 Host Bridge：

```bash
tesla/build.sh binary
```

```bash
python3 tesla/dev/dev_server.py
```

然后浏览器打开 <http://127.0.0.1:49508/>。

## 跟进上游

本仓库保留了 OpenList 的完整提交历史，车机相关改动集中在 `tesla/`、`internal/tesla/` 和少量
`*_tesla.go` 文件里，对上游文件只有几处一两行的改动。升级时合并上游标签，然后同步修改 `tesla/VERSION`：

```bash
git fetch https://github.com/OpenListTeam/OpenList --tags
```

```bash
git merge v4.x.y
```

不加 `-tags tesla` 编译出来的仍是完整的官方 OpenList。
