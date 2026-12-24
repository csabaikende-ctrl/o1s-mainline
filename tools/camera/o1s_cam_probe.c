// SPDX-License-Identifier: GPL-2.0
/*
 * One-shot bring-up probe for the Galaxy S21 (o1s) front camera, S5K3J1.
 *
 * apply=0 (default): read-only. Dumps the camera PMIC (S2MPB02) supply
 *   registers, the CIS_CLK1 clock registers and the camera pin states.
 * apply=1: runs the stock power-on sequence (supplies, reset, 26 MHz MCLK),
 *   reads the sensor model ID over a bit-banged I2C on gpm2-0/1 (the pins
 *   of stock hsi2c_40), then restores every register and pin it touched.
 *
 * Values come from the stock o1s r21 device tree (is_sensor_3j1 power_seq)
 * and Samsung's S2MPB02 regulator / Exynos 2100 CMU tables.
 */
#include <linux/delay.h>
#include <linux/gpio/consumer.h>
#include <linux/gpio/driver.h>
#include <linux/gpio/machine.h>
#include <linux/i2c.h>
#include <linux/io.h>
#include <linux/module.h>
#include <linux/of.h>

static bool apply;
module_param(apply, bool, 0444);
MODULE_PARM_DESC(apply, "power the sensor and read its ID (default: read-only dump)");

#define PMIC_ADDR	0x59
#define SENSOR_ADDR	0x10

#define CMU_TOP_BASE	0x1a330000
#define CMU_TOP_SIZE	0x4000
#define CIS1_MUX	0x101c	/* bit0: 0 = OSCCLK (26 MHz), 1 = PLL_SHARED2_D2 */
#define CIS1_DIV	0x1818	/* bits4:0 divratio */
#define CIS1_GATE	0x2020	/* bit20 manual, bit21 cg_val */
#define CIS1_QCH	0x3008	/* bit0 enable, bit1 clock_req */

#define PERIC1_BASE	0x10730000
#define GPG1_CON	0x0e0	/* MCLK1 is gpg1-1, function 2 = clock out */

struct pmic_step {
	u8 reg;
	u8 val;
	const char *name;
};

/* Stock order: BUCK2 (shared), VDDAF, VDDA, VDDIO, VDDD. */
static const struct pmic_step pmic_on[] = {
	{ 0x0e, 0x90, "BUCK2 vsel 1.300 V" },	/* 400 mV + 144 * 6.25 mV */
	{ 0x0d, 0xc0, "BUCK2 enable" },		/* OR-ed into B2CTRL1 */
	{ 0x2d, 0xd8, "LDO16 VDDAF_2.8V_VT" },	/* en | (2.80 - 0.6) / 25 mV */
	{ 0x2c, 0xde, "LDO15 VDDA_2.95V_VT" },	/* en | (2.95 - 0.6) / 25 mV */
	{ 0x26, 0xb0, "LDO9 VDDIO_1.8V_VT" },	/* en | (1.80 - 0.6) / 25 mV */
	{ 0x22, 0xa4, "LDO5 VDDD_1.05V_VT" },	/* en | (1.05 - 0.6) / 12.5 mV */
};

static struct i2c_adapter *pmic_bus;
static struct gpio_desc *scl, *sda, *rst;

static int pmic_rd(u8 reg)
{
	union i2c_smbus_data d;
	int ret = i2c_smbus_xfer(pmic_bus, PMIC_ADDR, 0, I2C_SMBUS_READ, reg,
				 I2C_SMBUS_BYTE_DATA, &d);
	return ret < 0 ? ret : d.byte;
}

static int pmic_wr(u8 reg, u8 val)
{
	union i2c_smbus_data d = { .byte = val };

	return i2c_smbus_xfer(pmic_bus, PMIC_ADDR, 0, I2C_SMBUS_WRITE, reg,
			      I2C_SMBUS_BYTE_DATA, &d);
}

/* --- minimal open-drain bit-bang I2C, ~100 kHz --- */
#define T()	udelay(5)
static void line(struct gpio_desc *d, int hi)
{
	if (hi)
		gpiod_direction_input(d);
	else
		gpiod_direction_output_raw(d, 0);
}

static void scl_hi(void)
{
	int i;

	line(scl, 1);
	for (i = 0; i < 1000 && !gpiod_get_raw_value(scl); i++)
		udelay(1);	/* clock stretching */
}

static void bb_start(void)
{
	line(sda, 1); scl_hi(); T();
	line(sda, 0); T();
	line(scl, 0); T();
}

