#!/bin/bash
# ================================================================
# diy-part1.sh —— 源码树定制（feeds 安装之后、加载 .config 之前）
# 运行目录：OpenWrt 源码根（$BUILD_ROOT/openwrt）
#
# diy-part1 = 往源码树里"注入"，diy-part2 = 对 .config "定型"。
#
# 本脚本做三件事（全部幂等，重复执行安全）：
#   1) 注入 PT1570-R10 板级支持（DTS + image/Makefile + sysupgrade 白名单）
#   2) 把 rtl_ax_ap 驱动整套替换为已真机验证的 PT1570 版本
#      （PE IRAM revert；含 pe-tx-code.h，md5 校验在 overlay 脚本内）
#      ⚠️ 因此 workflow 不再需要 "Build PE firmware" 现场编译步骤——
#         那一步编出的正是已知坏版 PE 头文件，会被这里直接覆盖。
#   3) 修补上游（fitblk 64MiB 上限；新树无 tyfza1-factory，权威副本由 files/ 注入）
#      + 注入 rtl_ax_ap 所需内核适配层（Kconfig patch / tyfza1 LED / modules.mk）
# ================================================================
set -euo pipefail

ASSETS="${ASSETS:-$GITHUB_WORKSPACE}"
WRT="${WRT:-$PWD}"
BOARD="r10"          # R10-only，固定值
DTS_STATUS="${DTS_STATUS:-verified}"

echo "=========================================="
echo "diy-part1: 注入 PT1570-R10 板级支持"
echo "  assets = $ASSETS"
echo "  wrt    = $WRT"
echo "=========================================="

test -f "$WRT/package/base-files/files/bin/config_generate" \
  || { echo "ERROR: $WRT 不是 OpenWrt 源码根" >&2; exit 1; }

# ---- 0. feeds 裁剪：去掉不编的 feed，消掉两处 kconfig 递归依赖 ----
# 新上游 feeds.conf.default 带 video（qt5 全套），本仓库一个 qt5 包都不编；
# 但 feeds/video/frameworks/qt5/qt5base/Config.in 里那个 choice 与
# PACKAGE_qt5base-gui 互相依赖，每次 make defconfig 都刷两屏
# "recursive dependency detected"。packages feed 里 fwknop 的 FWKNOPD_GPG
# 被 luci-app-fwknopd select、又反过来 depends on PACKAGE_fwknopd，同样成环。
# 两处都与本机型无关，直接在 feeds 安装之后剪掉（diy-part1 正好跑在
# feeds install 之后、make defconfig 之前）。
if [ -f "$WRT/feeds.conf" ]; then
  sed -i '/^src-git video[[:space:]]/d' "$WRT/feeds.conf"
  echo "feeds.conf: 已移除 video feed（不编 qt5）"
fi
rm -rf "$WRT/feeds/video" "$WRT/package/feeds/video"
# 只删 Options 文件，包本体和 luci-app-fwknopd 都还在，只是不再成环
rm -f "$WRT/feeds/packages/net/fwknop/Config.in"
echo "feeds 裁剪完成：video feed 移除、fwknop/Config.in 移除"

# ---- 1. 板级支持 ----
PT1570_BOARD="$BOARD" ASSETS="$ASSETS" WRT="$WRT" DTS_STATUS="$DTS_STATUS" \
  bash "$ASSETS/scripts/apply-board.sh"

# ---- 2. WiFi 驱动 overlay（必须在任何 make 之前：内核展开 files-6.18 要用）----
ASSETS="$ASSETS" WRT="$WRT" bash "$ASSETS/scripts/overlay-wifi-driver.sh"

# ---- 3. 上游包内修补（factory 校准提取 284 字节）----
ASSETS="$ASSETS" WRT="$WRT" bash "$ASSETS/scripts/patch-upstream.sh"

echo "🎉 diy-part1.sh 完成"
