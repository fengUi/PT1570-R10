/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef RTL_AX_AP_XB_TSSI_H
#define RTL_AX_AP_XB_TSSI_H
#include <linux/firmware.h>
#include "board-cal.h"
#include "xb-tssi-program.h"

extern bool rtl_ax_xb_rfe54;

struct rtl_ax_xb_tssi {
	bool input_ready, ready;
	s8 curves[2][2][30];
	u8 thermal[2];
	u32 operations, thermal_readback[2][16], track_readback[2], RF10055[2];
};

/* 同 c-tssi.h：2.4G 温度补偿表缺失时降级为全 0 曲线，不再让 probe 失败。 */
static inline int rtl_ax_xb_tssi_load(struct device *dev, struct rtl_ax_xb_tssi *state)
{
	const struct firmware *fw;
	int ret = request_firmware(&fw, "realtek/tyfza1/rtl8192xbe/tssi-thermal-2g.bin", dev);

	if (ret) {
		dev_warn(dev, "2.4G TSSI thermal table unavailable (%d), flat compensation\n", ret);
		memset(state->curves, 0, sizeof(state->curves));
		state->input_ready = false;
		return 0;
	}
	if (fw->size != sizeof(state->curves)) {
		dev_warn(dev, "2.4G TSSI thermal table size %zu != %zu, ignored\n",
			 fw->size, sizeof(state->curves));
		memset(state->curves, 0, sizeof(state->curves));
		state->input_ready = false;
	} else {
		memcpy(state->curves, fw->data, sizeof(state->curves));
		state->input_ready = true;
	}
	release_firmware(fw);
	return 0;
}

static inline void rtl_ax_xb_tssi_meter(const struct rtl_ax_io *io,
	const struct rtl_ax_board_cal *cal, unsigned int path, struct rtl_ax_xb_tssi *state)
{
	s8 table[64] = {};
	u32 offset = path * 0x2000;
	u8 thermal = cal->thermal[path], reference = thermal == 255 ? 32 : thermal & 63;
	unsigned int i, j;

	/* Original meter@35c4e8 normaltype,HS reference and actual
	 * base-then-FEM curves. Saturate the 30-point table as original. */
	state->thermal[path] = thermal;
	if (thermal != 255) {
		for (i = 0; i < 32; i++)
			table[i] = -state->curves[path][1][min(i, 29U)];
		for (i = 63, j = 1; i >= 32; i--, j++)
			table[i] = state->curves[path][0][min(j, 29U)];
	}
	rtl_ax_channel_field(io, 0x5810 + offset, BIT(16), 0);
	rtl_ax_channel_field(io, 0x5810 + offset, BIT(24), 1);
	rtl_ax_channel_field(io, 0x5810 + offset, 0xfc00, reference);
	rtl_ax_channel_field(io, 0x5864 + offset, 0x03f00000, reference);
	for (i = 0; i < 16; i++) {
		u32 value = (u8)table[i * 4] | (u32)(u8)table[i * 4 + 1] << 8 |
			(u32)(u8)table[i * 4 + 2] << 16 | (u32)(u8)table[i * 4 + 3] << 24;

		io->write32(io->ctx, (0x5c00 + offset + i * 4) | 0x10000, value);
		state->thermal_readback[path][i] = io->read32(io->ctx, (0x5c00 + offset + i * 4) | 0x10000);
	}
	rtl_ax_channel_field(io, 0x5864 + offset, BIT(26), 1);
	rtl_ax_channel_field(io, 0x5864 + offset, BIT(26), 0);
	state->operations += 22;
}