static void bb_stop(void)
{
	line(sda, 0); T();
	scl_hi(); T();
	line(sda, 1); T();
}

static bool bb_write(u8 b)
{
	int i;
	bool ack;

	for (i = 7; i >= 0; i--) {
		line(sda, (b >> i) & 1); T();
		scl_hi(); T();
		line(scl, 0);
	}
	line(sda, 1); T();
	scl_hi(); T();
	ack = !gpiod_get_raw_value(sda);
	line(scl, 0); T();
	return ack;
}

static u8 bb_read(bool ack)
{
	u8 b = 0;
	int i;

	line(sda, 1);
	for (i = 0; i < 8; i++) {
		T(); scl_hi(); T();
		b = (b << 1) | !!gpiod_get_raw_value(sda);
		line(scl, 0);
	}
	line(sda, ack ? 0 : 1); T();
	scl_hi(); T();
	line(scl, 0); line(sda, 1); T();
	return b;
}

static bool bb_probe(u8 addr)
{
	bool ack;

	bb_start();
	ack = bb_write(addr << 1);
	bb_stop();
	return ack;
}

static int bb_read16(u8 addr, u16 reg, u16 *val)
{
	u8 hi, lo;

	bb_start();
	if (!bb_write(addr << 1) || !bb_write(reg >> 8) || !bb_write(reg & 0xff)) {
		bb_stop();
		return -ENXIO;
	}
	bb_start();
	if (!bb_write((addr << 1) | 1)) {
		bb_stop();
		return -ENXIO;
	}
	hi = bb_read(true);
	lo = bb_read(false);
	bb_stop();
	*val = (hi << 8) | lo;
	return 0;
}

static struct gpio_desc *own_gpio(const char *bank, unsigned int pin,
				  const char *label)
{
	struct gpio_device *gdev = gpio_device_find_by_label(bank);
	struct gpio_desc *d;

	if (!gdev)
		return ERR_PTR(-ENODEV);
	d = gpiochip_request_own_desc(gpio_device_get_chip(gdev), pin, label,
				      GPIO_ACTIVE_HIGH, GPIOD_ASIS);
	gpio_device_put(gdev);
	return d;
}

static void free_gpio(struct gpio_desc *d)
{
	if (!IS_ERR_OR_NULL(d))
		gpiochip_free_own_desc(d);
}

