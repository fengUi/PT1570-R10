// SPDX-License-Identifier: GPL-2.0-only
/* Per-radio NI VP/EPP/EQ state, attached via rtl9617c-ni WFO radio API. */
#include <linux/etherdevice.h>
#include <linux/of.h>
#include <linux/of_platform.h>

#define RING_BYTES (1U << (tx->ni.epp_shift ? tx->ni.epp_shift : RTL9617C_WIFI_EPP_SHIFT))
#define NI_UPLINK_MASK 1023U
#define EPP_CONSUMERS 0x11c00
#define EPP_RETIRE_TARGETS 0x19400
static DEFINE_MUTEX(ni_test_lock);
static void ni_route_ps(struct work_struct *work);
#include "pe-event.h"

static void ni_state_init(struct rtl_ax_tx *tx)
{
	struct rtl_ax_ni_state *state = &tx->ni;

	state->tx = tx;
	state->slot = tx->pdev->device == 0xc852 ? 0 : 1;
	state->epp_shift = RTL9617C_WIFI_EPP_SHIFT;
	INIT_WORK(&state->ps_work, ni_route_ps);
}

static struct device *ni_device_lookup(struct rtl_ax_tx *tx)
{
	struct platform_device *pdev;
	struct device_node *np;

	if (tx->ni.dev)
		return tx->ni.dev;
	np = of_find_compatible_node(NULL, NULL, "realtek,rtl9617c-ni");
	if (!np)
		return NULL;
	pdev = of_find_device_by_node(np);
	of_node_put(np);
	if (pdev)
		tx->ni.dev = &pdev->dev;
	return tx->ni.dev;
}

static void ni_test_buffered(struct rtl_ax_tx *tx, unsigned int macid, u16 tids)
{
	struct ieee80211_sta *sta;
	unsigned int tid;
	local_bh_disable(); rcu_read_lock();
	sta = ieee80211_find_sta_by_ifaddr(tx->hw, tx->pe.memory + 0xe400 + macid * 8, NULL);
	for (tid = 0; sta && tid < 8; tid++)
		ieee80211_sta_set_buffered(sta, tid, tids & BIT(tid));
	rcu_read_unlock(); local_bh_enable();
}

static void ni_route_ps(struct work_struct *work)
{
	struct rtl_ax_tx *tx = container_of(work, struct rtl_ax_ni_state, ps_work)->tx;
	u16 pending[128] = {};
	unsigned int macid, tid, id;
	unsigned long flags;

	/* Original stop_sta_xmit includes num_pending_txreq in its TIM decision. */
	spin_lock_irqsave(&tx->lock, flags);
	for_each_set_bit(id, tx->pending, RTL_AX_TX_ENTRIES)
		if (tx->slots[id].tid < 8)
			pending[tx->slots[id].macid] |= BIT(tx->slots[id].tid);
	spin_unlock_irqrestore(&tx->lock, flags);
	for (macid = 1; macid < 128; macid++) {
		u32 mask = 0;
		if (!READ_ONCE(tx->peer_authorized[macid]) && !READ_ONCE(tx->ni.route_tim[macid])) continue;
		if (READ_ONCE(tx->peer_asleep[macid])) {
			mask = pending[macid];
			for (tid = 0; tid < 8; tid++)
				if (tx->pe_active && get_unaligned_le32(tx->pe.memory + 0x18000 + (macid * 8 + tid) * 4)) mask |= BIT(tid);
		}
		if (mask != READ_ONCE(tx->ni.route_tim[macid])) {
			ni_test_buffered(tx, macid, mask);
			WRITE_ONCE(tx->ni.route_tim[macid], mask);
		}
	}
}

static void ni_route_sleep(struct rtl_ax_tx *tx, unsigned int macid)
{
	if (READ_ONCE(tx->peer_authorized[macid])) schedule_work(&tx->ni.ps_work);
}

