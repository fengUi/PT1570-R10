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

# ---- 0. Kconfig 去环：就地修补 Config.in，绝不删文件 ----
# 新上游 feeds 有两处与本机型无关、却会让 make defconfig 失败的递归依赖：
#   video/qt5base: choice(depends on PACKAGE_qt5base-gui)
#                  <- PACKAGE_qt5base-gui depends on BUILD_qt5base-gui_OPENGL_OPENGLES2
#                  <- 该 choice
#   packages/fwknop: PACKAGE_fwknopd <- selected by PACKAGE_luci-app-fwknopd
#                    <- depends on FWKNOPD_GPG <- depends on PACKAGE_fwknopd
# ⚠️ 不能删 Config.in：`tmp/.config-package.in` 会残留 source 行，kconfig 直接
#    "glob failed: No files found ..." 让 defconfig 退出 2（2026-12-01 实测）。
#    只摘掉成环的那一行 depends on，符号全部保留，luci 的引用仍是合法依赖。
if [ -f "$WRT/feeds.conf" ]; then
  sed -i '/^src-git video[[:space:]]/d' "$WRT/feeds.conf"
  echo "feeds.conf: 已移除 video feed 声明（不编 qt5）"
fi
python3 - "$WRT" <<'PY'
import pathlib, sys

wrt = pathlib.Path(sys.argv[1])

def write(p, text):
    with open(p, 'w', encoding='utf-8', newline='\n') as f:
        f.write(text)

def report(action, p):
    print('  feeds 去环: %s %s' % (action, p.relative_to(wrt)))

# 1) fwknop：菜单级 depends on PACKAGE_fwknopd 是环的起点，其它内容原样保留。
p = wrt / 'feeds/packages/net/fwknop/Config.in'
dep = '\tdepends on PACKAGE_fwknopd || PACKAGE_fwknop\n'
fallback = (
    '#fwknop config\n'
    'menu "Configuration"\n\n'
    'config FWKNOPD_GPG\n'
    '\tbool "Enable GPG support"\n'
    '\tselect PACKAGE_gnupg2\n'
    '\tdefault n\n\n'
    'config FWKNOPD_NFQ_CAPTURE\n'
    '\tbool "Enable netfilter_queue capture support (disables libpcap support)"\n'
    '\tselect PACKAGE_iptables-mod-nfqueue\n'
    '\tdefault n\n\n'
    'endmenu\n'
)
if p.exists():
    text = p.read_text(encoding='utf-8', errors='replace')
    if dep in text:
        write(p, text.replace(dep, '', 1))
        report('移除菜单依赖', p)
    else:
        report('已去环（幂等跳过）', p)
else:
    p.parent.mkdir(parents=True, exist_ok=True)
    write(p, fallback)
    report('重建去环版本', p)

# 2) video/qt5base：只去掉 choice 块里的 depends on PACKAGE_qt5base-gui；
#    文件里另外 4 处同名 depends 是普通依赖，不能动。
root = wrt / 'feeds/video'
if root.is_dir():
    for p in root.rglob('Config.in'):
        text = p.read_text(encoding='utf-8', errors='replace')
        if 'BUILD_qt5base-gui_OPENGL_OPENGLES2' not in text \
           or 'depends on PACKAGE_qt5base-gui' not in text:
            continue
        out, inside, removed = [], False, 0
        for line in text.splitlines(keepends=True):
            s = line.strip()
            if s == 'choice' or s.startswith('choice '):
                inside = True
            elif s == 'endchoice':
                inside = False
            if inside and s == 'depends on PACKAGE_qt5base-gui':
                removed += 1
                continue
            out.append(line)
        if removed:
            write(p, ''.join(out))
            report('移除 choice 依赖', p)
        else:
            report('已去环（幂等跳过）', p)
PY
echo "feeds 去环完成：Config.in 全部保留（避免 source glob failed）"

# ---- 1. 板级支持 ----
PT1570_BOARD="$BOARD" ASSETS="$ASSETS" WRT="$WRT" DTS_STATUS="$DTS_STATUS" \
  bash "$ASSETS/scripts/apply-board.sh"

# ---- 2. WiFi 驱动 overlay（必须在任何 make 之前：内核展开 files-6.18 要用）----
ASSETS="$ASSETS" WRT="$WRT" bash "$ASSETS/scripts/overlay-wifi-driver.sh"

# ---- 3. 上游包内修补（factory 校准提取 284 字节）----
ASSETS="$ASSETS" WRT="$WRT" bash "$ASSETS/scripts/patch-upstream.sh"

# ---- 4. 注入 honk + luci-app-honk + vmlinux-btf-builtin (daeuniverse/openwrt-packages) ----
HONK_FEED="$WRT/package/daeuniverse"
if [ ! -d "$HONK_FEED/honk" ]; then
  rm -rf "$HONK_FEED"
  git clone --depth=1 https://github.com/daeuniverse/openwrt-packages.git "$HONK_FEED"
  rm -rf "$HONK_FEED/dae" "$HONK_FEED/luci-app-dae" "$HONK_FEED/vmlinux-btf" "$HONK_FEED/.git"
fi
if [ ! -f "$HONK_FEED/honk/src/Cargo.toml" ]; then
  rm -rf "$HONK_FEED/honk/src"
  git clone --depth=1 --branch v0.1.0-beta.7 https://github.com/daeuniverse/honk.git "$HONK_FEED/honk/src"
fi

echo "🎉 diy-part1.sh 完成"
