#ifndef RTL_AX_AP_XB_GAPK_H
#define RTL_AX_AP_XB_GAPK_H

#include "phy.h"
#include "xb-iqk.h"

struct rtl_ax_xb_gapk {
	unsigned int channel;
	bool ready;
	u32 kip_saved[2][8];
	u32 kip_restored[2][8];
	u32 rf_saved[2][4];
	u32 rf_restored[2][4];
	u32 track_offset[2][8];
	u32 power_offset[2][8];
};

static const u32 rtl_ax_xb_gapk_kip_regs[8] = {
	0x813c, 0x8124, 0x8120, 0xc0c4, 0xc0e8, 0xc0d4, 0xc0d8, 0xc0ec,
};

static const u32 rtl_ax_xb_gapk_rf_regs[4] = {
	0x00000, 0x00005, 0x10005, 0x000df,
};

static inline int rtl_ax_xb_one_shot(const struct rtl_ax_io *io, u32 val)
{
	u32 poll;
	int i;

	if ((io->read32(io->ctx, 0x1bff8) & 0xff) != 0)
		rtl_ax_channel_field(io, 0x8010, 0x000000ff, 0);

	io->write32(io->ctx, 0x18000, val);

	for (i = 0; i < 2000; i++) {
		poll = io->read32(io->ctx, 0x1bff8) & 0xff;
		if (poll == 0x55)
			break;
		io->delay_us(io->ctx, 10);
	}
	io->delay_us(io->ctx, 1);

	for (i = 0; i < 2000; i++) {
		poll = io->read32(io->ctx, 0x180fc) & 0xffff;
		if (poll == 0x8000)
			break;
		io->delay_us(io->ctx, 1);
	}
	io->delay_us(io->ctx, 1);

	rtl_ax_channel_field(io, 0x8010, 0x000000ff, 0);
	return poll == 0x8000 ? 0 : -ETIMEDOUT;
}

static inline int rtl_ax_xb_gapk_bb_afe(const struct rtl_ax_io *io, unsigned int path)
{
	u32 base12 = path ? 0x3200 : 0x1200;
	u32 base56 = path ? 0x7600 : 0x5600;
	u32 basec0 = path ? 0xc100 : 0xc000;
	int ret;

	ret = rtl_ax_phy_rf_write_masked(io, path, 0x10005, 0x00001, 0);
	if (ret)
		return ret;
	rtl_ax_channel_field(io, 0x20fc, BIT(16 + path), 1);
	rtl_ax_channel_field(io, 0x20fc, BIT(20 + path), 0);
	rtl_ax_channel_field(io, 0x20fc, BIT(24 + path), 1);
	rtl_ax_channel_field(io, 0x20fc, BIT(28 + path), 0);
	io->write32(io->ctx, 0x10000 | (base56 + 0x70), 0xf801fffd);
	rtl_ax_channel_field(io, base12 + 0xa0, BIT(15), 0);
	rtl_ax_channel_field(io, base12 + 0xa0, 0x00007000, 7);
	rtl_ax_channel_field(io, base12 + 0xa0, BIT(15), 1);
	rtl_ax_xb_iqk_rxclock(io, path, 3);
	if (path == 1) {
		rtl_ax_channel_field(io, 0xc1d4, 0x0c000000, 0);
		rtl_ax_channel_field(io, 0xc1d8, 0x000001e0, 7);
	}
	rtl_ax_channel_field(io, basec0 + 0xec, 0x00006000, 0);
	rtl_ax_channel_field(io, base12 + 0xb8, BIT(30), 1);
	rtl_ax_channel_field(io, 0x030c, 0xff000000, 0x1f);
	rtl_ax_channel_field(io, 0x030c, 0xff000000, 0x13);
	rtl_ax_channel_field(io, 0x032c, 0xffff0000, 1);
	rtl_ax_channel_field(io, 0x032c, 0xffff0000, 0x41);
	rtl_ax_channel_field(io, 0x20fc, BIT(20 + path), 1);
	rtl_ax_channel_field(io, 0x20fc, BIT(28 + path), 1);
	return 0;
}