static int uplink_release(struct rtl_ax_tx *tx)
{
	u32 status;
	int ret;

	if (!tx->ni.uplink_active)
		return 0;
	put_unaligned_le32(0, tx->pe.memory + PE_PROBE_MAILBOX + 372);
	dma_wmb();
	ret = rtl_ax_tx_pause(tx);
	if (ret)
		return ret;
	ret = readl_poll_timeout(tx->ni.vp + 0x1c, status,
		(status & NI_UPLINK_MASK) == (readl(tx->ni.vp + 0x18) & NI_UPLINK_MASK), 10, 100000);
	if (ret) {
		rtl_ax_tx_open(tx);
		return ret;
	}
	put_unaligned_le32(0, tx->pe.memory + PE_PROBE_MAILBOX + 352);
	put_unaligned_le32(get_unaligned_le32(tx->pe.memory + PE_PROBE_MAILBOX + 360),
		tx->pe.memory + PE_PROBE_MAILBOX + 364);
	tx->ni.uplink_active = false;
	dma_wmb();
	rtl_ax_tx_open(tx);
	return 0;
}

static void uplink_counter_start(struct rtl_ax_tx *tx, u32 start)
{
	u8 *memory = tx->pe.memory;
	u32 old_read = get_unaligned_le32(memory + PE_PROBE_MAILBOX + 364);
	/* A queue-base reload starts a new cursor epoch. Preserve each held
	 * payload's distance from the old read cursor in the new epoch. */
	for (unsigned int i = 0; i < 2; i++) {
		u8 *held = memory + 0x17810 + i * 8;
		if (get_unaligned_le32(held))
			put_unaligned_le32((start - (old_read - get_unaligned_le32(held + 4))) & 0x7fffffff, held + 4);
	}
	put_unaligned_le32(start, memory + PE_PROBE_MAILBOX + 360);
	put_unaligned_le32(start, memory + PE_PROBE_MAILBOX + 364);
	put_unaligned_le32(start, memory + PE_PROBE_MAILBOX + 472);
}

int rtl_ax_tx_uplink(struct rtl_ax_tx *tx, struct net_device *netdev, unsigned int macid, unsigned int wifi_id)
{
	u32 vp_read;
	int ret = 0;

	mutex_lock(&ni_test_lock);
	if (!macid) {
		ret = uplink_release(tx);
		goto done;
	}
	if (tx->ni.route_dev != netdev || tx->ni.route_macid != macid ||
	    !tx->ni.active || tx->ni.uplink_active || !wifi_id || wifi_id > 60) {
		ret = -EINVAL;
		goto done;
	}
	ret = rtl_ax_tx_pause(tx);
	if (ret) {
		rtl_ax_tx_open(tx);
		goto done;
	}
	vp_read = rtl9617c_ni_wifi_vp_read(tx->ni.dev, tx->ni.slot) & NI_UPLINK_MASK;
	put_unaligned_le32(lower_32_bits(tx->ni.uplink_dma), tx->pe.memory + PE_PROBE_MAILBOX + 356);
	uplink_counter_start(tx, vp_read);
	for (unsigned int word = 96; word <= 97; word++)
		put_unaligned_le32(0, tx->pe.memory + PE_PROBE_MAILBOX + word * 4);
	put_unaligned_le32(0, tx->pe.memory + PE_PROBE_MAILBOX + 452);
	put_unaligned_le32(wifi_id, tx->pe.memory + PE_PROBE_MAILBOX + 368);
	put_unaligned_le32(macid, tx->pe.memory + PE_PROBE_MAILBOX + 372);
	rtl_ax_rx_uplink_peer(tx->rx, wifi_id, tx->hw);
	dma_wmb();
	put_unaligned_le32(0xb3001100U + tx->ni.vp_index * 0xa0U, tx->pe.memory + PE_PROBE_MAILBOX + 352);
	tx->ni.uplink_active = true;
	rtl_ax_tx_open(tx);
done:
	mutex_unlock(&ni_test_lock);
	return ret;
}

static bool ni_epps_empty(struct rtl_ax_tx *tx)
{
	u32 mask = RING_BYTES - 1;
	unsigned int cos;

	for (cos = 0; cos < 8; cos++)
		if ((readl(tx->ni.regs + 0x7000 + tx->ni.cpu * 32 + cos * 4) & mask) !=
		    (readl(tx->ni.regs + 0x7100 + tx->ni.cpu * 32 + cos * 4) & mask))
			return false;
	return true;
}

