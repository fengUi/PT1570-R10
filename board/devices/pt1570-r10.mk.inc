# SPDX-License-Identifier: GPL-2.0-only
# 由 apply-board.sh 插入到 image/Makefile 的最后一条 BuildImage 调用之前。
# ⚠️ 注释里不要写 BuildImage 调用的字面量：注入脚本曾因此把注释劈开，
#    生成一条提前执行的 BuildImage，导致本机型不进 target 元数据
#    （2026-12-01 实测）。
# 产物规则沿用 crysister/rtl9617c-immortalwrt 的 FIT + external-static-with-rootfs。
# 2026-11-30 适配：pon 包改名为 rtl9617c-pon-control / luci-app-rtl9617c-pon；
# WiFi 由注入的 kmod-rtl-ax-ap 提供（新上游默认走 rtw89）。

define Device/youhua_pt1570_r10
  DEVICE_VENDOR := Youhua
  DEVICE_MODEL := PT1570-R10
  # 只影响显示文本（profiles.json / 固件选择器标题 / sysupgrade -l），
  # 不进固件文件名，也不参与 sysupgrade 机型校验（那用 SUPPORTED_DEVICES）。
  # 与 DTS model 的 "(..., UBI)" 保持一致：一看型号就知道跑的是哪套升级流程。
  DEVICE_VARIANT := UBI
  # image.mk 会把 profile 名的下划线转成逗号（youhua,pt1570,r10），
  # 与 DTS compatible 对不上，sysupgrade 会拒绝；必须显式追加正确值。
  SUPPORTED_DEVICES += youhua,pt1570-r10
  DEVICE_DTS := rtl9617c-pt1570-r10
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
	fit gzip $$(KDIR)/image-rtl9617c-pt1570-r10.dtb with-initrd | pad-to 128k
  KERNEL_INITRAMFS_SUFFIX := -recovery.itb
  FILESYSTEMS := squashfs
  IMAGES := sysupgrade.itb
  IMAGE/sysupgrade.itb := append-kernel | \
	fit gzip $$(KDIR)/image-rtl9617c-pt1570-r10.dtb external-static-with-rootfs | \
	pad-rootfs | append-metadata
endef
TARGET_DEVICES += youhua_pt1570_r10
