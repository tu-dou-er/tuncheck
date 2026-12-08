# Argo Tunnel Manager

一个单文件交互式 Linux Argo Tunnel 网络检测与修复工具。

## 两种模式

- **标准版**：针对当前已验证的 Ubuntu 24.04 环境。默认配置为 `cbonline`、`169.254.1.1/32`、Cloudflare 路由 `198.41.192.0/24` 与 `198.41.200.0/24`、`argo`、`redsocks`、SOCKS5 `127.0.0.1:1080`。
- **通用版**：尝试自动识别 Argo/cloudflared systemd 服务和运行 UID；可通过 `/etc/argo-tunnel-manager/general.conf` 覆盖接口、地址、路由及代理参数。它不是对所有发行版/防火墙实现的保证兼容。

## 一键运行

将仓库上传到 GitHub 后，把下面的 `YOUR_USER` 替换成你的 GitHub 用户名：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/YOUR_USER/argo-tunnel-manager/main/argo.sh)
```

也可以下载后执行：

```bash
curl -fsSLO https://raw.githubusercontent.com/YOUR_USER/argo-tunnel-manager/main/argo.sh
chmod +x argo.sh
sudo ./argo.sh
```

建议以 root 运行。若当前不是 root：

```bash
sudo bash <(curl -fsSL https://raw.githubusercontent.com/YOUR_USER/argo-tunnel-manager/main/argo.sh)
```

注意：部分 shell 对 `sudo bash <(curl ...)` 的文件描述符传递有限制；遇到问题时使用“下载后执行”的方式。

## 菜单功能

1. 环境检测（只读）
2. 一键修复
3. 查看隧道连接状态
4. 查看网络及代理状态
5. 查看运行日志
6. 切换详细代码输出（默认关闭）

## 修复范围与安全边界

- 只管理本工具配置的虚拟网卡、指定路由和专用 NAT 链 `ARGO_REDSOCKS`。
- 修复前要求用户确认。
- 创建/更新开机恢复 systemd 服务，并给 Argo 服务添加依赖。
- 动态读取 Argo systemd 服务的运行用户并解析 UID，不固定写死 UID 996。
- 不修改 sing-box JSON，不修改 silkd 配置，不生成或上传 Cloudflare Tunnel Token。
- 不会主动重启一个正在运行的 Argo 服务；若服务已运行，cloudflared 通常会自行重试连接。
- 日志位于 `/var/log/argo-tunnel-manager/manager.log`。
- 备份位于 `/var/backups/argo-tunnel-manager/`。

## 通用版自定义

创建 `/etc/argo-tunnel-manager/general.conf`，例如：

```bash
ARGO_SERVICE="cloudflared"
REDSOCKS_SERVICE="redsocks"
ARGO_IFACE="cbonline"
ARGO_ADDR="169.254.1.1/32"
ARGO_ROUTES="198.41.192.0/24 198.41.200.0/24"
ARGO_CHAIN="ARGO_REDSOCKS"
ARGO_REDSOCKS_PORT="12345"
SOCKS_HOST="127.0.0.1"
SOCKS_PORT="1080"
```

该配置由 root 权限脚本读取，请勿放入密码或 Token。

## 上传到 GitHub

1. 在 GitHub 新建仓库 `argo-tunnel-manager`。
2. 上传 `argo.sh` 和 `README.md`。
3. 等待 GitHub 保存后，使用上方 raw.githubusercontent.com 命令运行。

## 重要提示

首次使用建议先运行“环境检测”，确认识别出的服务名、网卡和路由正确，再运行“一键修复”。通用版会尽力自动识别，但不同系统的 nftables/iptables 后端、服务名称和网络拓扑可能不同。建议先在测试机验证。

本项目不包含任何 Cloudflare Tunnel Token、UUID、密码或用户私有配置。
