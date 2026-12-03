# SPDX-License-Identifier: GPL-2.0-only
obj-$(CONFIG_RTL_AX_AP) += rtl_ax_ap.o
# 上游 master 的 CONFIG_RTL9617C_WIFI=y (rtl9617c-wifi.c) 已原生导出
# rtl9617c_wifi_setup_tc/peer_route/id 与 rtl_wifi_start/stop；
# 再编 compat.o 会造成重复导出，故这里不再编入。
rtl_ax_ap-y := pci.o phy.o rx.o tx.o power-tables.o limits.o
