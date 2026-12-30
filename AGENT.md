# Agent 部署手册

给 AI agent 的部署说明。人看 README.md，agent 按本文件执行。
目标：把 cfst-dns-updater 装到一台常开 Linux 设备上，每天 04:00 自动选
Cloudflare 优选 IP 更新域名 A 记录，08:00 可选 Bark 推送。

## 前置条件（不满足就停下报告，不要硬装）

1. 一台 7x24 常开的 Linux 设备（旧手机刷 Linux、树莓派、NAS、VPS 均可），
   架构 arm64/amd64/armv7/armv6，凌晨 4 点有网。
2. 用户有 Cloudflare 账号，且域名已托管在 Cloudflare（NS 已指向 CF）。
3. 目标 A 记录已预先创建、灰云（DNS only，不代理），初始值任意。
4. 用户能亲自在 Cloudflare 控制台创建 API Token（见「人工节点」）。

## 人工节点（agent 不要代劳）

- **创建 API Token**：必须用户本人在控制台操作。引导用户：
  Cloudflare 控制台 → 右上角头像 → My Profile → API Tokens →
  Create Token → Custom token → 权限只加一条 `Zone / DNS / Edit` →
  Zone Resources 只选目标域名 → 创建后复制 token。
  不要让用户把 token 发到公开渠道；填入设备本地 config.env 即可。
- **Bark key**（可选）：用户在 iPhone 装 Bark App 后，首页 URL 中的
  key 即是。不配不影响核心功能。

## 部署步骤

```bash
# 1. 预检（只读，不改系统）。有 [缺] 项先解决，解决不了停下报告
./preflight.sh

# 2. 安装：下载测速工具到 ~/cfst-dns-updater/，写 crontab，生成 config 模板
./install.sh

# 3. 填配置（token 由用户提供或用户自己填；填完 chmod 600）
vim ~/cfst-dns-updater/config.env
chmod 600 ~/cfst-dns-updater/config.env

# 4. 再跑预检，此时应包含 API 验证通过
./preflight.sh

# 5. 手动跑一次完整流程验证（测速约 5-15 分钟，属正常）
~/cfst-dns-updater/update.sh
tail ~/cfst-dns-updater/cfst.log
```

## 验证标准（全部满足才算部署完成）

- [ ] `crontab -l` 有两行 cfst-dns-updater（04:00 update、08:00 bark-send）
- [ ] 手动运行日志出现「选中」和「DNS 已更新」或「已是最新」
- [ ] 外部 DNS 查询（DoH，如 https://dns.google/resolve?name=<记录>&type=A）
      返回的 IP 与日志选中一致——不要只看本地解析，可能被本地 DNS 劫持/缓存
- [ ] config.env 权限 600，且不在任何 git 仓库里
- [ ] 若配了 Bark：手动跑 `~/cfst-dns-updater/bark-send.sh` 后手机收到推送

## 常见故障

| 现象 | 原因 | 处理 |
|---|---|---|
| 预检 API 验证失败 | token 权限/Zone/记录名不对，或 A 记录没建 | 逐项核对；记录必须预先存在 |
| 三档均无合格 IP | 本地网络差或偏好地区线路异常 | 正常兜底行为，DNS 不动；连续多天如此再排查网络 |
| 测速很久没结果 | 每档约 5-8 分钟，三档最坏 ~20 分钟 | 等；日志有「测速开始」即在跑 |
| DNS 更新了但本地解析还是旧的 | 本地 DNS 缓存/代理改写 | 以 DoH 外部查询为准，TTL 300 秒后本地应刷新 |
| 凌晨没跑 | 设备关机/休眠/断网 | 不影响已有 DNS；恢复后次日自动继续 |
| 推送没收到 | Bark key 错或 08:00 设备离线 | 手动跑 bark-send.sh 看报错；推送失败不影响 DNS |

## 安全红线

- Token 只给单域名 DNS Edit，不要用 Global API Key，不要给宽权限 token。
- 不要把 config.env、token、Bark key 提交到仓库或发到聊天/日志里。
- 无合格 IP 时不要改脚本强行更新——保留旧 DNS 是设计，不是 bug。
- 不要为了「测得更快」把 ping 次数调低或把丢包门槛放宽，标准是实测定的。
