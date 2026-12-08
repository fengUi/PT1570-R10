# SPDX-License-Identifier: GPL-2.0-only
# Injected into target/linux/rtl9617c/modules.mk (absent on
# crysister/rtl9617c-immortalwrt).  Makes the verified RTL AX AP backend a
# selectable kmod so DEVICE_PACKAGES can pull it in.
define KernelPackage/rtl-ax-ap
  SUBMENU:=Wireless Drivers
  TITLE:=TYFZA1 native RTL8852C/RTL8192XB AP driver
  DEPENDS:=@TARGET_rtl9617c +@DRIVER_11AC_SUPPORT +@DRIVER_11AX_SUPPORT
  KCONFIG:=CONFIG_CFG80211 CONFIG_MAC80211 CONFIG_RTL_AX_AP
  FILES:= \
	$(LINUX_DIR)/net/wireless/cfg80211.ko \
	$(LINUX_DIR)/net/mac80211/mac80211.ko \
	$(LINUX_DIR)/drivers/net/wireless/realtek/rtl_ax_ap/rtl_ax_ap.ko
  AUTOLOAD:=$(call AutoLoad,50,rtl_ax_ap)
endef

define KernelPackage/rtl-ax-ap/description
  PT1570-verified native Wi-Fi stack with PE forwarding.  crysister's tree
  otherwise builds rtw89; this kmod replaces it for R10 only.
endef

$(eval $(call KernelPackage,rtl-ax-ap))
