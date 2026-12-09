#!/bin/bash
# 把板级支持与 PT1570 验证过的 WiFi 栈注入 crysister/rtl9617c-immortalwrt。
# 幂等：同一源码树重复执行不会重复插入。
#
#   env ASSETS = 本资产目录（含 board/ scripts/）
#   env WRT    = 源码树路径
#   env DTS_STATUS = experimental | verified
#
# 注入点：
#   1. target/linux/rtl9617c/dts/<DTS>.dts    R10 + 4GE 两个 upstream 缺失板型
#   2. target/linux/rtl9617c/image/Makefile   在 BuildImage 之前插 Device 定义
#   3. target/linux/rtl9617c/base-files/lib/upgrade/platform.sh
#                                            sysupgrade 白名单 + fit_do_upgrade
#   4. target/linux/rtl9617c/base-files/etc/board.d/{01_leds,02_network}
#                                            新上游没有 R10/4GE case，补上
#   5. 内核适配层：rtl_ax_ap 的 Kconfig/Makefile patch、tyfza1 LED 控制器、
#      rtl9617c-wifi.h/tyfza1-led.h、modules.mk、config-6.18 符号
#      新上游树本身没有这些（默认走 rtw89），所以整套随 CI 注入。
#
# 2026-11-30：上游从 lyq1996/rtl9617c-openwrt 切到
# crysister/rtl9617c-immortalwrt。新树里没有 rtl9617c-tyfza1.dtsi、
# rtl9617c-xram.c、pt1500-fip.sh、tyfza1-pon-control，相关旧补丁全部
# 改成"新树等价实现"或直接跳过。

set -euo pipefail

ASSETS="${ASSETS:-$(cd "$(dirname "$0")/.." && pwd)}"
WRT="${WRT:-$ASSETS/wrt}"
STATUS="${DTS_STATUS:-experimental}"

# 两个注入板型：profile|DTS|board_name|Device 片段
BOARDS="
youhua_pt1570_r10|rtl9617c-pt1570-r10|youhua,pt1570-r10|pt1570-r10.mk.inc
tianyi_tyfza1_4ge|rtl9617c-tyfza1-4ge|tianyi,tyfza1-4ge|tyfza1-4ge.mk.inc
"

IMG_MK="$WRT/target/linux/rtl9617c/image/Makefile"
PLATFORM="$WRT/target/linux/rtl9617c/base-files/lib/upgrade/platform.sh"
DTS_DIR="$WRT/target/linux/rtl9617c/dts"
LEDS="$WRT/target/linux/rtl9617c/base-files/etc/board.d/01_leds"
NETWORK="$WRT/target/linux/rtl9617c/base-files/etc/board.d/02_network"
KCONFIG="$WRT/target/linux/rtl9617c/config-6.18"

fail() { echo "ERROR: $*" >&2; exit 1; }

for f in "$IMG_MK" "$PLATFORM" "$LEDS" "$NETWORK" "$KCONFIG" "$DTS_DIR/rtk-taurus.dtsi"; do
  test -f "$f" || fail "missing $f（上游布局变了？）"
done

# ---- 1/6. DTS + Device 定义 + sysupgrade 白名单 ----
while IFS='|' read -r PROFILE DTS BOARD_NAME INC_NAME; do
  [ -n "$PROFILE" ] || continue
  INC="$ASSETS/board/devices/$INC_NAME"
  DTS_SRC="$ASSETS/board/dts/${DTS}.dts"
  test -f "$INC" && test -f "$DTS_SRC" || fail "缺少 $INC 或 $DTS_SRC"

  cp -v "$DTS_SRC" "$DTS_DIR/${DTS}.dts"
  # 只有 R10 有真机数据；4GE 是新上游缺失、本仓库注入的板型，永远视为
  # experimental，不能因为 workflow 的 DTS_STATUS=verified 就放行。
  if [ "$PROFILE" = "youhua_pt1570_r10" ] && [ "$STATUS" = "verified" ] \
     && grep -q 'UNVERIFIED' "$DTS_DIR/${DTS}.dts"; then
    fail "DTS_STATUS=verified，但 $DTS 仍带 UNVERIFIED 标记"
  fi

  if ! grep -qx "define Device/${PROFILE}" "$IMG_MK"; then
    python3 - "$IMG_MK" "$INC" "$PROFILE" <<'PY'
