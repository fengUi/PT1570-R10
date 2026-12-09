#!/bin/bash
# ================================================================
# diy-part2.sh —— 默认值定制 + 配置定型（加载 .config 之后运行）
# 运行目录：OpenWrt 源码根（$BUILD_ROOT/openwrt）
# ================================================================
set -euo pipefail

# ---- 失败诊断 ----------------------------------------------------
# 断言失败时输出 GitHub 注解（::error::），run 页面顶部直接能看到原因，
# 不用翻几千行日志；ERR trap 兜住"没预想到会失败"的命令（如 for sym in $REMOVED_PKGS; do
  sed -i "/^CONFIG_PACKAGE_${sym}=/d; /^# CONFIG_PACKAGE_${sym} is not set$/d" .config
  echo "# CONFIG_PACKAGE_${sym} is not set" >> .config
done
make defconfig）。
# 注意 fail 里的 exit 不触发 ERR trap，所以不会重复报错。
fail() { echo "::error::diy-part2: $*" >&2; exit 1; }
trap 'rc=$?; [ "$rc" -eq 0 ] || echo "::error::diy-part2 意外失败 rc=$rc：$BASH_COMMAND" >&2' ERR

# 机型选择出问题时把现场一次性打全：这两类证据能直接把原因分开——
#   A. tmp/.config-target.in 里没有 DEVICE_xxx  -> image/Makefile 注入没生效
#   B. 有，但 .config 里被丢掉                   -> defconfig 没采纳（依赖/choice 问题）
dev_diag() {
  {
    echo "---------- 机型选择诊断 ----------"
    printf 'TARGET_MODEL env = <%s>\n' "${TARGET_MODEL-<unset>}"
    printf 'PROFILE          = <%s>  (len=%d)\n' "$PROFILE" "${#PROFILE}"
    printf '.config 行数      = %s\n' "$(wc -l < .config 2>/dev/null || echo '?')"
    echo "-- .config 里的 TARGET_* 符号 --"
    grep -nE '^CONFIG_TARGET_' .config 2>/dev/null | head -40 || true
    echo "-- .config 里的 DEVICE_* 行（含未选中的） --"
    grep -nE 'CONFIG_TARGET_[A-Za-z0-9_]+_DEVICE_' .config 2>/dev/null | head -20 || true
    echo "-- tmp/.config-target.in 里 rtl9617c 的定义 --"
    grep -nE 'TARGET_rtl9617c' tmp/.config-target.in 2>/dev/null | head -30 || true
    echo "-- tmp/.targetinfo 里 rtl9617c 的 profile（只看本 target 块）--"
    awk '/^Target: /{show = ($2 ~ /^rtl9617c/)} show' tmp/.targetinfo 2>/dev/null \
      | grep -E '^Target:|^Target-Profile:' | head -30 || true
    echo "-- image/Makefile 的 Device / BuildImage 顺序 --"
    grep -nE '^define Device/|^TARGET_DEVICES \+=|^\$\(eval \$\(call BuildImage\)\)' \
      target/linux/rtl9617c/image/Makefile 2>/dev/null | tail -20 || true
    echo "----------------------------------"
  } >&2
}

ASSETS="${ASSETS:-$GITHUB_WORKSPACE}"

# ---- 机型选择：来自 workflow_dispatch 的 target_model 输入 ----
# 只编所选机型；其余机型在下面第 5 节统一关闭。
ALL_DEVICES="youhua_pt1570_r10 tianyi_tyfza1_2p5g tianyi_tyfza1_4ge youhua_pt1500_h10_2p5g"
# defconfig 容易丢弃的包：先重新断言，硬断言阶段再复核同一份清单。
CORE_PKGS="rtl9617c-pon-control luci-app-rtl9617c-pon luci-app-rtl9617c-qos-v2 \
           kmod-rtl-ax-ap luci-ssl uhttpd fitblk \
           honk luci-app-honk luci-lib-daeuniverse luci-i18n-daeuniverse-zh-cn \
           vmlinux-btf-builtin kmod-veth kmod-sched-bpf \
           kmod-nft-queue kmod-nfnetlink-queue v2ray-geoip v2ray-geosite"
# 只在硬断言阶段复核的包（不参与重新断言，避免掩盖 defconfig 的丢包问题）。
EXTRA_PKGS="luci-theme-argon luci-i18n-argon-config-zh-cn \
            wpad-mesh-openssl"
