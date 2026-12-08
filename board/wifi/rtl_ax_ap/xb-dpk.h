#ifndef RTL_AX_AP_XB_DPK_H
#define RTL_AX_AP_XB_DPK_H

#include "phy.h"
#include "rf-runtime.h"
#include "xb-iqk.h"

struct rtl_ax_xb_dpk {
	unsigned int channel;
	unsigned int bandwidth;
	bool ready;
	bool cal_ok[2];
	u8 kset[2];
	u8 pwsf[2];
	u8 ther_init[2];
	u8 dpk_gs[2];
	u8 cur_therm[2];
	s8 therm_delta[2];
	u8 rek_cnt[2][2];
	u8 rek_mask[2];
	u8 sync_rxg[2];
	u8 last_ts0[2];
	bool agc_fail[2];
	u32 kip_saved[2][8];
	u32 kip_restored[2][8];
	u32 rf_saved[2][4];
	u32 rf_restored[2][4];
	u32 reg_81bc[2];
};

static const u32 rtl_ax_xb_dpk_kip_bkup_regs[8] = {
	0x813c, 0x8124, 0x8120, 0xc0c4, 0xc0e8, 0xc0d4, 0xc0d8, 0xc0ec,
};

static const u32 rtl_ax_xb_dpk_rf_bkup_regs[4] = {
	0x000de, 0x000df, 0x00005, 0x10005,
};

static const u32 rtl_ax_xb_dpk_sram_regs[8] = {
	0x8190, 0x8194, 0x8198, 0x81a4, 0x81a8, 0x81c4, 0x81c8, 0x81e8,
};

static const u8 rtl_ax_xb_dpk_coef_offsets[20] = {
	0x00, 0x01, 0x02, 0x04, 0x05, 0x06, 0x08, 0x09, 0x0a, 0x0c,
	0x0d, 0x0e, 0x10, 0x11, 0x13, 0x14, 0x16, 0x17, 0x19, 0x1a,
};

static inline bool rtl_ax_xb_dpk_one_shot(const struct rtl_ax_io *io,
	unsigned int path, u8 dpk_mode)
{
	u32 cmd = ((u32)dpk_mode << 8) | (path * 0x12 + 0x19);
	u16 cnt1 = 0, cnt2 = 0;

	io->write32(io->ctx, 0x18000, cmd);

	while ((io->read32(io->ctx, 0x1bff8) & 0xff) != 0x55 && cnt1 < 2000) {
		io->delay_us(io->ctx, 10);
		cnt1++;
	}
	io->delay_us(io->ctx, 1);

	while ((io->read32(io->ctx, 0x180fc) & 0xffff) != 0x8000 && cnt2 < 2000) {
		io->delay_us(io->ctx, 1);
		cnt2++;
	}
	rtl_ax_channel_field(io, 0x8010, 0x000000ff, 0);

	return cnt1 == 2000 || cnt2 == 2000;
}

static inline void rtl_ax_xb_dpk_rxagc(const struct rtl_ax_io *io,
	unsigned int path, bool enable)
{
	rtl_ax_channel_field(io, path ? 0x4a9c : 0x4730, BIT(31), enable ? 1 : 0);
}

static inline void rtl_ax_xb_dpk_kip_rfc(const struct rtl_ax_io *io,
	unsigned int path, bool enable)
{
	rtl_ax_channel_field(io, path ? 0x7670 : 0x5670, BIT(1), enable ? 1 : 0);
}

static inline void rtl_ax_xb_dpk_txpwr_force(const struct rtl_ax_io *io,
	unsigned int path, bool enable)
{
	u32 base56 = path ? 0x7600 : 0x5600;
	u32 base58 = path ? 0x7800 : 0x5800;

	rtl_ax_channel_field(io, base56 + 0xcc, BIT(28), enable ? 1 : 0);
	rtl_ax_channel_field(io, base58 + 0x0c, BIT(15), enable ? 1 : 0);
}

static inline void rtl_ax_xb_dpk_kip_pwr_clk(const struct rtl_ax_io *io,
	bool enable)
{
	if (enable) {
		io->write32(io->ctx, 0x18008, 0x00000080);
		io->write32(io->ctx, 0x18088, 0x807f030a);
	} else {
		io->write32(io->ctx, 0x18008, 0x00000000);
		io->write32(io->ctx, 0x18088, 0x80000000);
		rtl_ax_channel_field(io, 0x80f4, BIT(18), 1);
	}
}

static inline void rtl_ax_xb_dpk_tssi_pause(const struct rtl_ax_io *io,
	unsigned int path, bool pause)
{
	rtl_ax_channel_field(io, path ? 0x7818 : 0x5818, BIT(30), pause ? 1 : 0);
}

static inline void rtl_ax_xb_dpk_bb_afe_setting(const struct rtl_ax_io *io,
	unsigned int path)
{
	u32 base12 = path ? 0x3200 : 0x1200;
	u32 base56 = path ? 0x7600 : 0x5600;
	u32 basec0 = path ? 0xc100 : 0xc000;

	rtl_ax_channel_field(io, 0x20fc, BIT(16 + path), 1);
	rtl_ax_channel_field(io, 0x20fc, BIT(20 + path), 0);
	rtl_ax_channel_field(io, 0x20fc, BIT(24 + path), 1);
	rtl_ax_channel_field(io, 0x20fc, BIT(28 + path), 0);
	io->write32(io->ctx, 0x10000 | (base56 + 0x70), 0xd801dffd);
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
}

