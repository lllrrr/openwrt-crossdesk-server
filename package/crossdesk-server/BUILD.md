# CrossDesk Server OpenWrt 构建说明

本目录是 `crossdesk-server` 的 OpenWrt 软件包（上游源码版本默认 `1.1.42`，许可证 `LGPL-3.0-only`）。
`luci-app-crossdesk-server` 为独立的 LuCI 前端包，许可证 `MIT`。

## 1. 推荐的 SDK 构建方式

在 OpenWrt SDK 或完整源码树中，将两个目录放入 `package/`（或通过 `src-link` 链接），并启用：

- `crossdesk-server`（会通过 `PKG_BUILD_DEPENDS` 自动准备 `nlohmannjson`、`websocketpp`）
- `luci-app-crossdesk-server`（位于 LuCI 源或同级 `package/` 目录）
- 运行时依赖：`libopenssl`、`libsqlite3`、`libstdcpp`、`ca-bundle`、`openssl-util`、`curl`、`jsonfilter`（由包 `DEPENDS` 自动选择）
- 可选运行时联动：`coturn`

```sh
make menuconfig   # Network -> crossdesk-server；LuCI -> Applications -> luci-app-crossdesk-server
make package/crossdesk-server/compile V=s
```

### 1.1 上游源码依赖与 feed 差异

上游 `xmake.lua` 声明依赖：

| 依赖 | 上游版本 | OpenWrt 官方 feed | 处理方式 |
| --- | --- | --- | --- |
| `nlohmann_json` | 3.11.3 | `packages` feed 提供 `nlohmannjson` 3.11.2（BUILDONLY） | `PKG_BUILD_DEPENDS:=nlohmannjson` |
| `websocketpp` | 0.8.2 | `packages` feed 提供 `websocketpp` 0.8.2（BUILDONLY） | `PKG_BUILD_DEPENDS:=websocketpp` |
| `sqlite3` | 3.49.0 | `packages` feed 提供 `libsqlite3`（含头文件与库） | 运行时 `DEPENDS` + 构建前检测 |
| `openssl3` | >= 3.2（上游声明 3.3.2） | OpenWrt core 提供 `libopenssl`（当前 >= 3.5） | 运行时 `DEPENDS` + 构建前版本检测 |
| `asio` | 1.32.0 | **feed 中无对应包** | 需额外提供头文件到 staging include |
| `spdlog` | 1.14.1 | **feed 中无对应包** | 本包按 **header-only** 方式使用，需额外提供头文件到 staging include |

`spdlog` 采用 header-only 用法：Makefile 不再定义 `-DSPDLOG_COMPILED_LIB`，也不再链接 `-lspdlog`，仅需 `spdlog/spdlog.h` 等头文件（其自带 bundled fmt 即可）。

### 1.2 手动提供 asio / spdlog 头文件

由于官方 feed 不包含 `asio` 与 `spdlog`，在运行 `make package/crossdesk-server/compile` 前，必须将上游指定版本的头文件安装到 SDK 的 staging include 目录，例如：

```sh
STAGING_INC="$STAGING_DIR/usr/include"   # 在 SDK 环境中取值
mkdir -p "$STAGING_INC"
# asio 1.32.0：将 asio/include/asio.hpp 与 asio/include/asio/ 复制到 $STAGING_INC/
# spdlog 1.14.1：将 spdlog/include/spdlog/ 复制到 $STAGING_INC/
```

也可以在自己的私有 feed 中补充对应的 BUILDONLY 头文件包，并把包名加入 `PKG_BUILD_DEPENDS`。
`Build/Compile` 会在调用编译器前检查以下 staging 路径，缺失时给出明确错误：

- 头文件：`asio.hpp`、`spdlog/spdlog.h`、`nlohmann/json.hpp`、`websocketpp/config/asio_no_tls.hpp`、`sqlite3.h`、`openssl/opensslv.h`
- 库：`libsqlite3.so`、`libssl.so`、`libcrypto.so`
- OpenSSL 版本：优先解析 `opensslv.h` 中的 `OPENSSL_VERSION_MAJOR` / `OPENSSL_VERSION_MINOR`（要求 major > 3，或 major = 3 且 minor >= 2），并兼容旧式十六进制 `OPENSSL_VERSION_NUMBER >= 0x30200000` 回退（3.2 起提供 `EVP_KDF` 的 `ARGON2ID`，源码 Argon2id 依赖此项）

### 1.3 使用预编译二进制

如果 SDK 中无法准备上述 C++ 头文件，可在可信构建环境中按上游 `xmake.lua` 编译出目标架构的 `crossdesk_server`，然后通过：

```sh
make package/crossdesk-server/compile CROSSDESK_PREBUILT_BIN=/abs/path/to/crossdesk_server V=s
```

`CROSSDESK_PREBUILT_BIN` 为非空时仅校验并安装该二进制，不执行本地 C++ 编译。请确认二进制的架构、动态库依赖（`libssl`、`libcrypto`、`libsqlite3`、`libstdc++`）与目标固件一致。

## 2. 运行时说明

- 自签证书由 `/usr/share/crossdesk/generate-certs.sh` 生成，并持久化复用根 CA（`api.crossdesk.cn_root.crt/key`）；仅当根 CA 缺失/损坏/即将过期、叶证书缺失/不匹配/即将过期、未由当前根 CA 签发或 SAN 不覆盖当前域名/IP 时才重新签发。
- 防火墙规则通过 procd `data.firewall` 注册，fw4 通过 `ubus call service get_data '{"type":"firewall"}'` 读取；自检同样读取该接口并核对运行中的 nft 规则。
- 公网 IP 同步脚本 `/usr/share/crossdesk/crossdesk-ip-sync.sh --sync` 退出码：`0` 成功、`2` 服务未启用、`3` 服务未运行、`4` 同步忙、`5` 解析失败、`6` 重载失败。
- `reload_certs` 退出码：`0` 成功、`2` 服务未启用、`3` coturn 未运行或 ubus/jsonfilter 不可用、`4` 证书校验失败、`5` 发送信号失败。