import sys, pathlib, re
mk, inc, profile = (pathlib.Path(p) for p in sys.argv[1:4])
text = mk.read_text(encoding='utf-8')
marker = '$(eval $(call BuildImage))'

# 清理历史上被本脚本写坏的半截 BuildImage 行：早期版本用 str.replace 在
# marker 第一次出现处插入，而注入注释里也含这个字面量，第二次插入会把注释
# 劈成 `$(eval $(call BuildImage)) 之前。` —— 这是**活跃**的 make 语句，
# 会在后面的 Device 定义之前就生成 target 元数据，机型因此消失。
text, n_bad = re.subn(r'^\$\(eval \$\(call BuildImage\)\)\s+\S.*$', '', text,
                      flags=re.M)

# 只认独占一行的真 marker，并从后往前找最后一个（避开注释/残留文本）。
lines = text.splitlines(keepends=True)
idx = next((i for i in range(len(lines) - 1, -1, -1)
            if lines[i].strip() == marker), None)
if idx is None:
    raise SystemExit('ERROR: BuildImage marker not found in image/Makefile')
block = inc.read_text(encoding='utf-8').rstrip() + '\n\n'
lines[idx:idx] = [block]
with open(mk, 'w', encoding='utf-8', newline='\n') as f:
    f.write(''.join(lines))
print('injected Device/%s before last BuildImage%s' %
      (profile, (' (removed %d broken line)' % n_bad) if n_bad else ''))
PY
  else
    echo "Device/${PROFILE} already present, skip"
  fi

  # 新 platform.sh 是 case "$board" in ... 两处（check + do_upgrade），
  # 锚点行形如 "\tyouhua,pt1500-h10-2p5g|\"，不再是旧的 ") ;;"。
  if ! grep -Eq "(^|[[:space:]|])${BOARD_NAME}([[:space:]|)]|$)" "$PLATFORM"; then
    python3 - "$PLATFORM" "$BOARD_NAME" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); name = sys.argv[2]
lines = p.read_text(encoding='utf-8').splitlines(keepends=True)
targets = [i for i, l in enumerate(lines) if 'youhua,pt1500-h10-2p5g' in l]
if not targets:
    raise SystemExit('ERROR: platform.sh 锚点 youhua,pt1500-h10-2p5g 未找到')
for i in reversed(targets):
    indent = lines[i][:len(lines[i]) - len(lines[i].lstrip())]
    lines.insert(i, indent + name + '|\\\n')
p.write_text(''.join(lines), encoding='utf-8')
print('platform.sh whitelist += %s (%d case blocks)' % (name, len(targets)))
PY
  else
    echo "platform.sh already lists $BOARD_NAME, skip"
  fi
done <<< "$BOARDS"

# ---- 1b/6. 注入结果自检：metadata 能否看到机型全靠这里的顺序 ----
python3 - "$IMG_MK" <<'PY'
import sys, pathlib
lines = pathlib.Path(sys.argv[1]).read_text(encoding='utf-8').splitlines()
marker = '$(eval $(call BuildImage))'
active = [i for i, l in enumerate(lines) if l.strip() == marker]
if len(active) != 1:
    raise SystemExit('ERROR: image/Makefile 有 %d 条活跃 BuildImage（应为 1）'
                     % len(active))
pos = active[0]
for name in ('youhua_pt1570_r10', 'tianyi_tyfza1_4ge'):
    d = next((i for i, l in enumerate(lines)
              if l.strip() == 'define Device/' + name), None)
    t = next((i for i, l in enumerate(lines)
              if l.strip() == 'TARGET_DEVICES += ' + name), None)
    if d is None or t is None or d >= pos or t >= pos:
        raise SystemExit('ERROR: Device/%s 未排在唯一 BuildImage 之前，'
                         'target 元数据会缺这个机型' % name)
print('image/Makefile 自检通过：两个 Device 都在唯一 BuildImage 之前')
PY

# ---- 2/6. sysupgrade 升级流程：新上游已是 fit_do_upgrade ----
if grep -q 'fit_do_upgrade "$1"' "$PLATFORM"; then
  echo "platform.sh already uses fit_do_upgrade, skip"
else
  # 兼容旧树：nand_do_upgrade 硬编码写 UBI 卷，运行中的 fitblk 占用卷 ->
  # "系统里升级成功、重启后固件没变"。
  python3 - "$PLATFORM" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); text = p.read_text(encoding='utf-8')