REMOVED_PKGS="tailscale luci-app-tailscale-community luci-i18n-tailscale-community-zh-cn kmod-tun \
              luci-app-samba4 samba4-server wsdd2 avahi-daemon vsftpd \
              luci-app-upnp miniupnpd-nftables luci-app-wol \
              luci-theme-fluent luci-i18n-fluent-zh-cn \
              block-mount kmod-fs-ext4 kmod-fs-vfat kmod-nls-utf8 \
              kmod-usb-storage kmod-usb-storage-uas"
# 去掉可能混进来的 CR / 首尾空白（2026-11-30 首跑教训：这类不可见字符会让
# 下面的白名单 case 仍然命中、精确比较却全部失配，最后表现成"启用了 0 个机型"）。
PROFILE="$(printf '%s' "${TARGET_MODEL:-youhua_pt1570_r10}" \
           | tr -d '\r\n' \
           | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
[ -n "$PROFILE" ] || PROFILE=youhua_pt1570_r10
case " $ALL_DEVICES " in
  *" $PROFILE "*) ;;
  *) fail "未知机型 '$PROFILE'（可选：$ALL_DEVICES）" ;;
esac
# 双保险：上面的 case 对首尾空白不敏感，这里再做一次精确成员比较。
_exact=0
for _d in $ALL_DEVICES; do [ "$_d" = "$PROFILE" ] && _exact=1; done
[ "$_exact" = "1" ] \
  || fail "机型名 '$PROFILE' 与列表不完全一致（含不可见字符？请重跑并只选下拉项）"
# 主机名/SSID 默认值跟随机型（仍可用环境变量覆盖）
case "$PROFILE" in
  youhua_pt1570_r10)      MODEL_LABEL="PT1570-R10" ;;
  tianyi_tyfza1_2p5g)     MODEL_LABEL="TYFZA1-2.5G" ;;
  tianyi_tyfza1_4ge)      MODEL_LABEL="TYFZA1-4GE" ;;
  youhua_pt1500_h10_2p5g) MODEL_LABEL="PT1500-H10" ;;
esac
WRT_IP="${WRT_IP:-192.168.1.1}"
WRT_NAME="${WRT_NAME:-$MODEL_LABEL}"
# 2026-11-19 起无线默认值完全跟随 ITB 原厂固件：SSID/加密由
# files/etc/uci-defaults/92-tyfza1-wifi-default 在首启时生成，不再编译期改写模板。
WRT_TZ="${WRT_TZ:-<+08>-8}"
WRT_ZONENAME="${WRT_ZONENAME:-Asia/Shanghai}"
FW_AUTHOR="${FW_AUTHOR:-lu-1991}"
echo "TARGET_MODEL=$PROFILE (hostname=$MODEL_LABEL)"

CFG="package/base-files/files/bin/config_generate"
WIFI_UC="package/network/config/wifi-scripts/files/lib/wifi/mac80211.uc"

echo "=========================================="
echo "diy-part2: 默认值定制 + 配置定型"
echo "=========================================="

echo "---- [1/7] config_generate 默认值 ----"
# ---- 1. config_generate 默认值 ----
if [ -f "$CFG" ]; then
  sed -i "s/192\.168\.[0-9]*\.[0-9]*/$WRT_IP/g" "$CFG"
  sed -i "s|set system\.@system\[-1\]\.hostname='[^']*'|set system.@system[-1].hostname='$WRT_NAME'|" "$CFG"
  sed -i "s|timezone='[^']*'|timezone='$WRT_TZ'|" "$CFG"
  sed -i "s|zonename='[^']*'|zonename='$WRT_ZONENAME'|" "$CFG"
  sed -i \
    -e "s|time\.apple\.com|ntp.aliyun.com|g" \
    -e "s|time1\.google\.com|time1.cloud.tencent.com|g" \
    -e "s|time\.cloudflare\.com|ntp.ntsc.ac.cn|g" \
    -e "s|pool\.ntp\.org|cn.pool.ntp.org|g" "$CFG"
  echo "✅ IP=$WRT_IP hostname=$WRT_NAME tz=$WRT_TZ NTP=国内源"
else
  echo "::warning::未找到 $CFG，跳过默认值修改"
fi