static inline void rtl_ax_xb_dpk_bb_afe_restore(const struct rtl_ax_io *io,
	unsigned int path)
{
	u32 base12 = path ? 0x3200 : 0x1200;
	u32 base56 = path ? 0x7600 : 0x5600;

	rtl_ax_channel_field(io, base12 + 0xb8, BIT(30), 0);
	rtl_ax_channel_field(io, 0x20fc, BIT(16 + path), 1);
	rtl_ax_channel_field(io, 0x20fc, BIT(20 + path), 0);
	rtl_ax_channel_field(io, 0x20fc, BIT(24 + path), 1);
	rtl_ax_channel_field(io, 0x20fc, BIT(28 + path), 0);
	io->write32(io->ctx, 0x10000 | (base56 + 0x70), 0);
	rtl_ax_channel_field(io, base12 + 0xa0, 0x000ff000, 0);
	rtl_ax_channel_field(io, 0x20fc, BIT(16 + path), 0);
	rtl_ax_channel_field(io, 0x20fc, BIT(24 + path), 0);
}

static inline void rtl_ax_xb_dpk_tpg_sel(const struct rtl_ax_io *io,
	unsigned int bandwidth)
{
	if (bandwidth == 3) {
		rtl_ax_channel_field(io, 0x806c, 0x00000006, 3);
		io->write32(io->ctx, 0x18068, 0x0180ff30);
	} else if (bandwidth == 2) {
		rtl_ax_channel_field(io, 0x806c, 0x00000006, 0);
		io->write32(io->ctx, 0x18068, 0xffe0fa00);
	} else if (bandwidth == 1) {
		rtl_ax_channel_field(io, 0x806c, 0x00000006, 2);
		io->write32(io->ctx, 0x18068, 0xff4009e0);
	} else {
		rtl_ax_channel_field(io, 0x806c, 0x00000006, 1);
		io->write32(io->ctx, 0x18068, 0xf9f007d0);
	}
}

static inline void rtl_ax_xb_dpk_rf_setting(const struct rtl_ax_io *io,
	unsigned int path)
{
	rtl_ax_phy_rf_write_masked(io, path, 0x00000, 0xfffff, 0x50121);
	rtl_ax_phy_rf_write_masked(io, path, 0x10000, 0xf0000, 5);
	rtl_ax_phy_rf_write_masked(io, path, 0x00001, 0x70000, 7);
	rtl_ax_phy_rf_write_masked(io, path, 0x000df, 0x01000, 1);
	rtl_ax_phy_rf_write_masked(io, path, 0x0009e, 0x00100, 1);
	rtl_ax_phy_rf_write_masked(io, path, 0x00083, 0x00007, 2);
	rtl_ax_phy_rf_write_masked(io, path, 0x00083, 0x000f0, 14);
}

static inline void rtl_ax_xb_dpk_kip_preset(const struct rtl_ax_io *io,
	unsigned int path, u8 kidx)
{
	u32 base81 = path ? 0x8200 : 0x8100;
	u32 rf0 = 0;

	rtl_ax_phy_rf_read(io, path, 0x00000, &rf0);
	rtl_ax_channel_field(io, 0x8078, 0x000fffff, rf0);
	rtl_ax_channel_field(io, base81 + 0xbc + (kidx << 2), 0x00003f00, 1);
	rtl_ax_xb_dpk_kip_rfc(io, path, true);
	rtl_ax_channel_field(io, base81 + 0x04, BIT(8), kidx);
	rtl_ax_xb_dpk_one_shot(io, path, 0x28);
}

static inline void rtl_ax_xb_dpk_kip_restore(const struct rtl_ax_io *io,
	unsigned int path)
{
	rtl_ax_xb_dpk_one_shot(io, path, 0x31);
	rtl_ax_xb_dpk_txpwr_force(io, path, false);
}

static inline u8 rtl_ax_xb_dpk_kset_query(const struct rtl_ax_io *io,
	unsigned int path)
{
	u32 base81 = path ? 0x8200 : 0x8100;
	u32 val;

	rtl_ax_channel_field(io, base81 + 0xd4, 0x003f0000, 0x10);
	val = io->read32(io->ctx, 0x10000 | (base81 + 0xfc)) >> 29;
	return (u8)(val - 1);
}

static inline void rtl_ax_xb_dpk_kip_set_txagc(const struct rtl_ax_io *io,
	unsigned int path, u8 txagc_bb, bool set, struct rtl_ax_xb_dpk *state)
{
	if (set) {
		u32 val = clamp_t(u32, txagc_bb, 7, 24);

		rtl_ax_channel_field(io, path ? 0x76cc : 0x56cc, 0x0ff80000, val << 2);
	}
	rtl_ax_xb_dpk_one_shot(io, path, 0x29);
	state->kset[path] = rtl_ax_xb_dpk_kset_query(io, path);
}

static inline bool rtl_ax_xb_dpk_sync_check(const struct rtl_ax_io *io,
	unsigned int path, u8 kset, u8 *rxgain, u16 *i_dc, u16 *q_dc)
{
	u16 dc_i, dc_q;
	u32 val, rxg, corr;

	rtl_ax_channel_field(io, 0x80d4, 0x003f0000, 0);
	val = io->read32(io->ctx, 0x180fc);
	*rxgain = val & 0xff;
	rxg = (val >> 8) & 0xff;
	(void)kset;

	rtl_ax_channel_field(io, 0x80d4, 0x003f0000, 9);
	val = io->read32(io->ctx, 0x180fc);
	dc_i = (val >> 16) & 0xfff;
	dc_q = val & 0xfff;
	if (dc_i >> 11)
		dc_i = 0x1000 - dc_i;
	if (dc_q >> 11)
		dc_q = 0x1000 - dc_q;
	*i_dc = dc_i;
	*q_dc = dc_q;

	rtl_ax_channel_field(io, 0x80d4, 0x003f0000, 8);
	corr = io->read32(io->ctx, 0x180fc) & 0x3f;
	(void)corr;
	rtl_ax_channel_field(io, 0x80d4, 0x003f0000, 0x31);

	return dc_i > 200 || dc_q > 200 || rxg <= 159;
}