old_bin = "RAMFS_COPY_BIN='fw_printenv fw_setenv'\n"
new_bin = "RAMFS_COPY_BIN='fw_printenv fw_setenv fitblk'\n"
old_do = ("platform_do_upgrade() {\n\tCI_KERNPART=fit\n"
          "\tCI_UBIPART=ubi_device\n\tnand_do_upgrade \"$1\"\n}\n")
new_do = "platform_do_upgrade() {\n\tfit_do_upgrade \"$1\"\n}\n"
for name, old, new in (("RAMFS_COPY_BIN", old_bin, new_bin),
                       ("platform_do_upgrade", old_do, new_do)):
    if text.count(old) != 1:
        raise SystemExit('ERROR: platform.sh %s 片段命中 %d 次，需人工核对' %
                         (name, text.count(old)))
    text = text.replace(old, new, 1)
p.write_text(text, encoding='utf-8')
print('platform.sh upgraded to fit_do_upgrade flow')
PY
fi

# H10 的 pt1500-fip.sh 在新上游不存在；存在时仍需按机型守护，避免覆盖 R10 钩子。
FIP_SH="$WRT/target/linux/rtl9617c/base-files/lib/upgrade/pt1500-fip.sh"
if [ ! -f "$FIP_SH" ]; then
  echo "pt1500-fip.sh 不存在（新上游已移除），跳过"
elif grep -q 'PT1570_R10_UPGRADE_HOOK_GUARD' "$FIP_SH"; then
  echo "pt1500-fip.sh already guarded, skip"
else
  python3 - "$FIP_SH" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); lines = p.read_text(encoding='utf-8').splitlines()
try:
    start = next(i for i, l in enumerate(lines) if l.startswith('platform_check_image()'))
except StopIteration:
    raise SystemExit('ERROR: pt1500-fip.sh 里找不到 platform_check_image()')
guard = ['', '# PT1570_R10_UPGRADE_HOOK_GUARD（PT1570-R10-CI 注入）',
         '# sysupgrade 会 source /lib/upgrade/*.sh 全部脚本，本文件字母序排在',
         '# platform.sh 之后；不守护就会覆盖 R10 的升级钩子。仅在 H10 机型生效。',
         'case "$(board_name 2>/dev/null)" in',
         'youhua,pt1500-h10|youhua,pt1500-h10-2p5g)']
p.write_text('\n'.join(lines[:start] + guard + lines[start:] + [';;', 'esac']) + '\n',
             encoding='utf-8')
print('pt1500-fip.sh guarded')
PY
fi

# ---- 3/6. board.d：新 upstream 没有 R10/4GE 的 LED 与网络 case ----
python3 - "$LEDS" "$NETWORK" <<'PY'
import pathlib, sys
leds, network = (pathlib.Path(p) for p in sys.argv[1:3])

led_case = '''youhua,pt1570-r10)
    ucidef_set_led_netdev "wan" "WAN" "LED_PPP_G" "wan" "link tx rx"
    ucidef_set_led_netdev "lan1" "LAN1" "LED_EPHY0" "lan1"
    ucidef_set_led_netdev "lan2" "LAN2" "LED_EPHY1" "lan2"
    ucidef_set_led_netdev "lan3" "LAN3" "LED_EPHY2" "lan3"
    ucidef_set_led_netdev "lan4" "LAN4" "LED_EPHY3" "lan4"
\t;;
'''
led_4ge = '''tianyi,tyfza1-4ge)
    ucidef_set_led_netdev "wan" "WAN" "LED_PPP_G" "wan" "link tx rx"
    ucidef_set_led_netdev "lan1" "LAN1" "LED_EPHY0" "lan1"
    ucidef_set_led_netdev "lan2" "LAN2" "LED_EPHY1" "lan2"
    ucidef_set_led_netdev "lan3" "LAN3" "LED_EPHY2" "lan3"
    ucidef_set_led_netdev "lan4" "LAN4" "LED_EPHY3" "lan4"
\t;;
'''
text = leds.read_text(encoding='utf-8')
if 'youhua,pt1570-r10)' not in text:
    anchor = 'case "$board" in\n'
    if text.count(anchor) != 1:
        raise SystemExit('ERROR: 01_leds 锚点 case "$board" in 命中 %d 次' % text.count(anchor))
    inject = led_case + ('' if 'tianyi,tyfza1-4ge' in text else led_4ge)
    text = text.replace(anchor, anchor + inject, 1)
    leds.write_text(text, encoding='utf-8')
    print('01_leds: R10 case injected')

