#!/bin/bash
# ================================================================
# preflight.sh —— PT1570-R10-CI 静态自检
# 在仓库根目录运行；可选 env WRT=已注入的源码树 做第 8 节深度校验。
# 任何 FAIL 都会让 CI 在编译前终止（workflow 第 12 步调用）。
# ================================================================
set -uo pipefail
cd "$(dirname "$0")/.."

FAILS=0
FAILED_MSGS=()
ok()   { echo "  OK   $*"; }
bad()  { echo "  FAIL $*"; FAILS=$((FAILS+1)); FAILED_MSGS+=("$*"); }
warn() { echo "  WARN $*"; }
sec()  { echo "=== $* ==="; }

# ---------------------------------------------------------------
sec "1. 项目结构完整性"
# workflow 文件名不写死：用户可能在网页上传时改名（如 "Build PT1570-R10.yml"），
# GitHub 不在乎文件名，只要内容对即可 —— 按"目录里至少一个 yml"检查。
WF=$(find .github/workflows -maxdepth 1 -name '*.yml' -o -maxdepth 1 -name '*.yaml' 2>/dev/null | head -1)
for f in diy-part1.sh diy-part2.sh \
         configs/youhua_pt1570-r10.config \
         scripts/apply-board.sh scripts/overlay-wifi-driver.sh \
         scripts/patch-upstream.sh scripts/verify-rf-tables.py \
         scripts/verify-fit-boot.py \
         board/dts/rtl9617c-pt1570-r10.dts board/devices/pt1570-r10.mk.inc \
         board/dts/rtl9617c-tyfza1-4ge.dts board/devices/tyfza1-4ge.mk.inc \
         board/kernel/901-pt1570-native-radio.patch \
         board/kernel/902-pt1570-native-leds.patch \
         board/kernel/903-mac80211-rx-shortcut-state.patch \
         board/kernel/leds-tyfza1.c board/kernel/tyfza1-led.h \
         board/kernel/rtl9617c-wifi.h board/kernel/modules.mk \
         files/etc/uci-defaults/95-pt1570-wan-default \
         files/etc/uci-defaults/96-pt1570-r10-leds \
         files/etc/uci-defaults/97-pt1570-r10-wifi24 \
         files/etc/uci-defaults/98-pt1570-r10-wifi-stability \
         files/etc/uci-defaults/99-pt1570-fit \
         files/etc/init.d/tyfza1-factory; do
  [ -f "$f" ] && ok "$f" || bad "缺 $f"
done
[ -n "$WF" ] && ok "workflow 文件: $WF" || bad "缺 .github/workflows/*.yml"

# ---------------------------------------------------------------
sec "2. 换行符（CRLF 曾让 CI 秒挂）"
# 仓库不再依赖 .gitattributes：换行由 workflow 的 Normalize line endings 步骤
# 在编译前按 git 跟踪清单统一归一化（二进制自动跳过）。这里只做内容检查：
# 工作区有 CRLF 只告警（Windows autocrlf=true 检出即如此），硬性要求是
# workflow 里那个归一化步骤必须在位。
CRLF_LIST=$(python3 - <<'PY'
import pathlib, subprocess, sys
out = subprocess.run(["git", "ls-files", "-z"], capture_output=True).stdout
bad = []
for raw in out.split(b"\0"):
    if not raw:
        continue
    p = pathlib.Path(raw.decode())
    if not p.is_file():
        continue
    d = p.read_bytes()
    if b"\x00" in d[:8192]:      # 二进制跳过
        continue
    if b"\r" in d:
        bad.append(str(p))
for b in bad[:5]:
    print(b)
sys.exit(1 if bad else 0)
PY
) && ok "工作区文本文件均为 LF" \
  || warn "工作区有文本文件是 CRLF（workflow 会归一化，不影响编译）：$(echo "$CRLF_LIST" | tr '\n' ' ')"

if [ -n "$WF" ] && [ -f "$WF" ]; then
  NSTEP=$(awk '/- name: Normalize line endings/{f=1;next} f&&/^      - name:/{exit} f' "$WF")
  if [ -n "$NSTEP" ]; then
    grep -q 'git", "ls-files"' <<<"$NSTEP" \
      && ok "workflow 按 git 清单归一化换行（不依赖 .gitattributes）" \
      || bad "workflow 归一化只覆盖固定后缀，仍有漏文件风险"
    grep -q 'LINE_ENDING_OK' <<<"$NSTEP" \
      && ok "换行归一化日志标记在位" || bad "缺 LINE_ENDING_OK 标记"
  else
    bad "缺 Normalize line endings 步骤（换行只靠仓库状态，不可靠）"
  fi
fi

# ---------------------------------------------------------------
sec "3. 射频表完整性（82 张：RFE50 + RFE54 + PON_2G 全量）"
T=files/lib/firmware/realtek/tyfza1
n=$(find "$T" -name '*.txt' | wc -l)
[ "$n" = 82 ] && ok "82 张 .txt" || bad "射频表 $n != 82"
nb=$(find "$T" -name '*.bin' | wc -l)
[ "$nb" -ge 7 ] && ok "WiFi 固件 bin ≥ 7 ($nb)" || bad "bin 仅 $nb"
python3 scripts/verify-rf-tables.py "$T" >/dev/null \
  && ok "驱动解析器逐字段模拟通过" || bad "有射频表解析不过"

# TSSI 温补表：路径与大小必须和驱动 request_firmware 的期望一致
# （xb-tssi.h: rtl8192xbe/tssi-thermal-2g.bin = curves[2][2][30] = 120B；
#   c-tssi.h:  rtl8852ce/tssi-thermal-5g.bin  = curves[3][2][2][30] = 360B）。
# 2026-11-16 踩坑：2g 表被放进 rtl8852ce/ 且 336B —— 驱动请求的是 rtl8192xbe/
# 路径，大小不符也会被 "size != , ignored" 丢弃，等于白带。
t2="$T/rtl8192xbe/tssi-thermal-2g.bin"
t5="$T/rtl8852ce/tssi-thermal-5g.bin"
[ -f "$t2" ] && [ "$(wc -c < "$t2")" = 120 ] \
  && ok "2.4G TSSI 表 120B（rtl8192xbe/，与驱动期望一致）" \
  || bad "2.4G TSSI 表缺失或大小 != 120B（$t2）"
