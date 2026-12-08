# PT1570-R10-CI

友华 **PT1570-R10**（Realtek **RTL9617C**）的 OpenWrt FIT 固件云编译仓库。

- 上游基座（2026-11-30 切换）：`crysister/rtl9617c-immortalwrt`。

---

## 1. 硬件规格

| 项目 | 规格 |
|---|---|
| SoC | Realtek RTL9617C，4×ARM Cortex-A55，target `rtl9617c/generic`（包架构 `aarch64_cortex-a53`，跟新上游 `CPU_TYPE`） |
| 有线 | 4×GE（内部 GPHY 4 颗），面板标 LAN1–LAN4 |
| 上行 | PON（`rtl9617c-pon-control`），WAN = `pon0` + DHCP（2026-12-03 起取消 VLAN 1101 / PPPoE） |
| 5G | RTL8852CE（PCIe0 → `phy0`），协议/信道由驱动能力推导（HE80 / auto） |
| 2.4G | RTL8192XBE（PCIe1 → `phy1`），协议/信道由驱动能力推导（HE20 / auto） |
| 存储 | SPI NAND + UBI 5 分区；rootfs 以 FIT 子镜像形式挂在 `/dev/fit0` |
| 按键 | reset(gpio8)、rfkill(gpio99)、lights-toggle(gpio103) |
| 灯 | 12 颗（internet / los / pon / phone / usb0 / usb1 / power / wps / lan0–3） |
| factory 卷 | `0x1000` MAC、`0x2000` 5G 校准、`0x3000` 2.4G 校准、`0x4000` BOSA、`0x5000` PON A2H |

---

### 支持的机型

| `target_model` | 机型 | Release tag | 状态 |
|---|---|---|---|
| `youhua_pt1570_r10` | 友华 PT1570-R10 | `pt1570-r10` | ✅ 本仓库真机验证 |
| `tianyi_tyfza1_2p5g` | 天邑 TYFZA1 2.5G | `tyfza1-2p5g` | ⚠️ 上游机型，未验证 |
| `tianyi_tyfza1_4ge` | 天邑 TYFZA1 4GE | `tyfza1-4ge` | ⚠️ 上游机型，未验证 |
| `youhua_pt1500_h10_2p5g` | 友华 PT1500-H10 2.5G | `pt1500-h10-2p5g` | ⚠️ 上游机型，未验证 |

---
## 2. 刷完的出厂默认值

| 项目 | 默认值 |
|---|---|
| 管理地址 | `192.168.1.1`（root 无密码，首登请自行设置） |
| 主机名 | 跟随机型，如 `PT1570-R10` |
| 时区 | `Asia/Shanghai`，NTP 用国内源（aliyun / tencent / ntsc / cn.pool） |
| 5G | SSID `PT1570-R10-5G-<MAC末4位>`，**WPA2-PSK / `12345678`** |
| 2.4G | SSID `PT1570-R10-<MAC末4位>`，**WPA2-PSK / `12345678`** |

> SSID 前缀按机型取（`PT1570-R10` / `PT1570-H10`），非 pt1570 板型（如 TYFZA1-4GE）保留 `TYFZA1`。
> 首启脚本只在 SSID 仍是默认值（空 / OpenWrt / ImmortalWrt / 旧 `TYFZA1-*`）时重写，用户自定义的 SSID 不会被覆盖；升级固件后也能自愈。

---

## 3. 目录结构