static inline void rtl_ax_xb_tssi_ifem_step(const struct rtl_ax_io *io,
	unsigned int step, struct rtl_ax_xb_tssi *state)
{
	static const u16 slope_regs[] = {
		0x5834, 0x5854, 0x5824, 0x582c,
		0x583c, 0x5844, 0x584c, 0x585c,
	};
	unsigned int path, i;
	u32 p13;

	if (rtl_ax_xb_rfe54)
		return;
	if (step == 2 || step == 12) {
		p13 = (step >= 11) ? 0x2000 : 0;
		rtl_ax_channel_field(io, 0x5814 + p13, 0x01ffffff, 0x0026d000);
		rtl_ax_channel_field(io, 0x5814 + p13, 0xf8000000, 0);
		rtl_ax_channel_field(io, 0x581c + p13, 0x3fffffff, 0x3dc80280);
		rtl_ax_channel_field(io, 0x580c + p13, BIT(28), 1);
		rtl_ax_channel_field(io, 0x580c + p13, BIT(30), 1);
		rtl_ax_channel_field(io, 0x5834 + p13, 0x3fffffff, 0x000115f2);
		rtl_ax_channel_field(io, 0x5838 + p13, 0x7fffffff, 0x00000121);
		rtl_ax_channel_field(io, 0x5854 + p13, 0x3fffffff, 0x000115f2);
		rtl_ax_channel_field(io, 0x5858 + p13, 0x7fffffff, 0x00000121);
		rtl_ax_channel_field(io, 0x58d8 + p13, 0xffffffff, 0x8008016c);
		state->operations += 10;
	} else if (step == 4 || step == 14) {
		p13 = (step >= 11) ? 0x2000 : 0;
		rtl_ax_channel_field(io, 0x5814 + p13, BIT(13), 1);
		rtl_ax_channel_field(io, 0x5814 + p13, 0x003c0000, 6);
		state->operations += 2;
	} else if (step == 8 || step == 18) {
		path = step >= 11 ? 1 : 0;
		p13 = path << 13;
		rtl_ax_channel_field(io, 0x5634 + p13, 0x000ffc00, path ? 0x005 : 0x006);
		rtl_ax_channel_field(io, 0x5634 + p13, 0x3ff00000, path ? 0x01d : 0x01e);
		rtl_ax_channel_field(io, 0x5638 + p13, 0x000003ff, path ? 0x02b : 0x02c);
		rtl_ax_channel_field(io, 0x5638 + p13, 0x000ffc00, path ? 0x0a0 : 0x09b);
		rtl_ax_channel_field(io, 0x5640 + p13, 0x000ffc00, path ? 0x005 : 0x006);
		rtl_ax_channel_field(io, 0x5640 + p13, 0x3ff00000, path ? 0x01d : 0x01e);
		rtl_ax_channel_field(io, 0x5644 + p13, 0x000003ff, path ? 0x02b : 0x02c);
		rtl_ax_channel_field(io, 0x5644 + p13, 0x000ffc00, path ? 0x0a0 : 0x09b);
		state->operations += 8;
	} else if (step == 9 || step == 19) {
		p13 = (step >= 11) ? 0x2000 : 0;
		rtl_ax_channel_field(io, 0x580c + p13, BIT(28), 1);
		rtl_ax_channel_field(io, 0x580c + p13, BIT(30), 1);
		for (i = 0; i < ARRAY_SIZE(slope_regs); i++) {
			u32 r0 = slope_regs[i] + p13;

			rtl_ax_channel_field(io, r0, 0x0003ffff, 0x115f2);
			rtl_ax_channel_field(io, r0, 0x3ffc0000, 0);
			rtl_ax_channel_field(io, r0 + 4, 0x00000fff, 0x121);
			rtl_ax_channel_field(io, r0 + 4, 0x003ff000, 0);
		}
		state->operations += 2 + ARRAY_SIZE(slope_regs) * 4;
	} else if (step == 21) {
		for (path = 0; path < 2; path++) {
			p13 = path << 13;
			rtl_ax_channel_field(io, 0x5818 + p13, BIT(28), 0);
			rtl_ax_channel_field(io, 0x58e8 + p13, 0x0000003f, 0x07);
			rtl_ax_channel_field(io, 0x5820 + p13, BIT(31), 0);
			rtl_ax_channel_field(io, 0x5820 + p13, BIT(31), 1);
			rtl_ax_channel_field(io, 0x5818 + p13, BIT(28), 1);
		}
		state->operations += 10;
	}
}

static inline int rtl_ax_xb_tssi_start(const struct rtl_ax_io *io,
	const struct rtl_ax_board_cal *cal, struct rtl_ax_xb_tssi *state)
{
	unsigned int step, i, path;
	int ret;

	state->ready = false;
	state->operations = 0;
	/* Native register tables extracted from this board's actual ELF,
	 * not the original host executable. Original do_tssi@361060:
	 * disable,A all stages,B all stages,enable; DE follows in caller. */
	for (step = 0; step < ARRAY_SIZE(rtl_ax_xb_tssi_steps); step++) {
		const struct rtl_ax_tssi_step *program = &rtl_ax_xb_tssi_steps[step];

		if (program->thermal_path >= 0) {
			rtl_ax_xb_tssi_meter(io, cal, program->thermal_path, state);
			continue;
		}
		for (i = 0; i < program->count; i++) {
			const struct rtl_ax_tssi_op *op = &program->ops[i];

			if (op->rf_path == 255)
				rtl_ax_channel_field(io, op->address, op->mask, op->value);
			else {
				ret = rtl_ax_phy_rf_write_masked(io, op->rf_path, op->address, op->mask, op->value);
				if (ret)
					return ret;
			}
			state->operations++;
		}
		rtl_ax_xb_tssi_ifem_step(io, step, state);
	}
	for (path = 0; path < 2; path++) {
		state->track_readback[path] = io->read32(io->ctx, (0x5818 + path * 0x2000) | 0x10000);
		ret = rtl_ax_phy_rf_read(io, path, 0x10055, &state->RF10055[path]);
		if (ret)
			return ret;
	}
	state->ready = true;
	return 0;
}
#endif
