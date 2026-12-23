# wireproxy-auto

Debian 13 多实例 SOCKS5 管理脚本。将每条线路的配置放到 `/etc/wireproxy-auto/conf.d/`，每个文件对应一个独立的 wireproxy 进程和一个本机 SOCKS5 端口。

## 安装

在使用 systemd 的 Debian 13 amd64 或 arm64 主机上，以 root 执行以下命令。需要能访问 Debian 软件源和 GitHub。

```bash
apt-get update && apt-get install -y curl ca-certificates
curl -fsSL https://raw.githubusercontent.com/bqbfanglian/wireproxy-auto/main/wireproxy-auto.sh -o wireproxy-auto.sh
bash wireproxy-auto.sh install
```

脚本下载 [wireproxy v1.1.3](https://github.com/windtf/wireproxy/releases/tag/v1.1.3)，验证 SHA256，安装到独立目录，并启用开机自动扫描。管理命令位于 `/usr/local/sbin/wireproxy-auto`。

## 添加和管理线路

例如，当前目录有两份已填好密钥的配置，可以执行

```bash
install -m 600 hk.conf jp.conf /etc/wireproxy-auto/conf.d/
wireproxy-auto sync
wireproxy-auto status
```

空闲端口从 1080 开始分配。示例输出如下

```text
NAME                     SOCKS5                 SERVICE
hk                       127.0.0.1:1080         active
jp                       127.0.0.1:1081         active
```

- 每隔约 15 秒自动扫描一次，也可以随时运行 `wireproxy-auto sync`。首次按文件名排序，已有线路在修改配置或重启后保留端口。新线路跳过已监听的 TCP 端口。
- 修改配置只重启内容发生变化的实例。格式检查或 wireproxy 的 `-n` 校验失败时保留上次通过校验的副本。通过校验不保证节点可用。
- 把 `hk.conf` 改名为 `hk.conf.off` 或移出目录，下一次扫描会停止该实例并释放端口。单独执行 `systemctl stop` 后，自动扫描会重新启动它。
- 仅监听本机 IPv4。运行副本会替换原来的 SOCKS5 地址和端口，保留用户名和密码等设置。没有认证的代理可被本机其他用户使用。

## 配置要求

使用独立完整的 [wireproxy 配置](https://github.com/windtf/wireproxy#sample-config-file)，包含 `[Interface]` 和 `[Peer]`。可带一个 `[Socks5]`，省略时自动添加。不支持外部 `WGConfig` 引用、HTTP、端口转发或其他额外段。多条线路请使用各自的 WireGuard 客户端密钥，避免共用同一个固定的 UDP ListenPort。

文件名以英文字母或数字开头，主体最多 100 个字符，可包含字母、数字、点、短横线和下划线，扩展名为小写 `.conf`。只读取目录直属的普通文件。建议先上传为 `.tmp` 再改名。

原文件保持不变。运行副本保存在 `/var/lib/wireproxy-auto/`，两处均含私钥，请限制访问并避免上传到公开仓库。

## 测试与排查

将示例中的端口和线路名换成实际值。若启用了认证，请给 curl 加上 `--proxy-user 用户名` 并按提示输入密码。

```bash
curl --max-time 15 --proxy socks5h://127.0.0.1:1080 https://api.ipify.org
journalctl -u wireproxy-auto@hk.service -n 50 --no-pager
journalctl -u wireproxy-auto.service -n 50 --no-pager
systemctl status wireproxy-auto.timer
```

停止自动扫描和所有托管实例，保留配置

```bash
systemctl disable --now wireproxy-auto.timer
systemctl stop wireproxy-auto.service
systemctl stop 'wireproxy-auto@*.service'
```

恢复时运行 `systemctl enable --now wireproxy-auto.timer` 和 `wireproxy-auto sync`。
