// SPDX-License-Identifier: GPL-2.0-or-later
/* PT1570-R10-CI: rtl_ax_ap -> crysister/rtl9617c-immortalwrt compatibility layer.
 *
 * The verified PT1570 driver comes from lyq1996/rtl9617c-openwrt and expects
 * three NI helpers that the new upstream rtl9617c-ni driver no longer exports:
 *
 *   rtl9617c_wifi_setup_tc()   -- maps to new rtl9617c_ni_fe_setup_tc()
 *   rtl9617c_wifi_peer_route() -- old FE peer route, absent upstream
 *   rtl9617c_wifi_id()         -- old FE interface id, absent upstream
 *
 * setup_tc is forwarded to the new flow-engine API.  peer_route/id return
 * -EOPNOTSUPP: the driver treats those as "FE offload unavailable" and keeps
 * the AP up in native mac80211/PE mode (no hardware flow offload for WiFi
 * peers).  It does NOT block probe/AP startup.  Device binding is discovered
 * at runtime via platform_bus_type ("rtl9617c-ni"), so no NI driver patch is
 * required and module load order does not matter.
 */
#include <linux/device.h>
#include <linux/module.h>
#include <linux/netdevice.h>
#include <linux/platform_device.h>
#include <linux/rtl9617c-wifi.h>
#include <linux/string.h>

/* Provided by target/linux/rtl9617c/files-6.18/.../rtl9617c_ni.h */
extern int rtl9617c_ni_fe_setup_tc(struct device *dev, struct net_device *netdev,
				   enum tc_setup_type type, void *data);

/* The NI controller is a DT platform device, so dev_name() is the unit
 * address ("4f4300000.ethernet"), NOT the driver name "rtl9617c-ni".
 * Match on driver->name instead of bus_find_device_by_name(). */
static int rtl_ax_ni_match(struct device *dev, const void *data)
{
	const char *name = data;

	return dev->driver && dev->driver->name && !strcmp(dev->driver->name, name);
}

static struct device *rtl_ax_ni_device(void)
{
	return bus_find_device(&platform_bus_type, NULL, "rtl9617c-ni",
			       rtl_ax_ni_match);
}

int rtl9617c_wifi_setup_tc(struct net_device *netdev, enum tc_setup_type type, void *data)
{
	struct device *ni = rtl_ax_ni_device();
	int ret;

	if (!ni)
		return -ENODEV;
	ret = rtl9617c_ni_fe_setup_tc(ni, netdev, type, data);
	put_device(ni);
	return ret;
}
EXPORT_SYMBOL_GPL(rtl9617c_wifi_setup_tc);

int rtl9617c_wifi_peer_route(struct net_device *netdev, const u8 *address,
			     unsigned int destination)
{
	return -EOPNOTSUPP;
}
EXPORT_SYMBOL_GPL(rtl9617c_wifi_peer_route);

int rtl9617c_wifi_id(struct net_device *netdev)
{
	return -EOPNOTSUPP;
}
EXPORT_SYMBOL_GPL(rtl9617c_wifi_id);

/* Kept for source compatibility with the old driver tree; not used by the
 * verified PT1570 board path. */
int rtl_wifi_start(struct device *ni)
{
	return 0;
}
EXPORT_SYMBOL_GPL(rtl_wifi_start);

void rtl_wifi_stop(void)
{
}
EXPORT_SYMBOL_GPL(rtl_wifi_stop);

MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("rtl_ax_ap compatibility helpers for rtl9617c-immortalwrt");