static int ni_test_release(struct rtl_ax_tx *tx)
{
	unsigned int i;
	int ret;

	if (tx->ni.active) {
		/* Stop new EPP publication before draining PE and detaching WFO radio. */
		writel(readl(tx->ni.regs + 0x6108) & ~BIT(tx->ni.cpu), tx->ni.regs + 0x6108);
		readl(tx->ni.regs + 0x6108);
		if (!ni_epps_empty(tx)) return -EBUSY;
		if (get_unaligned_le32(tx->pe.memory + PE_PROBE_MAILBOX + 152)) return -EBUSY;
		/* Empty EPPs do not account for WPs awaiting RPQ or EQ return. */
		if (get_unaligned_le32(tx->pe.memory + PE_PROBE_MAILBOX + 120)) return -EBUSY;
	}
	ret = rtl_ax_tx_pause(tx);
	if (ret) return ret;
	ret = rtl_ax_rx_pe_rpq_stop(tx->rx);
	if (ret) return ret;
	pe_event_release(tx);
	cancel_work_sync(&tx->ni.ps_work);
	if (get_unaligned_le32(tx->pe.memory + PE_PROBE_MAILBOX + 96)) {
		for (i = 0; i < RTL_AX_TX_RINGS; i++)
			tx->producer[i] = get_unaligned_le32(tx->pe.memory + PE_PROBE_MAILBOX + 128 + i * 4);
		put_unaligned_le32(0, tx->pe.memory + PE_PROBE_MAILBOX + 96);
	}
	dma_wmb();
	if (tx->ni.active)
		rtl9617c_ni_wifi_radio_detach(tx->ni.dev, tx->ni.slot);
	rtl_ax_tx_open(tx);
	if (tx->ni.regs) iounmap(tx->ni.regs);
	tx->ni.active = tx->ni.uplink_active = false;
	tx->ni.regs = tx->ni.vp = NULL;
	return 0;
}

static int ni_test_prepare(struct rtl_ax_tx *tx, unsigned int macid)
{
	struct rtl9617c_wifi_radio_info info = {};
	unsigned int i;
	int ret;

	if (!ni_device_lookup(tx))
		return -ENODEV;
	ret = rtl9617c_ni_wifi_radio_attach(tx->ni.dev, tx->ni.slot, &info);
	if (ret) {
		pr_warn("native PE WFO radio%u attach failed: %d\n", tx->ni.slot, ret);
		return ret;
	}
	tx->ni.regs = ioremap(0x4f4300000ULL, 0x10000);
	if (!tx->ni.regs) {
		rtl9617c_ni_wifi_radio_detach(tx->ni.dev, tx->ni.slot);
		return -ENOMEM;
	}
	tx->ni.cpu = info.cpu;
	tx->ni.eq = info.eq;
	tx->ni.vp_index = info.vp;
	tx->ni.vp = info.vp_regs;
	tx->ni.uplink_dma = info.uplink_dma;
	tx->ni.epp_shift = info.epp_shift ? info.epp_shift : RTL9617C_WIFI_EPP_SHIFT;
	tx->ni.epp_base = info.epp_base;
	memcpy(tx->ni.epp_cursors, info.epp_cursors, sizeof(tx->ni.epp_cursors));
	tx->ni.active = true;
	pr_info("native PE WFO slot=%u cpu=%u eq=%u vp=%u epp_shift=%u base=%08x cursor=%u\n",
		tx->ni.slot, tx->ni.cpu, tx->ni.eq, tx->ni.vp_index,
		tx->ni.epp_shift, info.epp_base, info.epp_cursor);

	memset(tx->pe.memory + 0x11000, 0, 0xc00);
	memset(tx->pe.memory + 0x13000, 0, 0x4000);
	memset(tx->pe.memory + 0x19000, 0, 0x400);
	memset(tx->pe.memory + 0x18000, 0, 0x1000);
	put_unaligned_le32(0, tx->pe.memory + PE_PROBE_MAILBOX + 680);
	put_unaligned_le32(0, tx->pe.memory + PE_PROBE_MAILBOX + 684);
	put_unaligned_le32(0, tx->pe.memory + PE_PROBE_MAILBOX + 152);
	put_unaligned_le32(0, tx->pe.memory + PE_PROBE_MAILBOX + 224);
	put_unaligned_le32(0, tx->pe.memory + PE_PROBE_MAILBOX + 228);
	for (i = 0; i < 8; i++)
		put_unaligned_le32(info.epp_cursors[i], tx->pe.memory + EPP_CONSUMERS + i * 4);
	put_unaligned_le32(0x7000 + tx->ni.cpu * 32, tx->pe.memory + PE_PROBE_MAILBOX + 456);
	put_unaligned_le32(0x7100 + tx->ni.cpu * 32, tx->pe.memory + PE_PROBE_MAILBOX + 460);
	put_unaligned_le32(0x6368 + tx->ni.cpu * 8, tx->pe.memory + PE_PROBE_MAILBOX + 464);
	put_unaligned_le32(tx->ni.eq, tx->pe.memory + PE_PROBE_MAILBOX + 468);
	put_unaligned_le32(tx->ni.epp_shift, tx->pe.memory + PE_PROBE_MAILBOX + 668);
	put_unaligned_le32(info.epp_base, tx->pe.memory + PE_PROBE_MAILBOX + 100);
	put_unaligned_le32(info.epp_cursor, tx->pe.memory + PE_PROBE_MAILBOX + 104);
	put_unaligned_le32(macid, tx->pe.memory + PE_PROBE_MAILBOX + 108);
	for (i = 0; i < RTL_AX_TX_RINGS; i++)
		put_unaligned_le32(tx->producer[i], tx->pe.memory + PE_PROBE_MAILBOX + 128 + i * 4);
	put_unaligned_le32(1, tx->pe.memory + PE_PROBE_MAILBOX + 96);
	ret = pe_event_prepare(tx);
	if (ret) return ret;
	rtl_ax_rx_pe_rpq_start(tx->rx, tx->pe.memory);
	dma_wmb();
	return 0;
}

