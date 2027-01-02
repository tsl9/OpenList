# OpenList for Tesla（车机精简版）

把 OpenList 做成特斯拉车机上的**后台常驻网盘服务** + **触屏管理面板**，以
[PlaidBox](https://github.com/jiahao2333/PlaidBox) 的 L4 应用包（`.tpkg.tar.gz`）形式安装。

> 需要车机已有合法的 root 权限并已安装 PlaidBox（≥ 2.9.0）。本项目不提供任何获取 root 的方法。
> **目前只在 PC 上用模拟环境验证过，尚未在实车上测试。**

## 它是什么

| 部分 | 位置 | 说明 |
| --- | --- | --- |
| 一键安装 | `install.sh` | 自包含安装脚本：下载、叠加 WebApp 目录（应用栏加图标）、启动服务、重启 QtCar；可卸载还原。不依赖 PlaidBox、不需要固件偏移量 |
| 后台服务 | `app/openlist.server/service/run` | 伴生服务。守护 OpenList 进程，崩溃自动拉起，写心跳和服务发现文件；非 PlaidBox 环境下顺带拉起管理面板桥接 |
| 精简版 OpenList | `go build -tags tesla` | 见下方「精简了什么」 |
| 管理面板 | `app/openlist.server/http/index.html` | 应用栏图标打开的 WebApp（行驶中也可打开）：上传、播放视频 / 音频、启停 / 重启、改端口、添加 / 编辑 / 启停 / 删除存储、一键挂载 U 盘、从 U 盘导入存储配置、浏览文件、看日志 |
| 管理桥接 | `openlist tesla-bridge`（`cmd/tesla_bridge.go`） | 独立安装时给管理面板提供 `execHost` 的轻量 HTTP 桥接（只允许调用 `helper.sh` 子命令，仅车机本机可达）；装了 PlaidBox 则改用其桥接 |
| 特权脚本 | `app/openlist.server/backend/helper.sh` | 管理面板经桥接调用；同时接入 PlaidBox 顶栏「快捷开关」 |

### 精简了什么（相对官方 OpenList）

- **存储驱动**：只保留本地磁盘（U 盘）和国内网盘：115 / 115 Open、123 Open、139 移动云盘、
  天翼云盘（189 / 189PC）、阿里云盘 Open、百度网盘、夸克 / UC / 夸克 Open、迅雷、微云；
  另有 **Emby** 驱动，用来把第三方 Emby 服务器的片库挂载成一个存储。
  想增删，改 [`drivers/all_tesla.go`](../drivers/all_tesla.go) 一个文件即可。
- **没有登录和密码保护**：所有请求都以内置管理员身份执行，不需要账号、令牌；通行密钥（WebAuthn）、
  SSO、LDAP、两步验证、用户管理等接口都不注册。
- **只允许车机本机访问**：强制只监听 `127.0.0.1`（配置文件和环境变量都改不了），HTTPS / HTTP3 / Unix Socket 关闭。
- **去掉 WebDAV、S3、FTP、SFTP** 服务端，以及媒体库、Emby / Subsonic 服务端接口、转码、分享、压缩包浏览、MCP。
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

## 安装到车机（一条命令）

在**已 root、处于 P 挡**的车机上执行（脚本只用可逆的内存 bind mount，不写只读根分区）：

```bash
curl -fsSL https://raw.githubusercontent.com/tsl9/OpenList/main/tesla/install.sh | bash
```

它会：下载安装包 → 解包到持久分区 `/opt/games` → 把 OpenList 叠加进原厂 WebApp 目录（应用栏多出
一个 **OpenList** 图标）→ 启动后台服务 → 在 P 挡重启一次 QtCar 让图标出现。装好后点图标即进管理面板。

> **不需要固件偏移量。** 应用栏图标是通过 web-apps 目录注册的，不是像 allplay-tesla 那样在内存里
> patch QtCar（那只有原生 Qt 插件才需要偏移量）。所以这条命令对 AMD（infoz）和 Intel（ice）车型、各固件版本通用，
> 也**不要求车上预装 PlaidBox**——管理面板的控制由随服务启动的内置轻量桥接（`openlist tesla-bridge`，默认 `127.0.0.1:5245`）提供；
> 若车上已装 PlaidBox，则自动改用 PlaidBox 的桥接。

常用参数：

| 参数 | 说明 |
| --- | --- |
| `--pkg 文件` | 用本地 `.tpkg.tar.gz` 安装（SSH 侧载、离线场景），不走下载 |
| `--url 地址` | 自定义下载源 |
| `--port N` | 指定服务端口（默认 5244） |
| `--no-reload` | 不重启 QtCar（下次车机重启后图标才出现） |
| `--uninstall` | 卸载叠加层与服务，恢复原厂（保留已配置的存储和数据） |
| `--purge` | 配合 `--uninstall`，连同数据一起删除 |

**程序在车机上运行，U 盘只放备份**。程序在 `/opt/games/usr/openlist.server`，设置在
`/opt/games/var/Plugin.openlist.server`。U 盘上（目录不存在会自动创建，可用 `--home 目录` 改位置）：

```text
/mnt/usb/.app/openlist/
├── pkg/         安装包
├── install.sh   安装脚本
├── data/        设置和已配置存储的备份
└── README.txt   常用命令
```

- **配置一变就备份**：后台服务发现设置或存储有改动并稳定下来后，把数据库的一致性快照和端口设置存到 U 盘。U 盘没插或不可写时跳过，等能写了再补存。
- **启动时从 U 盘恢复**：运行安装脚本时，如果 U 盘上的备份和车机上的不一致，就用 U 盘的覆盖车机的；但车机上有还没存到 U 盘的改动时，保留车机的。
- **没有 U 盘也能装能用**，只是没有备份，重启后要联网重装。

这套"车机运行、U 盘备份"的规则整理成了一份通用规范，其他车机程序可以直接照做：[USB-BACKUP-SPEC.md](USB-BACKUP-SPEC.md)。

**重启车机后**：bind mount 和服务会消失，执行 U 盘里保存的脚本即可恢复，不需要网络：

```bash
bash /mnt/usb/.app/openlist/install.sh
```

彻底卸载：

```bash
curl -fsSL https://raw.githubusercontent.com/tsl9/OpenList/main/tesla/install.sh | bash -s -- --uninstall
```

### SSH 侧载（开发迭代）

```bash
scp -O tesla/out/openlist.server-1.0.20.tpkg.tar.gz tesla/install.sh root@<车机IP>:/tmp/
```

```bash
ssh root@<车机IP> 'bash /tmp/install.sh --pkg /tmp/openlist.server-1.0.20.tpkg.tar.gz'
```

排错日志：`/var/log/openlist-tesla.log`（管理面板“日志”页同样内容）。

## 服务自愈

后台服务（OpenList + 管理桥接）偶尔会被车机的各种服务顺带杀掉，只剩应用图标和 UI。现在做了三重恢复：

- **互相看护**：管理桥接是**独立进程**（不随主服务一起死），它每 5 秒检查主服务并在其缺失时拉起；主服务也会拉起桥接。只要其中一个还活着，另一个就会在几秒内恢复。
- **打开 UI 时检测**：打开应用发现服务没运行（但你没有手动停止它），会自动通过桥接拉起，顶部也有“启动服务”按钮可手动触发。
- **尊重手动停止**：你在面板里点了“停止”后不会被自动拉起，直到你再点“启动”。

- **接入车机监督（runit）**：安装时会把服务作为一个 runit 服务，**加进车机当前运行模式**（`/run/runit/runsvdir` 下可写的运行模式目录，和 allplay 同级），由车机的 runsvdir 负责看护。这样即使主服务和桥接被车机**一起**杀掉，车机也会在几秒内重新拉起。只做加法——不修改、不移除、不重定向任何车机原有服务或模式。`service/run` 带单例文件锁，无论谁启动（runit / 安装脚本 / 桥接）都只会有一个在跑。

只有车机重启清空了 `/run` 内存挂载时，才需要重新运行一次安装命令（`/run` 下的 runit 接入和挂载本就是开机态，重启还原）。

## 命令面板（本地命令组）

管理面板的“命令”页把命令按**组**保存在车机本地（随 U 盘备份），每条以 **root** 身份手动执行。

- **从地址获取**：填一个返回 JSON 的地址（车机侧拉取），给下载的这一组起个名字，勾选要保存的命令，存为一个命令组。
  JSON 形如 `{"name":"组名","commands":[{"name":"名称","time":"时间","desc":"描述","cmd":"要执行的命令"}]}`，
  顶层直接是命令数组也可以；`command`/`description` 等别名都接受。
- **新建组 / 重命名 / 删除组**：手动建空组、改组名、删整组。
- **组内命令**：逐条添加、编辑（别名 / 描述 / 时间 / 命令）、删除。
- **逐条执行**：点某条的“执行”，先弹出该命令确认再运行，单独显示输出和退出码。各条相互独立，不共享环境。
- **一键执行**：点组顶部“一键执行”，整组命令会**合成一个脚本、在同一个 shell 里依次运行**——也就是共用环境变量、工作目录，前一条 `export` 或 `cd` 对后面都生效。运行前先预览拼好的脚本，确认后才执行，组下方显示合并输出。
- **不会自动或定时执行**；每次运行最长 120 秒。

> 命令以 root 执行。从地址导入时只填你自己、且用 HTTPS 的地址；HTTP 或不可信地址可能被中间人替换命令。执行前务必看清内容。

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