```
.
├── diy-part1.sh                    # feeds 之后、加载 .config 之前：往源码树"注入"
├── diy-part2.sh                    # 加载 .config 之后：默认值定制 + 两次 defconfig + 硬断言
├── configs/
│   └── youhua_pt1570-r10.config     # 机型无关的基础包集合（机型由 target_model 决定）
├── files/                           # 原样覆盖进 rootfs
│   ├── etc/init.d/tyfza1-factory            # factory 校准提取（必须精确 284 字节）
│   ├── etc/uci-defaults/92-tyfza1-wifi-default     # 原厂 SSID + WPA2-PSK（首启生成）
│   ├── etc/uci-defaults/92-tyfza1-wireless-country # 原厂 country=CN
│   ├── etc/uci-defaults/95-pt1570-wan-default  # 默认 WAN：pon0 + DHCP（取消 VLAN 1101）+ PON FE
│   ├── etc/uci-defaults/96-pt1570-r10-leds     # 面板灯 → 真实网口
│   ├── etc/uci-defaults/97-pt1570-r10-wifi24   # 2.4G 首启兜底：country/启用/不隐藏（见 §6）
│   ├── etc/uci-defaults/98-pt1570-r10-wifi-stability  # 断流缓解：不踢空闲终端 + country（见 FAQ）
│   ├── etc/uci-defaults/99-pt1570-fit          # 时区/主机名/FIT 接线兜底
│   └── lib/firmware/realtek/tyfza1/            # WiFi AP 固件 + 82 张射频表（RFE50 + RFE54 + YH1570）
├── board/
│   ├── dts/rtl9617c-pt1570-r10.dts  # R10 板级 DTS（基于新上游 rtk-taurus.dtsi）
│   ├── dts/rtl9617c-tyfza1-4ge.dts  # 上游缺失的 4GE 板型（未真机验证）
│   ├── devices/pt1570-r10.mk.inc    # image/Makefile 的 Device 定义片段
│   ├── devices/tyfza1-4ge.mk.inc    # 4GE 的 Device 定义片段
│   ├── kernel/                      # 新上游缺失的内核适配层：901/902/903 patch、tyfza1 LED、
│   │                                # rtl9617c-wifi.h（上游存在时只合并宏）、tyfza1-led.h、modules.mk
│   └── wifi/rtl_ax_ap/              # 已真机验证的驱动全套（WFO 64B headroom + 2.4G 校准/速率/扫描完善）
├── scripts/
│   ├── apply-board.sh               # 注入 DTS + Device + board.d case + 内核适配层
│   ├── overlay-wifi-driver.sh       # 整套替换驱动（含 pe-tx-code.h md5 强校验）
│   ├── patch-upstream.sh            # 上游修补：WiFi 固件校验 + fitblk 上限（旧树 factory/xram 代码已删）
│   ├── preflight.sh                 # 静态自检，编译前跑，任何 FAIL 立即终止
│   ├── verify-rf-tables.py          # 82 张表逐字段模拟驱动解析器
│   └── verify-fit-boot.py           # 产物 FIT 结构 + bootargs 可启动性校验
├── .github/workflows/
│   └── Build-PT1570-R10.yml         # 唯一 workflow（支持 push main 自动编译 + 手动触发）
```

> 仓库不依赖 `.gitattributes` / `.gitignore`：换行由 workflow 的
> `Normalize line endings` 步骤按 git 清单在编译前统一归一化（二进制自动跳过），
> 文件权限由 `Apply custom rootfs files` 在拷贝后统一 chmod，二者都不看仓库里
> 存的 mode。本地编译产物（`openwrt/`、`dl/`、`*.itb` 等）不要提交即可。
> Windows 本地若开了 `core.autocrlf=true`，建议 `git config core.autocrlf false`，
> 避免固件 bin 被当作文本转换（CI 侧不受影响）。

---

## 4. Wi-Fi 修复与自动编译更新说明（2026-12-08）

- **5G 射频表与发射功率修复**：新增 PT1570-R10 专属 5G 射频表 `RTK66587_BPF_YH1570`（射频表增至 82 张）；`power-tables.c` 默认启用 `stock_power=true`（对齐原厂 FCC `TXPWR_LMT`、取消 regdb 截断），并移除会压低 5G HE80 功率并导致校验异常的 `0xd208` / `0xd21c` 限功率 bit。
- **2.4G（RTL8192XB）校准与晶振适配**：`pci.c` 默认开启 `independent_xtal=true`、新增 `xb_rfe54` 参数并更新 `tssi-thermal-2g.bin`；补全 `xb-dpk.h`、`xb-gapk.h`、`xb-op5k.h`、`xb-tssi.h`、`cfo.h`、`dig-runtime.h` 校准与动态增益链路。
- **WFO 硬件加速与系统调度优化**：`pe-tx-code.h` 升级为 WFO 适配版（`64B headroom + 1024 VP + CPU4/5`，MD5 `7d260ee18eae9a7fc9ccad72d2e67031`）；`apply-board.sh` 为 `rtl_ax_ap` 启用 RFS `rps_flow_cnt` 多核收包分发，并将 `rtl9617c-cpu` 的 `schedutil` 调频延迟由 `100000` 降至 `20000` 微秒。
- **速率自适应、扫描与 DFS 完善**：新增 `rate-report.h`、`physts.h`、`scan.h`、`dfs.h`，完善 PPDU 信号/RSSI 采样、Beamformee（`bfee`）状态、扫描帧匹配及 DFS/ACI 报告，并移除 `rx.c` 中的调试抓包开销。
- **自动编译**：`.github/workflows/Build-PT1570-R10.yml` 已开启 `push` 到 `main` 分支自动编译并滚动发布 Release（同时保留 `workflow_dispatch` 手动触发）。

---

## 5. 上游与致谢

### 上游基座（2026-11-30 起）

| 项目 | 值 |
|---|---|
| 仓库 | `crysister/rtl9617c-immortalwrt` |
| 默认分支 | `master` |
| 基座 | ImmortalWrt + Linux 6.18.64；feeds 含 `crysister/rtl9617c-packages` |


### 致谢

- 源码基座：[`crysister/rtl9617c-immortalwrt`](https://github.com/crysister/rtl9617c-immortalwrt)
- Workflow 结构参考：P3TERX `Actions-OpenWrt`
- DTS 依据：PT1570-R10 真机 `/proc/device-tree` 全量导出（447 个属性）交叉核对

许可证随上游：GPL-2.0。刷机有风险，请先确认自己有救砖手段（U-Boot Web Failsafe / 串口）。