static int ni_test_remove(struct rtl_ax_tx *tx)
{
	int ret;
	u32 status;
	unsigned int i;

	if (tx->ni.route_dev) rtl_ax_tx_ni_route(tx, tx->ni.route_dev, 0);
	if (!tx->ni.active) {
		if (tx->ni.dev) { put_device(tx->ni.dev); tx->ni.dev = NULL; }
		return 0;
	}
	ret = ni_test_release(tx);
	if (!ret) {
		if (tx->ni.dev) { put_device(tx->ni.dev); tx->ni.dev = NULL; }
		return rtl_ax_tx_pause(tx);
	}
	/* PCIe DMA is already closed by radio teardown. Stop NI publication
	 * before releasing the PE mailbox, its IRQ action, or the EPP memory. */
	writel(readl(tx->ni.regs + 0x6108) & ~BIT(tx->ni.cpu), tx->ni.regs + 0x6108);
	readl(tx->ni.regs + 0x6108);
	ret = rtl_ax_tx_pause(tx);
	if (ret) return ret;
	pe_event_release(tx);
	cancel_work_sync(&tx->ni.ps_work);
	ret = rtl_ax_rx_pe_rpq_stop(tx->rx);
	if (ret) return ret;
	for (i = 0; i < 128; i++) {
		u32 address = get_unaligned_le32(tx->pe.memory + 0xc400 + i * 8);
		while (address) {
			u32 next;
			dma_sync_single_for_cpu(tx->dma_device, address, 4, DMA_FROM_DEVICE);
			next = get_unaligned_le32(phys_to_virt(address));
			ret = readl_poll_timeout(tx->ni.regs + (0x6368 + tx->ni.cpu * 8), status, status & BIT(31), 1, 100000);
			if (ret) return ret;
			writel(address | tx->ni.eq, tx->ni.regs + (0x636c + tx->ni.cpu * 8));
			put_unaligned_le32(next, tx->pe.memory + 0xc400 + i * 8);
			address = next;
		}
	}
	/* Queued BIDs have no WP owner yet; their links remain in BID headroom. */
	for (i = 0; i < 128 * 8; i++) {
		u32 address = get_unaligned_le32(tx->pe.memory + 0x15000 + i * 4);
		while (address) {
			u32 next;
			dma_sync_single_for_cpu(tx->dma_device, address, 16, DMA_FROM_DEVICE);
			next = get_unaligned_le32(phys_to_virt(address + 12)) & ~127U;
			ret = readl_poll_timeout(tx->ni.regs + (0x6368 + tx->ni.cpu * 8), status, status & BIT(31), 1, 100000);
			if (ret) return ret;
			writel(address | tx->ni.eq, tx->ni.regs + (0x636c + tx->ni.cpu * 8));
			put_unaligned_le32(next, tx->pe.memory + 0x15000 + i * 4);
			address = next;
		}
	}
	rtl9617c_ni_wifi_radio_detach(tx->ni.dev, tx->ni.slot);
	if (tx->ni.route_dev) { dev_put(tx->ni.route_dev); tx->ni.route_dev = NULL; }
	iounmap(tx->ni.regs);
	tx->ni.active = tx->ni.uplink_active = false;
	tx->ni.regs = tx->ni.vp = NULL;
	if (tx->ni.dev) { put_device(tx->ni.dev); tx->ni.dev = NULL; }
	return 0;
}