static inline bool rtl_ax_xb_dpk_kip_set_rxagc(const struct rtl_ax_io *io,
	unsigned int path, u8 kset, u8 *rxgain, u16 *i_dc, u16 *q_dc)
{
	u32 rf0 = 0;

	rtl_ax_xb_dpk_kip_rfc(io, path, false);
	rtl_ax_phy_rf_read(io, path, 0x00000, &rf0);
	rtl_ax_channel_field(io, 0x8078, 0x000fffff, rf0);
	rtl_ax_xb_dpk_kip_rfc(io, path, true);
	rtl_ax_xb_dpk_one_shot(io, path, 0x2a);
	return rtl_ax_xb_dpk_sync_check(io, path, kset, rxgain, i_dc, q_dc);
}

static inline void rtl_ax_xb_dpk_lbk_rxiqk(const struct rtl_ax_io *io,
	unsigned int path, bool bypass)
{
	u32 base81 = path ? 0x8200 : 0x8100;
	u32 rf0 = 0, r17 = 0;
	u8 rxbb;
	int i;

	rtl_ax_channel_field(io, base81 + 0xa0, BIT(7), 1);
	if (bypass) {
		io->write32(io->ctx, 0x10000 | (base81 + 0x3c), 0x40000002);
		return;
	}

	rtl_ax_channel_field(io, 0x8074, BIT(31), 1);
	rtl_ax_xb_dpk_kip_rfc(io, path, false);

	rtl_ax_phy_rf_read(io, path, 0x00000, &rf0);
	rxbb = (rf0 >> 5) & 0x1f;
	rtl_ax_phy_rf_write_masked(io, path, 0x000dc, 0x00300, 3);
	rtl_ax_phy_rf_read(io, path, 0x00017, &r17);
	rtl_ax_phy_rf_write_masked(io, path, 0x0001f, 0x30000, (r17 >> 10) & 3);
	rtl_ax_phy_rf_write_masked(io, path, 0x0001f, 0x003ff, r17 & 0x3ff);
	rtl_ax_phy_rf_write_masked(io, path, 0x00000, 0xf0000, 13);
	rtl_ax_phy_rf_write_masked(io, path, 0x00084, 0xf0000, 10);
	rtl_ax_phy_rf_write_masked(io, path, 0x00084, 0x03000,
		rxbb > 13 ? 0 : (rxbb <= 10 ? 2 : 1));
	rtl_ax_phy_rf_write_masked(io, path, 0x0001e, 0xfffff, 0x80014);
	for (i = 0; i < 10; i++)
		io->delay_us(io->ctx, 10);

	rtl_ax_xb_dpk_kip_rfc(io, path, true);
	rtl_ax_channel_field(io, 0x802c, 0x0fff0000, 0x25);
	rtl_ax_xb_dpk_one_shot(io, path, 6);

	io->read32(io->ctx, 0x10000 | (base81 + 0x3c));
	rtl_ax_xb_dpk_kip_rfc(io, path, false);
	rtl_ax_phy_rf_write_masked(io, path, 0x000dc, 0x00300, 0);
	rtl_ax_channel_field(io, 0x8074, BIT(31), 0);
	rtl_ax_channel_field(io, 0x80d0, 0x00300000, 0);
	rtl_ax_channel_field(io, base81 + 0xdc, BIT(1), 1);
	rtl_ax_phy_rf_write_masked(io, path, 0x00000, 0xf0000, 5);
	rtl_ax_xb_dpk_kip_rfc(io, path, true);
}

static inline u16 rtl_ax_xb_dpk_dgain_read(const struct rtl_ax_io *io)
{
	rtl_ax_channel_field(io, 0x80d4, 0x003f0000, 0);
	return (io->read32(io->ctx, 0x180fc) >> 16) & 0xfff;
}

static inline s8 rtl_ax_xb_dpk_dgain_mapping(u16 dgain)
{
	if (dgain > 0xaa4)
		return 6;
	if ((u16)(dgain - 0x97d) <= 0x127)
		return 5;
	if ((u16)(dgain - 0x875) <= 0x107)
		return 4;
	if ((u16)(dgain - 0x789) <= 0xeb)
		return 3;
	if ((u16)(dgain - 0x6b7) <= 0xd1)
		return 2;
	if ((u16)(dgain - 0x5fc) <= 0xba)
		return 1;
	if ((u16)(dgain - 0x556) <= 0xa5)
		return 0;
	if ((u16)(dgain - 0x4c1) <= 0x94)
		return -1;
	if ((u16)(dgain - 0x43d) <= 0x83)
		return -2;
	if ((u16)(dgain - 0x3c7) <= 0x75)
		return -3;
	if ((u16)(dgain - 0x35e) <= 0x68)
		return -4;
	if ((u16)(dgain - 0x2ac) <= 0xb1)
		return -5;
	if ((u16)(dgain - 0x262) <= 0x49)
		return -6;
	if ((u16)(dgain - 0x220) <= 0x41)
		return -7;
	return -8;
}