static int __init cam_probe_init(void)
{
	struct device_node *np, *bus_np;
	void __iomem *cmu = NULL, *peric1 = NULL;
	int saved[ARRAY_SIZE(pmic_on)];
	u32 s_mux, s_div, s_gate, s_qch, s_con;
	int rst_was_input = 1;
	int i, ret = 0, v;
	u16 id = 0;

	np = of_find_compatible_node(NULL, NULL, "t2s,s2mpb02-torch");
	if (!np)
		return -ENODEV;
	bus_np = of_get_parent(np);
	of_node_put(np);
	pmic_bus = of_find_i2c_adapter_by_node(bus_np);
	of_node_put(bus_np);
	if (!pmic_bus)
		return -EPROBE_DEFER;

	cmu = ioremap(CMU_TOP_BASE, CMU_TOP_SIZE);
	peric1 = ioremap(PERIC1_BASE, 0x1000);
	if (!cmu || !peric1) {
		ret = -ENOMEM;
		goto out;
	}

	/* ---- read-only dump ---- */
	v = pmic_rd(0x00);
	if (v < 0) {
		pr_err("o1s-cam: S2MPB02 not answering (%d), stopping\n", v);
		ret = v;
		goto out;
	}
	pr_info("o1s-cam: S2MPB02 id 0x%02x\n", v);
	for (i = 0; i < ARRAY_SIZE(pmic_on); i++) {
		saved[i] = pmic_rd(pmic_on[i].reg);
		if (saved[i] < 0) {
			ret = saved[i];
			goto out;
		}
		pr_info("o1s-cam: pmic 0x%02x = 0x%02x  (%s)\n",
			pmic_on[i].reg, saved[i], pmic_on[i].name);
	}
	s_mux = readl(cmu + CIS1_MUX);
	s_div = readl(cmu + CIS1_DIV);
	s_gate = readl(cmu + CIS1_GATE);
	s_qch = readl(cmu + CIS1_QCH);
	s_con = readl(peric1 + GPG1_CON);
	pr_info("o1s-cam: CIS_CLK1 mux 0x%08x div 0x%08x gate 0x%08x qch 0x%08x\n",
		s_mux, s_div, s_gate, s_qch);
	pr_info("o1s-cam: gpg1 con 0x%08x (pin1 func %u)\n", s_con, (s_con >> 4) & 0xf);

	scl = own_gpio("gpm2", 0, "o1s-cam-scl");
	sda = own_gpio("gpm2", 1, "o1s-cam-sda");
	rst = own_gpio("gpp13", 0, "o1s-cam-rst");
	if (IS_ERR(scl) || IS_ERR(sda) || IS_ERR(rst)) {
		pr_err("o1s-cam: cannot claim gpm2-0/1 or gpp13-0\n");
		ret = -EBUSY;
		goto out;
	}
	rst_was_input = gpiod_get_direction(rst);
	pr_info("o1s-cam: rst gpp13-0 %s %d, scl %d, sda %d\n",
		rst_was_input ? "in" : "out", gpiod_get_raw_value(rst),
		gpiod_get_raw_value(scl), gpiod_get_raw_value(sda));

	if (!apply) {
		pr_info("o1s-cam: read-only run done\n");
		goto out;
	}

	/* ---- power on (stock scenario_normal_on) ---- */
	gpiod_direction_output_raw(rst, 0);
	for (i = 0; i < ARRAY_SIZE(pmic_on); i++) {
		u8 val = pmic_on[i].val;

		if (pmic_on[i].reg == 0x0d)
			val |= saved[i];
		ret = pmic_wr(pmic_on[i].reg, val);
		if (ret < 0) {
			pr_err("o1s-cam: write %s failed (%d)\n", pmic_on[i].name, ret);
			goto power_off;
		}
	}
	usleep_range(1000, 1500);		/* after VDDD: 1000 us */
	line(scl, 1);
	line(sda, 1);
	udelay(10);				/* on_i2c: 10 us */
	pr_info("o1s-cam: supplies on, scl %d sda %d (1 = pulled up)\n",
		gpiod_get_raw_value(scl), gpiod_get_raw_value(sda));
	gpiod_direction_output_raw(rst, 1);	/* rst_high */

	writel(s_con & ~0xf0u, peric1 + GPG1_CON);	/* MCLK pin: clock out */
	writel((s_con & ~0xf0u) | 0x20, peric1 + GPG1_CON);
	writel(s_mux & ~1u, cmu + CIS1_MUX);		/* OSCCLK */
	writel(s_div & ~0x1fu, cmu + CIS1_DIV);		/* /1 -> 26 MHz */
	writel((s_qch & ~1u) | 2u, cmu + CIS1_QCH);
	writel(s_gate | BIT(20) | BIT(21), cmu + CIS1_GATE);
	usleep_range(9000, 10000);		/* MCLK: 9000 us */

	pr_info("o1s-cam: ACK at 0x%02x: %s\n", SENSOR_ADDR,
		bb_probe(SENSOR_ADDR) ? "yes" : "no");
	ret = bb_read16(SENSOR_ADDR, 0x0000, &id);
	if (ret)
		pr_info("o1s-cam: model id read failed (%d)\n", ret);
	else
		pr_info("o1s-cam: model id 0x%04x\n", id);
	ret = 0;

power_off:
	/* ---- restore (stock scenario_normal_off order) ---- */
	writel(s_gate, cmu + CIS1_GATE);
	writel(s_qch, cmu + CIS1_QCH);
	writel(s_div, cmu + CIS1_DIV);
	writel(s_mux, cmu + CIS1_MUX);
	writel(s_con, peric1 + GPG1_CON);
	gpiod_direction_output_raw(rst, 0);
	line(scl, 1);
	line(sda, 1);
	for (i = ARRAY_SIZE(pmic_on) - 1; i >= 0; i--)
		pmic_wr(pmic_on[i].reg, saved[i]);
	if (rst_was_input)
		gpiod_direction_input(rst);
	pr_info("o1s-cam: everything restored\n");

out:
	free_gpio(scl);
	free_gpio(sda);
	free_gpio(rst);
	if (cmu)
		iounmap(cmu);
	if (peric1)
		iounmap(peric1);
	put_device(&pmic_bus->dev);
	return ret;
}

static void __exit cam_probe_exit(void)
{
}

module_init(cam_probe_init);
module_exit(cam_probe_exit);
MODULE_DESCRIPTION("Galaxy S21 front camera bring-up probe");
MODULE_LICENSE("GPL");