int rtl_ax_tx_ni_route(struct rtl_ax_tx *tx, struct net_device *netdev, unsigned int macid)
{
	u32 status;
	unsigned int i;
	int ret = 0;

	if (!tx->pe_active || macid >= 128) return -EINVAL;
	mutex_lock(&ni_test_lock);
	if (!macid) {
		if (!tx->ni.route_dev) goto unlock;
		ret = uplink_release(tx);
		if (ret) goto unlock;
		for (i = 1; i < 128; i++) {
			if (!tx->ni.route_peers[i]) continue;
			put_unaligned_le32(0, tx->pe.memory + 0x11a00 + i * 4);
			dma_wmb();
			rtl_ax_rx_uplink_disable(tx->rx, i);
			ret = rtl9617c_wifi_peer_route(tx->ni.route_dev, tx->pe.memory + 0xe400 + i * 8, false);
			if (ret) goto unlock;
		}
		/* FE no longer submits this peer. Return its queued, unsent BIDs even
		 * when the disconnected STA remains asleep; submitted WPs await RPQ. */
		ret = rtl_ax_tx_pause(tx);
		if (ret) goto unlock;
		put_unaligned_le32(128, tx->pe.memory + PE_PROBE_MAILBOX + 248);
		dma_wmb();
		rtl_ax_tx_open(tx);
		/* Sleeping MAC queues retain submitted WPs until PKT_DROP releases them. */
		for (i = 1; i < 128; i++) {
			if (!tx->ni.route_peers[i]) continue;
			ret = rtl_ax_mac_drop_peer(tx->pdev, i);
			if (ret) goto unlock;
		}
		ret = read_poll_timeout(get_unaligned_le32, status,
			!status && !get_unaligned_le32(tx->pe.memory + PE_PROBE_MAILBOX + 152) && ni_epps_empty(tx),
			100, 2000000, false, tx->pe.memory + PE_PROBE_MAILBOX + 120);
		if (ret) goto unlock;
		for (i = 1; i < 128; i++) {
			if (tx->ni.route_peers[i]) ni_test_buffered(tx, i, false);
			WRITE_ONCE(tx->ni.route_peers[i], false);
			WRITE_ONCE(tx->peer_offloaded[i], false);
			put_unaligned_le32(0, tx->pe.memory + 0x11a00 + i * 4);
		}
		WRITE_ONCE(tx->ni.route_macid, 0);
		cancel_work_sync(&tx->ni.ps_work);
		ret = ni_test_release(tx);
		if (ret) goto unlock;
		dev_put(tx->ni.route_dev); tx->ni.route_dev = NULL;
		goto unlock;
	}
	if (tx->ni.active || tx->ni.route_dev) { ret = -EBUSY; goto unlock; }
	if (!(get_unaligned_le32(tx->pe.memory + 0xd000 + macid * 32 + 16) & BIT(16))) {
		ret = -ENOLINK; goto unlock;
	}
	ret = wait_event_timeout(tx->key_flush_wait, READ_ONCE(tx->occupied) <= 96, msecs_to_jiffies(1000)) ? 0 : -ETIMEDOUT;
	if (ret) goto unlock;
	ret = rtl_ax_tx_pause(tx);
	if (ret) goto unlock;
	ret = ni_test_prepare(tx, macid);
	if (ret) { ni_test_release(tx); rtl_ax_tx_open(tx); goto unlock; }
	for (i = 28; i < 31; i++) put_unaligned_le32(0, tx->pe.memory + PE_PROBE_MAILBOX + i * 4);
	put_unaligned_le32(0, tx->pe.memory + PE_PROBE_MAILBOX + 248);
	tx->ni_reports = tx->ni_failed = 0;
	put_unaligned_le32(0, tx->pe.memory + PE_PROBE_MAILBOX + 300);
	put_unaligned_le32(0, tx->pe.memory + PE_PROBE_MAILBOX + 304);
	dev_hold(netdev); tx->ni.route_dev = netdev;
	WRITE_ONCE(tx->ni.route_macid, macid);
	memset(tx->ni.route_tim, 0, sizeof(tx->ni.route_tim));
	rtl_ax_tx_open(tx);
	schedule_work(&tx->ni.ps_work);
	for (i = 1; i < 128; i++) {
		if (!tx->peer_authorized[i] ||
		    !(get_unaligned_le32(tx->pe.memory + 0xd000 + i * 32 + 16) & BIT(16))) continue;
		put_unaligned_le32(1, tx->pe.memory + 0x11a00 + i * 4);
		dma_wmb();
		ret = rtl9617c_wifi_peer_route(netdev, tx->pe.memory + 0xe400 + i * 8, 16 + tx->ni.cpu);
		if (ret) {
			put_unaligned_le32(0, tx->pe.memory + 0x11a00 + i * 4);
			dma_wmb();
			goto unlock;
		}
		WRITE_ONCE(tx->ni.route_peers[i], true);
	}
unlock:
	mutex_unlock(&ni_test_lock);
	return ret;
}