static inline u8 rtl_ax_xb_dpk_gainloss_read(const struct rtl_ax_io *io)
{
	rtl_ax_channel_field(io, 0x80d4, 0x003f0000, 6);
	rtl_ax_channel_field(io, 0x80bc, BIT(14), 1);
	return (io->read32(io->ctx, 0x180fc) >> 4) & 0x0f;
}

static inline u8 rtl_ax_xb_dpk_gainloss(const struct rtl_ax_io *io,
	unsigned int path, struct rtl_ax_xb_dpk *state)
{
	u32 base81 = path ? 0x8200 : 0x8100;

	rtl_ax_xb_dpk_one_shot(io, path, 0x2c);
	rtl_ax_xb_dpk_kip_set_txagc(io, path, 0xff, false, state);
	rtl_ax_channel_field(io, base81 + 0xf0, 0x0003ffff, 0);
	rtl_ax_channel_field(io, base81 + 0xf0, 0xf0000000, 0);
	return rtl_ax_xb_dpk_gainloss_read(io);
}

static inline u8 rtl_ax_xb_dpk_pas_read(const struct rtl_ax_io *io, bool is_check)
{
	u32 val, i_val, q_val, val1, val31;

	rtl_ax_channel_field(io, 0x80d4, 0x00ff0000, 6);
	rtl_ax_channel_field(io, 0x80bc, BIT(14), 0);
	rtl_ax_channel_field(io, 0x80c0, 0x00ff0000, 8);
	if (!is_check)
		return 0;

	rtl_ax_channel_field(io, 0x80c0, 0xff000000, 0);
	val = io->read32(io->ctx, 0x180fc);
	i_val = (val >> 16) & 0xffff;
	q_val = val & 0xffff;
	if (i_val > 0x7ff)
		i_val = 0x1000 - i_val;
	if (q_val > 0x7ff)
		q_val = 0x1000 - q_val;
	val1 = i_val * i_val + q_val * q_val;

	rtl_ax_channel_field(io, 0x80c0, 0xff000000, 31);
	val = io->read32(io->ctx, 0x180fc);
	i_val = (val >> 16) & 0xffff;
	q_val = val & 0xffff;
	if (i_val > 0x7ff)
		i_val = 0x1000 - i_val;
	if (q_val > 0x7ff)
		q_val = 0x1000 - q_val;
	val31 = i_val * i_val + q_val * q_val;

	if (val1 < val31)
		return 2;
	return val1 >= 3 * val31 ? 1 : 0;
}

static inline bool rtl_ax_xb_dpk_agc(const struct rtl_ax_io *io,
	unsigned int path, u8 txagc, struct rtl_ax_xb_dpk *state)
{
	u8 agc_state = 0, step = 0, gl_idx = 0, pas, rxg = 0;
	bool go_on = false;
	u16 dgain = 0, i_dc = 0, q_dc = 0;

	while (!go_on && step <= 5) {
		switch (agc_state) {
		case 0:
			if (rtl_ax_xb_dpk_kip_set_rxagc(io, path, state->kset[path],
					&rxg, &i_dc, &q_dc))
				return true;
			state->sync_rxg[path] = rxg;
			dgain = rtl_ax_xb_dpk_dgain_read(io);
			if (step == 0)
				rtl_ax_xb_dpk_lbk_rxiqk(io, path, false);
			agc_state = 2;
			break;
		case 1: {
			u32 rf0 = 0;
			int rxbb;

			rtl_ax_xb_dpk_kip_rfc(io, path, false);
			rtl_ax_phy_rf_read(io, path, 0x00000, &rf0);
			rxbb = ((rf0 >> 5) & 0x1f) + rtl_ax_xb_dpk_dgain_mapping(dgain);
			rxbb = clamp(rxbb, 0, 31);
			rtl_ax_phy_rf_write_masked(io, path, 0x00000, 0x003e0, rxbb);
			rtl_ax_xb_dpk_kip_rfc(io, path, true);
			agc_state = ((u16)(dgain - 0x156) <= 0x62c) ? 2 : 0;
			step++;
			break;
		}
		case 2:
			gl_idx = rtl_ax_xb_dpk_gainloss(io, path, state);
			pas = rtl_ax_xb_dpk_pas_read(io, true);
			if (gl_idx == 0 && pas == 2)
				agc_state = 4;
			else if (gl_idx == 0)
				agc_state = (pas == 1) ? 3 : 4;
			else
				agc_state = (gl_idx < 4) ? 5 : 3;
			break;
		case 3:
			if (txagc <= 7) {
				go_on = true;
			} else {
				txagc = max_t(int, (int)txagc - 3, 7);
				rtl_ax_xb_dpk_kip_set_txagc(io, path, txagc, true, state);
			}
			step++;
			agc_state = 0;
			break;
		case 4:
			if (txagc > 23) {
				go_on = true;
			} else {
				txagc = min_t(int, (int)txagc + 2, 24);
				rtl_ax_xb_dpk_kip_set_txagc(io, path, txagc, true, state);
			}
			step++;
			agc_state = 0;
			break;
		case 5: {
			u32 rf0 = 0;
			u8 rxbb;

			rtl_ax_xb_dpk_kip_rfc(io, path, false);
			rtl_ax_phy_rf_read(io, path, 0x00000, &rf0);
			rxbb = min_t(u32, ((rf0 >> 5) & 0x1f) + gl_idx, 31);
			rtl_ax_phy_rf_write_masked(io, path, 0x00000, 0x003e0, rxbb);
			rtl_ax_xb_dpk_kip_rfc(io, path, true);
			go_on = true;
			break;
		}
		default:
			go_on = true;
			break;
		}
	}
	return false;
}

