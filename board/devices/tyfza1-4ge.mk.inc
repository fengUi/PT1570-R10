# SPDX-License-Identifier: GPL-2.0-only
# 由 apply-board.sh 插入到 image/Makefile 的最后一条 BuildImage 调用之前。
# ⚠️ 注释里不要写 BuildImage 调用的字面量：注入脚本曾因此把注释劈开，
#    生成一条提前执行的 BuildImage，导致机型不进 target 元数据（2026-12-01 实测）。
# UNVERIFIED：crysister/rtl9617c-immortalwrt 没有 4GE 板型，这里按 FIT 规则补一个。
# 包集合与 R10 相同（同一套 rtl9617c-pon-control / rtl_ax_ap 栈），仅 profile/DTS 不同。

define Device/tianyi_tyfza1_4ge
  DEVICE_VENDOR := Tianyi
  DEVICE_MODEL := TYFZA1
  DEVICE_VARIANT := 4GE-UBI
  SUPPORTED_DEVICES += tianyi,tyfza1-4ge
  DEVICE_DTS := rtl9617c-tyfza1-4ge
  DEVICE_DTS_DIR := ../dts
  DEVICE_PACKAGES := fitblk kmod-rtl-ax-ap rtl9617c-pon-control luci-app-rtl9617c-pon \
	luci-app-rtl9617c-qos-v2 \
	ubi-utils nand-utils iw wpad-mesh-openssl wifi-scripts wireless-regdb \
	kmod-gpio-button-hotplug kmod-usb3 kmod-usb-storage kmod-usb-storage-uas \
	block-mount kmod-fs-vfat kmod-fs-ext4 kmod-nls-utf8 \
	luci luci-ssl luci-proto-ppp luci-app-firewall uhttpd uhttpd-mod-ubus \
	firewall4 dnsmasq
  KERNEL := kernel-bin | gzip
  KERNEL_INITRAMFS := kernel-bin | gzip | \
	fit gzip $$(KDIR)/image-rtl9617c-tyfza1-4ge.dtb with-initrd | pad-to 128k
  KERNEL_INITRAMFS_SUFFIX := -recovery.itb
  FILESYSTEMS := squashfs
  IMAGES := sysupgrade.itb
  IMAGE/sysupgrade.itb := append-kernel | \
	fit gzip $$(KDIR)/image-rtl9617c-tyfza1-4ge.dtb external-static-with-rootfs | \
	pad-rootfs | append-metadata
endef
TARGET_DEVICES += tianyi_tyfza1_4ge