int rtl_ax_tx_ni_peer(struct rtl_ax_tx *tx, struct net_device *netdev, unsigned int macid)
{
	int id, ret;
	if (!tx->pe_active || READ_ONCE(tx->peer_offloaded[macid])) return 0;
	if (!(get_unaligned_le32(tx->pe.memory + 0xd000 + macid * 32 + 16) & BIT(16))) return -ENOLINK;
	id = rtl9617c_wifi_id(netdev);
	if (id < 0) return id;
	if (!tx->ni.active) {
		ret = rtl_ax_tx_ni_route(tx, netdev, macid);
		if (ret) return ret;
	}
	if (!tx->ni.uplink_active) {
		ret = rtl_ax_tx_uplink(tx, netdev, tx->ni.route_macid, id);
		if (ret) return ret;
	}
	mutex_lock(&ni_test_lock);
	put_unaligned_le32(1, tx->pe.memory + 0x11a00 + macid * 4);
	dma_wmb();
	ret = rtl9617c_wifi_peer_route(netdev, tx->pe.memory + 0xe400 + macid * 8, 16 + tx->ni.cpu);
	if (!ret) {
		WRITE_ONCE(tx->ni.route_peers[macid], true);
		WRITE_ONCE(tx->peer_offloaded[macid], true);
		rtl_ax_rx_uplink_enable(tx->rx, macid);
	} else {
		put_unaligned_le32(0, tx->pe.memory + 0x11a00 + macid * 4);
		dma_wmb();
	}
	mutex_unlock(&ni_test_lock);
	return ret ? ret : 1;
}

static void ni_peer_fence(struct rtl_ax_tx *tx)
{
	u32 mask = 0;

	/* FE withdrawal is complete and PE is paused. Fence the existing entries;
	 * other stations may keep appending after these producer positions. */
	for (unsigned int cos = 0; cos < 8; cos++) {
		u32 producer = readl(tx->ni.regs + 0x7000 + tx->ni.cpu * 32 + cos * 4) & (RING_BYTES - 1);
		put_unaligned_le32(producer, tx->pe.memory + EPP_RETIRE_TARGETS + cos * 4);
		if (producer != get_unaligned_le32(tx->pe.memory + EPP_CONSUMERS + cos * 4)) mask |= BIT(cos);
	}
	dma_wmb();
	put_unaligned_le32(mask, tx->pe.memory + PE_PROBE_MAILBOX + 684);
}

