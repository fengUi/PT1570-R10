/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef RTL_AX_NI_STATE_H
#define RTL_AX_NI_STATE_H
struct rtl_ax_tx;
struct rtl_ax_ni_state {
	struct rtl_ax_tx *tx;
	struct device *dev;
	void __iomem *regs, *vp;
	dma_addr_t uplink_dma;
	unsigned int slot, cpu, eq, vp_index, epp_shift;
	u32 epp_base, epp_cursors[8];
	bool active, uplink_active;
	struct net_device *route_dev;
	unsigned int route_macid;
	u32 route_tim[128];
	bool route_peers[128];
	struct work_struct ps_work;
};
#endif