static inline int rtl_ax_xb_gapk_rf_setup(const struct rtl_ax_io *io, unsigned int path)
{
	int ret;

	ret = rtl_ax_phy_rf_write_masked(io, path, 0x00005, 0x00001, 0);
	if (ret)
		return ret;
	io->write32(io->ctx, 0x18008, 0x00000080);
	io->write32(io->ctx, 0x18088, 0x81ff010a);

	ret = rtl_ax_phy_rf_write_masked(io, path, 0x00005, 0x00001, 0);
	if (!ret)
		ret = rtl_ax_phy_rf_write_masked(io, path, 0x10005, 0xfffff, 0x03ffd);
	if (!ret)
		ret = rtl_ax_phy_rf_write_masked(io, path, 0x00000, 0xfffff, 0x503e1);
	if (!ret)
		ret = rtl_ax_phy_rf_write_masked(io, path, 0x10000, 0xf0000, 5);
	if (!ret)
		ret = rtl_ax_phy_rf_write_masked(io, path, 0x000df, 0x01000, 1);
	if (!ret)
		ret = rtl_ax_phy_rf_write_masked(io, path, 0x0009e, 0x00100, 1);
	if (!ret)
		ret = rtl_ax_phy_rf_write_masked(io, path, 0x00083, 0x00007, 2);
	if (!ret)
		ret = rtl_ax_phy_rf_write_masked(io, path, 0x00083, 0x000f0, 14);
	return ret;
}

static inline int rtl_ax_xb_gapk_track(const struct rtl_ax_io *io, unsigned int path,
	struct rtl_ax_xb_gapk *state)
{
	u32 base56 = path ? 0x7600 : 0x5600;
	u32 base81 = path ? 0x8200 : 0x8100;
	int ret, i;

	rtl_ax_channel_field(io, 0x80e4, 0x0000003f, 0x20);
	rtl_ax_channel_field(io, 0x801c, 0x000e0000, 2);
	rtl_ax_channel_field(io, 0x80e0, 0x000001f0, 7);
	rtl_ax_channel_field(io, 0x80e0, 0x0000f000, 0);
	rtl_ax_channel_field(io, 0x8038, 0x003f0000, 0x2d);
	rtl_ax_channel_field(io, base81 + 0x58, 0x001fffff, 0x1554);
	rtl_ax_channel_field(io, base56 + 0x70, BIT(1), 1);
	rtl_ax_channel_field(io, base81 + 0xcc, 0x0000003f, 9);
	rtl_ax_channel_field(io, 0x802c, 0x0fff0000, 9);

	ret = rtl_ax_xb_one_shot(io, path ? 0x1029 : 0x1019);
	if (ret)
		return ret;

	rtl_ax_channel_field(io, base81 + 0xcc, 0x0000003f, 0x3f);
	ret = rtl_ax_xb_one_shot(io, path ? 0x1529 : 0x1519);

	rtl_ax_channel_field(io, base56 + 0x70, BIT(1), 0);
	rtl_ax_channel_field(io, 0x80e0, BIT(0), 0);
	io->write32(io->ctx, 0x180d4, 0x00130000);

	for (i = 0; i < 8; i++) {
		rtl_ax_channel_field(io, 0x80e4, 0x00000f00, 0x06 + i);
		state->track_offset[path][i] = io->read32(io->ctx, 0x180fc);
	}
	return ret;
}

static inline int rtl_ax_xb_gapk_power(const struct rtl_ax_io *io, unsigned int path,
	struct rtl_ax_xb_gapk *state)
{
	u32 base56 = path ? 0x7600 : 0x5600;
	u32 base81 = path ? 0x8200 : 0x8100;
	int ret, i;

	rtl_ax_channel_field(io, 0x80e0, 0x000001f0, 7);
	rtl_ax_channel_field(io, 0x8038, 0x003f0000, 0x2d);
	rtl_ax_channel_field(io, base81 + 0x70, 0x001fffff, 0x540);
	rtl_ax_channel_field(io, base56 + 0x70, BIT(1), 1);
	io->write32(io->ctx, 0x10000 | (base81 + 0xcc), 0x12);
	rtl_ax_channel_field(io, 0x802c, 0x0fff0000, 9);

	ret = rtl_ax_xb_one_shot(io, path ? 0x1129 : 0x1119);
	if (ret)
		return ret;

	rtl_ax_channel_field(io, base81 + 0xcc, 0x0000003f, 0x3f);
	ret = rtl_ax_xb_one_shot(io, path ? 0x1629 : 0x1619);

	rtl_ax_channel_field(io, base56 + 0x70, BIT(1), 0);
	rtl_ax_channel_field(io, 0x801c, 0x000e0000, 0);
	io->write32(io->ctx, 0x180d4, 0x00130000);

	for (i = 0; i < 8; i++) {
		rtl_ax_channel_field(io, 0x80e4, 0x00000f00, 0x06 + i);
		state->power_offset[path][i] = io->read32(io->ctx, 0x180fc);
	}
	return ret;
}