static inline void rtl_ax_xb_dpk_set_mdpd_para(const struct rtl_ax_io *io,
	unsigned int path, u8 kidx, u8 order)
{
	u32 base81 = path ? 0x8200 : 0x8100;

	switch (order) {
	case 0:
		rtl_ax_channel_field(io, 0x80a0, 0x00000003, 0);
		rtl_ax_channel_field(io, 0x809c, 0x00000600, 2);
		rtl_ax_channel_field(io, 0x80a0, 0x00001f00, 0);
		rtl_ax_channel_field(io, 0x8070, 0x70000000, 0);
		rtl_ax_channel_field(io, base81 + 0xbc + (kidx << 2), 0x07000000, 6);
		break;
	case 1:
		rtl_ax_channel_field(io, 0x80a0, 0x00000003, 1);
		rtl_ax_channel_field(io, 0x809c, 0x00000600, 1);
		rtl_ax_channel_field(io, 0x80a0, 0x00001f00, 0);
		rtl_ax_channel_field(io, 0x8070, 0x70000000, 0);
		rtl_ax_channel_field(io, base81 + 0xbc + (kidx << 2), 0x07000000, 2);
		break;
	case 2:
		rtl_ax_channel_field(io, 0x80a0, 0x00000003, 2);
		rtl_ax_channel_field(io, 0x809c, 0x00000600, 0);
		rtl_ax_channel_field(io, 0x80a0, 0x00001f00, 0);
		rtl_ax_channel_field(io, 0x8070, 0x70000000, 0);
		break;
	case 3:
		rtl_ax_channel_field(io, 0x80a0, 0x00000003, 3);
		rtl_ax_channel_field(io, 0x809c, 0x00000600, 3);
		rtl_ax_channel_field(io, 0x80a0, 0x00001f00, 4);
		rtl_ax_channel_field(io, 0x8070, 0x70000000, 1);
		break;
	}
}

static inline bool rtl_ax_xb_dpk_c_check(const struct rtl_ax_io *io)
{
	u32 cond_c;

	rtl_ax_channel_field(io, 0x80e8, BIT(6), 0);
	rtl_ax_channel_field(io, 0x80d8, BIT(17), 1);
	rtl_ax_channel_field(io, 0x80d8, 0x000001ff, 0x196);
	rtl_ax_channel_field(io, 0x80d4, 0x003f0000, 12);
	cond_c = io->read32(io->ctx, 0x180fc);
	rtl_ax_channel_field(io, 0x80d4, 0x003f0000, 13);
	io->read32(io->ctx, 0x180fc);
	if (cond_c & BIT(31))
		cond_c = 0x80000000U - (cond_c & 0x7fffffffU);
	rtl_ax_channel_field(io, 0x80d8, BIT(17), 0);
	/* Returns true when |cond_c| <= 0x03333333 (C condition fail flag). */
	return cond_c <= 0x03333333U;
}

static inline bool rtl_ax_xb_dpk_coef_check(const struct rtl_ax_io *io,
	unsigned int path, unsigned int bandwidth)
{
	u8 count = (bandwidth == 1) ? 20 : 12;
	u32 base81 = path ? 0x8200 : 0x8100;
	u32 basea5 = path ? 0xa9e0 : 0xa5e0;
	bool fail = false;
	u8 i;

	io->write32(io->ctx, 0x10000 | (base81 + 0xd8), 0x00010000);
	for (i = 0; i < count; i++) {
		u32 raw = io->read32(io->ctx,
			0x10000 | (basea5 + ((u32)rtl_ax_xb_dpk_coef_offsets[i] << 2)));
		u16 ci = (raw >> 16) & 0x7ff;
		u16 cq = raw & 0x7ff;

		if ((ci > 0x380 && !(ci >> 10)) || (ci <= 0x47f && (ci >> 10)) ||
		    (cq > 0x380 && !(cq >> 10)) || (cq <= 0x47f && (cq >> 10))) {
			fail = true;
			break;
		}
	}
	io->write32(io->ctx, 0x10000 | (base81 + 0xd8), 0);
	return fail;
}

static inline bool rtl_ax_xb_dpk_ldl_phase_check(const struct rtl_ax_io *io)
{
	u32 raw;
	u16 amp, phs;

	rtl_ax_channel_field(io, 0x80d4, 0x00ff0000, 6);
	rtl_ax_channel_field(io, 0x80bc, BIT(14), 0);
	rtl_ax_channel_field(io, 0x80c0, 0x00ff0000, 8);
	rtl_ax_channel_field(io, 0x80c0, 0xff000000, 0);
	amp = (io->read32(io->ctx, 0x180fc) >> 16) & 0xffff;
	raw = io->read32(io->ctx, 0x180fc) & 0xffff;
	phs = (raw > 0x7ff) ? (u16)(0x1000 - raw) : (u16)raw;

	if (amp > 0x7ff)
		return true;
	return !((s32)phs < (((s32)(amp * 3)) >> 2));
}

static inline bool rtl_ax_xb_dpk_rek_check(const struct rtl_ax_io *io,
	unsigned int path, unsigned int bandwidth, u8 rxgain, u8 rxg_ts0,
	bool c_fail, u8 *reason)
{
	u32 ov;
	int diff;

	diff = abs((int)rxgain - ((int)rxg_ts0 - 16));
	if (diff > 2) {
		*reason |= BIT(0);
		return true;
	}
	if (c_fail) {
		*reason |= BIT(1);
		return true;
	}

	rtl_ax_channel_field(io, 0x80d4, 0x003f0000, 15);
	ov = (io->read32(io->ctx, 0x180fc) >> 30) & 0x01;
	if (ov) {
		*reason |= BIT(2);
		return true;
	}
	if (rtl_ax_xb_dpk_coef_check(io, path, bandwidth)) {
		*reason |= BIT(3);
		return true;
	}
	if (rtl_ax_xb_dpk_ldl_phase_check(io)) {
		*reason |= BIT(4);
		return true;
	}
	return false;
}

