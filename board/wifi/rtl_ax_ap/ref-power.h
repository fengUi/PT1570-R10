/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef RTL_AX_AP_REF_POWER_H
#define RTL_AX_AP_REF_POWER_H
#include "channel.h"

struct rtl_ax_ref_power {
	bool ready;
	u16 power_cw, tssi_cw;
	u32 bb_word, mac_readback, bb_readback[4];
};

static inline void rtl_ax_ref_power_start(const struct rtl_ax_io *io,
	unsigned int chip, struct rtl_ax_ref_power *state)
{
	static const u32 address[4] = { 0x5804, 0x5808, 0x7804, 0x7808 };
	unsigned int base_code = (chip == RTL_AX_8192XB && !rtl_ax_xb_rfe54) ? 39 : 33;
	unsigned int i;

	/* Stock PT1570-R10: C RFE54 uses base_code 33 (0x2b21000),
	 * XB RFE50 uses base_code 39 (0x2b27000). */
	state->power_cw = base_code * 8;
	state->tssi_cw = 300 - 128;
	state->bb_word = (u32)state->tssi_cw << 18 | (u32)state->power_cw << 9;
	rtl_ax_update32(io, 0xd200, 0x0ffffc00, 0);
	state->mac_readback = io->read32(io->ctx, 0xd200);
	for (i = 0; i < ARRAY_SIZE(address); i++) {
		rtl_ax_channel_field(io, address[i], 0x07ffffff, state->bb_word);
		state->bb_readback[i] = io->read32(io->ctx, address[i] | 0x10000);
	}
	state->ready = true;
}
#endif