echo "---- [1b/7] 无线方案（完全对齐 ITB 原厂固件） ----"
# ---- 1b. 无线默认值：mac80211.uc 保持原厂/上游原样 ----
# 2026-11-19：从 new-fit-4ge-20261119.itb 解包确认，原厂 mac80211.uc 与上游
# 逐行相同；SSID / WPA2-PSK / 首启启用全部由原厂 uci-defaults 负责：
#   files/etc/uci-defaults/92-tyfza1-wifi-default
#   files/etc/uci-defaults/92-tyfza1-wireless-country
# 本脚本不再改写生成器，只做"没有被上一版钉死脚本污染"的硬断言。
WIFI_DEF=files/etc/uci-defaults/92-tyfza1-wifi-default
test -f "$WIFI_DEF" \
  || fail "缺少原厂无线默认脚本 $WIFI_DEF"
grep -qF 'apply_vif default_radio0 "$model-5G-$suffix"' "$WIFI_DEF" \
  || fail "$WIFI_DEF 未设置型号化 5G SSID"
grep -qF 'apply_vif default_radio1 "$model-$suffix"' "$WIFI_DEF" \
  || fail "$WIFI_DEF 未设置型号化 2.4G SSID"
grep -qF "model='PT1570-R10'" "$WIFI_DEF" \
  || fail "$WIFI_DEF 缺 PT1570-R10 型号前缀映射"
grep -qF 'wireless.$vif.encryption=psk2' "$WIFI_DEF" \
  || fail "$WIFI_DEF 未设置 WPA2-PSK（裸值）"
grep -qF 'wireless.$vif.key=12345678' "$WIFI_DEF" \
  || fail "$WIFI_DEF 未设置默认密钥（裸值）"
! grep -qE "encryption='psk2'|key='12345678'" "$WIFI_DEF" \
  || fail "$WIFI_DEF 的 uci 值带字面单引号，hostapd 会失配"
# 2026-11-19 启动链路复核：factory 卷异常时 /tmp/tyfza1-factory/lan_mac 不存在，
# br-lan 在 S10boot 也还没建，原版 92 号脚本会 exit 0 提前退出并被 boot 删除，
# 导致 5G 停在 disabled=1 / SSID=OpenWrt / 加密=none。CI 版必须有回退与重试。
grep -qF 'suffix="0000"' "$WIFI_DEF" \
  || fail "$WIFI_DEF 缺无 MAC 兜底（factory 卷异常时默认无线配置会整段跳过）"
! grep -qE '^\[ -n "\$suffix" \] \|\| exit 0' "$WIFI_DEF" \
  || fail "$WIFI_DEF 仍会在无 MAC 时 exit 0 被 boot 删除"
grep -qF "|| exit 1" "$WIFI_DEF" \
  || fail "$WIFI_DEF 缺 wifi-iface 时序重试保护"
grep -qF "wifi config" "$WIFI_DEF" \
  || fail "$WIFI_DEF 缺主动 wifi config（phy 晚起时 SSID 会停在默认值）"
grep -qF 'is_default_ssid()' "$WIFI_DEF" \
  || fail "$WIFI_DEF 缺默认值自愈判定（升级后 SSID 无法恢复）"
# htmode / 信道仍交还驱动推导：模板里不允许残留旧的 HT20 钉死。
if [ -f "$WIFI_UC" ]; then
  if grep -qE 'htmode[[:space:]]*=[[:space:]]*"HT20"' "$WIFI_UC"; then
    fail "mac80211.uc 仍存在 htmode 钉死（应交还驱动推导）"
  fi
  grep -qF 'filter(htmode_order, (m) => band[lc(m)])[0]' "$WIFI_UC" \
    || fail "mac80211.uc 的 htmode 推导块缺失（原厂应保持上游原样）"
  echo "✅ mac80211.uc 保持原厂原样，htmode/信道交还驱动推导"
else
  echo "::warning::未找到 $WIFI_UC，跳过模板核验"
fi
echo "✅ 无线默认：PT1570-R10-xxxx / PT1570-R10-5G-xxxx + WPA2-PSK（首启由 92 号脚本生成，默认值自愈）"