static inline bool rtl_ax_xb_dpk_rek_check_40m(const struct rtl_ax_io *io,
	unsigned int path, u8 rxgain, bool c_ok)
{
	u32 val, ov;
	int diff;

	rtl_ax_channel_field(io, 0x80d4, 0x003f0000, 0);
	val = io->read32(io->ctx, 0x180fc) & 0xff;
	diff = abs(((int)val - 16) - (int)rxgain);
	if (diff > 1)
		return true;

	rtl_ax_channel_field(io, 0x80d4, 0x003f0000, 15);
	ov = (io->read32(io->ctx, 0x180fc) >> 30) & 0x01;
	if (ov)
		return true;
	return !c_ok;
}

static inline void rtl_ax_xb_dpk_get_coef_for_avg(const struct rtl_ax_io *io,
	unsigned int path, unsigned int bandwidth, s16 coef_i[20], s16 coef_q[20])
{
	u8 count = (bandwidth == 1) ? 20 : 12;
	u32 base81 = path ? 0x8200 : 0x8100;
	u32 basea5 = path ? 0xa9e0 : 0xa5e0;
	u8 i;

	io->write32(io->ctx, 0x10000 | (base81 + 0xd8), 0x00010000);
	for (i = 0; i < count; i++) {
		u32 raw = io->read32(io->ctx,
			0x10000 | (basea5 + ((u32)rtl_ax_xb_dpk_coef_offsets[i] << 2)));
		u16 vi = (raw >> 16) & 0x7ff;
		u16 vq = raw & 0x7ff;

		coef_i[i] = (vi & 0x400) ? (s16)(vi | 0xf800) : (s16)vi;
		coef_q[i] = (vq & 0x400) ? (s16)(vq | 0xf800) : (s16)vq;
	}
	io->write32(io->ctx, 0x10000 | (base81 + 0xd8), 0);
}

static inline void rtl_ax_xb_dpk_avg_coef(const struct rtl_ax_io *io,
	unsigned int path, unsigned int bandwidth, const u8 rek_cnt[2],
	const s16 ci0[20], const s16 cq0[20], const s16 ci1[20], const s16 cq1[20])
{
	u8 count = (bandwidth == 1) ? 20 : 12;
	u32 base81 = path ? 0x8200 : 0x8100;
	u32 basea5 = path ? 0xa9e0 : 0xa5e0;
	u8 i;

	io->write32(io->ctx, 0x10000 | (base81 + 0xd8), 0x00010000);
	for (i = 0; i < count; i++) {
		u32 oi, oq;

		if (rek_cnt[0] == 5 && rek_cnt[1] <= 4) {
			oi = (u16)ci1[i] & 0x7ff;
			oq = (u16)cq1[i] & 0x7ff;
		} else if (rek_cnt[1] == 5 && rek_cnt[0] <= 4) {
			oi = (u16)ci0[i] & 0x7ff;
			oq = (u16)cq0[i] & 0x7ff;
		} else {
			oi = ((u32)(ci0[i] + ci1[i]) >> 1) & 0x7ff;
			oq = ((u32)(cq0[i] + cq1[i]) >> 1) & 0x7ff;
		}
		io->write32(io->ctx,
			0x10000 | (basea5 + ((u32)rtl_ax_xb_dpk_coef_offsets[i] << 2)),
			oq | (oi << 16));
	}
	io->write32(io->ctx, 0x10000 | (base81 + 0xd8), 0);
}

static inline bool rtl_ax_xb_dpk_idl_mpa_one_shot(const struct rtl_ax_io *io,
	unsigned int path, unsigned int bandwidth, u8 kset, u8 *rxg_ts0)
{
	u32 base81 = path ? 0x8200 : 0x8100;
	bool c_ok;

	rtl_ax_xb_dpk_tpg_sel(io, bandwidth);
	rtl_ax_channel_field(io, base81 + 0xa0, BIT(7), 1);
	rtl_ax_xb_dpk_one_shot(io, path, 0x38);
	rtl_ax_xb_dpk_one_shot(io, path, 0x34);
	c_ok = rtl_ax_xb_dpk_c_check(io);
	rtl_ax_channel_field(io, 0x80d4, 0x003f0000, 0);
	*rxg_ts0 = io->read32(io->ctx, 0x180fc) & 0xff;
	rtl_ax_channel_field(io, 0x80d4, 0x003f0000, 9);
	io->read32(io->ctx, 0x180fc);
	rtl_ax_xb_dpk_one_shot(io, path, 0x35);

	if (bandwidth == 1) {
		rtl_ax_channel_field(io, 0x806c, 0x00000006, 0);
		rtl_ax_channel_field(io, 0x8094, 0xff000000, 0x9f);
		rtl_ax_channel_field(io, 0x80f4, 0x0000ff00, 0x65);
	} else {
		rtl_ax_channel_field(io, 0x806c, 0x00000006, 2);
		rtl_ax_channel_field(io, 0x8094, 0xff000000, 0x00);
		rtl_ax_channel_field(io, 0x80f4, 0x0000ff00, 0x67);
	}

	rtl_ax_xb_dpk_one_shot(io, path, 0x36);
	rtl_ax_channel_field(io, base81 + 0xcc, 0x0000003f, 0x3f);
	rtl_ax_xb_dpk_one_shot(io, path, 0x37);
	rtl_ax_channel_field(io, base81 + 0xbc + (kset << 2), 0xf0000000, 0);
	return c_ok;
}