[ -f "$t5" ] && [ "$(wc -c < "$t5")" = 360 ] \
  && ok "5G TSSI 表 360B（rtl8852ce/）" \
  || bad "5G TSSI 表缺失或大小 != 360B（$t5）"
# 2.4G 目录下不允许出现 5g 命名、5G 目录下不允许出现 2g 命名（防再次放错）
[ ! -f "$T/rtl8852ce/tssi-thermal-2g.bin" ] && [ ! -f "$T/rtl8192xbe/tssi-thermal-5g.bin" ] \
  && ok "TSSI 表未串位（2g 在 rtl8192xbe / 5g 在 rtl8852ce）" \
  || bad "TSSI 表放错目录（2g 只能 rtl8192xbe，5g 只能 rtl8852ce）"

# ---------------------------------------------------------------
sec "4. 机型配置关键符号"
CFG=configs/youhua_pt1570-r10.config
for sym in CONFIG_TARGET_rtl9617c=y CONFIG_TARGET_ARCH_PACKAGES=\"aarch64_cortex-a53\" \
           CONFIG_PACKAGE_fitblk=y CONFIG_PACKAGE_kmod-rtl-ax-ap=y \
           CONFIG_PACKAGE_rtl9617c-pon-control=y \
           CONFIG_PACKAGE_luci-app-rtl9617c-pon=y CONFIG_PACKAGE_luci-ssl=y \
           CONFIG_PACKAGE_uhttpd=y CONFIG_PACKAGE_tailscale=y \
           CONFIG_PACKAGE_wpad-mesh-openssl=y CONFIG_LUCI_LANG_zh_Hans=y; do
  grep -q "^${sym}$" "$CFG" && ok "$sym" || bad "$CFG 缺 $sym"
done
! grep -q '^CONFIG_PACKAGE_uboot-envtools=y$' "$CFG" \
  && ok "uboot-envtools 未启用" || bad "uboot-envtools 必须关闭"
# 机型选择已移交 diy-part2（target_model 输入）：配置文件不得再写死任何 DEVICE
grep -qE '^CONFIG_TARGET_rtl9617c_generic_DEVICE_.+=y$' "$CFG" \
  && bad "$CFG 仍写死机型（应由 diy-part2 按 TARGET_MODEL 选择）" \
  || ok "配置文件机型无关（机型选择在 diy-part2）"
grep -q 'PROFILE="$(printf' diy-part2.sh \
  && grep -q 'ALL_DEVICES=' diy-part2.sh \
  && grep -q '^dev_diag()' diy-part2.sh \
  && ok "diy-part2 机型选择逻辑在位（含空白归一化 + 失败诊断）" \
  || bad "diy-part2 缺机型选择逻辑"