echo "---- [1c/7] 2.4G 开机兜底脚本 ----"
# ---- 1c. 2.4G 开机兜底：首启阶段补齐 country / 启用 / 不隐藏 ----
# 编译期改的是"生成器"，前提是刷机时选"不保留配置"；否则 /etc/config/wireless
# 不会重新生成，等于没改。这里在首启阶段再兜一次。
# 注意：协议（htmode）与信道同样交还驱动推导，兜底脚本不做钉死 —— 与原厂一致。
WIFI24=files/etc/uci-defaults/97-pt1570-r10-wifi24
test -f "$WIFI24" \
  || fail "缺少 $WIFI24（2.4G 只有编译期改写，重启后可能回退）"
grep -qE "country='?CN" "$WIFI24" \
  || fail "$WIFI24 未设置 country=CN"
if grep -qE "htmode='?[A-Z]+[0-9]+|channel='?[0-9]+" "$WIFI24"; then
  fail "$WIFI24 不应钉死 htmode / 信道（应交还驱动推导）"
fi
echo "✅ 2.4G 开机兜底脚本就位：$WIFI24"

echo "---- [1d/7] 精简 QoS 菜单（移除硬件行为审计与流量镜像抓包） ----"
python3 - <<'PY'
import json, pathlib

drop_keys = {"admin/network/rtl9617c_mirror", "admin/network/rtl9617c_audit"}
patched = 0
for root_name in ("feeds", "package"):
    root = pathlib.Path(root_name)
    if not root.is_dir():
        continue
    for p in root.rglob("luci-app-rtl9617c-qos-v2.json"):
        data = json.loads(p.read_text(encoding="utf-8"))
        changed = False
        for k in drop_keys:
            if k in data:
                del data[k]
                changed = True
        if changed:
            p.write_text(json.dumps(data, indent="\t", ensure_ascii=False) + "\n", encoding="utf-8")
            print(f"  patched {p}: removed mirror/audit menus")
            patched += 1
if patched == 0:
    print("  info: no luci-app-rtl9617c-qos-v2.json found in feeds/package (will clean via uci-defaults)")
PY

echo "---- [2/7] apk 源声明 ----"
# ---- 2. apk 源声明 ----
mkdir -p files/etc/apk/repositories.d
{
  echo "# 本 target 架构 aarch64_cortex-a55，官方/国内镜像一般没有该目录，"
  echo "# 默认不启用任何外部源。配套内核模块与用户态包用同批 packages。"
} > files/etc/apk/repositories.d/distfeeds.list
echo "✅ distfeeds.list 已生成"

echo "---- [3/7] 固件版本号 ----"
# ---- 3. 固件版本号：追加作者与构建时间 ----
FW_BUILD_TIME="${FW_BUILD_TIME:-$(TZ=Asia/Shanghai date '+%Y-%m-%d %H:%M')}"
DESC_BODY='%D %V %C'
FW_DESC_SUFFIX="${FW_DESC_SUFFIX:-· ${FW_AUTHOR} · ${FW_BUILD_TIME}}"
FW_DESC_LINE="DISTRIB_DESCRIPTION='${DESC_BODY} ${FW_DESC_SUFFIX}'"
OSREL_LINE="OPENWRT_RELEASE=\"${DESC_BODY} ${FW_DESC_SUFFIX}\""
export FW_DESC_LINE OSREL_LINE
for f in package/base-files/files/etc/openwrt_release \
         package/base-files/files/usr/lib/os-release; do
  if [ -f "$f" ]; then
    if [ "${f##*/}" = "openwrt_release" ]; then
      perl -i -pe 's/^DISTRIB_DESCRIPTION=.*/$ENV{FW_DESC_LINE}/' "$f"
    else
      perl -i -pe 's/^OPENWRT_RELEASE=.*/$ENV{OSREL_LINE}/' "$f"
    fi
    echo "✅ 版本号模板已更新: $f"
  fi
done

echo "---- [4/7] 机型 profile ----"
# ---- 4. 机型 profile 双保险 ----
grep -q "^CONFIG_TARGET_rtl9617c_generic_DEVICE_${PROFILE}=y$" .config || \
  echo "CONFIG_TARGET_rtl9617c_generic_DEVICE_${PROFILE}=y" >> .config
sed -i "/^CONFIG_TARGET_PROFILE=/d" .config
echo "CONFIG_TARGET_PROFILE=\"DEVICE_${PROFILE}\"" >> .config