static inline bool rtl_ax_xb_dpk_idl_mpa(const struct rtl_ax_io *io,
	unsigned int path, unsigned int bandwidth, u8 rxgain,
	struct rtl_ax_xb_dpk *state)
{
	u8 order, cnt, tries;
	s16 ci0[20], cq0[20], ci1[20], cq1[20];
	bool c_fail;

	rtl_ax_channel_field(io, 0x80a0, BIT(16), 1);
	if ((io->read32(io->ctx, 0x180ec) >> 8) & 1)
		order = 2;
	else if ((io->read32(io->ctx, 0x180ec) >> 9) & 1)
		order = 0;
	else
		order = 1;
	rtl_ax_xb_dpk_set_mdpd_para(io, path, 0, order);

	if (bandwidth == 1) {
		rtl_ax_channel_field(io, 0x809c, BIT(8), 0);
		for (tries = 0; tries < 5; tries++) {
			rtl_ax_xb_dpk_one_shot(io, path, 0x2d);
			rtl_ax_xb_dpk_one_shot(io, path, 0x33);
			rtl_ax_xb_dpk_one_shot(io, path, 0x2e);
			c_fail = rtl_ax_xb_dpk_c_check(io);
			if (!rtl_ax_xb_dpk_rek_check_40m(io, path, rxgain, !c_fail))
				break;
		}
		state->rek_cnt[path][0] = tries;
		return tries == 5;
	}

	for (cnt = 0; cnt < 2; cnt++) {
		u8 reason = 0;

		for (tries = 0; tries < 5; tries++) {
			u8 rxg_ts0 = 0;

			c_fail = rtl_ax_xb_dpk_idl_mpa_one_shot(io, path, bandwidth,
				state->kset[path], &rxg_ts0);
			state->last_ts0[path] = rxg_ts0;
			if (!rtl_ax_xb_dpk_rek_check(io, path, bandwidth, rxgain, rxg_ts0,
					c_fail, &reason))
				break;
		}
		state->rek_mask[path] |= reason;
		state->rek_cnt[path][cnt] = tries;
		if (cnt == 0)
			rtl_ax_xb_dpk_get_coef_for_avg(io, path, bandwidth, ci0, cq0);
		else {
			rtl_ax_xb_dpk_get_coef_for_avg(io, path, bandwidth, ci1, cq1);
			rtl_ax_xb_dpk_avg_coef(io, path, bandwidth, state->rek_cnt[path],
				ci0, cq0, ci1, cq1);
		}
	}

	return state->rek_cnt[path][0] == 5 && state->rek_cnt[path][1] == 5;
}

static inline void rtl_ax_xb_dpk_para_query(const struct rtl_ax_io *io,
	unsigned int path, struct rtl_ax_xb_dpk *state)
{
	u32 reg = (rtl_ax_xb_dpk_sram_regs[state->kset[path]] + (path << 8)) | 0x10000;
	u32 val = io->read32(io->ctx, reg);

	state->pwsf[path] = (val >> 10) & 0x3f;
	state->ther_init[path] = val >> 26;
}

static inline u8 rtl_ax_xb_dpk_order_convert(const struct rtl_ax_io *io)
{
	switch (io->read32(io->ctx, 0x180a0) & 0x3) {
	case 0:
		return 6;
	case 1:
		return 2;
	case 2:
		return 0;
	case 3:
		return 7;
	default:
		return 0xff;
	}
}

static inline void rtl_ax_xb_dpk_on(const struct rtl_ax_io *io,
	unsigned int path, struct rtl_ax_xb_dpk *state)
{
	u32 base81 = path ? 0x8200 : 0x8100;
	u32 gs_reg = rtl_ax_xb_dpk_sram_regs[state->kset[path]] + (path << 8);
	u8 kmap = BIT(state->kset[path]);

	rtl_ax_channel_field(io, base81 + 0xdc, BIT(16), 1);
	rtl_ax_channel_field(io, base81 + 0xdc, BIT(16), 0);
	rtl_ax_channel_field(io, base81 + 0xbc, 0x07000000,
		rtl_ax_xb_dpk_order_convert(io));
	rtl_ax_channel_field(io, base81 + 0xbc, 0xf0000000, kmap);
	rtl_ax_channel_field(io, gs_reg, 0x0000007f, 0x5b);
	state->dpk_gs[path] = io->read32(io->ctx, 0x10000 | gs_reg) & 0x7f;
	rtl_ax_channel_field(io, base81 + 0xb4, 0x07fc0000, 0x76);
}

static inline void rtl_ax_xb_dpk_onoff(const struct rtl_ax_io *io,
	unsigned int path, bool fail)
{
	if (!fail)
		return;
	rtl_ax_channel_field(io, (path ? 0x8200 : 0x8100) + 0xbc, 0xf0000000, 0);
}