net_case = '''\tyouhua,pt1570-r10)
\t\tucidef_set_interfaces_lan_wan "lan1 lan2 lan3 lan4" "pon0"
\t\t;;
'''
net_4ge = '''\ttianyi,tyfza1-4ge)
\t\tucidef_set_interfaces_lan_wan "lan1 lan2 lan3 lan4" "pon0"
\t\t;;
'''
text = network.read_text(encoding='utf-8')
if 'youhua,pt1570-r10)' not in text:
    anchor = '\tcase "$board" in\n'
    if text.count(anchor) != 1:
        raise SystemExit('ERROR: 02_network 锚点 case "$board" in 命中 %d 次' % text.count(anchor))
    inject = net_case + ('' if 'tianyi,tyfza1-4ge' in text else net_4ge)
    text = text.replace(anchor, anchor + inject, 1)
    network.write_text(text, encoding='utf-8')
    print('02_network: R10 case injected')
PY

# ---- 3b/6. Wi-Fi RFS (rtl_ax_ap) 与 schedutil 调频延迟优化 ----
PKT_STEER="$WRT/target/linux/rtl9617c/base-files/usr/libexec/platform/packet-steering.sh"
if [ -f "$PKT_STEER" ] && grep -q '\*/rtw89_\*)' "$PKT_STEER" && ! grep -q '\*/rtl_ax_ap)' "$PKT_STEER"; then
  python3 - "$PKT_STEER" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
text = p.read_text(encoding='utf-8')
anchor = '\t\t*/rtw89_*)'
end_marker = '\t\t\t;;\n\tesac'
idx = text.find(anchor)
assert idx != -1
end = text.find(end_marker, idx)
assert end != -1
rtl_arm = (
    '\t\t\t;;\n'
    '\t\t*/rtl_ax_ap)\n'
    '\t\t\tdevpath="${driver%/device/driver}"\n'
    '\t\t\tfor q in "$devpath"/queues/rx-*/rps_flow_cnt; do\n'
    '\t\t\t\t[ -w "$q" ] && echo "$wifi_rfs_queue" > "$q" 2>/dev/null || true\n'
    '\t\t\tdone\n'
    '\t\t\t;;\n\tesac'
)
text = text[:end] + rtl_arm + text[end + len(end_marker):]
p.write_text(text, encoding='utf-8', newline='\n')
print('packet-steering.sh: enabled RFS rps_flow_cnt for rtl_ax_ap')
PY
fi

CPU_INIT="$WRT/feeds/rtl9617c/luci-app-rtl9617c-pon/root/etc/init.d/rtl9617c-cpu"
if [ -f "$CPU_INIT" ] && grep -q "printf '100000\\\\n'" "$CPU_INIT"; then
  python3 - "$CPU_INIT" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
text = p.read_text(encoding='utf-8')
old = "printf '100000\\n'"
new = "printf '20000\\n'"
if old in text:
    p.write_text(text.replace(old, new, 1), encoding='utf-8', newline='\n')
    print('rtl9617c-cpu: schedutil rate_limit_us 100000 -> 20000')
PY
fi

# ---- 4/6. 内核适配层（rtl_ax_ap + tyfza1 LED）----
KPATCH="$WRT/target/linux/rtl9617c/patches-6.18"
WF="$WRT/target/linux/rtl9617c/files-6.18"
mkdir -p "$KPATCH" "$WF/include/linux" "$WF/drivers/leds" \
         "$WF/drivers/net/wireless/realtek"
for p in 901-pt1570-native-radio.patch 902-pt1570-native-leds.patch \
         903-mac80211-rx-shortcut-state.patch 904-cfg80211-no-signed-regdb.patch; do
  cp -v "$ASSETS/board/kernel/$p" "$KPATCH/$p"