echo "---- [4b/7] ccache / initramfs ----"
# ---- 4b. 编译加速（ccache）与镜像范围（initramfs） ----
# ccache 的开关在上游 config/Config-devel.in 里是：
#     menuconfig DEVEL
#     config CCACHE
#         bool "Use ccache" if DEVEL        <-- 有 "if DEVEL"
# 也就是说 DEVEL=n 时该符号**不可见**，Kconfig 会把它强制回默认值 n，
# .config 里写的 CONFIG_CCACHE=y 会被 defconfig 改写成 "# ... is not set"。
# 2026-11-14 实测：只写 CCACHE=y 时，下面第 6 节的断言直接失败（job 25 秒退出）。
# 所以必须同时打开 DEVEL —— 它只是让"开发者选项"可见，不改默认产物。
sed -i '/^# CONFIG_DEVEL is not set$/d; /^CONFIG_DEVEL=/d' .config
echo "CONFIG_DEVEL=y" >> .config
# DEVEL=y 会顺带把 AUTOREBUILD 的默认值变成 y（config/Config-devel.in 里
# "bool ... if DEVEL" + "default y"）。CI 里它只会让 make 反复重编，显式关掉。
sed -i '/^# CONFIG_AUTOREBUILD is not set$/d; /^CONFIG_AUTOREBUILD=/d' .config
echo "# CONFIG_AUTOREBUILD is not set" >> .config
# ccache 缓存目录由 rules.mk 决定：CONFIG_CCACHE_DIR 为空时用 $(TOPDIR)/.ccache
# （即源码根的 .ccache），workflow 按这个路径做缓存。
sed -i '/^# CONFIG_CCACHE is not set$/d; /^CONFIG_CCACHE=/d' .config
echo "CONFIG_CCACHE=y" >> .config
echo "✅ ccache: 启用（DEVEL=y，AUTOREBUILD 关闭）"

# initramfs-recovery 要单独再编一遍内核（约多 8 分钟）。
# 默认不编；需要救砖镜像时在 Run workflow 里勾 build_initramfs。
if [ "${BUILD_INITRAMFS:-false}" = "true" ]; then
  sed -i '/^# CONFIG_TARGET_ROOTFS_INITRAMFS is not set$/d' .config
  echo "CONFIG_TARGET_ROOTFS_INITRAMFS=y" >> .config
  echo "✅ initramfs-recovery: 构建（+约 8 分钟）"
else
  sed -i '/^CONFIG_TARGET_ROOTFS_INITRAMFS=y$/d' .config
  echo "# CONFIG_TARGET_ROOTFS_INITRAMFS is not set" >> .config
  echo "✅ initramfs-recovery: 跳过（仅出 sysupgrade.itb）"
fi

echo "---- [5/7] 两次 defconfig（最慢的一步） ----"
# ---- 5. 两次 defconfig + 丢包重新断言 ----
# uboot-envtools 的 host fw_printenv 在此 target 会挂，必须保持关闭
sed -i 's|^CONFIG_PACKAGE_uboot-envtools=y|# CONFIG_PACKAGE_uboot-envtools is not set|' .config

# 兜底：删掉 tmp/*.in 里指向已不存在文件的 source 行。kconfig 遇到这种行会
# "glob failed: No files found ..." 直接让 defconfig 退出 2（2026-12-01 实测）。
python3 - <<'PY'
import pathlib, re
for name in ('tmp/.config-package.in', 'tmp/.config-target.in', 'tmp/.config-feeds.in'):
    p = pathlib.Path(name)
    if not p.exists():
        continue
    out, removed = [], []
    for line in p.read_text(encoding='utf-8', errors='replace').splitlines(keepends=True):
        m = re.match(r'^\s*source\s+"([^"]+)"\s*$', line)
        if m and not pathlib.Path(m.group(1)).exists():
            removed.append(m.group(1))
            continue
        out.append(line)
    if removed:
        with open(p, 'w', encoding='utf-8', newline='\n') as f:
            f.write(''.join(out))
        print('  kconfig 清理 %s: %d 条失效 source（%s）'
              % (name, len(removed), ', '.join(removed[:3])))
PY

for sym in $REMOVED_PKGS; do
  sed -i "/^CONFIG_PACKAGE_${sym}=/d; /^# CONFIG_PACKAGE_${sym} is not set$/d" .config
  echo "# CONFIG_PACKAGE_${sym} is not set" >> .config
