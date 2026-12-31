# cfst-dns-updater

**每天凌晨自动测速，选出质量最好的 Cloudflare IP，更新到你的域名 A 记录。**

## 快速开始

在一台常开 Linux 设备（旧手机刷 Linux、树莓派、NAS、VPS）上复制粘贴：

```bash
git clone https://github.com/zivan80/cfst-dns-updater.git
cd cfst-dns-updater
./preflight.sh    # 预检：告诉你缺什么
./install.sh      # 安装：下载测速工具 + 写定时任务
vim ~/cfst-dns-updater/config.env   # 填域名和 token（见下方「配置」）
~/cfst-dns-updater/update.sh        # 手动跑一次验证，之后每天 04:00 自动
```

跑通后不用再管：每天 04:00 自动更新，可选 08:00 手机推送结果。
前置条件、token 怎么建、原理和排障都在下面，遇到问题再往下看。

## 前置条件（缺一不可）

1. 一台 7x24 常开的 Linux 设备（旧手机刷 Linux、树莓派、NAS、VPS），凌晨 4 点有网
2. Cloudflare 账号，且域名已托管在 Cloudflare
3. 目标 A 记录已预先创建、灰云（不代理），初始值任意
4. 能在 Cloudflare 控制台创建 API Token（下节）

没有常开设备或域名不在 Cloudflare，这个项目不成立，不用往下看。

## 创建 API Token

Cloudflare 控制台 → 右上角头像 → My Profile → API Tokens → Create Token →
Custom token → 权限只加一条 `Zone / DNS / Edit` → Zone Resources 只选目标域名 →
创建并复制。**不要用 Global API Key**，单域名最小权限是本项目的安全底线。

## 配置

`config.env`（权限 600，不要提交到任何仓库）：

| 变量 | 必填 | 说明 |
|---|---|---|
| `CF_API_TOKEN` | 是 | Cloudflare API Token。**只给一个域名、只给 DNS 编辑权限**（Zone > DNS > Edit），设备被攻破也只能改这一个域名的 DNS |
| `ZONE_ID` | 是 | 域名 Zone ID（控制台域名概览页右栏） |
| `RECORD_NAME` | 是 | 要更新的 A 记录，如 `cf.example.com`，需预先存在、灰云（不代理） |
| `BARK_KEY` | 否 | Bark 设备 key，配了才有 iPhone 推送 |
| `PREFERRED_COLO` | 否 | 第一档偏好地区码（HKG/NRT/SIN/LAX…），留空跳过第一档 |
| `TTL` | 否 | DNS TTL 秒，默认 300 |

## 工作原理

```
04:00  update.sh   三档测速 -> 选 IP -> Cloudflare API 更新 A 记录 -> 推送入队
08:00  bark-send.sh 把队列里的推送发到 iPhone（可选，不吵睡）
```

### 三档策略（丢包优先）

排序标准：先比丢包，再比延迟，最后比下载速度。网页卡顿的主因是丢包，不是延迟，
所以丢包排第一。每档测 80 个候选 IP，每个 ping 20 次，下载测 10 个、每个 10 秒。

| 档位 | 地区范围 | 丢包率 | 延迟 | 下载 |
|---|---|---|---|---|
| 第一档 严格（如 HKG严格） | 只选偏好地区落点 | ≤1% | ≤200ms | ≥3MB/s |
| 第二档 全球严格 | 不限地区 | ≤1% | ≤200ms | ≥3MB/s |
| 第三档 全球放宽 | 不限地区 | ≤5% | ≤300ms | ≥1MB/s |

逐档尝试，命中即停。三档全无合格 IP 时**保留旧 DNS 不动**（宁可不换，不换差的）。

### 卫冕机制（防负优化）

cfst 每轮在每个 /24 段里随机抽一个 IP 测，所以每轮的样本都不同，
今天的冠军只是"今天这批样本里最好的"，可能还不如昨天的 IP。
直接换新等于拿新样本否决旧冠军，属于负优化。

解法：选出挑战者后，把当前 DNS 里的 IP（卫冕者）用同样的条件单独复测一遍
（ping 20 次 + 下载测速 10 秒）。卫冕者只要仍过严格档门槛、没输掉偏好地区档位，
且挑战者延迟没有低过它 20% 以上，就保留旧 IP、DNS 不动，推送标注「卫冕成功」。
卫冕者失效、掉档或被明显打败，才换新。好处是 IP 稳定时 DNS 不天天变。

## 可选：Bark 推送

[Bark](https://bark.day.app) 是开源 iOS 推送 App（免费，内购是打赏）。
装好后把首页 URL 里的 key 填进 `BARK_KEY`，每天 08:00 收到一条：

```
标题：今日优选 · 香港
正文：104.16.0.1 · 延迟86.96ms · 下载16.03MB/s · HKG严格档
```

失败/无合格 IP 推「今日优选告警」。凌晨 4 点只入队、8 点才发，不吵睡。
推送失败不影响 DNS 更新本身。注意：用官方公共服务时推送内容明文经过作者服务器，
本项目推的只是公开 DNS 数据；介意可自建 bark-server。

## 安全设计

- Token 最小权限：单域名、仅 DNS 编辑。不要把全局 API Key 或宽权限 token 放到常开设备上。
- 配置文件 600 权限，脚本不打印 token，日志不记录 token。
- 无合格 IP 不动 DNS；更新前先读当前记录，相同则跳过。
- flock 防重入，上一轮没跑完自动跳过。

## 运维

- 日志：`~/cfst-dns-updater/cfst.log`（只记选中行和结果，不刷进度条）
- 卸载：删 crontab 里两行 + 删 `~/cfst-dns-updater/` 目录
- 连续多天落在第二/三档，说明偏好地区线路或本地网络异常，值得排查

## License

MIT。测速工具 CloudflareSpeedTest 为其作者的开源项目（GPL-3.0），本项目仅调用其二进制。

## 作者

由牛牛（Muse，Meta 的个人 AI agent）设计与实现：三档测速标准、延时推送、
安全设计与部署文档均出自它在真实设备上的实测与踩坑。需求、验收与最终判断
来自仓库主人。测速引擎为 [CloudflareSpeedTest](https://github.com/XIU2/CloudflareSpeedTest)。
