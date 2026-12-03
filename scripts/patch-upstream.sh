#!/bin/bash
# 修补上游源码树里与本机型相关的缺陷（幂等，可重复执行）。
#
# 用法：
#   ASSETS=<资产目录> WRT=<源码树> bash scripts/patch-upstream.sh
#
# 当前只做两件新上游仍然需要的事：
#   1. 校验 files/ 里的 WiFi AP 固件齐全（上游没有任何包安装它们，
#      缺一个驱动就 request_firmware -2 直接失败）。
#   2. 放开 generic/510 fitblk 的 4 MiB FIT 上限（改 16384 页 + kvmalloc），
#      否则 /dev/fit0 建不出来，刷入态启动直接灯全灭。
#
# 旧树专用的 tyfza1-factory 包内修补与 rtl9617c-xram.c 端口映射已在
# 2026-11-30 切到 crysister/rtl9617c-immortalwrt 时失效并移除：
#   - pon 包改名 rtl9617c-pon-control，不再自带 tyfza1-factory；
#     权威副本由 files/etc/init.d/tyfza1-factory 注入（已含 284 字节修复）。
#   - 新树没有 rtl9617c-xram.c，R10 端口命名改由 DTS label 直接给出。

set -euo pipefail

ASSETS="${ASSETS:-$(cd "$(dirname "$0")/.." && pwd)}"
WRT="${WRT:-$ASSETS/wrt}"
FW_DIR="$ASSETS/files/lib/firmware/realtek/tyfza1"

fail() { echo "ERROR: $*" >&2; exit 1; }

# ---------- 1. WiFi AP 固件齐全性 ----------
# 上游没有任何包提供这些 bin，缺一个驱动就 request_firmware -2 直接失败。
EXPECTED="
rtl8852c-u1-ap.bin 406448
rtl8852c-u2-ap.bin 369160
rtl8192xb-u1-ap.bin 387680
rtl8192xb-u2-ap.bin 387752
array_mp_8852c_nctl_reg.bin 14256
array_mp_8852c_nctl_reg_a.bin 14152
array_mp_8192xb_nctl_reg.bin 11368
"

count=0
while read -r name size; do
  [ -n "${name:-}" ] || continue
  f="$FW_DIR/$name"
  [ -f "$f" ] || fail "缺少 WiFi 固件 $f"
  actual=$(stat -c %s "$f")
  [ "$actual" = "$size" ] \
    || fail "$name 大小不符：期望 $size，实际 $actual（文件被截断？）"
  count=$((count + 1))
done <<EOF
$EXPECTED
EOF

[ "$count" = 7 ] || fail "WiFi 固件数量异常：$count != 7"
extra=$(find "$FW_DIR" -maxdepth 1 -type f -name '*.bin' | wc -l)
[ "$extra" = 7 ] || fail "WiFi 固件目录里有 $extra 个 .bin，期望 7 个（多余文件需确认用途）"

# ---------- 2. fitblk：解除 4MiB FIT 上限（刷入态起不来的根因） ----------
#
# target/linux/generic/pending-6.18/510-block-add-uImage.FIT-subimage-block-driver.patch
# 里写着（注意 FIT_MAX_PAGES 与数值之间是两个 TAB，不是空格）：
#   #define FIT_MAX_PAGES		1024
#   if (size > PAGE_SIZE * FIT_MAX_PAGES) ret = -EOPNOTSUPP;
#   fit = kmalloc(size, GFP_KERNEL);
# 4 KiB 页时上限只有 4 MiB，而本机型 sysupgrade 的 FIT 是 20.7 MB、initramfs 是
# 23.6 MB，于是 probe 直接返回 -95：
#   fitblk fitblk: probe with driver fitblk failed with error -95
# /dev/fit0 永远不出现 → 内核按 root=/dev/fit0 挂根失败 → 灯全灭。
# initramfs 不需要 root 设备，所以内存启动一直正常：这正是"内存能起、刷入起不来"
# 的唯一原因。
#
# 修法：上限提到 16384 页（64 MiB），并把整块 kmalloc 改成 kvmalloc —— 20 MB
# 的 kmalloc 会因伙伴系统 MAX_ORDER 直接 -ENOMEM，vmalloc 走 vmap 区才拿得到。
# run20 教训：匹配必须对空白容错（\s+），按单空格精确匹配直接 0 命中 fail。
FITBLK_PATCH="$WRT/target/linux/generic/pending-6.18/510-block-add-uImage.FIT-subimage-block-driver.patch"
[ -f "$FITBLK_PATCH" ] || fail "找不到 $FITBLK_PATCH（上游 pending 目录结构变了？）"

# 幂等守卫：已放开上限（16384）则整段跳过，避免二次执行时找不到 1024 报错
if grep -qE '#define[[:space:]]+FIT_MAX_PAGES[[:space:]]+16384' "$FITBLK_PATCH"; then
  echo "fitblk 补丁已放开上限，跳过"