done
make defconfig
# 机型符号必须真的存在于 target 元数据里。不存在时 defconfig 不报错，只会把
# .config 里那行 DEVICE_xxx=y 静默丢掉，最后表现成"启用了 0 个机型"。
grep -q "^config TARGET_rtl9617c_generic_DEVICE_${PROFILE}\$" tmp/.config-target.in 2>/dev/null \
  || { dev_diag; fail "target 元数据里没有 DEVICE_${PROFILE}（image/Makefile 注入无效？）"; }
# 兜底：defconfig 若把 target 三件套清掉（choice 的 reset/默认值变化），后面的
# "0 机型" 就是这么来的。重新写回再收一次，把这条路径堵死。
if ! grep -q '^CONFIG_TARGET_rtl9617c=y$' .config \
   || ! grep -q '^CONFIG_TARGET_rtl9617c_generic=y$' .config; then
  echo "  defconfig 丢掉了 TARGET 三件套，写回后重跑一次"
  {
    echo 'CONFIG_TARGET_rtl9617c=y'
    echo 'CONFIG_TARGET_rtl9617c_generic=y'
    echo 'CONFIG_TARGET_BOARD="rtl9617c"'
    echo 'CONFIG_TARGET_SUBTARGET="generic"'
  } >> .config
  for sym in $REMOVED_PKGS; do
  sed -i "/^CONFIG_PACKAGE_${sym}=/d; /^# CONFIG_PACKAGE_${sym} is not set$/d" .config
  echo "# CONFIG_PACKAGE_${sym} is not set" >> .config
done
make defconfig
fi
for sym in $CORE_PKGS; do
  if ! grep -q "^CONFIG_PACKAGE_${sym}=y$" .config; then
    sed -i "/^# CONFIG_PACKAGE_${sym} is not set$/d; /^CONFIG_PACKAGE_${sym}=/d" .config
    echo "CONFIG_PACKAGE_${sym}=y" >> .config
    echo "  re-asserted $sym"
  fi
done
for sym in $REMOVED_PKGS; do
  sed -i "/^CONFIG_PACKAGE_${sym}=/d; /^# CONFIG_PACKAGE_${sym} is not set$/d" .config
  echo "# CONFIG_PACKAGE_${sym} is not set" >> .config
done
make defconfig

# 只构建所选机型：defconfig 会把 target 的默认机型一起选中，多产出其它 itb。
# 产物文件名 tianyi_* 字母序在 youhua_* 之前，取产物/校验时极易抓错（2026-11-13 实测）。
# 先补一次所选机型（defconfig 可能把它清成 not set），再关掉其余机型。
grep -q "^CONFIG_TARGET_rtl9617c_generic_DEVICE_${PROFILE}=y$" .config \
  || echo "CONFIG_TARGET_rtl9617c_generic_DEVICE_${PROFILE}=y" >> .config
for d in $ALL_DEVICES; do
  [ "$d" = "$PROFILE" ] && continue
  sed -i "s|^CONFIG_TARGET_rtl9617c_generic_DEVICE_${d}=y$|# CONFIG_TARGET_rtl9617c_generic_DEVICE_${d} is not set|" .config
done
n_dev=$(grep -cE '^CONFIG_TARGET_rtl9617c_generic_DEVICE_[A-Za-z0-9_]+=y$' .config || true)
if [ "$n_dev" != "1" ]; then
  dev_diag
  fail "启用了 $n_dev 个机型，必须只有 $PROFILE"
fi

echo "---- [6/7] 硬断言 ----"
# ---- 6. 硬断言（任何一条失败都说明配置被破坏，提前终止而不是编两小时后炸）----
echo "===== hard assertions ====="
# 虚拟包防御：miniupnpd 只有 PROVIDES，写裸名必被 defconfig 丢弃
! grep -q '^CONFIG_PACKAGE_miniupnpd=y$' .config \
  || fail "CONFIG_PACKAGE_miniupnpd=y 是虚拟包，必须写 miniupnpd-nftables"
grep -q "^CONFIG_TARGET_rtl9617c_generic_DEVICE_${PROFILE}=y$" .config \
  || fail "profile $PROFILE 未启用"
# defconfig 会把没有依赖的选项清掉，这里确认"加速"与"镜像范围"没被悄悄改回去
grep -q '^CONFIG_DEVEL=y$' .config \
  || fail "CONFIG_DEVEL 被 defconfig 丢弃（它不可见时 CONFIG_CCACHE 会连带失效）"