static inline int rtl_ax_xb_gapk_restore_path(const struct rtl_ax_io *io, unsigned int path)
{
	u32 base12 = path ? 0x3200 : 0x1200;
	u32 base56 = path ? 0x7600 : 0x5600;
	int ret;

	ret = rtl_ax_xb_one_shot(io, path ? 0x1229 : 0x1219);
	io->write32(io->ctx, 0x18008, 0);
	io->write32(io->ctx, 0x18088, 0x80000000);
	if (!ret)
		ret = rtl_ax_phy_rf_write_masked(io, path, 0x000ef, 0x00004, 0);
	if (!ret)
		ret = rtl_ax_phy_rf_write_masked(io, path, 0x00000, 0xf0000, 3);
	if (!ret)
		ret = rtl_ax_phy_rf_write_masked(io, path, 0x00005, 0x00001, 1);

	rtl_ax_channel_field(io, base12 + 0xb8, BIT(30), 0);
	rtl_ax_channel_field(io, 0x20fc, BIT(16 + path), 1);
	rtl_ax_channel_field(io, 0x20fc, BIT(20 + path), 0);
	rtl_ax_channel_field(io, 0x20fc, BIT(24 + path), 1);
	rtl_ax_channel_field(io, 0x20fc, BIT(28 + path), 0);
	io->write32(io->ctx, 0x10000 | (base56 + 0x70), 0);
	rtl_ax_channel_field(io, base12 + 0xa0, 0x000ff000, 0);
	rtl_ax_channel_field(io, 0x20fc, BIT(16 + path), 0);
	rtl_ax_channel_field(io, 0x20fc, BIT(24 + path), 0);
	if (!ret)
		ret = rtl_ax_phy_rf_write_masked(io, path, 0x10005, 0x00001, 1);
	return ret;
}

static inline int rtl_ax_xb_gapk_start(const struct rtl_ax_io *io,
	unsigned int center, struct rtl_ax_xb_gapk *state)
{
	unsigned int path, i;
	int ret = 0, step_ret;

	state->ready = false;
	state->channel = center;
	memset(state->track_offset, 0, sizeof(state->track_offset));
	memset(state->power_offset, 0, sizeof(state->power_offset));

	for (path = 0; path < 2; path++) {
		for (i = 0; i < ARRAY_SIZE(rtl_ax_xb_gapk_kip_regs); i++)
			state->kip_saved[path][i] = io->read32(io->ctx,
				(rtl_ax_xb_gapk_kip_regs[i] + path * 0x100) | 0x10000);
		for (i = 0; i < ARRAY_SIZE(rtl_ax_xb_gapk_rf_regs); i++) {
			ret = rtl_ax_phy_rf_read(io, path, rtl_ax_xb_gapk_rf_regs[i],
				&state->rf_saved[path][i]);
			if (ret)
				return ret;
		}
	}

	for (path = 0; path < 2; path++) {
		ret = rtl_ax_phy_rf_write_masked(io, path, 0x00018, 0x80000, 0);
		if (!ret)
			ret = rtl_ax_phy_rf_write_masked(io, path, 0x10018, 0x80000, 0);
		rtl_ax_channel_field(io, path ? 0x4a9c : 0x4730, BIT(31), 0);
		if (!ret)
			ret = rtl_ax_xb_gapk_bb_afe(io, path);
		if (!ret)
			ret = rtl_ax_xb_gapk_rf_setup(io, path);
		if (!ret)
			ret = rtl_ax_xb_gapk_track(io, path, state);
		if (!ret)
			ret = rtl_ax_xb_gapk_power(io, path, state);
		step_ret = rtl_ax_xb_gapk_restore_path(io, path);
		if (!ret)
			ret = step_ret;
		if (ret)
			break;
	}

	for (path = 0; path < 2; path++) {
		for (i = 0; i < ARRAY_SIZE(rtl_ax_xb_gapk_kip_regs); i++) {
			u32 address = (rtl_ax_xb_gapk_kip_regs[i] + path * 0x100) | 0x10000;

			io->write32(io->ctx, address, state->kip_saved[path][i]);
			state->kip_restored[path][i] = io->read32(io->ctx, address);
		}
		for (i = 0; i < ARRAY_SIZE(rtl_ax_xb_gapk_rf_regs); i++) {
			step_ret = rtl_ax_phy_rf_write_masked(io, path,
				rtl_ax_xb_gapk_rf_regs[i], 0xfffff, state->rf_saved[path][i]);
			if (!ret)
				ret = step_ret;
			step_ret = rtl_ax_phy_rf_read(io, path,
				rtl_ax_xb_gapk_rf_regs[i], &state->rf_restored[path][i]);
			if (!ret)
				ret = step_ret;
		}
		rtl_ax_channel_field(io, path ? 0x4a9c : 0x4730, BIT(31), 1);
	}

	state->ready = !ret;
	return ret;
}

#endif