# 2026-12-01 三次失败：Device 片段注释里写了 BuildImage 调用的字面量，
# 第二次注入把注释劈开 -> 多出一条提前执行的 BuildImage -> R10 不进元数据。
! grep -qF '$(eval $(call BuildImage))' board/devices/*.mk.inc \
  && grep -q '唯一 BuildImage' scripts/apply-board.sh \
  && ok "Device 片段无 marker 字面量，apply-board 有顺序自检" \
  || bad "Device 片段含 BuildImage 字面量或缺注入自检"
if [ -n "${WRT:-}" ] && [ -f "$WRT/target/linux/rtl9617c/image/Makefile" ]; then
  n_bi=$(grep -cE '^\$\(eval \$\(call BuildImage\)\)' \
    "$WRT/target/linux/rtl9617c/image/Makefile" 2>/dev/null || true)
  [ "$n_bi" = "1" ] \
    && ok "注入后 image/Makefile 只有 1 条活跃 BuildImage" \
    || bad "注入后 image/Makefile 有 $n_bi 条活跃 BuildImage（应为 1）"
fi

# feeds 去环（2026-12-01 二次失败后修正）：必须**就地修补** Config.in，
# 不能删——删了会在 tmp/.config-package.in 留下 source 行导致 glob failed。
grep -q 'feeds/video' diy-part1.sh \
  && grep -q 'net/fwknop/Config.in' diy-part1.sh \
  && grep -q 'glob failed' diy-part1.sh \
  && ! grep -q 'rm -f "$WRT/feeds/packages/net/fwknop/Config.in"' diy-part1.sh \
  && grep -q 'glob failed' diy-part2.sh \
  && ok "feeds Config.in 就地去环 + defconfig 前清理失效 source（不删文件）" \
  || bad "feeds 去环写法不对（删 Config.in 会造成 glob failed）"

# 主题与新增服务（2026-11-18）：Fluent 走拉库编译（diy-part2 [1d]），argon 并存
grep -q '^CONFIG_PACKAGE_luci-theme-fluent=y$' "$CFG" \
  && grep -q '^CONFIG_PACKAGE_luci-i18n-fluent-zh-cn=y$' "$CFG" \
  && ok "luci-theme-fluent + zh-cn 语言包=y（拉库编译）" || bad "$CFG 缺 luci-theme-fluent/语言包"
! grep -q 'luci-theme-vantage=y' "$CFG" \
  && ok "Vantage 已移除" || bad "$CFG 仍有 luci-theme-vantage=y（已换 Fluent）"
grep -q '^CONFIG_PACKAGE_luci-theme-argon=y$' "$CFG" \
  && grep -q '^CONFIG_PACKAGE_luci-i18n-argon-config-zh-cn=y$' "$CFG" \
  && ok "argon 主题 + 中文语言包已开（设置页由主题 PKG_PROVIDES 提供）" \
  || bad "$CFG 缺 argon 主题/语言包"
! grep -q '^CONFIG_PACKAGE_luci-app-argon-config=y$' "$CFG" \
  && ok "未写 argon-config 虚拟包（新上游由主题 PROVIDES）" \
  || bad "$CFG 仍写 luci-app-argon-config=y（新上游是虚拟名，会被 defconfig 丢）"
grep -q 'FLUENT_SHA=' diy-part2.sh \
  && grep -q 'LazuliKao/luci-theme-fluent' diy-part2.sh \
  && grep -q 'cp -a .fluent-src/package/luci-theme-fluent' diy-part2.sh \
  && ok "diy-part2 Fluent 拉库步骤在位" || bad "diy-part2 缺 Fluent 拉库步骤"
# 默认主题脚本：新上游 feed 的 argon 脚本叫 95-rtl9617c-argon（旧树是
# 97-rtl9617c-argon-default）。98 必须排在它之后，否则会被改回 Argon。
FDEF=files/etc/uci-defaults/98-pt1570-fluent-default
if [ -f "$FDEF" ] \
   && grep -q "mediaurlbase='/luci-static/fluent'" "$FDEF" \
   && [ "$(basename "$FDEF")" \> "95-rtl9617c-argon" ]; then
  ok "Fluent 默认主题脚本在位且排在 feed 的 95-rtl9617c-argon 之后"
else
  bad "缺 $FDEF 或未设 mediaurlbase=fluent 或文件名排在 95-rtl9617c-argon 之前"
fi
grep -q '^CONFIG_PACKAGE_luci-app-samba4=y$' "$CFG" \
  && grep -q '^CONFIG_PACKAGE_vsftpd=y$' "$CFG" \
  && grep -q '^CONFIG_PACKAGE_luci-app-upnp=y$' "$CFG" \
  && grep -q '^CONFIG_PACKAGE_miniupnpd-nftables=y$' "$CFG" \
  && grep -q '^CONFIG_PACKAGE_luci-app-wol=y$' "$CFG" \
  && ok "局域网服务四件套在位" || bad "$CFG 缺局域网服务四件套"
# miniupnpd 是虚拟包（PROVIDES），写裸名会被 defconfig 静默丢掉（run 已实测报错）
! grep -q '^CONFIG_PACKAGE_miniupnpd=y$' "$CFG" \
  && ok "未写裸虚拟包 miniupnpd" || bad "CONFIG_PACKAGE_miniupnpd=y 是虚拟包，必选 miniupnpd-nftables"
# 静态主题文件（htdocs 等）不许出现在 files/；uci-defaults 里的默认主题脚本除外
! find files \( -iname '*vantage*' -o -iname '*fluent*' \) ! -path '*/etc/uci-defaults/*' \
  -print -quit 2>/dev/null | grep -q . \
  && ok "files/ 无 Vantage/Fluent 静态残留" || bad "files/ 残留主题注入文件（应删除）"

# ---------------------------------------------------------------
sec "5. workflow 结构与防回归"
if [ -z "$WF" ]; then
  bad "没有 workflow 文件可检查"
else
grep -q 'configs/youhua_pt1570-r10.config' "$WF" \
  && ok "引用机型配置" || bad "未引用机型配置"
grep -q 'REPO_URL: https://github.com/crysister/rtl9617c-immortalwrt.git' "$WF" \
  && ok "上游已切到 crysister/rtl9617c-immortalwrt" \
  || bad "workflow 仍指向旧上游（lyq1996/rtl9617c-openwrt）"
grep -q 'dts/rtk-taurus.dtsi' "$WF" \
  && ok "上游基线断言为新 rtk-taurus.dtsi" || bad "workflow 仍断言旧 tyfza1.dtsi"
grep -q 'diy-part1.sh' "$WF" && grep -q 'diy-part2.sh' "$WF" \
  && ok "diy 两段式已接入" || bad "workflow 未调用 diy 脚本"
! grep -qi 'wifi_diag\|CONFIG_DEVMEM' "$WF" \
  && ok "无诊断模式残留" || bad "workflow 仍有 wifi_diag/DEVMEM"
! grep -q 'matrix:' "$WF" \
  && ok "无 matrix（R10-only 固化）" || bad "不应再有 matrix"
grep -q 'Build PE firmware' "$WF" \
  && bad "仍有现场 PE 编译步骤（应由 overlay 的 pe-tx-code.h 提供）" \
  || ok "已删除现场 PE 编译（md5 校验在 diy-part2）"
grep -q 'target_model:' "$WF" \
  && ok "机型可选输入（target_model）" || bad "缺机型选择输入"
grep -q 'release_tag=$RELEASE_TAG' "$WF" \
  && ok "按机型固定 tag 滚动 Release" || bad "Release tag 不是按机型固定"
grep -q 'Restore dl cache' "$WF" \
  && ok "dl 缓存已启用" || bad "缺 dl 缓存（编译会慢很多）"
grep -q 'verify-fit-boot.py' "$WF" \
  && ok "产物可启动性校验已接入" || bad "缺 verify-fit-boot 校验"
fi

# ---------------------------------------------------------------
sec "5b. 打包链（改名后的路径 / rootfs 权限归一）"
if [ -n "$WF" ] && [ -f "$WF" ]; then
  # 权限位全部由 workflow 在拷贝后归一化，仓库里存 100644 还是 100755 都不看。
  # preflight 因此只验证两件事：归一化机制在位、脚本内容正确，不查任何 mode。
  STEP=$(awk '/- name: Apply custom rootfs files/{f=1;next} f&&/^      - name:/{exit} f' "$WF")
  if [ -n "$STEP" ]; then
    grep -q -- '-exec chmod 0755' <<<"$STEP" \
      && grep -q -- '-exec chmod 0644' <<<"$STEP" \
      && grep -q 'etc/uci-defaults' <<<"$STEP" \
      && ok "workflow 拷贝后统一 chmod（目录 0755 / 文件 0644 / 脚本 0755）" \
      || bad "workflow 权限归一化不完整（仍隐含依赖仓库 mode）"
    grep -q 'ROOTFS_PERM_OK' <<<"$STEP" \
      && ok "权限归一化断言在位（不依赖仓库 mode）" || bad "缺 ROOTFS_PERM_OK 断言"
  else
    bad "找不到 Apply custom rootfs files 步骤"
  fi
  grep -q 'ROOTFS_EXEC_OK' "$WF" \
    && ok "镜像内脚本可执行断言在位" || bad "缺 ROOTFS_EXEC_OK 权限断言"

  # 脚本内容校验（与权限位无关）：shebang + busybox ash 语法。
  sbad=0; n_scripts=0
  while IFS= read -r f; do
    n_scripts=$((n_scripts + 1))
    head -n1 "$f" | grep -q '^#!/bin/sh' || { bad "$f shebang 不是 #!/bin/sh"; sbad=1; }
    sh -n "$f" 2>/dev/null || { bad "$f 语法错误"; sbad=1; }
  done < <(find files/etc/init.d files/etc/uci-defaults -type f | sort)
  [ "$sbad" = 0 ] && ok "rootfs 脚本内容校验通过（$n_scripts 个，只看 shebang/语法）"

  # Stamp 会把 -squashfs-sysupgrade 与 .itb 之间插入时间戳，
  # 单固件 artifact 的 glob 必须以 * 收尾，写死 .itb 会永远匹配不到。
  grep -q 'squashfs-sysupgrade\*\.itb' "$WF" \
    && ok "单固件 artifact 路径兼容时间戳改名" \
    || bad "单固件 artifact 路径写死 .itb（改名后匹配不到）"
  # 文件名里不能有冒号：Windows 解压 zip / 保存 Release 附件会失败。
  grep -q "date '+%Y%m%d-%H%M'" "$WF" \
    && ok "文件名时间戳 Windows 安全（无冒号/括号）" \
    || bad "文件名时间戳含冒号，Windows 上解压会失败"
else
  bad "没有 workflow 可检查"
fi

# ---------------------------------------------------------------
sec "5c. 无线默认值（2026-11-19 起完全对齐 ITB 原厂固件）"
# 原厂 new-fit-4ge-20261119.itb 的 mac80211.uc 与上游逐行相同；SSID / 加密 /
# 启用全部由原厂 uci-defaults 在首启生成，不再编译期改写生成器。
# htmode / 信道仍交还驱动推导：2G=HE20、5G=HE80、信道 auto。
D2=diy-part2.sh
if [ -f "$D2" ]; then
  ! grep -qF 'htmode = "HT20"' "$D2" \
    && ok "生成器不钉 htmode（协议交还驱动推导，与原厂一致）" \
    || bad "diy-part2 仍存在 HT20 钉死（应交还驱动推导）"
  ! grep -qF "band_name == '2g' ?" "$D2" \
    && ok "不再编译期注入 SSID（由原厂 92 号脚本生成）" \
    || bad "diy-part2 仍在改写 mac80211.uc 的 SSID"
  grep -qF 'wireless.$vif.encryption=psk2' files/etc/uci-defaults/92-tyfza1-wifi-default 2>/dev/null \
    && ok "默认加密 = WPA2-PSK（裸值，无字面引号）" \
    || bad "缺 92 号脚本或加密值带引号（hostapd 会失配）"
  ! grep -qE "encryption='psk2'|key='12345678'" files/etc/uci-defaults/92-tyfza1-wifi-default 2>/dev/null \
    && ok "uci 值无字面单引号（修复加密/密钥失配）" \
    || bad "92 号脚本 uci 值带字面单引号，hostapd 会拿到错误值"
  grep -qF 'apply_vif default_radio0 "$model-5G-$suffix"' files/etc/uci-defaults/92-tyfza1-wifi-default 2>/dev/null \
    && ok "5G SSID = <型号>-5G-xxxx（PT1570-R10，非 TYFZA1）" \
    || bad "92 号脚本未设置型号化 5G SSID"
  grep -qF 'apply_vif default_radio1 "$model-$suffix"' files/etc/uci-defaults/92-tyfza1-wifi-default 2>/dev/null \
    && ok "2.4G SSID = <型号>-xxxx（PT1570-R10，非 TYFZA1）" \
    || bad "92 号脚本未设置型号化 2.4G SSID"
  grep -qF "model='PT1570-R10'" files/etc/uci-defaults/92-tyfza1-wifi-default 2>/dev/null \
    && ok "型号前缀按 board_name 取（R10=PT1570-R10，4GE 保留 TYFZA1）" \
    || bad "92 号脚本缺型号前缀映射"
  grep -q '^CONFIG_PACKAGE_wpad-mesh-openssl=y$' configs/youhua_pt1570-r10.config 2>/dev/null \
    && ok "wpad 变体 = wpad-mesh-openssl（与原厂 ITB 一致）" \
    || bad "配置未切到 wpad-mesh-openssl"
  W24=files/etc/uci-defaults/97-pt1570-r10-wifi24
  [ -f "$W24" ] \
    && ok "2.4G 开机兜底脚本在位" || bad "缺 $W24"
  grep -qE "country='?CN" "$W24" 2>/dev/null \
    && ok "兜底脚本统一 country=CN（与原厂 92 号一致）" || bad "兜底脚本未设 country=CN"
  ! grep -qE "htmode='?[A-Z]+[0-9]+|channel='?[0-9]+" "$W24" 2>/dev/null \
    && ok "兜底脚本不钉 htmode / 信道" || bad "兜底脚本钉死了 htmode / 信道"
  # 只碰 2.4G：脚本里出现 radio0 的直写就说明会连 5G 一起改，属于越界
  ! grep -q 'radio0' "$W24" 2>/dev/null \
    && ok "兜底脚本不碰 5G（无 radio0 直写）" || bad "兜底脚本出现 radio0 直写"
  # 断流缓解脚本（2026-11-16）：不踢空闲终端 + 统一 country=CN
  W98=files/etc/uci-defaults/98-pt1570-r10-wifi-stability
  [ -f "$W98" ] \
    && ok "断流缓解脚本在位" || bad "缺 $W98"
  grep -q 'skip_inactivity_poll' "$W98" 2>/dev/null \
    && grep -q 'disassoc_low_ack' "$W98" 2>/dev/null \
    && ok "断流缓解：不踢空闲终端（skip_inactivity_poll + disassoc_low_ack）" \
    || bad "断流缓解脚本缺 skip_inactivity_poll / disassoc_low_ack"
  ! grep -qE "htmode='?[A-Z]+[0-9]+|channel='?[0-9]+" "$W98" 2>/dev/null \
    && ok "断流缓解脚本不钉 htmode / 信道" || bad "断流缓解脚本钉死了 htmode / 信道"
  ! grep -q 'radio0' "$W98" 2>/dev/null \
    && ok "断流缓解脚本按 band/hwmode 判定（无 radio0 直写）" \
    || bad "断流缓解脚本出现 radio0 直写"
  # 首启健壮性（2026-11-19 复核）：factory 卷异常时原厂 92 号脚本的两个 MAC
  # 来源都不存在，原版会 exit 0 提前退出且被 boot 删除 -> 5G 不启用、
  # SSID=OpenWrt、加密=none。CI 版必须能回退并保留脚本重试。
  W92=files/etc/uci-defaults/92-tyfza1-wifi-default
  grep -qF '/sys/class/ieee80211/phy0/macaddress' "$W92" 2>/dev/null \
    && ok "92 号脚本有 S10 阶段可用的 MAC 回退源" \
    || bad "92 号脚本缺 MAC 回退源"
  grep -qF 'suffix="0000"' "$W92" 2>/dev/null \
    && ok "拿不到 MAC 也下发默认无线配置" \
    || bad "92 号脚本拿不到 MAC 时仍会跳过配置"
  ! grep -qE '^\[ -n "\$suffix" \] \|\| exit 0' "$W92" 2>/dev/null \
    && ok "无 MAC 时不再 exit 0 被 boot 误删" \
    || bad "92 号脚本仍残留无 MAC 即 exit 0"
  grep -qF "wifi config" "$W92" 2>/dev/null \
    && ok "无线配置未生成时主动 wifi config 兜底（修复时序）" \
    || bad "92 号脚本缺主动 wifi config，phy 晚起时 SSID 会停在默认值"
  grep -qE "grep -q ['\"]=wifi-iface['\"] \|\| exit 1" "$W92" 2>/dev/null \
    && ok "wifi-iface 始终缺失时返回 1 保留脚本重试" \
    || bad "92 号脚本缺时序重试保护"
  grep -qF 'is_default_ssid()' "$W92" 2>/dev/null \
    && ! grep -qE 'tyfza1_wifi_default.*\&\& exit 0' "$W92" 2>/dev/null \
    && ok "SSID 默认值才重写、用户自定义不覆盖（升级也可自愈）" \
    || bad "92 号脚本仍用一次性标记跳过，升级后 SSID 无法自愈"
fi

# ---------------------------------------------------------------
sec "5d. 编译加速（缓存 / ccache / 并发）"
if [ -n "$WF" ] && [ -f "$WF" ]; then
  grep -q 'pt1570-tc-\${{ steps.resolve.outputs.tc }}' "$WF" \
    && ok "工具链缓存按工具链指纹分 key（与 SOURCE_HASH 解耦）" \
    || bad "工具链缓存未按工具链指纹分 key"
  ! grep -q 'pt1570-tc-\${{ env.SOURCE_HASH }}' "$WF" \
    && ok "工具链缓存不再绑定 SOURCE_HASH" \
    || bad "工具链缓存仍绑定 SOURCE_HASH（上游小改动会重编 10 分钟）"
  grep -q 'staging_dir/toolchain-\*' "$WF" \
    && ok "工具链缓存路径覆盖 staging_dir/toolchain-*" \
    || bad "工具链缓存路径不对"
  grep -q 'pt1570-ccache-\${{ steps.resolve.outputs.cfg }}' "$WF" \
    && ok "ccache 缓存按配置指纹分 key（与 SOURCE_HASH 解耦）" \
    || bad "ccache 缓存未按配置指纹分 key"
  ! grep -q 'pt1570-ccache-\${{ env.SOURCE_HASH }}' "$WF" \
    && ok "ccache 缓存不再绑定 SOURCE_HASH" \
    || bad "ccache 缓存仍绑定 SOURCE_HASH"
  grep -q 'pt1570-feeds-' "$WF" \
    && ok "feeds 目录缓存已接入" || bad "缺 feeds 缓存"
  grep -q 'build_initramfs' "$WF" \
    && ok "initramfs 可选构建（默认省 8 分钟）" \
    || bad "缺 build_initramfs 输入"
  grep -q 'BUILD_INITRAMFS' "$WF" && grep -q 'BUILD_INITRAMFS' diy-part2.sh \
    && ok "BUILD_INITRAMFS 已传到 diy-part2" || bad "BUILD_INITRAMFS 未贯通"
  grep -q 'CONFIG_CCACHE=y' diy-part2.sh \
    && ok "diy-part2 启用 CONFIG_CCACHE" || bad "diy-part2 未启用 ccache"
  # 上游 config/Config-devel.in 里 CCACHE 是 `bool "Use ccache" if DEVEL`：
  # DEVEL=n 时该符号不可见，defconfig 会把 CCACHE 强制回 not set。
  # 2026-11-14 实测过：只写 CCACHE=y 会让第 6 节断言失败，job 25 秒退出。
  grep -q 'CONFIG_DEVEL=y' diy-part2.sh \
    && ok "diy-part2 同时打开 CONFIG_DEVEL（CCACHE 才可见）" \
    || bad "缺 CONFIG_DEVEL=y，CONFIG_CCACHE 会被 defconfig 重置"
  grep -q 'CONFIG_AUTOREBUILD is not set' diy-part2.sh \
    && ok "diy-part2 关闭 AUTOREBUILD（DEVEL 会把它默认成 y）" \
    || bad "缺 AUTOREBUILD 关闭，DEVEL=y 后 make 会反复重编"
  grep -q 'openwrt/.ccache' "$WF" \
    && ok "ccache 缓存路径含源码根 .ccache（rules.mk 的真实目录）" \
    || bad "ccache 缓存路径不对（rules.mk 用 TOPDIR/.ccache，不是 staging_dir）"
  # -F + 双引号里转义 $：匹配 diy-part2 里那条 `grep -q '^CONFIG_DEVEL=y$'` 硬断言
  grep -qF "CONFIG_DEVEL=y\$" diy-part2.sh \
    && ok "DEVEL 在硬断言里被复核" || bad "硬断言缺 DEVEL 复核（DEVEL 被丢则 CCACHE 也废）"

  # 上游 ref：inputs 默认值与 env 兜底值必须一致。
  # 默认 master（每次取最新提交），也允许填完整 40 位 SHA 做字节级复现。
  # 回归点：只改一处 -> 界面显一个值、实际编另一个，日志和镜像对不上。
  ref_input=$(grep -oE "default: '[^']+'" "$WF" | head -1 | cut -d"'" -f2)
  ref_env=$(grep -E "^[[:space:]]*SOURCE_REF:" "$WF" | grep -oE "'[^']+'" | head -1 | cut -d"'" -f2)
  if [ -n "$ref_input" ] && [ "$ref_input" = "$ref_env" ]; then
    ok "上游 ref 两处一致（${ref_input}）"
  else
    bad "上游 ref 不一致（input=${ref_input:-空} env=${ref_env:-空}）"
  fi
  if [ "$ref_input" = "master" ] || echo "$ref_input" | grep -qE '^[0-9a-f]{40}$'; then
    ok "上游 ref 合法（master 最新提交 或 完整 40 位 SHA）"
  else
    bad "上游 ref 既不是 master 也不是完整 40 位 SHA：${ref_input:-空}"
  fi
else
  bad "没有 workflow 可检查"
fi

# ---------------------------------------------------------------
sec "5e. Release 旧附件清理（滚动发布只留最新一套）"
if [ -n "$WF" ] && [ -f "$WF" ]; then
  grep -q 'prune_release:' "$WF" \
    && ok "存在 prune_release 开关（默认勾选）" || bad "缺 prune_release 输入"
  grep -q 'PRUNE_RELEASE:' "$WF" \
    && ok "PRUNE_RELEASE 已映射到 env" || bad "PRUNE_RELEASE 未进入 env"

  l_keep=$(grep -n 'name: Record release asset whitelist' "$WF" | cut -d: -f1)
  l_up=$(grep -n 'name: Upload firmware to release' "$WF" | cut -d: -f1)
  l_pru=$(grep -n 'name: Prune stale release assets' "$WF" | cut -d: -f1)
  if [ -n "$l_keep" ] && [ -n "$l_up" ] && [ -n "$l_pru" ] \
     && [ "$l_keep" -lt "$l_up" ] && [ "$l_up" -lt "$l_pru" ]; then
    ok "顺序：记清单 → 上传 → 清理（先传后删，上传失败不会留空 Release）"
  else
    bad "上传/清理顺序不对（keep=${l_keep:-无} up=${l_up:-无} prune=${l_pru:-无}）"
  fi

  # 判空护栏：清单为空时 grep 会失败，若当成"不匹配"会把附件全删光
  grep -q '本次产物清单为空，跳过清理' "$WF" \
    && ok "护栏：清单为空则跳过清理" || bad "缺『清单为空跳过』护栏"
  grep -q '零交集' "$WF" \
    && ok "护栏：清单与附件零交集则中止" || bad "缺『零交集中止』护栏"
  grep -q 'GH_TOKEN' "$WF" \
    && ok "清理步骤带 GH_TOKEN（依赖 contents: write）" || bad "清理步骤缺 GH_TOKEN"
else
  bad "没有 workflow 可检查"
fi

# ---------------------------------------------------------------
sec "6. WiFi 驱动 overlay 资产完整性"
DRV=board/wifi/rtl_ax_ap
if [ -d "$DRV" ]; then
  got=$(md5sum "$DRV/pe-tx-code.h" 2>/dev/null | cut -d' ' -f1)
  [ "$got" = "7d260ee18eae9a7fc9ccad72d2e67031" ] \
    && ok "pe-tx-code.h = 参考 PE 版本 (WFO NI/1024-VP/64B headroom)" || bad "pe-tx-code.h md5 不符（$got）"
  grep -q 'PT1570-RF-TABLE-QUIRK' "$DRV/limits.c" \
    && ok "limits.c 含 PShape 空列兼容" || bad "limits.c 缺 PShape 兼容"
  grep -q 'state->input_ready = false;' "$DRV/c-tssi.h" \
    && grep -q 'state->input_ready = false;' "$DRV/xb-tssi.h" \
    && ok "TSSI 缺表降级分支在位" || bad "TSSI 降级分支缺失（缺表会导致 probe 失败）"
  ! grep -q 'pe-core\.o' "$DRV/Makefile" \
    && ok "Makefile 无 pe-core.o 残留" || bad "Makefile 仍引用 pe-core.o"
  ! grep -qE '^rtl_ax_ap-y[[:space:]]*.*compat\.o' "$DRV/Makefile" \
    && ok "Makefile 不编 compat.o（上游 rtl9617c-wifi.c 已原生导出 NI WiFi API）" \
    || bad "Makefile 仍编 compat.o（与上游 rtl_wifi_* 重复导出）"
  grep -q 'RTL9617C_WIFI' "$DRV/Kconfig" \
    && ok "Kconfig 依赖 RTL9617C_WIFI（上游提供 NI WiFi API）" \
    || bad "Kconfig 缺 RTL9617C_WIFI 依赖（会 undefined symbol）"
  grep -q 'ARCH_REALTEK_TAURUS' "$DRV/Kconfig" \
    && grep -q 'RTL9617C_NI' "$DRV/Kconfig" \
    && ok "Kconfig 已改用新上游 SoC/NI 符号" \
    || bad "Kconfig 仍依赖旧 ARCH_RTL9617C / RTL9617C_XRAM_ETH"
  grep -q 'upstream header kept' scripts/apply-board.sh \
    && ok "rtl9617c-wifi.h 采用保留上游的合并注入" \
    || bad "apply-board.sh 仍在直接覆盖 rtl9617c-wifi.h（会抹掉 wifi_radio_info）"
  for f in board/kernel/901-pt1570-native-radio.patch \
           board/kernel/902-pt1570-native-leds.patch \
           board/kernel/903-mac80211-rx-shortcut-state.patch \
           board/kernel/leds-tyfza1.c board/kernel/tyfza1-led.h \
           board/kernel/rtl9617c-wifi.h board/kernel/modules.mk; do
    [ -f "$f" ] && ok "$f" || bad "缺 $f"
  done
  # rtl_ax_ap/rx.c 调用这三个 mac80211 内部 helper；新上游没有导出，
  # 必须由 903 patch 补回，否则编译期 implicit declaration 直接失败。
  P903=board/kernel/903-mac80211-rx-shortcut-state.patch
  grep -q 'EXPORT_SYMBOL_GPL(ieee80211_rx_shortcut_snapshot)' "$P903" \
    && grep -q 'EXPORT_SYMBOL_GPL(ieee80211_rx_shortcut_sync)' "$P903" \
    && grep -q 'EXPORT_SYMBOL_GPL(ieee80211_rx_shortcut_account)' "$P903" \
    && ok "903 patch 提供三个 rx_shortcut helper 导出" \
    || bad "903 patch 缺 rx_shortcut helper 导出（rtl_ax_ap/rx.c 会编译失败）"
else
  bad "缺 $DRV（overlay 无从谈起）"
fi

# ---------------------------------------------------------------
sec "7. factory 校准 284 字节（WiFi -EINVAL 的根因修复）"
INIT=files/etc/init.d/tyfza1-factory
grep -q '284' "$INIT" \
  && ok "init 脚本含 284 字节提取" || bad "init 脚本无 284 断言"
! grep -qE 'bs=4096|count=[0-9]{2,}' "$INIT" \
  || { grep -qE 'count=1 ' "$INIT" && ok "整块提取方式正确" \
       || bad "init 脚本提取方式异常（4096 直写会 -EINVAL）"; }
# ---------------------------------------------------------------
sec "7b. R10 端口命名与面板灯（2026-11-14 真机逐口验证的接线修正）"
if grep -q 'label = "lan4"' board/dts/rtl9617c-pt1570-r10.dts \
   && grep -q 'port@0' board/dts/rtl9617c-pt1570-r10.dts; then
  ok "R10 端口命名改由 DTS label 提供（NI port0=LAN4 .. port3=LAN1）"
else
  bad "R10 DTS 缺反序端口 label（新上游没有 xram.c，必须在 DTS 中命名）"
fi
test -f files/etc/uci-defaults/96-pt1570-r10-leds \
  && ok "R10 面板灯纠正脚本在位" || bad "缺 96-pt1570-r10-leds"
WAN_SCRIPT=files/etc/uci-defaults/95-pt1570-wan-default
grep -q 'lan0' "$WAN_SCRIPT" \
  && ok "陈旧 wan=lan0 已纳入纠正白名单" || bad "95 脚本未覆盖陈旧 lan0 WAN"
grep -q 'youhua,pt1570-r10' "$WAN_SCRIPT" \
  && ok "WAN 默认脚本按板判别" || bad "WAN 默认脚本缺板级判别"
# 2026-12-03：取消 pon0.1101 VLAN、WAN 默认 DHCP
grep -qF "network.wan.proto='dhcp'" "$WAN_SCRIPT" \
  && ok "WAN 默认协议 = DHCP" || bad "WAN 默认协议不是 DHCP"
grep -qF "network.wan.device='pon0'" "$WAN_SCRIPT" \
  && ok "WAN 设备 = pon0（不打 VLAN）" || bad "WAN 设备不是 pon0"
! grep -qE 'uci -q set network\.@device.*type=8021q|vlan_dev="pon0' "$WAN_SCRIPT" 2>/dev/null \
  && ok "不再创建 pon0.1101 8021q VLAN 设备" || bad "95 脚本仍在建 8021q VLAN"
grep -qF 'uci -q delete "network.$sec"' "$WAN_SCRIPT" 2>/dev/null \
  && ok "清理升级残留的旧 VLAN device" || bad "95 脚本不清旧 VLAN，升级后 DHCP 不生效"
grep -q 'pppoe-wan' scripts/apply-board.sh \
  && bad "01_leds 仍指向 pppoe-wan（DHCP 下应为 wan）" \
  || ok "01_leds WAN 灯指向 wan（DHCP 接口名）"

# ---------------------------------------------------------------
sec "7d. 系统内升级修复（上游 8c91b228b4：release fitblk before sysupgrade）"
# 2026-11-16 朋友真机实证：旧流程 nand_do_upgrade 硬编码写 UBI 卷，但运行中的
# rootfs 正挂在该卷的 fitblk 上，卷被占用 -> "系统里升级成功、重启无变化"。
# 修复 = platform_do_upgrade 改 fit_do_upgrade + RAMFS 复制 fitblk 工具。
grep -q 'fit_do_upgrade "$1"' scripts/apply-board.sh \
  && grep -q "fw_setenv fitblk" scripts/apply-board.sh \
  && ok "apply-board.sh 注入 fit_do_upgrade 升级流程（含 ramfs fitblk）" \
  || bad "apply-board.sh 缺 fit_do_upgrade 升级流程注入"
# 旧流程是否清除由 apply-board.sh 的收尾断言兜底（platform.sh 缺 fit_do_upgrade 直接失败）
grep -q '4xGE, UBI' board/dts/rtl9617c-pt1570-r10.dts \
  && ok "概览标记 UBI（区别于旧固件 FIT ABI，看型号即知升级是否生效）" \
  || bad "DTS model 缺 UBI 概览标记"
# 2026-11-16 真机实证：sysupgrade 会 source /lib/upgrade/*.sh 全部脚本，
# pt1500-fip.sh 字母序在 platform.sh 之后，会把 platform_check_image /
# platform_do_upgrade 覆盖成 H10 的 fip 逻辑 -> 网页升级第一句就报
# "this image is for youhua,pt1500-h10"。必须按机型 case 守护。
grep -q 'PT1570_R10_UPGRADE_HOOK_GUARD' scripts/apply-board.sh \
  && ok "apply-board.sh 注入 pt1500-fip.sh 机型守护（挡 H10 钩子覆盖）" \
  || bad "apply-board.sh 缺 pt1500-fip.sh 机型守护注入"

# ---------------------------------------------------------------
sec "7e. WiFi 校准文件链路（2026-11-18：缺 symlink = probe -ENOENT 无线全灭）"
# 驱动 board-cal.h request_firmware 读 /lib/firmware/.../flash-calibration.bin，
# 真文件由 tyfza1-factory(START=09) 开机生成在 /tmp，rootfs 里必须是符号链接
# （原厂 rootfs 如此；GitHub 网页上传把 symlink 弄丢了才引入这个坑）。
for chip in rtl8192xbe rtl8852ce; do
  LNK="files/lib/firmware/realtek/tyfza1/$chip/flash-calibration.bin"
  MODE=$(git ls-files -s -- "$LNK" 2>/dev/null | awk '{print $1}')
  [ "$MODE" = "120000" ] \
    && ok "$LNK 是符号链接（git mode 120000）" \
    || bad "$LNK 不是符号链接（git mode=${MODE:-无}，驱动 probe 会失败）"
  FB="files/lib/firmware/realtek/tyfza1/$chip/flash-calibration.factory-fallback.bin"
  if [ "$(stat -c %s "$FB" 2>/dev/null)" = "284" ] \
     && [ "$(head -c 8 "$FB")" = "TYFC0003" ]; then
    ok "fallback blob 284B TYFC0003 ($chip，源自 mtd3 NV_CFG 备份)"
  else
    bad "$FB 不是 284B TYFC0003"
  fi
done
grep -q 'factory_fallback ' files/etc/init.d/tyfza1-factory \
  && grep -q 'flash-calibration.factory-fallback.bin' files/etc/init.d/tyfza1-factory \
  && ok "tyfza1-factory 兜底逻辑在位（factory 卷空时不至于无线全灭）" \
  || bad "tyfza1-factory 缺 factory_fallback 兜底逻辑"

# ---------------------------------------------------------------
sec "8. 源码树注入深度校验（可选，WRT=源码树时执行）"
if [ -n "${WRT:-}" ] && [ -d "$WRT/target/linux/rtl9617c" ]; then
  test -f "$WRT/target/linux/rtl9617c/dts/rtl9617c-pt1570-r10.dts" \
    && ok "WRT 已注入 R10 DTS" || bad "WRT 缺 R10 DTS"
  grep -q "SUPPORTED_DEVICES += youhua,pt1570-r10" \
       "$WRT/target/linux/rtl9617c/image/Makefile" \
    && ok "image/Makefile 已注入机型" || bad "image/Makefile 未注入机型"
  grep -q "youhua,pt1570-r10" \
       "$WRT/target/linux/rtl9617c/base-files/lib/upgrade/platform.sh" \
    && ok "sysupgrade 白名单已注入" || bad "platform.sh 未注入机型"
  grep -q 'fit_do_upgrade "$1"' \
       "$WRT/target/linux/rtl9617c/base-files/lib/upgrade/platform.sh" \
    && ok "platform.sh 已升级为 fit_do_upgrade 流程" \
    || bad "platform.sh 仍是旧 nand_do_upgrade 流程（系统内升级会静默失败）"
  grep -q 'fitblk' \
       "$WRT/target/linux/rtl9617c/base-files/lib/upgrade/platform.sh" \
    && ok "RAMFS_COPY_BIN 已带 fitblk（新上游写作 'fitblk fit_check_sign'）" \
    || bad "RAMFS_COPY_BIN 缺 fitblk"
  grep -q '^CONFIG_RTL_AX_AP=m$' "$WRT/target/linux/rtl9617c/config-6.18" \
    && ok "WRT 已注入 CONFIG_RTL_AX_AP=m" || bad "WRT 缺 CONFIG_RTL_AX_AP=m"
  # 2026-12-01：新上游 config-6.18 只留 CFG80211/MAC80211 主符号，子符号
  # 全缺。syncconfig 看到 (NEW) 会在 CI 的 /dev/null stdin 下 Error 1。
  _kc="$WRT/target/linux/rtl9617c/config-6.18"
  _miss=0
  for _s in CONFIG_CFG80211_CRDA_SUPPORT CONFIG_CFG80211_DEFAULT_PS \
            CONFIG_CFG80211_REQUIRE_SIGNED_REGDB CONFIG_CFG80211_USE_KERNEL_REGDB_KEYS \
            CONFIG_MAC80211_HAS_RC CONFIG_MAC80211_LEDS \
            CONFIG_MAC80211_RC_DEFAULT_MINSTREL CONFIG_MAC80211_RC_MINSTREL; do
    grep -q "^$_s=" "$_kc" || { bad "WRT config-6.18 缺 $_s（syncconfig (NEW) 会挂）"; _miss=1; }
  done
  for _s in CONFIG_CFG80211_DEBUGFS CONFIG_CFG80211_DEVELOPER_WARNINGS \
            CONFIG_CFG80211_WEXT CONFIG_MAC80211_DEBUG_MENU \
            CONFIG_MAC80211_HWSIM CONFIG_MAC80211_MESH CONFIG_NL80211_TESTMODE \
            CONFIG_RTL8XXXU CONFIG_RTW88 CONFIG_RTW89 CONFIG_VIRT_WIFI; do
    grep -q "^# $_s is not set$" "$_kc" \
      || { bad "WRT config-6.18 缺 '# $_s is not set'（syncconfig (NEW) 会挂）"; _miss=1; }
  done
  [ "$_miss" -eq 0 ] && ok "WRT config-6.18 所有 CFG80211/MAC80211 子符号已显式落位"
  grep -q '^CONFIG_UIMAGE_FIT_BLK=y$' "$WRT/target/linux/rtl9617c/config-6.18" \
    && ok "UIMAGE_FIT_BLK=y" || bad "缺 UIMAGE_FIT_BLK（root=/dev/fit0 挂不上）"
  grep -q '^CONFIG_MTD_ROOTFS_ROOT_DEV=y$' "$WRT/target/linux/generic/config-6.18" \
    && ok "MTD_ROOTFS_ROOT_DEV=y" || bad "缺 MTD_ROOTFS_ROOT_DEV"
  _wh="$WRT/target/linux/rtl9617c/files-6.18/include/linux/rtl9617c-wifi.h"
  grep -q '^#define RTL9617C_WIFI_BUFFERS' "$_wh" \
    && grep -q '^#define RTL9617C_WIFI_BID_START' "$_wh" \
    && ok "WRT rtl9617c-wifi.h 已保留上游并补入 rtl_ax_ap 私有宏" \
    || bad "WRT rtl9617c-wifi.h 缺 rtl_ax_ap 私有宏（ni-test.h 会编译失败）"
else
  echo "  SKIP 未指定 WRT（CI 中 workflow 会校验同样内容）"
fi

# ---------------------------------------------------------------
echo
if [ "$FAILS" -eq 0 ]; then
  echo "PREFLIGHT_OK=True"
  exit 0
else
  # 只看日志末尾（CI 里被折叠/截断的地方）看不到具体哪条失败，
  # 所以在最后再汇总一遍，并用 ::error:: 让 GitHub 渲染成页面顶部注解。
  echo "---- 失败项汇总（共 $FAILS 条） ----"
  for m in "${FAILED_MSGS[@]}"; do
    echo "  FAIL $m"
    echo "::error::preflight: $m"
  done
  echo "PREFLIGHT_OK=False fails=$FAILS"
  exit 1
fi