echo "  OK   CONFIG_DEVEL=y"
grep -q '^CONFIG_CCACHE=y$' .config \
  || fail "CONFIG_CCACHE 被 defconfig 丢弃（编译会慢很多）"
echo "  OK   CONFIG_CCACHE=y"
if grep -qE '^CONFIG_AUTOREBUILD=y$' .config; then
  fail "CONFIG_AUTOREBUILD 被 DEVEL 带成 y（会让 make 反复重编）"
fi
echo "  OK   AUTOREBUILD 已关闭"
if [ "${BUILD_INITRAMFS:-false}" = "true" ]; then
  grep -q '^CONFIG_TARGET_ROOTFS_INITRAMFS=y$' .config \
    || fail "勾了 build_initramfs 但 CONFIG_TARGET_ROOTFS_INITRAMFS 未启用"
  echo "  OK   initramfs-recovery 已启用"
else
  grep -q '^# CONFIG_TARGET_ROOTFS_INITRAMFS is not set$' .config \
    || fail "未勾 build_initramfs，但 initramfs 仍被启用（会多编一次内核）"
  echo "  OK   initramfs-recovery 已关闭"
fi
for sym in $CORE_PKGS $EXTRA_PKGS; do
  grep -q "^CONFIG_PACKAGE_${sym}=y$" .config \
    || fail "$sym 在两次 defconfig 后被丢弃"
  echo "  OK   $sym"
done
for sym in tailscale luci-app-tailscale-community samba4-server luci-app-samba4 \
           vsftpd miniupnpd-nftables luci-app-upnp luci-app-wol luci-theme-fluent; do
  if grep -q "^CONFIG_PACKAGE_${sym}=y$" .config; then
    fail "精简包 ${sym} 仍被启用（应已卸载）"
  fi
done
echo "  OK   已确认卸载 tailscale/samba4/vsftpd/upnp/wol/fluent 等精简包，默认使用 Argon 主题"
grep -q '^# CONFIG_PACKAGE_uboot-envtools is not set$' .config \
  || fail "uboot-envtools 必须关闭"
echo "  OK   uboot-envtools disabled"

# FIT rootfs 能不能挂上，取决于两个内核符号（必须落在 target config，
# 写顶层 .config 会被 for sym in $REMOVED_PKGS; do
  sed -i "/^CONFIG_PACKAGE_${sym}=/d; /^# CONFIG_PACKAGE_${sym} is not set$/d" .config
  echo "# CONFIG_PACKAGE_${sym} is not set" >> .config
done
make defconfig 静默丢弃）
grep -q '^CONFIG_UIMAGE_FIT_BLK=y$' target/linux/rtl9617c/config-6.18 \
  || fail "target config-6.18 缺少 CONFIG_UIMAGE_FIT_BLK=y"
grep -q '^CONFIG_MTD_ROOTFS_ROOT_DEV=y$' target/linux/generic/config-6.18 \
  || fail "generic config-6.18 缺少 CONFIG_MTD_ROOTFS_ROOT_DEV=y"
echo "  OK   UIMAGE_FIT_BLK + MTD_ROOTFS_ROOT_DEV"
# 新上游默认不带 rtl_ax_ap / tyfza1 LED 符号，apply-board.sh 必须已经注入。
grep -q '^CONFIG_RTL_AX_AP=m$' target/linux/rtl9617c/config-6.18 \
  || fail "target config-6.18 缺 CONFIG_RTL_AX_AP=m（apply-board.sh 未生效？）"
grep -q '^CONFIG_LEDS_TYFZA1=y$' target/linux/rtl9617c/config-6.18 \
  || fail "target config-6.18 缺 CONFIG_LEDS_TYFZA1=y（rtl_ax_ap 会 undefined symbol）"
echo "  OK   RTL_AX_AP + LEDS_TYFZA1（移植层已注入）"