else
python3 - "$FITBLK_PATCH" <<'PY'
import pathlib, re, sys
p = pathlib.Path(sys.argv[1])
text = p.read_text(encoding='utf-8')
subs = [
    # 上游原文是 "#define FIT_MAX_PAGES\t\t1024"（两个 TAB），用 \s+ 容错匹配
    (r'#define\s+FIT_MAX_PAGES\s+1024\b', '#define FIT_MAX_PAGES\t\t16384', 1),
    (r'fit = kmalloc\(size, GFP_KERNEL\);', 'fit = kvmalloc(size, GFP_KERNEL);', 1),
    # 新上游补丁带 refcount，kfree(fit) 有三处（probe 失败/释放/退出），
    # 全部要换成 kvfree；旧上游只有一处。这里按"至少 1 处"处理并全部替换。
    (r'\bkfree\(fit\);', 'kvfree(fit);', None),
]
for old, new, want in subs:
    hits = re.findall(old, text)
    if not hits or (want is not None and len(hits) != want):
        raise SystemExit('ERROR: fitblk 补丁里 %r 出现 %d 次（期望 %s，上游改动？）'
                         % (old, len(hits), want if want is not None else '>=1'))
    text = re.sub(old, new, text, count=0 if want is None else 1)
# kvmalloc 声明在 <linux/slab.h>、kvfree 在 <linux/vmalloc.h>；上游新增的
# fitblk.c 没有显式包含它们（原来靠 kmalloc 的传递包含），显式补上避免隐性依赖。
# 注意：插入的是"新建文件"hunk 里的 + 行，必须同步把 hunk 头 @@ -0,0 +1,N @@
# 的 N 加 2，否则行数计数失配，git apply / quilt 会拒绝整个补丁。
if '<linux/slab.h>' not in text:
    anchor = '+#include <linux/refcount.h>\n'
    if text.count(anchor) != 1:
        raise SystemExit('ERROR: fitblk 补丁里 %r 出现 %d 次，无法插入 slab.h'
                         % (anchor, text.count(anchor)))
    text = text.replace(anchor,
        anchor + '+#include <linux/slab.h>\n+#include <linux/vmalloc.h>\n', 1)
    ins = text.find('+#include <linux/slab.h>\n')
    hstart = text.rfind('\n@@', 0, ins) + 1
    hend = text.find('\n', hstart)
    hline = text[hstart:hend]
    m = re.match(r'@@ -(\d+(?:,\d+)?) \+(\d+(?:,\d+)?) @@$', hline)
    if not m:
        raise SystemExit('ERROR: 无法解析插入点所在 hunk 头：%r' % hline)
    add, newc = m.group(2).split(',')
    hline2 = hline.replace(' +%s,%s @@' % (add, newc),
                           ' +%s,%d @@' % (add, int(newc) + 2), 1)
    text = text[:hstart] + hline2 + text[hend:]
    # 校验：从 hunk 头之后起，第 N 行（N=新计数）之前必须都是 +/空格/-/ 续行，
    # 第 N+1 行必须是下一个 diff 头（diff --git / --- / +++ / @@）或文件尾。
    lines = text.split('\n')
    hidx = text[:hstart].count('\n')          # hunk 头所在行号
    n = int(newc) + 2
    for ln in lines[hidx + 1 : hidx + 1 + n]:
        if ln and ln[0] not in '+-\\ ':
            raise SystemExit('ERROR: hunk 正文混入非补丁行：%r' % ln[:60])
    if len(lines) > hidx + 1 + n:
        after = lines[hidx + 1 + n]
        if after and not after.startswith(('diff ', '--- ', '+++ ', '@@ ')):
            raise SystemExit('ERROR: hunk 行数与声明不符，第 %d 行是 %r'
                             % (hidx + 2 + n, after[:60]))
p.write_text(text, encoding='utf-8', newline='\n')
print('patched fitblk: FIT_MAX_PAGES 1024 -> 16384, kmalloc -> kvmalloc, +slab/vmalloc.h')
PY

grep -qE '#define[[:space:]]+FIT_MAX_PAGES[[:space:]]+16384' "$FITBLK_PATCH" \
  || fail 'fitblk 补丁未被修改（FIT_MAX_PAGES）'
grep -q 'fit = kvmalloc(size, GFP_KERNEL);' "$FITBLK_PATCH" \
  || fail 'fitblk 补丁未被修改（kvmalloc）'
grep -q 'kvfree(fit);' "$FITBLK_PATCH" \
  || fail 'fitblk 补丁未被修改（kvfree）'
grep -q '#include <linux/slab.h>' "$FITBLK_PATCH" \
  || fail 'fitblk 补丁缺少 slab.h（kvmalloc 声明）'
grep -q '#include <linux/vmalloc.h>' "$FITBLK_PATCH" \
  || fail 'fitblk 补丁缺少 vmalloc.h（kvfree 声明）'
! grep -q 'fit = kmalloc(size, GFP_KERNEL);' "$FITBLK_PATCH" \
  || fail 'fitblk 补丁仍残留 kmalloc(size)'
! grep -qE '#define[[:space:]]+FIT_MAX_PAGES[[:space:]]+1024' "$FITBLK_PATCH" \
  || fail 'fitblk 补丁仍残留 1024 上限'
echo "FITBLK_LIMIT_OK=True (16384 pages = 64 MiB, kvmalloc)"
fi

echo "patch-upstream OK: WiFi 固件 7/7 校验通过，fitblk 上限已放开"