done
cp -v "$ASSETS/board/kernel/leds-tyfza1.c" "$WF/drivers/leds/leds-tyfza1.c"
cp -v "$ASSETS/board/kernel/tyfza1-led.h" "$WF/include/linux/tyfza1-led.h"
# 上游 master 已自带完整的 rtl9617c-wifi.h（含 ni_wifi_endpoint /
# wifi_radio_info 结构体及 rtl9617c_wifi_* 原型）。直接覆盖会把结构体
# 抹掉，ni_qm.c 会报 "undefined type"；所以只在头文件缺失时落整份
# fallback，存在时只补 rtl_ax_ap 私有宏，保留上游定义。
python3 - "$ASSETS/board/kernel/rtl9617c-wifi.h" \
          "$WF/include/linux/rtl9617c-wifi.h" <<'PY'
import pathlib, re, sys

src_path, dst_path = map(pathlib.Path, sys.argv[1:3])
src = src_path.read_text(encoding='utf-8')
if not dst_path.exists():
    dst_path.write_text(src, encoding='utf-8')
    print('rtl9617c-wifi.h: upstream header absent, installed fallback')
else:
    text = dst_path.read_text(encoding='utf-8')
    additions = []
    for line in src.splitlines():
        m = re.match(r'^#define\s+(RTL9617C_WIFI_(?:BUFFERS|BID_START))\b', line)
        if m and not re.search(r'^#define\s+%s\b' % m.group(1), text, re.M):
            additions.append(line)
    if additions:
        marker = '#define RTL9617C_WIFI_H\n'
        if marker in text:
            text = text.replace(marker, marker + '\n'.join(additions) + '\n', 1)
        else:
            text = text.rstrip('\n') + '\n' + '\n'.join(additions) + '\n'
        dst_path.write_text(text, encoding='utf-8')
    print('rtl9617c-wifi.h: upstream header kept, merged %d macro(s)' % len(additions))
PY
cp -v "$ASSETS/board/kernel/modules.mk" "$WRT/target/linux/rtl9617c/modules.mk"
cp -a "$ASSETS/board/wifi/rtl_ax_ap/." \
      "$WF/drivers/net/wireless/realtek/rtl_ax_ap/"
# 上游 master 自带 rtl9617c-wifi.c 提供 NI WiFi API，本仓库驱动资产已移除
# compat.c；同时清掉上游独有的 pe-core.c（参考版是单 PE1 引擎，不编它）。
# 两个 rm 都保留：本地已注入过的旧树可能残留 compat.c，不清会留着死代码。
rm -f "$WF/drivers/net/wireless/realtek/rtl_ax_ap/pe-core.c" \
      "$WF/drivers/net/wireless/realtek/rtl_ax_ap/compat.c"