# 默认 WAN = pon0 + DHCP（2026-12-03 按用户要求取消 pon0.1101 VLAN / PPPoE）。
# 其它机型的上行未在本仓库验证，不带这套默认值，由上游默认配置接管。
WAN_DEF=files/etc/uci-defaults/95-pt1570-wan-default
if [ "$PROFILE" = "youhua_pt1570_r10" ]; then
  test -f "$WAN_DEF" \
    || fail "缺少默认 WAN 的 uci-defaults 脚本"
  grep -qF "network.wan.proto='dhcp'" "$WAN_DEF" \
    || fail "默认 WAN 未设为 DHCP"
  grep -qF "network.wan.device='pon0'" "$WAN_DEF" \
    || fail "默认 WAN 未指向 pon0"
  # 不再创建 8021q VLAN 子接口；旧版本 pon0.1101 仅作为清理对象出现。
  ! grep -qE 'uci -q set network\.@device.*type=8021q|vlan_dev=' "$WAN_DEF" \
    || fail "$WAN_DEF 仍在创建 8021q VLAN 子接口（应已取消）"
  # 新 pon 包（rtl9617c-pon-control）的 /etc/config/pon 没有 offload 选项，
  # FE 数据面由驱动 enable_datapath() 自管；脚本里再写 uci 开关属于误导。
  ! grep -q 'pon\.pon\.offload' "$WAN_DEF" \
    || fail "$WAN_DEF 仍在写新栈不存在的 pon.pon.offload"
  echo "  OK   default WAN -> pon0 (dhcp), no VLAN, FE 由驱动自管"
else
  # 同步删掉资产树与源码树两份副本，避免 payload 校验 MISMATCH / 镜像带错默认值
  rm -f "$WAN_DEF" "$ASSETS/files/etc/uci-defaults/95-pt1570-wan-default"
  echo "  SKIP default WAN（$PROFILE 非 R10，交由上游默认）"
fi

# 板级注入核验
grep -q "SUPPORTED_DEVICES += youhua,pt1570-r10" target/linux/rtl9617c/image/Makefile \
  || fail "image/Makefile 缺少 SUPPORTED_DEVICES"
grep -q "youhua,pt1570-r10" target/linux/rtl9617c/base-files/lib/upgrade/platform.sh \
  || fail "platform.sh 白名单缺少 youhua,pt1570-r10"
test -f target/linux/rtl9617c/dts/rtl9617c-pt1570-r10.dts \
  || fail "DTS 缺失"
echo "  OK   DTS + image/Makefile + platform.sh"

# 空配置 defconfig 会把上游默认 target 的包写成显式 =y（污染源），反向断言
for bad in kmod-mac80211 kmod-cfg80211 kmod-mt7915e kmod-mt76-core \
           wpad-basic-mbedtls mt7981-wo-firmware eip197-mini-firmware; do
  if grep -qE "^CONFIG_PACKAGE_${bad}=(y|m)$" .config; then
    fail "检测到污染包 ${bad}（默认 target 的包残留）"
  fi
done
echo "  OK   无 mediatek/openwrt_one 残留包"

# WiFi 驱动 overlay 核验：PE 头必须是已适配 WFO (64B headroom + 1024 VP + CPU4/5) 的 4076-word 版本
DST=target/linux/rtl9617c/files-6.18/drivers/net/wireless/realtek/rtl_ax_ap
got=$(md5sum "$DST/pe-tx-code.h" | cut -d' ' -f1)
[ "$got" = "7d260ee18eae9a7fc9ccad72d2e67031" ] \
  || fail "pe-tx-code.h md5=$got，参考版 PE 程序未生效"
echo "  OK   rtl_ax_ap = PT1570 verified version"

# hostapd / wpad 必须编入 11ac / 11ax，否则运行时会报 unknown configuration item 'ieee80211ax'
grep -q "^CONFIG_DRIVER_11AC_SUPPORT=y$" .config \
  || fail ".config 缺少 CONFIG_DRIVER_11AC_SUPPORT=y"
grep -q "^CONFIG_DRIVER_11AX_SUPPORT=y$" .config \
  || fail ".config 缺少 CONFIG_DRIVER_11AX_SUPPORT=y"
echo "  OK   wpad 802.11ac/11ax enabled"

# honk (eBPF) 必须启用 KERNEL_DEBUG_INFO_BTF（需先关掉 KERNEL_DEBUG_INFO_REDUCED）
grep -q "^CONFIG_KERNEL_DEBUG_INFO_BTF=y$" .config \
  || fail ".config 缺少 CONFIG_KERNEL_DEBUG_INFO_BTF=y"
echo "  OK   kernel BTF enabled"

echo "===== key config ====="
grep -E '^CONFIG_TARGET_(BOARD|SUBTARGET)=' .config || true
cp .config "$ASSETS/Config-final.txt"
echo "🎉 diy-part2.sh 完成"