static inline bool rtl_ax_xb_dpk_main(const struct rtl_ax_io *io,
	unsigned int bandwidth, unsigned int path, struct rtl_ax_xb_dpk *state)
{
	bool fail;

	rtl_ax_xb_dpk_kip_rfc(io, path, false);
	rtl_ax_phy_rf_write_masked(io, path, 0x00005, 0x00001, 0);
	rtl_ax_phy_rf_write_masked(io, path, 0x10005, 0xfffff, 0x3ffd);
	rtl_ax_xb_dpk_rf_setting(io, path);
	rtl_ax_xb_dpk_kip_pwr_clk(io, true);
	rtl_ax_xb_dpk_kip_preset(io, path, 0);
	rtl_ax_xb_dpk_txpwr_force(io, path, true);
	rtl_ax_xb_dpk_kip_set_txagc(io, path, 0x10, true, state);
	rtl_ax_xb_dpk_tpg_sel(io, bandwidth);

	fail = rtl_ax_xb_dpk_agc(io, path, 0x10, state);
	state->agc_fail[path] = fail;
	if (!fail) {
		fail = rtl_ax_xb_dpk_idl_mpa(io, path, bandwidth, state->sync_rxg[path], state);
		rtl_ax_xb_dpk_para_query(io, path, state);
		if (!fail)
			rtl_ax_xb_dpk_on(io, path, state);
	}

	rtl_ax_xb_dpk_kip_rfc(io, path, false);
	rtl_ax_phy_rf_write_masked(io, path, 0x00000, 0xf0000, 1);
	return fail;
}

static inline int rtl_ax_xb_dpk_start(const struct rtl_ax_io *io,
	unsigned int center, unsigned int bandwidth, struct rtl_ax_xb_dpk *state)
{
	unsigned int path, i;
	int ret = 0, step_ret;
	bool fail;

	memset(state, 0, sizeof(*state));
	state->channel = center;
	state->bandwidth = bandwidth;

	for (path = 0; path < 2; path++) {
		for (i = 0; i < ARRAY_SIZE(rtl_ax_xb_dpk_kip_bkup_regs); i++)
			state->kip_saved[path][i] = io->read32(io->ctx,
				(rtl_ax_xb_dpk_kip_bkup_regs[i] + path * 0x100) | 0x10000);
		for (i = 0; i < ARRAY_SIZE(rtl_ax_xb_dpk_rf_bkup_regs); i++) {
			ret = rtl_ax_phy_rf_read(io, path, rtl_ax_xb_dpk_rf_bkup_regs[i],
				&state->rf_saved[path][i]);
			if (ret)
				return ret;
		}
		rtl_ax_xb_dpk_tssi_pause(io, path, true);
	}

	for (path = 0; path < 2; path++) {
		rtl_ax_xb_dpk_rxagc(io, path, false);
		rtl_ax_phy_rf_write_masked(io, path, 0x10005, 0x00001, 0);
		rtl_ax_xb_dpk_bb_afe_setting(io, path);
		fail = rtl_ax_xb_dpk_main(io, bandwidth, path, state);
		rtl_ax_xb_dpk_onoff(io, path, fail);
		state->cal_ok[path] = !fail;
	}

	for (path = 0; path < 2; path++) {
		rtl_ax_xb_dpk_kip_restore(io, path);
		for (i = 0; i < ARRAY_SIZE(rtl_ax_xb_dpk_kip_bkup_regs); i++) {
			u32 address = (rtl_ax_xb_dpk_kip_bkup_regs[i] + path * 0x100) | 0x10000;

			io->write32(io->ctx, address, state->kip_saved[path][i]);
			state->kip_restored[path][i] = io->read32(io->ctx, address);
		}
		for (i = 0; i < ARRAY_SIZE(rtl_ax_xb_dpk_rf_bkup_regs); i++) {
			step_ret = rtl_ax_phy_rf_write_masked(io, path,
				rtl_ax_xb_dpk_rf_bkup_regs[i], 0xfffff, state->rf_saved[path][i]);
			if (!ret)
				ret = step_ret;
			step_ret = rtl_ax_phy_rf_read(io, path,
				rtl_ax_xb_dpk_rf_bkup_regs[i], &state->rf_restored[path][i]);
			if (!ret)
				ret = step_ret;
		}
		rtl_ax_xb_dpk_bb_afe_restore(io, path);
		rtl_ax_xb_dpk_rxagc(io, path, true);
		rtl_ax_xb_dpk_tssi_pause(io, path, false);
		state->reg_81bc[path] = io->read32(io->ctx, 0x10000 | (path ? 0x82bc : 0x81bc));
	}

	rtl_ax_xb_dpk_kip_pwr_clk(io, false);
	state->ready = !ret && (state->cal_ok[0] || state->cal_ok[1]);
	return ret;
}

static inline void rtl_ax_xb_dpk_track(const struct rtl_ax_io *io,
	struct rtl_ax_xb_dpk *state)
{
	unsigned int path;

	if (!state->ready)
		return;

	for (path = 0; path < 2; path++) {
		u32 base81 = path ? 0x8200 : 0x8100;
		u8 cur_therm, tssi_stat;
		s8 delta;

		if (!state->cal_ok[path])
			continue;

		tssi_stat = io->read32(io->ctx, path ? 0x17c60 : 0x15c60) & 0x3f;
		rtl_ax_channel_field(io, base81 + 0xd4, 0x003f0000, 0x0f);
		cur_therm = io->read32(io->ctx, 0x10000 | (base81 + 0xfc)) & 0x3f;
		delta = (s8)((s8)(cur_therm - state->ther_init[path]) / 2);
		state->cur_therm[path] = cur_therm;
		state->therm_delta[path] = delta;

		if (tssi_stat && !((io->read32(io->ctx, 0x180f0) >> 29) & 1))
			rtl_ax_channel_field(io, base81 + 0xb4, 0x07fc0000, 0x76 - delta);
	}
}

#endif