static bool ni_peer_idle(struct rtl_ax_tx *tx, unsigned int macid)
{
	unsigned int i;
	if (get_unaligned_le32(tx->pe.memory + PE_PROBE_MAILBOX + 684)) return false;
	dma_rmb();
	if (get_unaligned_le32(tx->pe.memory + 0x11800 + macid * 4)) return false;
	for (i = 0; i < 128; i++)
		if (get_unaligned_le32(tx->pe.memory + 0xc400 + i * 8) &&
		    ((get_unaligned_le32(tx->pe.memory + 0xc404 + i * 8) >> 8) & 127) == macid)
			return false;
	return true;
}

int rtl_ax_tx_ni_retire_peer(struct rtl_ax_tx *tx, unsigned int macid)
{
	unsigned int i;
	u32 status;
	int ret;
	if ((!READ_ONCE(tx->ni.route_peers[macid]) && !rtl_ax_rx_uplink_active(tx->rx, macid))) return 0;
	/* Key/BA retirement must stop admission before attempting FE withdrawal. */
	put_unaligned_le32(0, tx->pe.memory + 0x11a00 + macid * 4);
	dma_wmb();
	rtl_ax_rx_uplink_disable(tx->rx, macid);
	for (i = 1; i < 128; i++)
		if (i != macid && READ_ONCE(tx->ni.route_peers[i])) break;
	if (i == 128) return rtl_ax_tx_ni_route(tx, tx->ni.route_dev, 0);
	mutex_lock(&ni_test_lock);
	ret = rtl9617c_wifi_peer_route(tx->ni.route_dev, tx->pe.memory + 0xe400 + macid * 8, false);
	if (ret) goto unlock;
	ret = rtl_ax_tx_pause(tx);
	if (ret) goto unlock;
	ret = readl_poll_timeout(tx->ni.vp + 0x1c, status,
		(status & NI_UPLINK_MASK) == (readl(tx->ni.vp + 0x18) & NI_UPLINK_MASK), 10, 100000);
	if (!ret) rtl_ax_rx_uplink_retire(tx->rx, macid);
	ni_peer_fence(tx);
	put_unaligned_le32(macid, tx->pe.memory + PE_PROBE_MAILBOX + 248);
	dma_wmb();
	rtl_ax_tx_open(tx);
	if (ret) goto unlock;
	/* PE admission is closed and its last submission has finished; flush before waiting for RPQ. */
	ret = rtl_ax_mac_drop_peer(tx->pdev, macid);
	if (ret) goto unlock;
	ret = read_poll_timeout(ni_peer_idle, status, status, 100, 2000000, false, tx, macid);
	if (ret) goto unlock;
	WRITE_ONCE(tx->ni.route_peers[macid], false);
	WRITE_ONCE(tx->peer_offloaded[macid], false);
	put_unaligned_le32(0, tx->pe.memory + 0x11a00 + macid * 4);
	put_unaligned_le32(0, tx->pe.memory + PE_PROBE_MAILBOX + 248);
	dma_wmb();
	ni_test_buffered(tx, macid, false);
	tx->ni.route_tim[macid] = 0;
unlock:
	mutex_unlock(&ni_test_lock);
	return ret;
}

int rtl_ax_tx_ni_test(struct rtl_ax_tx *tx, unsigned int macid, unsigned int tid)
{
	int ret;

	if (!tx->pe_active || macid >= 128 || tid > 7) return -EINVAL;
	if (!macid) {
		mutex_lock(&ni_test_lock);
		ret = get_unaligned_le32(tx->pe.memory + PE_PROBE_MAILBOX + 120) ? -EBUSY :
			tx->ni.active ? ni_test_release(tx) : 0;
		mutex_unlock(&ni_test_lock);
		return ret;
	}
	return -EOPNOTSUPP;
}