# 新 target config-6.18 没有 WiFi / 自定义 LED 符号，显式落进来（幂等）。
# 注意：CONFIG_CFG80211=m / CONFIG_MAC80211=m 会把 net/wireless/Kconfig 与
# net/mac80211/Kconfig 的整棵子菜单"点亮"。新上游 config-6.18 只留了这两个
# 主符号，子符号一个都没写；generic/config-6.18 里也只覆盖了 CFG80211_WEXT
# 等少数几个。内核构建时 syncconfig 遇到没有值的可见符号会打印 (NEW) 并
# 等待输入，CI 的 stdin 是 /dev/null，于是 --syncconfig 直接 Error 1，
# 顶层报 include/config/auto.conf.cmd: No such file or directory。
#
# 修复参照旧上游 lyq1996/rtl9617c-openwrt@20b4cf4 的 config-6.18：把当时
# 已验证过的 CFG80211/MAC80211 子符号全部显式写回。n 值必须写成
# "# CONFIG_X is not set"（kconfig 的 sym_has_value 只认这两种行），
# 不能写成 CONFIG_X=n。
python3 - "$KCONFIG" <<'PY'
import pathlib, re, sys
p = pathlib.Path(sys.argv[1]); text = p.read_text(encoding='utf-8')
need = {
    'CONFIG_CFG80211': 'm',
    'CONFIG_MAC80211': 'm',
    # 901 patch 的 source 行在 drivers/net/wireless/realtek/Kconfig 的
    # `if WLAN_VENDOR_REALTEK` 块里；新上游不编 rtw89 时该符号默认 n。
    'CONFIG_WLAN_VENDOR_REALTEK': 'y',
    'CONFIG_LEDS_TYFZA1': 'y',
    'CONFIG_RTL_AX_AP': 'm',
    # honk (eBPF CO-RE) 需要内核内置 /sys/kernel/btf/vmlinux
    'CONFIG_DEBUG_INFO': 'y',
    'CONFIG_DEBUG_INFO_BTF': 'y',
    'CONFIG_DEBUG_INFO_BTF_MODULES': 'y',
    # 旧上游已验证的 CFG80211 子符号（缺一个就会在 syncconfig 里冒 (NEW)）。
    'CONFIG_CFG80211_CRDA_SUPPORT': 'y',
    'CONFIG_CFG80211_DEBUGFS': 'n',
    'CONFIG_CFG80211_DEFAULT_PS': 'y',
    'CONFIG_CFG80211_DEVELOPER_WARNINGS': 'n',
    'CONFIG_CFG80211_REQUIRE_SIGNED_REGDB': 'n',
    'CONFIG_CFG80211_USE_KERNEL_REGDB_KEYS': 'n',
    'CONFIG_CFG80211_WEXT': 'n',
    # 旧上游已验证的 MAC80211 子符号。
    'CONFIG_MAC80211_DEBUG_MENU': 'n',
    'CONFIG_MAC80211_HAS_RC': 'y',
    'CONFIG_MAC80211_HWSIM': 'n',
    'CONFIG_MAC80211_LEDS': 'y',
    'CONFIG_MAC80211_MESH': 'n',
    'CONFIG_MAC80211_RC_DEFAULT': '"minstrel_ht"',
    'CONFIG_MAC80211_RC_DEFAULT_MINSTREL': 'y',
    'CONFIG_MAC80211_RC_MINSTREL': 'y',
    'CONFIG_NL80211_TESTMODE': 'n',
    # WLAN_VENDOR_REALTEK=y 点亮 drivers/net/wireless/realtek/Kconfig：
    # 下面四个在旧上游已验证配置里都显式写死，新上游全丢了。
    # RTL8XXXU / RTW88 / RTW89 是 visibly tristate/menuconfig，
    # VIRT_WIFI depends on CFG80211，也跟着这次 CFG80211=m 一起变成 NEW。
    'CONFIG_RTL8XXXU': 'n',
    'CONFIG_RTW88': 'n',
    'CONFIG_RTW89': 'n',
    'CONFIG_VIRT_WIFI': 'n',
}
changed = []
for sym, val in need.items():
    line = ('# %s is not set' % sym) if val == 'n' else ('%s=%s' % (sym, val))
    pat = re.compile(r'^(?:#\s*)?%s(?:\s+is not set|=.*)?$' % re.escape(sym), re.M)
    if pat.search(text):
        text, n = pat.subn(line, text, count=1)
        if n:
            changed.append(sym)
    else:
        text = text.rstrip('\n') + '\n' + line + '\n'
        changed.append(sym)
if changed:
    p.write_text(text, encoding='utf-8')
    print('config-6.18: asserted %d symbols (CFG80211/MAC80211 sub-options included)' % len(changed))
PY

# ---- 5/6. 结果校验 ----
grep -Eq "SUPPORTED_DEVICES [:+]= youhua,pt1570-r10" "$IMG_MK" \
  || fail "image/Makefile 缺 R10 SUPPORTED_DEVICES"
grep -Eq "SUPPORTED_DEVICES [:+]= tianyi,tyfza1-4ge" "$IMG_MK" \
  || fail "image/Makefile 缺 4GE SUPPORTED_DEVICES"
for b in youhua,pt1570-r10 tianyi,tyfza1-4ge; do
  grep -q "$b" "$PLATFORM" || fail "platform.sh 白名单缺 $b"
done
grep -q 'fit_do_upgrade "$1"' "$PLATFORM" \
  || fail "platform.sh 未启用 fit_do_upgrade（系统内升级会静默失败）"
grep -q 'fitblk' "$PLATFORM" \
  || fail "platform.sh RAMFS_COPY_BIN 缺 fitblk"
grep -q 'youhua,pt1570-r10)' "$LEDS" && grep -q 'youhua,pt1570-r10)' "$NETWORK" \
  || fail "board.d 的 R10 case 未注入"
grep -q '^CONFIG_RTL_AX_AP=m$' "$KCONFIG" \
  || fail "config-6.18 缺 CONFIG_RTL_AX_AP=m"
# 这组子符号必须全部显式存在，否则 syncconfig 会把它们当 (NEW) 提问，
# CI 的 stdin 是 /dev/null 时 --syncconfig 直接 Error 1。
for sym in CONFIG_CFG80211_CRDA_SUPPORT CONFIG_CFG80211_DEFAULT_PS \
           CONFIG_MAC80211_HAS_RC CONFIG_MAC80211_LEDS \
           CONFIG_MAC80211_RC_DEFAULT_MINSTREL CONFIG_MAC80211_RC_MINSTREL; do
  grep -q "^$sym=" "$KCONFIG" || fail "config-6.18 缺 $sym=..."
done
for sym in CONFIG_CFG80211_DEBUGFS CONFIG_CFG80211_DEVELOPER_WARNINGS \
           CONFIG_CFG80211_REQUIRE_SIGNED_REGDB CONFIG_CFG80211_USE_KERNEL_REGDB_KEYS \
           CONFIG_CFG80211_WEXT CONFIG_MAC80211_DEBUG_MENU \
           CONFIG_MAC80211_HWSIM CONFIG_MAC80211_MESH CONFIG_NL80211_TESTMODE \
           CONFIG_RTL8XXXU CONFIG_RTW88 CONFIG_RTW89 CONFIG_VIRT_WIFI; do
  grep -q "^# $sym is not set$" "$KCONFIG" \
    || fail "config-6.18 缺 '# $sym is not set'（syncconfig 会 (NEW) 卡住）"
done
test -f "$KPATCH/901-pt1570-native-radio.patch" \
  && test -f "$KPATCH/902-pt1570-native-leds.patch" \
  && test -f "$KPATCH/903-mac80211-rx-shortcut-state.patch" \
  && test -f "$KPATCH/904-cfg80211-no-signed-regdb.patch" \
  && grep -q 'ieee80211_rx_shortcut_snapshot' "$KPATCH/903-mac80211-rx-shortcut-state.patch" \
  && grep -q 'ieee80211_rx_shortcut_sync' "$KPATCH/903-mac80211-rx-shortcut-state.patch" \
  && grep -q 'ieee80211_rx_shortcut_account' "$KPATCH/903-mac80211-rx-shortcut-state.patch" \
  && test -f "$WF/drivers/leds/leds-tyfza1.c" \
  && test -f "$WF/include/linux/rtl9617c-wifi.h" \
  && test -f "$WF/drivers/net/wireless/realtek/rtl_ax_ap/rx.c" \
  && ! grep -qE '^rtl_ax_ap-y[[:space:]]*.*compat\.o' "$WF/drivers/net/wireless/realtek/rtl_ax_ap/Makefile" \
  || fail "内核适配层注入不完整（901/902/903 patch 或 rtl_ax_ap 资产缺失）"

# ---- 6/6. DTS 基线校验（新上游是 rtk-taurus.dtsi，不再是 tyfza1.dtsi）----
grep -q 'arm,cortex-a55' "$DTS_DIR/rtk-taurus.dtsi" \
  || fail "rtk-taurus.dtsi 不是 RTL9617C 基线"
for d in rtl9617c-pt1570-r10 rtl9617c-tyfza1-4ge; do
  f="$DTS_DIR/$d.dts"
  grep -q '#include "rtk-taurus.dtsi"' "$f" || fail "$d 未 include rtk-taurus.dtsi"
  grep -q 'rootdisk = <&ubi_rootdisk>' "$f" || fail "$d 缺 chosen.rootdisk"
  grep -q 'volname = "fit"' "$f" || fail "$d 缺 fit 卷定义"
  grep -q 'root=/dev/fit0' "$f" || fail "$d 缺 root=/dev/fit0 bootargs"
  for p in 0 1 2 3; do
    grep -q "port@$p" "$f" || fail "$d 缺 NI port@$p（4xGE 基线）"
  done
  ! grep -q 'phy_2p5g' "$f" || fail "$d 误用了 2.5G PHY 定义"
done
grep -q 'label = "lan4"' "$DTS_DIR/rtl9617c-pt1570-r10.dts" \
  && grep -q 'label = "lan1"' "$DTS_DIR/rtl9617c-pt1570-r10.dts" \
  || fail "R10 DTS 缺面板丝印端口命名"
echo "apply-board OK: status=$STATUS boards=R10+4GE wifi=rtl_ax_ap(upstream-ni-api) leds=tyfza1"
