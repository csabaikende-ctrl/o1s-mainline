// SPDX-License-Identifier: GPL-2.0-only
/*
 * Samsung Shannon modem (CP) of the Exynos 2100 (Galaxy S21, o1s), shared
 * memory interface.
 *
 * Ported from the Exynos 8895 (Galaxy S8+) driver by proshiv85-byte
 * (github.com/proshiv85-byte/exynos8895-mainline, GPL-2.0). The S21
 * hardware layer (PMU power sequence, mailbox interrupt groups, control
 * messages in shared memory, two carve-outs, channel table, secure boot
 * parameters) follows Samsung's cpif + cal-if drivers in the S21 kernel.
 *
 * The CP runs from a carve-out of the AP's DRAM. Linux loads the firmware
 * into it (from user space, through the "umts_boot0" ioctls that Samsung's
 * cbd uses), asks the secure monitor to verify and start it, and then talks
 * to it through "SBD" ring buffers in the IPC part of the carve-out and an
 * interrupt/mailbox block (MCU_IPC).
 *
 * The user space interface (device names, the S8+ driver's boot ioctls,
 * framing) is the one of the S8+ driver, so its shannond can drive it.
 *
 * Safety: probing reads the PMU CP registers and only clears and unmasks
 * the AP side of the mailbox; it makes no secure monitor call and does not
 * power the CP. The CP is powered, loaded and started only through the
 * umts_boot0 ioctls. No partition is touched.
 */

#include <linux/arm-smccc.h>
#include <linux/bitfield.h>
#include <linux/completion.h>
#include <linux/debugfs.h>
#include <linux/delay.h>
#include <linux/gpio/consumer.h>
#include <linux/if_arp.h>
#include <linux/interrupt.h>
#include <linux/io.h>
#include <linux/kfifo.h>
#include <linux/mfd/syscon.h>
#include <linux/miscdevice.h>
#include <linux/module.h>
#include <linux/netdevice.h>
#include <linux/of.h>
#include <linux/of_reserved_mem.h>
#include <linux/platform_device.h>
#include <linux/poll.h>
#include <linux/seq_file.h>
#include <linux/regmap.h>
#include <linux/skbuff.h>
#include <linux/slab.h>
#include <linux/uaccess.h>
#include <linux/unaligned.h>
#include <linux/wwan.h>

/* MCU_IPC (mailbox) registers */
#define MCU_IPC_MCUCTLR		0x00
#define MCU_IPC_INTGR0		0x08
#define MCU_IPC_INTCR0		0x0c
#define MCU_IPC_INTMR0		0x10
#define MCU_IPC_INTSR0		0x14
#define MCU_IPC_INTGR1		0x1c
#define MCU_IPC_INTCR1		0x20
/*
 * Control messages (mif DT "DRAM_V2"): words in the IPC region at
 * CMSG_OFFSET, in the order ap2cp_msg, cp2ap_msg, ap2cp_united_status,
 * cp2ap_united_status, ap2cp_llc_status, cp2ap_llc_status.
 */
#define CMSG_OFFSET		0xc0
#define CMSG_NUM		6
/* offset table the CP reads (offset_*_offset in the vendor DT) */
#define OFS_CMSG_OFFSET		0x60
#define OFS_SRINFO_OFFSET	0x64
#define OFS_CLK_TABLE_OFFSET	0x68
#define OFS_BUFF_DESC_OFFSET	0x6c
#define OFS_CAPABILITY_OFFSET	0x70
#define CAPABILITY_OFFSET	0xa0
#define CLK_TABLE_OFFSET	0x200
#define BUFF_DESC_OFFSET	0x800

/* control message slots (word index from CMSG_OFFSET) */
#define MBX_AP2CP_MSG		0
#define MBX_CP2AP_MSG		1
#define MBX_AP2CP_STATUS	2
#define MBX_CP2AP_STATUS	3

/* AP to CP interrupts */
#define INT_AP2CP_MSG		0
#define INT_AP2CP_WAKEUP	1

/* CP to AP interrupts */
#define IRQ_CP2AP_MSG		0
#define IRQ_CP2AP_STATUS	2
#define IRQ_CP2AP_ACTIVE	3
#define IRQ_CP2AP_WAKELOCK	8
#define IRQ_CP2AP_RAT_MODE	9
#define CP2AP_IRQS (BIT(IRQ_CP2AP_MSG) | BIT(IRQ_CP2AP_STATUS) |	\
		    BIT(IRQ_CP2AP_ACTIVE) | BIT(IRQ_CP2AP_WAKELOCK) |	\
		    BIT(IRQ_CP2AP_RAT_MODE))

/* fields of MBX_AP2CP_STATUS */
#define AP_STATUS		GENMASK(4, 1)
#define AP_PDA_ACTIVE		BIT(5)
#define AP_SYS_REV		GENMASK(13, 6)
#define AP_DS_DET		GENMASK(15, 14)
#define AP_UART_NOTI		BIT(16)
#define AP_EXT_BACKTRACE	BIT(17)
#define AP_CRASH_TYPE		GENMASK(26, 23)
#define AP_LCD_STATUS		BIT(27)

/* fields of MBX_CP2AP_STATUS */
#define CP_STATUS		GENMASK(4, 1)
#define CP_LTE_ACTIVE		BIT(5)
#define CP_WAKELOCK		BIT(6)
#define CP_RAT_MODE		GENMASK(31, 26)

/* the interrupt message word */
#define MASK_INT_VALID		0x0080
#define MASK_CMD_VALID		0x0040
#define MASK_CMD_FIELD		0x003f
#define MASK_SEND_DATA		0x0001

#define CMD_INIT_START		0x01
#define CMD_INIT_END		0x02
#define CMD_REQ_TIME_SYNC	0x05
#define CMD_KERNEL_PANIC	0x06
#define CMD_CRASH_RESET		0x07
#define CMD_PHONE_START		0x08
#define CMD_CRASH_EXIT		0x09
#define CMD_CP_DEEP_SLEEP	0x0a
#define CMD_NV_REBUILDING	0x0b
#define CMD_PIF_INIT_DONE	0x0d

/*
 * PMU (0x15860000), CP part. Sequences from Samsung's
 * cal-if/exynos2100/pmucal_cp_exynos2100.h. CP_CTRL_NS/S are only
 * reached through the secure monitor (see cp_ctrl_*).
 */
#define PMU_VGPIO_TX_MONITOR		0x0a10
#define PMU_CP_CONFIGURATION		0x3900
#define PMU_CP_STATUS			0x3904
#define PMU_CP_CTRL_NS			0x3910
#define PMU_CP_CTRL_S			0x3914
#define PMU_CP_OUT			0x3920
#define PMU_CP_IN			0x3924
#define PMU_CP_INT_EN			0x3944
#define PMU_SYSTEM_OUT			0x3c20

#define CP_CONFIGURATION_PWR		BIT(0)
#define CP_STATUS_PWR			BIT(0)
#define VGPIO_TX_MONITOR_BIT		BIT(29)
#define CP_OUT_PWRRCVR			BIT(22)
#define CP_OUT_DUMP_PC_NO_PG		BIT(16)
#define CP_IN_READY			BIT(4)
#define CP_INT_EN_BIT			BIT(3)
#define SYSTEM_OUT_CP			BIT(9)
/* CP_CTRL_NS */
#define CP_CTRL_NS_BIT4			BIT(4)
#define CP_CTRL_NS_BIT5			BIT(5)
/* CP_CTRL_S */
#define CP_START			BIT(3)
#define CP_SEQ_DELAY_US			280

/* the CP control registers are secure: the monitor reads/writes them */
#define SMC_CP			0x82000700
#define SMC_CP_READ_CTRL	3
#define SMC_CP_WRITE_CTRL	4
#define SMC_SSS_CLK		0x82001011
#define CP_CTRL_S_SEL		0
#define CP_CTRL_NS_SEL		1

/*
 * Carve-outs (vendor DT cp_shmem): memory-region 0 = cp_rmem (CP 0xd000000
 * + VSS 0x800000, where the images are loaded), memory-region 1 =
 * cp_rmem1 (IPC 8 MiB, then PKTPROC 16 MiB, PKTPROC_UL, L2B, BTL).
 */
#define SHM_BOOT_SIZE		0xd800000
#define SHM_VSS_SIZE		0x800000
#define SHM_IPC_SIZE		0x800000
#define SHM_PKTPROC_OFFSET	0x800000
#define SHM_PKTPROC_SIZE	0x1000000

/* secure monitor CP boot modes (vendor modem_prj.h) */
#define CP_BOOT_MODE_NORMAL	0
#define CP_BOOT_MODE_DUMP	1
#define CP_BOOT_RE_INIT		2
#define CP_BOOT_MODE_MANUAL	7
#define CP_BOOT_EXT_BAAW	11
#define CP_BOOT_MODE_VSS	12	/* stock cbd checks VSS on its own */
#define MODE_CP_CHECK_CONTINUE	8
#define CP_CHECK_SIGN_NOT_FINISH 0x100
#define CP_SIGN_MAX_TRY		0x1000

/* the IPC region: legacy map and SBD */
#define LEG_MAGIC		0x00
#define LEG_ACCESS		0x04
#define LEG_FMT_TX_HEAD		0x10
#define LEG_RAW_TX_HEAD		0x20
#define LEG_RAW_TX_TAIL		0x24
#define LEG_RAW_RX_HEAD		0x28
#define LEG_RAW_RX_TAIL		0x2c
#define LEG_RAW_TX_BUFF		12288
#define LEG_RAW_TX_SIZE		2084864
#define LEG_RAW_RX_BUFF		(LEG_RAW_TX_BUFF + LEG_RAW_TX_SIZE)
#define LEG_RAW_RX_SIZE		2097152
#define MEM_IPC_MAGIC		0xaa
#define MEM_BOOT_MAGIC		0x424f4f54

#define SBD_DESC_RGN_OFFSET	SZ_2K
#define SBD_DESC_RGN_SIZE	(SZ_64K - SZ_2K)
#define SBD_BUFF_RGN_OFFSET	SZ_64K
#define SBD_MAX_CHANNELS	32
#define SHM_SRINFO_OFFSET	0xf800
#define SHM_SRINFO_SBD_OFFSET	0xf800
#define SHM_SRINFO_SIZE		0x800
#define SHM_BOOTLOG_BASE	0xc00
#define SHM_BOOTLOG_SIZE	0x1ff


/* SIPC5 link layer header */
#define SIPC5_START_MASK	0xf8
#define SIPC5_PADDING_EXIST	0x04
#define SIPC5_EXT_FIELD_EXIST	0x02
#define SIPC5_EXT_FIELD_MASK	0x03
#define SIPC5_MULTI_FRAME_CFG	0x03
#define SIPC5_MIN_HDR		4
#define SIPC5_HDR_CTL		5
#define SIPC5_HDR_EXT		6

#define SIPC_CH_PDP_0		10
#define SIPC_CH_PDP_14		24
#define QOS_HIPRIO		10
#define QOS_NORMAL		11

/* user space ABI of the vendor driver */
#define IOCTL_MODEM_ON			_IO('o', 0x19)
#define IOCTL_MODEM_OFF			_IO('o', 0x20)
#define IOCTL_MODEM_RESET		_IO('o', 0x21)
#define IOCTL_MODEM_BOOT_ON		_IO('o', 0x22)
#define IOCTL_MODEM_BOOT_OFF		_IO('o', 0x23)
#define IOCTL_MODEM_BOOT_DONE		_IO('o', 0x24)
#define IOCTL_MODEM_STATUS		_IO('o', 0x27)
#define IOCTL_MODEM_DL_START		_IO('o', 0x28)
#define IOCTL_MODEM_FW_UPDATE		_IO('o', 0x29)
#define IOCTL_MODEM_DUMP_START		_IO('o', 0x32)
#define IOCTL_MODEM_FORCE_CRASH_EXIT	_IO('o', 0x34)
#define IOCTL_MODEM_XMIT_BOOT		_IO('o', 0x40)
#define IOCTL_MODEM_GET_SHMEM_SRINFO	_IO('o', 0x45)
#define IOCTL_MODEM_SET_SHMEM_SRINFO	_IO('o', 0x46)
#define IOCTL_MODEM_GET_CP_BOOTLOG	_IO('o', 0x47)
#define IOCTL_MODEM_CLR_CP_BOOTLOG	_IO('o', 0x48)
#define IOCTL_SECURITY_REQ		_IO('o', 0x53)
#define IOCTL_MODEM_CRASH_REASON	_IO('o', 0x55)
#define IOCTL_MODEM_AIRPLANE_MODE	_IO('o', 0x56)

struct modem_firmware {
	u64 binary;
	u32 size;
	u32 m_offset;
	u32 b_offset;
	u32 mode;
	u32 len;
} __packed;

struct modem_sec_req {
	u32 mode;
	u32 size_boot;
	u32 size_main;
	u32 dummy;
} __packed;

enum modem_state {
	STATE_OFFLINE,
	STATE_CRASH_RESET,
	STATE_CRASH_EXIT,
	STATE_BOOTING,
	STATE_ONLINE,
	STATE_NV_REBUILDING,
	STATE_LOADER_DONE,
	STATE_SIM_ATTACH,
	STATE_SIM_DETACH,
	STATE_CRASH_WATCHDOG,
};

enum shn_format { SHN_FMT, SHN_RAW, SHN_RFS, SHN_MULTI_RAW, SHN_BOOT, SHN_DUMP };
enum shn_io { SHN_IO_MISC, SHN_IO_NET, SHN_IO_NONE };

struct shn_iod_desc {
	const char *name;
	u8 ch;
	u8 format;
	u8 io;
	bool lnk_hdr;
	bool wwan_at;		/* also a WWAN AT port, for ModemManager */
	u16 ul_num, ul_size, dl_num, dl_size;
};

#define IOD(n, c, f, i, h, un, us, dn, ds) \
	{ .name = n, .ch = c, .format = f, .io = i, .lnk_hdr = h, \
	  .ul_num = un, .ul_size = us, .dl_num = dn, .dl_size = ds }

/*
 * The "iodevs" of the S21 vendor DT (o1s_eur_openx), in the same order (it
 * sets the link IDs). smd4 and umts_ciq0 are Korea/US-only option-region
 * channels the vendor driver skips on this model, so they are left out.
 * Downlink packet data uses pktproc on the S21 (not implemented yet); the
 * multipdp rings are ordinary SBD rings here, as in the vendor DT.
 */
static const struct shn_iod_desc shn_iods[] = {
	IOD("umts_cass", 35, SHN_RAW, SHN_IO_MISC, true, 16, 2048, 16, 2048),
	IOD("umts_ipc0", 235, SHN_FMT, SHN_IO_MISC, true, 16, 4096, 32, 4096),
	IOD("umts_ipc1", 236, SHN_FMT, SHN_IO_MISC, true, 16, 4096, 32, 4096),
	IOD("umts_rfs0", 245, SHN_RFS, SHN_IO_MISC, true, 16, 2048, 512, 2048),
	IOD("umts_csd", 1, SHN_RAW, SHN_IO_MISC, true, 32, 2048, 64, 2048),
	IOD("umts_router", 25, SHN_RAW, SHN_IO_MISC, true, 16, 2048, 16, 2048),
	IOD("umts_dm0", 28, SHN_RAW, SHN_IO_MISC, true, 16, 2048, 128, 2048),
	IOD("ipc_loopback0", 244, SHN_FMT, SHN_IO_MISC, true, 16, 2048, 32, 2048),
	IOD("rmnet0", 10, SHN_RAW, SHN_IO_NET, false, 0, 2048, 0, 2048),
	IOD("rmnet1", 11, SHN_RAW, SHN_IO_NET, false, 0, 2048, 0, 2048),
	IOD("rmnet2", 12, SHN_RAW, SHN_IO_NET, false, 0, 2048, 0, 2048),
	IOD("rmnet3", 13, SHN_RAW, SHN_IO_NET, false, 0, 2048, 0, 2048),
	IOD("rmnet4", 14, SHN_RAW, SHN_IO_NET, false, 0, 2048, 0, 2048),
	IOD("rmnet5", 15, SHN_RAW, SHN_IO_NET, false, 0, 2048, 0, 2048),
	IOD("rmnet6", 16, SHN_RAW, SHN_IO_NET, false, 0, 2048, 0, 2048),
	IOD("rmnet7", 17, SHN_RAW, SHN_IO_NET, false, 0, 2048, 0, 2048),
	IOD("multipdp_hiprio", 0, SHN_MULTI_RAW, SHN_IO_NONE, false,
	    256, 2048, 1024, 2048),
	IOD("multipdp", 0, SHN_MULTI_RAW, SHN_IO_NONE, false,
	    512, 2048, 1024, 2048),
	IOD("umts_boot0", 215, SHN_BOOT, SHN_IO_MISC, true, 0, 0, 0, 0),
	IOD("umts_ramdump0", 225, SHN_DUMP, SHN_IO_MISC, true, 0, 0, 0, 0),
};

struct shannon;

struct shn_iod {
	const struct shn_iod_desc *desc;
	struct shannon *shn;
	struct miscdevice misc;
	struct net_device *ndev;
	struct wwan_port *wwan;
	bool wwan_on;		/* the WWAN port is open: it gets the RX */
	struct sk_buff_head rxq;
	struct sk_buff_head multi_q[128];
	wait_queue_head_t wq;
	atomic_t opened;
	u8 info_id;
};

/* in shared memory, little endian */
struct sbd_rb_desc {
	__le16 ch;
	__le16 reserved;
	__le16 direction;
	__le16 signaling;
	__le32 sig_mask;
	__le16 length;
	__le16 id;
	__le16 buff_size;
	__le16 payload_offset;
} __packed;

struct sbd_rb_channel {
	__le32 ul_rbd_offset;
	__le32 ul_sbdv_offset;
	__le32 dl_rbd_offset;
	__le32 dl_sbdv_offset;
} __packed;

struct sbd_global_desc {
	__le32 version;
	__le32 num_channels;
	__le32 rbps_offset;
	struct sbd_rb_channel rb_ch[SBD_MAX_CHANNELS];
	struct sbd_rb_desc rb_desc[SBD_MAX_CHANNELS][2];
} __packed;

enum { UL, DL };

struct shn_rb {
	u16 id, ch, dir, len, buff_size;
	bool lnk_hdr;
	u8 *buff_rgn;
	__le16 *rp, *wp;
	__le32 *addr_v, *size_v;
	struct sk_buff *more_skb;	/* frame spanning several slots */
	unsigned int more_total;
	spinlock_t lock;		/* UL writers */
	struct shn_iod *iod;
};

struct shn_link {
	u16 ch;
	const struct shn_iod_desc *desc;
	struct shn_rb rb[2];
};

struct shannon {
	struct device *dev;
	void __iomem *mbox;
	void __iomem *ap2cp_cfg;	/* written 1 before the CP boots */
	struct regmap *pmu;
	void *shm;			/* cp_rmem: CP + VSS images */
	phys_addr_t shm_phys;
	size_t shm_size;
	u8 *ipc;			/* cp_rmem1: IPC region */
	phys_addr_t ipc_phys;
	size_t rmem1_size;
	int irq_mbox, irq_cp_active, irq_cp_reset_req;
	u32 hw_rev;

	spinlock_t mbox_lock;		/* mailbox read-modify-write */
	DECLARE_KFIFO(msgq, u16, 128);
	spinlock_t msgq_lock;		/* msgq, pending_irqs */
	u32 pending_irqs;

	struct mutex lock;		/* boot ioctls */
	enum modem_state state;
	bool sbd_active;
	bool ipc_up;			/* PHONE_START seen */
	bool boot_done;			/* INIT_END sent */
	bool aligned;
	struct completion init_cmpl;

	struct shn_iod iods[ARRAY_SIZE(shn_iods)];
	struct shn_iod *ch2iod[256];
	struct shn_link links[SBD_MAX_CHANNELS];
	u8 ch2link[256];
	unsigned int num_links;
	struct sbd_global_desc *g_desc;
	unsigned int desc_alloc, buff_alloc;
	struct dentry *debugfs;
	struct work_struct wwan_work;	/* AT port while the CP is online */
};

static const char *const state_names[] = {
	"OFFLINE", "CRASH_RESET", "CRASH_EXIT", "BOOTING", "ONLINE",
	"NV_REBUILDING", "LOADER_DONE", "SIM_ATTACH", "SIM_DETACH",
	"CRASH_WATCHDOG",
};

static int dump_rx;
module_param(dump_rx, int, 0644);
MODULE_PARM_DESC(dump_rx, "hex dump this many DL packets");

static bool sipc5_ipc_ch(u8 ch)
{
	return ch > 0 && (ch < 215 || ch > 234);
}

static bool sipc_ps_ch(u8 ch)
{
	return ch >= SIPC_CH_PDP_0 && ch <= SIPC_CH_PDP_14;
}

static bool sipc5_fmt_ch(u8 ch)
{
	return ch >= 235 && ch <= 244;
}

static bool sipc5_rfs_ch(u8 ch)
{
	return ch >= 245 && ch <= 254;
}

static unsigned int sipc5_hdr_len(const u8 *frm)
{
	if (frm[0] & SIPC5_EXT_FIELD_EXIST)
		return (frm[0] & SIPC5_EXT_FIELD_MASK) == SIPC5_MULTI_FRAME_CFG ?
			SIPC5_HDR_CTL : SIPC5_HDR_EXT;
	return SIPC5_MIN_HDR;
}

static unsigned int sipc5_frame_len(const u8 *frm)
{
	if ((frm[0] & SIPC5_EXT_FIELD_MASK) == 0x02)
		return get_unaligned_le32(frm + 2);
	return get_unaligned_le16(frm + 2);
}

static unsigned int sipc5_pad(unsigned int len)
{
	return (8 - (len & 7)) & 7;
}

static unsigned int circ_space(unsigned int qsize, unsigned int in,
			       unsigned int out)
{
	return in < out ? out - in - 1 : qsize + out - in - 1;
}

static unsigned int circ_usage(unsigned int qsize, unsigned int in,
			       unsigned int out)
{
	return in >= out ? in - out : qsize - out + in;
}

/* ---------------------------------------------------------------- mailbox */

static u32 mbox_get(struct shannon *shn, unsigned int n)
{
	return readl(shn->ipc + CMSG_OFFSET + 4 * n);
}

static void mbox_set(struct shannon *shn, unsigned int n, u32 val)
{
	writel(val, shn->ipc + CMSG_OFFSET + 4 * n);
}

static void mbox_update(struct shannon *shn, unsigned int n, u32 mask, u32 val)
{
	unsigned long flags;
	u32 v;

	spin_lock_irqsave(&shn->mbox_lock, flags);
	v = mbox_get(shn, n);
	v = (v & ~mask) | (val & mask);
	mbox_set(shn, n, v);
	spin_unlock_irqrestore(&shn->mbox_lock, flags);
}

static void mbox_int(struct shannon *shn, unsigned int n)
{
	writel(BIT(n), shn->mbox + MCU_IPC_INTGR1);
}

static void mbox_hw_init(struct shannon *shn)
{
	writel(0xffff, shn->mbox + MCU_IPC_INTCR1);
	writel(CP2AP_IRQS << 16, shn->mbox + MCU_IPC_INTCR0);
	writel(readl(shn->mbox + MCU_IPC_INTMR0) & ~(CP2AP_IRQS << 16),
	       shn->mbox + MCU_IPC_INTMR0);
}

/* the S21 mailbox has no software reset in use (use_sw_reset_reg = 0) */
static void mbox_sw_reset(struct shannon *shn)
{
	mbox_hw_init(shn);
}

/* offset table and capabilities the CP reads before it boots */
static void cmsg_init(struct shannon *shn)
{
	int i;

	writel(CMSG_OFFSET, shn->ipc + OFS_CMSG_OFFSET);
	writel(SHM_SRINFO_SBD_OFFSET, shn->ipc + OFS_SRINFO_OFFSET);
	writel(CLK_TABLE_OFFSET, shn->ipc + OFS_CLK_TABLE_OFFSET);
	writel(BUFF_DESC_OFFSET, shn->ipc + OFS_BUFF_DESC_OFFSET);
	writel(CAPABILITY_OFFSET, shn->ipc + OFS_CAPABILITY_OFFSET);
	for (i = 0; i < CMSG_NUM; i++)
		mbox_set(shn, i, 0);
	/* AP capabilities 0 and 1 are 0, the CP's are cleared too */
	for (i = 0; i < 4; i++)
		writel(0, shn->ipc + CAPABILITY_OFFSET + 4 * i);
}

static void send_ipc_irq(struct shannon *shn, u16 val)
{
	mbox_set(shn, MBX_AP2CP_MSG, val);
	mbox_int(shn, INT_AP2CP_MSG);
}

static void send_cmd(struct shannon *shn, u16 cmd)
{
	send_ipc_irq(shn, cmd | MASK_CMD_VALID | MASK_INT_VALID);
}

static unsigned int cp_status(struct shannon *shn)
{
	return FIELD_GET(CP_STATUS, mbox_get(shn, MBX_CP2AP_STATUS));
}

/* -------------------------------------------------------- CP power (PMU) */

static unsigned long shn_smc(unsigned long a0, unsigned long a1,
			     unsigned long a2, unsigned long a3)
{
	struct arm_smccc_res res;

	arm_smccc_smc(a0, a1, a2, a3, 0, 0, 0, 0, &res);
	return res.a0;
}

static int cp_ctrl_read(struct shannon *shn, int sel, u32 *val)
{
	u32 lo, hi;

	lo = shn_smc(SMC_CP, SMC_CP_READ_CTRL, 0, sel);
	hi = shn_smc(SMC_CP, SMC_CP_READ_CTRL, 1, sel);
	if ((lo & 0xffff) || (hi & 0xffff)) {
		dev_err(shn->dev, "CP_CTRL read failed: %#x %#x\n", lo, hi);
		return -EIO;
	}
	*val = (hi & 0xffff0000) | (lo >> 16);
	return 0;
}

static int cp_ctrl_write(struct shannon *shn, int sel, u32 val)
{
	unsigned long ret = shn_smc(SMC_CP, SMC_CP_WRITE_CTRL, val, sel);

	if (ret) {
		dev_err(shn->dev, "CP_CTRL write %#x failed: %lu\n", val, ret);
		return -EIO;
	}
	return 0;
}

static int cp_ctrl_update(struct shannon *shn, int sel, u32 clr, u32 set)
{
	u32 v;
	int ret;

	ret = cp_ctrl_read(shn, sel, &v);
	if (ret)
		return ret;
	ret = cp_ctrl_write(shn, sel, (v & ~clr) | set);
	cp_ctrl_read(shn, sel, &v);
	dev_dbg(shn->dev, "CP_CTRL_%s = %#x\n", sel ? "NS" : "S", v);
	return ret;
}

static void cp_print_status(struct shannon *shn)
{
	u32 ns = 0, s = 0, cfg, stat, out, in, sys;

	cp_ctrl_read(shn, CP_CTRL_NS_SEL, &ns);
	cp_ctrl_read(shn, CP_CTRL_S_SEL, &s);
	regmap_read(shn->pmu, PMU_CP_CONFIGURATION, &cfg);
	regmap_read(shn->pmu, PMU_CP_STATUS, &stat);
	regmap_read(shn->pmu, PMU_CP_OUT, &out);
	regmap_read(shn->pmu, PMU_CP_IN, &in);
	regmap_read(shn->pmu, PMU_SYSTEM_OUT, &sys);
	dev_info(shn->dev,
		 "CP_CTRL_NS %#x CP_CTRL_S %#x CP_CONFIGURATION %#x CP_STATUS %#x CP_OUT %#x CP_IN %#x SYSTEM_OUT %#x\n",
		 ns, s, cfg, stat, out, in, sys);
}

/* the PMU registers only, no secure monitor call: safe at probe time */
static void cp_print_pmu(struct shannon *shn)
{
	u32 cfg, stat, out, in, sys;

	regmap_read(shn->pmu, PMU_CP_CONFIGURATION, &cfg);
	regmap_read(shn->pmu, PMU_CP_STATUS, &stat);
	regmap_read(shn->pmu, PMU_CP_OUT, &out);
	regmap_read(shn->pmu, PMU_CP_IN, &in);
	regmap_read(shn->pmu, PMU_SYSTEM_OUT, &sys);
	dev_info(shn->dev,
		 "PMU: CP_CONFIGURATION %#x CP_STATUS %#x CP_OUT %#x CP_IN %#x SYSTEM_OUT %#x\n",
		 cfg, stat, out, in, sys);
}

static int cp_get_power_status(struct shannon *shn)
{
	u32 v;

	regmap_read(shn->pmu, PMU_CP_STATUS, &v);
	return !!(v & CP_STATUS_PWR);
}

static int cp_poll(struct shannon *shn, unsigned int reg, u32 mask, u32 val,
		   const char *name)
{
	u32 v;
	int ret;

	ret = regmap_read_poll_timeout(shn->pmu, reg, v, (v & mask) == val,
				       100, 100000);
	if (ret) {
		dev_err(shn->dev, "%s: %#x, waited for %#x\n", name, v, val);
		cp_print_status(shn);
	}
	return ret;
}

static void cp_set_dump_pc_no_pg(struct shannon *shn, bool on)
{
	regmap_update_bits(shn->pmu, PMU_CP_OUT, CP_OUT_DUMP_PC_NO_PG,
			   on ? CP_OUT_DUMP_PC_NO_PG : 0);
}

/* cp_init[] */
static int cp_power_on(struct shannon *shn)
{
	int ret;

	ret = cp_ctrl_update(shn, CP_CTRL_S_SEL, 0, CP_START);
	if (ret)
		return ret;
	regmap_update_bits(shn->pmu, PMU_SYSTEM_OUT, SYSTEM_OUT_CP,
			   SYSTEM_OUT_CP);
	ret = cp_poll(shn, PMU_VGPIO_TX_MONITOR, VGPIO_TX_MONITOR_BIT,
		      VGPIO_TX_MONITOR_BIT, "VGPIO_TX_MONITOR");
	if (ret)
		return ret;
	udelay(CP_SEQ_DELAY_US);
	regmap_update_bits(shn->pmu, PMU_CP_OUT, CP_OUT_PWRRCVR,
			   CP_OUT_PWRRCVR);
	regmap_update_bits(shn->pmu, PMU_CP_CONFIGURATION,
			   CP_CONFIGURATION_PWR, CP_CONFIGURATION_PWR);
	ret = cp_poll(shn, PMU_CP_STATUS, CP_STATUS_PWR, CP_STATUS_PWR,
		      "CP_STATUS");
	if (ret)
		return ret;
	return cp_poll(shn, PMU_CP_IN, CP_IN_READY, CP_IN_READY, "CP_IN");
}

/* cp_reset_assert[] */
static int cp_reset(struct shannon *shn)
{
	regmap_update_bits(shn->pmu, PMU_CP_CONFIGURATION,
			   CP_CONFIGURATION_PWR, 0);
	return cp_poll(shn, PMU_CP_STATUS, CP_STATUS_PWR, 0, "CP_STATUS");
}

/* cp_reset_release[] */
static int cp_release(struct shannon *shn)
{
	int ret;

	regmap_update_bits(shn->pmu, PMU_SYSTEM_OUT, SYSTEM_OUT_CP,
			   SYSTEM_OUT_CP);
	ret = cp_poll(shn, PMU_VGPIO_TX_MONITOR, VGPIO_TX_MONITOR_BIT,
		      VGPIO_TX_MONITOR_BIT, "VGPIO_TX_MONITOR");
	if (ret)
		return ret;
	udelay(CP_SEQ_DELAY_US);
	ret = cp_ctrl_update(shn, CP_CTRL_NS_SEL, CP_CTRL_NS_BIT4,
			     CP_CTRL_NS_BIT5);
	if (ret)
		return ret;
	regmap_update_bits(shn->pmu, PMU_CP_CONFIGURATION,
			   CP_CONFIGURATION_PWR, CP_CONFIGURATION_PWR);
	ret = cp_poll(shn, PMU_CP_STATUS, CP_STATUS_PWR, CP_STATUS_PWR,
		      "CP_STATUS");
	if (ret)
		return ret;
	ret = cp_poll(shn, PMU_CP_IN, CP_IN_READY, CP_IN_READY, "CP_IN");
	if (ret)
		return ret;
	regmap_update_bits(shn->pmu, PMU_CP_INT_EN, CP_INT_EN_BIT,
			   CP_INT_EN_BIT);
	return 0;
}

static int cp_power_off(struct shannon *shn)
{
	cp_set_dump_pc_no_pg(shn, false);
	return cp_reset(shn);
}

/* ------------------------------------------------------------ state, cmds */

static void shn_wake_all(struct shannon *shn)
{
	int i;

	for (i = 0; i < ARRAY_SIZE(shn->iods); i++)
		wake_up(&shn->iods[i].wq);
}

static void shn_set_state(struct shannon *shn, enum modem_state state)
{
	struct shn_iod *iod;
	int i;

	if (shn->state == state)
		return;
	dev_info(shn->dev, "state %s -> %s\n", state_names[shn->state],
		 state_names[state]);
	shn->state = state;

	for (i = 0; i < ARRAY_SIZE(shn->iods); i++) {
		iod = &shn->iods[i];
		if (!iod->ndev)
			continue;
		if (state == STATE_ONLINE)
			netif_carrier_on(iod->ndev);
		else
			netif_carrier_off(iod->ndev);
	}
	schedule_work(&shn->wwan_work);
	shn_wake_all(shn);
}

static bool rild_ready(struct shannon *shn)
{
	return shn->ch2iod[235] && atomic_read(&shn->ch2iod[235]->opened) &&
	       shn->ch2iod[245] && atomic_read(&shn->ch2iod[245]->opened);
}

static void legacy_reset(struct shannon *shn)
{
	int i;

	for (i = 0; i < 8; i++)
		writel(0, shn->ipc + LEG_FMT_TX_HEAD + 4 * i);
}

static void sbd_init(struct shannon *shn);

static void cmd_handler(struct shannon *shn, u16 cmd)
{
	switch (cmd) {
	case CMD_INIT_START:
		dev_info(shn->dev, "CP: INIT_START\n");
		sbd_init(shn);
		shn->aligned = false;
		shn->sbd_active = true;
		send_cmd(shn, CMD_PIF_INIT_DONE);
		break;
	case CMD_PHONE_START:
		if (shn->ipc_up)
			dev_dbg(shn->dev, "CP: PHONE_START\n");
		else
			dev_info(shn->dev, "CP: PHONE_START\n");
		if (!shn->ipc_up) {
			writel(0, shn->ipc + LEG_ACCESS);
			writel(0, shn->ipc + LEG_MAGIC);
			legacy_reset(shn);
			writel(MEM_IPC_MAGIC, shn->ipc + LEG_MAGIC);
			writel(1, shn->ipc + LEG_ACCESS);
			shn->ipc_up = true;
			complete_all(&shn->init_cmpl);
		}
		if (rild_ready(shn)) {
			dev_info(shn->dev, "INIT_END -> CP\n");
			send_cmd(shn, CMD_INIT_END);
			shn->boot_done = true;
		}
		break;
	case CMD_CRASH_RESET:
		dev_err(shn->dev, "CP: CRASH_RESET\n");
		shn->ipc_up = false;
		shn_set_state(shn, STATE_CRASH_RESET);
		break;
	case CMD_CRASH_EXIT:
		dev_err(shn->dev, "CP: CRASH_EXIT\n");
		shn->ipc_up = false;
		shn_set_state(shn, STATE_CRASH_EXIT);
		break;
	case CMD_NV_REBUILDING:
		dev_warn(shn->dev, "CP: NV_REBUILDING\n");
		shn_set_state(shn, STATE_NV_REBUILDING);
		break;
	default:
		dev_info(shn->dev, "CP: command %#x\n", cmd);
		break;
	}
}

/* --------------------------------------------------------------- SBD */

static void *desc_alloc(struct shannon *shn, size_t size)
{
	void *p = shn->ipc + shn->desc_alloc;

	shn->desc_alloc += size;
	return p;
}

static u32 ipc_off(struct shannon *shn, void *p)
{
	return (u8 *)p - shn->ipc;
}

static void sbd_setup_rb(struct shannon *shn, struct shn_link *l, int dir,
			 unsigned int id, __le16 *rbps)
{
	struct shn_rb *rb = &l->rb[dir];
	const struct shn_iod_desc *d = l->desc;
	struct sbd_rb_desc *rd = &shn->g_desc->rb_desc[id][dir];
	unsigned int i;

	rb->id = id;
	rb->ch = l->ch;
	rb->dir = dir;
	rb->len = dir == UL ? d->ul_num : d->dl_num;
	rb->buff_size = dir == UL ? d->ul_size : d->dl_size;
	rb->lnk_hdr = d->lnk_hdr;
	rb->iod = shn->ch2iod[rb->ch];

	rb->buff_rgn = shn->ipc + shn->buff_alloc;
	shn->buff_alloc += rb->len * rb->buff_size;

	rb->rp = &rbps[(dir * 2 + 0) * shn->num_links + id];
	rb->wp = &rbps[(dir * 2 + 1) * shn->num_links + id];

	rb->addr_v = desc_alloc(shn, rb->len * 4);
	rb->size_v = desc_alloc(shn, rb->len * 4);
	for (i = 0; i < rb->len; i++) {
		rb->addr_v[i] = cpu_to_le32(ipc_off(shn, rb->buff_rgn +
						    i * rb->buff_size));
		rb->size_v[i] = 0;
	}

	rd->ch = cpu_to_le16(rb->ch);
	rd->direction = cpu_to_le16(dir);
	rd->signaling = cpu_to_le16(1);
	rd->sig_mask = cpu_to_le32(MASK_INT_VALID | MASK_SEND_DATA);
	rd->length = cpu_to_le16(rb->len);
	rd->id = cpu_to_le16(id);
	rd->buff_size = cpu_to_le16(rb->buff_size);
	rd->payload_offset = 0;

	if (dir == UL) {
		shn->g_desc->rb_ch[id].ul_rbd_offset = cpu_to_le32(ipc_off(shn, rd));
		shn->g_desc->rb_ch[id].ul_sbdv_offset =
			cpu_to_le32(ipc_off(shn, rb->addr_v));
	} else {
		shn->g_desc->rb_ch[id].dl_rbd_offset = cpu_to_le32(ipc_off(shn, rd));
		shn->g_desc->rb_ch[id].dl_sbdv_offset =
			cpu_to_le32(ipc_off(shn, rb->addr_v));
	}
	kfree_skb(rb->more_skb);
	rb->more_skb = NULL;
}

static void sbd_init(struct shannon *shn)
{
	__le16 *rbps;
	unsigned int i;

	memset(shn->ipc + SBD_DESC_RGN_OFFSET, 0, SBD_DESC_RGN_SIZE);
	shn->desc_alloc = SBD_DESC_RGN_OFFSET;
	shn->buff_alloc = SBD_BUFF_RGN_OFFSET;

	shn->g_desc = desc_alloc(shn, sizeof(*shn->g_desc));
	rbps = desc_alloc(shn, sizeof(u16) * 4 * shn->num_links);
	shn->g_desc->version = cpu_to_le32(1);
	shn->g_desc->num_channels = cpu_to_le32(shn->num_links);
	shn->g_desc->rbps_offset = cpu_to_le32(ipc_off(shn, rbps));

	for (i = 0; i < shn->num_links; i++) {
		sbd_setup_rb(shn, &shn->links[i], UL, i, rbps);
		sbd_setup_rb(shn, &shn->links[i], DL, i, rbps);
	}
	if (shn->buff_alloc > SHM_IPC_SIZE)
		dev_err(shn->dev, "SBD buffers overflow the IPC region\n");

	dma_wmb();
	dev_info(shn->dev, "SBD: %u channels, desc %u bytes, buffers %u bytes\n",
		 shn->num_links, shn->desc_alloc, shn->buff_alloc);
}

static int sbd_tx(struct shannon *shn, struct shn_rb *rb, const void *data,
		  unsigned int len, u8 ps_ch)
{
	unsigned long flags;
	unsigned int in, out;

	if (len > rb->buff_size)
		return -EMSGSIZE;

	spin_lock_irqsave(&rb->lock, flags);
	in = le16_to_cpu(READ_ONCE(*rb->wp));
	out = le16_to_cpu(READ_ONCE(*rb->rp));
	if (in >= rb->len || out >= rb->len) {
		spin_unlock_irqrestore(&rb->lock, flags);
		dev_err_ratelimited(shn->dev, "UL ring %u dirty: %u %u\n",
				    rb->id, in, out);
		return -EIO;
	}
	if (!circ_space(rb->len, in, out)) {
		spin_unlock_irqrestore(&rb->lock, flags);
		return -ENOSPC;
	}
	memcpy(rb->buff_rgn + in * rb->buff_size, data, len);
	rb->size_v[in] = cpu_to_le32(len | (ps_ch << 16));
	dma_wmb();
	WRITE_ONCE(*rb->wp, cpu_to_le16((in + 1) % rb->len));
	spin_unlock_irqrestore(&rb->lock, flags);

	send_ipc_irq(shn, MASK_INT_VALID | MASK_SEND_DATA);
	return len;
}

/* ------------------------------------------------------------ RX demux */

static void iod_queue(struct shn_iod *iod, struct sk_buff *skb)
{
	if (READ_ONCE(iod->wwan_on)) {
		wwan_port_rx(iod->wwan, skb);
		return;
	}
	if (skb_queue_len(&iod->rxq) > 2048) {
		dev_warn_ratelimited(iod->shn->dev, "%s: RX queue full\n",
				     iod->desc->name);
		kfree_skb(skb);
		return;
	}
	skb_queue_tail(&iod->rxq, skb);
	wake_up(&iod->wq);
}

static void rx_net(struct shannon *shn, u8 ch, const u8 *data,
		   unsigned int len)
{
	struct shn_iod *iod = shn->ch2iod[ch];
	struct net_device *ndev;
	struct sk_buff *skb;

	if (!iod || !iod->ndev) {
		dev_warn_ratelimited(shn->dev, "DL packet for channel %u\n", ch);
		return;
	}
	ndev = iod->ndev;
	if (dump_rx > 0) {
		dump_rx--;
		dev_info(shn->dev, "DL ch %u len %u\n", ch, len);
		print_hex_dump(KERN_INFO, "DL: ", DUMP_PREFIX_OFFSET, 16, 1,
			       data, min(len, 64u), false);
	}
	if (!(ndev->flags & IFF_UP) || !len)
		return;
	skb = netdev_alloc_skb(ndev, len);
	if (!skb) {
		ndev->stats.rx_dropped++;
		return;
	}
	skb_put_data(skb, data, len);
	switch (data[0] >> 4) {
	case 4:
		skb->protocol = htons(ETH_P_IP);
		break;
	case 6:
		skb->protocol = htons(ETH_P_IPV6);
		break;
	default:
		ndev->stats.rx_errors++;
		kfree_skb(skb);
		return;
	}
	skb_reset_mac_header(skb);
	skb_reset_network_header(skb);
	ndev->stats.rx_packets++;
	ndev->stats.rx_bytes += len;
	netif_rx(skb);
}

/* a complete link frame (with its SIPC5 header) for a misc channel */
static void rx_frame(struct shannon *shn, struct sk_buff *skb, u8 ch)
{
	struct shn_iod *iod = shn->ch2iod[ch];
	unsigned int hlen;
	u8 cfg, ctrl;

	if (!iod || iod->desc->io != SHN_IO_MISC) {
		dev_warn_ratelimited(shn->dev, "frame for channel %u\n", ch);
		goto drop;
	}
	if (!atomic_read(&iod->opened) && !READ_ONCE(iod->wwan_on)) {
		dev_dbg(shn->dev, "%s not open, frame dropped\n", iod->desc->name);
		goto drop;
	}
	if (!iod->desc->lnk_hdr) {
		iod_queue(iod, skb);
		return;
	}
	if (skb->len < SIPC5_MIN_HDR || (skb->data[0] & SIPC5_START_MASK) !=
	    SIPC5_START_MASK) {
		dev_err_ratelimited(shn->dev, "%s: bad frame %*ph\n",
				    iod->desc->name, min(skb->len, 8u), skb->data);
		goto drop;
	}
	cfg = skb->data[0];
	hlen = sipc5_hdr_len(skb->data);
	if (sipc5_frame_len(skb->data) < skb->len)
		skb_trim(skb, sipc5_frame_len(skb->data));
	if ((cfg & SIPC5_EXT_FIELD_MASK) == SIPC5_MULTI_FRAME_CFG &&
	    sipc5_fmt_ch(ch)) {
		struct sk_buff_head *q;
		unsigned long flags;

		ctrl = skb->data[4];
		q = &iod->multi_q[ctrl & 0x7f];
		skb_pull(skb, hlen);
		skb_queue_tail(q, skb);
		if (!(ctrl & 0x80)) {
			spin_lock_irqsave(&iod->rxq.lock, flags);
			skb_queue_splice_tail_init(q, &iod->rxq);
			spin_unlock_irqrestore(&iod->rxq.lock, flags);
			wake_up(&iod->wq);
		}
		return;
	}
	skb_pull(skb, hlen);
	iod_queue(iod, skb);
	return;
drop:
	kfree_skb(skb);
}

static void rx_ring(struct shannon *shn, struct shn_rb *rb)
{
	unsigned int in = le16_to_cpu(READ_ONCE(*rb->wp));
	unsigned int out = le16_to_cpu(READ_ONCE(*rb->rp));
	unsigned int len, ch;
	struct sk_buff *skb;
	u8 *buf;

	if (in >= rb->len || out >= rb->len) {
		dev_err_ratelimited(shn->dev, "DL ring %u dirty: %u %u\n",
				    rb->id, in, out);
		return;
	}
	dma_rmb();
	while (out != in) {
		u32 sz = le32_to_cpu(rb->size_v[out]);

		len = sz & 0xffff;
		ch = sz >> 16;
		buf = rb->buff_rgn + out * rb->buff_size;
		if (len > rb->buff_size) {
			dev_err_ratelimited(shn->dev, "DL ring %u: size %u\n",
					    rb->id, len);
			goto next;
		}
		if (sipc_ps_ch(rb->ch)) {
			rx_net(shn, ch, buf, len);
			goto next;
		}
		if (rb->more_skb) {
			skb_put_data(rb->more_skb, buf,
				     min_t(unsigned int, len, skb_tailroom(rb->more_skb)));
			if (rb->more_skb->len >= rb->more_total) {
				rx_frame(shn, rb->more_skb, rb->ch);
				rb->more_skb = NULL;
			}
			goto next;
		}
		if (rb->lnk_hdr && len >= SIPC5_MIN_HDR &&
		    sipc5_frame_len(buf) > len) {
			rb->more_total = sipc5_frame_len(buf);
			rb->more_skb = alloc_skb(rb->more_total, GFP_KERNEL);
			if (rb->more_skb)
				skb_put_data(rb->more_skb, buf, len);
			goto next;
		}
		skb = alloc_skb(len, GFP_KERNEL);
		if (skb) {
			skb_put_data(skb, buf, len);
			rx_frame(shn, skb, rb->ch);
		}
next:
		out = (out + 1) % rb->len;
		WRITE_ONCE(*rb->rp, cpu_to_le16(out));
	}
}

static void rx_legacy(struct shannon *shn)
{
	u8 *buf = shn->ipc + LEG_RAW_RX_BUFF;
	unsigned int qsize = LEG_RAW_RX_SIZE;
	unsigned int in = readl(shn->ipc + LEG_RAW_RX_HEAD);
	unsigned int out = readl(shn->ipc + LEG_RAW_RX_TAIL);
	struct sk_buff *skb;
	unsigned int len, i;
	u8 hdr[SIPC5_MIN_HDR];

	if (in >= qsize || out >= qsize)
		return;
	dma_rmb();
	while (out != in) {
		for (i = 0; i < SIPC5_MIN_HDR; i++)
			hdr[i] = buf[(out + i) % qsize];
		len = sipc5_frame_len(hdr);
		if (hdr[0] & SIPC5_PADDING_EXIST)
			len += sipc5_pad(len);
		if ((hdr[0] & SIPC5_START_MASK) != SIPC5_START_MASK ||
		    len > circ_usage(qsize, in, out) || len < SIPC5_MIN_HDR) {
			dev_err(shn->dev, "legacy RX: bad frame %4ph\n", hdr);
			out = in;
			break;
		}
		skb = alloc_skb(len, GFP_KERNEL);
		if (skb) {
			u8 *d = skb_put(skb, len);

			for (i = 0; i < len; i++)
				d[i] = buf[(out + i) % qsize];
			rx_frame(shn, skb, hdr[1]);
		}
		out = (out + len) % qsize;
	}
	writel(out, shn->ipc + LEG_RAW_RX_TAIL);
}

static int tx_legacy(struct shannon *shn, const u8 *data, unsigned int len)
{
	u8 *buf = shn->ipc + LEG_RAW_TX_BUFF;
	unsigned int qsize = LEG_RAW_TX_SIZE;
	unsigned int in, out, i;
	int tries = 0;

	for (;;) {
		in = readl(shn->ipc + LEG_RAW_TX_HEAD);
		out = readl(shn->ipc + LEG_RAW_TX_TAIL);
		if (in >= qsize || out >= qsize)
			return -EIO;
		if (circ_space(qsize, in, out) >= len)
			break;
		if (++tries > 20)
			return -ENOSPC;
		msleep(50);
	}
	for (i = 0; i < len; i++)
		buf[(in + i) % qsize] = data[i];
	dma_wmb();
	writel((in + len) % qsize, shn->ipc + LEG_RAW_TX_HEAD);
	send_ipc_irq(shn, MASK_INT_VALID | MASK_SEND_DATA);
	return len;
}

static void shn_rx(struct shannon *shn)
{
	unsigned int i;

	if (!shn->sbd_active) {
		rx_legacy(shn);
		return;
	}
	for (i = 0; i < shn->num_links; i++) {
		struct shn_rb *rb = &shn->links[i].rb[DL];

		rx_ring(shn, rb);
	}
}

static irqreturn_t mbox_hardirq(int irq, void *data)
{
	struct shannon *shn = data;
	u32 stat;
	u16 msg;

	stat = readl(shn->mbox + MCU_IPC_INTSR0) & (CP2AP_IRQS << 16);
	if (!stat)
		return IRQ_NONE;
	writel(stat, shn->mbox + MCU_IPC_INTCR0);
	stat >>= 16;

	spin_lock(&shn->msgq_lock);
	if (stat & BIT(IRQ_CP2AP_MSG)) {
		msg = mbox_get(shn, MBX_CP2AP_MSG);
		if (!kfifo_put(&shn->msgq, msg))
			dev_err_ratelimited(shn->dev, "message queue full\n");
	}
	shn->pending_irqs |= stat;
	spin_unlock(&shn->msgq_lock);
	return IRQ_WAKE_THREAD;
}

static irqreturn_t mbox_thread(int irq, void *data)
{
	struct shannon *shn = data;
	u32 pending, st;
	bool rx = false;
	u16 msg;

	spin_lock_irq(&shn->msgq_lock);
	pending = shn->pending_irqs;
	shn->pending_irqs = 0;
	spin_unlock_irq(&shn->msgq_lock);

	if (pending & ~BIT(IRQ_CP2AP_MSG)) {
		st = mbox_get(shn, MBX_CP2AP_STATUS);
		dev_dbg(shn->dev, "irqs %#x, CP status %#x\n", pending, st);
		if ((pending & BIT(IRQ_CP2AP_ACTIVE)) && !(st & CP_LTE_ACTIVE) &&
		    shn->state == STATE_ONLINE) {
			dev_err(shn->dev, "CP went inactive\n");
			shn->ipc_up = false;
			shn_set_state(shn, STATE_OFFLINE);
		}
	}

	for (;;) {
		spin_lock_irq(&shn->msgq_lock);
		if (!kfifo_get(&shn->msgq, &msg)) {
			spin_unlock_irq(&shn->msgq_lock);
			break;
		}
		spin_unlock_irq(&shn->msgq_lock);
		dev_dbg(shn->dev, "CP message %#x\n", msg);
		if (msg & MASK_CMD_VALID)
			cmd_handler(shn, msg & MASK_CMD_FIELD);
		rx = true;
	}
	if (rx)
		shn_rx(shn);
	return IRQ_HANDLED;
}

static irqreturn_t cp_active_irq(int irq, void *data)
{
	struct shannon *shn = data;

	disable_irq_nosync(irq);
	dev_err(shn->dev, "CP_ACTIVE interrupt (CP failure), state %s\n",
		state_names[shn->state]);
	return IRQ_HANDLED;
}

static irqreturn_t cp_reset_req_irq(int irq, void *data)
{
	struct shannon *shn = data;

	disable_irq_nosync(irq);
	/* the S21 has no cp_reset_req_clear sequence */
	dev_err(shn->dev, "CP reset request (CP watchdog)\n");
	shn->ipc_up = false;
	shn_set_state(shn, STATE_CRASH_WATCHDOG);
	return IRQ_HANDLED;
}

/* ------------------------------------------------------------ boot ioctls */

/* stock o1s_eur_openx: ro.vendor.multisim.simslotcount = 2 (pSIM + eSIM) */
static int ds_det = 1;
module_param(ds_det, int, 0644);
MODULE_PARM_DESC(ds_det, "SIM slots for the CP: 0 single SIM, 1 dual SIM (default)");

static int shn_modem_on(struct shannon *shn)
{
	int ret = 0;

	dev_info(shn->dev, "CP on, CP status %#x\n",
		 mbox_get(shn, MBX_CP2AP_STATUS));
	shn->state = STATE_OFFLINE;
	shn->ipc_up = false;
	shn->boot_done = false;
	shn->sbd_active = false;

	/* vendor init_control_messages() */
	cmsg_init(shn);
	mbox_update(shn, MBX_AP2CP_STATUS, AP_SYS_REV,
		    FIELD_PREP(AP_SYS_REV, shn->hw_rev));
	mbox_update(shn, MBX_AP2CP_STATUS, AP_DS_DET,
		    FIELD_PREP(AP_DS_DET, ds_det ? 1 : 0));

	/*
	 * Stock cbd: IOCTL_POWER_RESET then IOCTL_POWER_ON. A CP that is
	 * already powered is reset (power_reset_cp); one that is off gets the
	 * cp_init sequence (power_on_cp).
	 */
	cp_set_dump_pc_no_pg(shn, false);
	if (cp_get_power_status(shn)) {
		dev_info(shn->dev, "CP already powered, resetting it\n");
		mbox_int(shn, INT_AP2CP_WAKEUP);
		usleep_range(5000, 10000);
		ret = cp_reset(shn);
		if (!ret) {
			usleep_range(5000, 10000);
			ret = cp_release(shn);
		}
		mbox_sw_reset(shn);
	} else {
		ret = cp_power_on(shn);
	}
	cp_print_status(shn);
	return ret;
}

static int shn_modem_off(struct shannon *shn)
{
	dev_info(shn->dev, "CP off\n");
	mbox_int(shn, INT_AP2CP_WAKEUP);
	fsleep(5000);
	shn->ipc_up = false;
	shn_set_state(shn, STATE_OFFLINE);
	return cp_power_off(shn);
}

/* vendor power_reset_cp() */
static int shn_modem_reset(struct shannon *shn)
{
	int ret = 0;

	dev_info(shn->dev, "CP reset\n");
	if (shn->state == STATE_OFFLINE)
		return 0;
	shn->ipc_up = false;
	shn->sbd_active = false;
	shn_set_state(shn, STATE_OFFLINE);
	if (cp_get_power_status(shn) > 0) {
		mbox_int(shn, INT_AP2CP_WAKEUP);
		usleep_range(5000, 10000);
		cp_set_dump_pc_no_pg(shn, false);
		ret = cp_reset(shn);
		if (ret)
			return ret;
		usleep_range(5000, 10000);
		ret = cp_release(shn);
		mbox_sw_reset(shn);
	}
	return ret;
}

static int shn_boot_on(struct shannon *shn)
{
	int cnt = 100;

	shn->ipc_up = false;
	shn->boot_done = false;
	shn->sbd_active = false;
	reinit_completion(&shn->init_cmpl);
	shn_set_state(shn, STATE_BOOTING);

	if (shn->ap2cp_cfg) {
		writel(1, shn->ap2cp_cfg);
		if (readl(shn->ap2cp_cfg) != 1) {
			dev_err(shn->dev, "AP2CP_CFG is %#x, not 1\n",
				readl(shn->ap2cp_cfg));
			return -EIO;
		}
	}

	while (!cp_status(shn)) {
		if (--cnt <= 0) {
			dev_err(shn->dev, "CP status still 0\n");
			cp_print_status(shn);
			return -EACCES;
		}
		usleep_range(10000, 20000);
	}
	dev_info(shn->dev, "boot on, CP status %u\n", cp_status(shn));
	mbox_update(shn, MBX_AP2CP_STATUS, AP_STATUS, FIELD_PREP(AP_STATUS, 1));
	mbox_update(shn, MBX_AP2CP_STATUS, AP_PDA_ACTIVE, AP_PDA_ACTIVE);
	if (shn->irq_cp_active > 0)
		enable_irq(shn->irq_cp_active);
	return 0;
}

static int shn_boot_off(struct shannon *shn)
{
	long ret;

	ret = wait_for_completion_interruptible_timeout(&shn->init_cmpl,
							15 * HZ);
	if (shn->irq_cp_active > 0)
		disable_irq(shn->irq_cp_active);
	if (ret <= 0) {
		dev_err(shn->dev, "no PHONE_START from the CP\n");
		cp_print_status(shn);
		return ret ? ret : -EAGAIN;
	}
	if (shn->irq_cp_reset_req > 0)
		enable_irq(shn->irq_cp_reset_req);
	shn_set_state(shn, STATE_ONLINE);
	mbox_update(shn, MBX_AP2CP_STATUS, AP_LCD_STATUS, AP_LCD_STATUS);
	return 0;
}

static int shn_dl_start(struct shannon *shn)
{
	shn->sbd_active = false;
	legacy_reset(shn);
	shn->aligned = true;
	writel(MEM_BOOT_MAGIC, shn->ipc + LEG_MAGIC);
	if (readl(shn->ipc + LEG_MAGIC) != MEM_BOOT_MAGIC)
		return -EFAULT;
	return 0;
}

static int shn_xmit_boot(struct shannon *shn, void __user *arg)
{
	struct modem_firmware mf;
	size_t space;
	u8 *base;

	if (copy_from_user(&mf, arg, sizeof(mf)))
		return -EFAULT;
	base = mf.mode ? shn->ipc : shn->shm;
	space = mf.mode ? SHM_IPC_SIZE : SHM_BOOT_SIZE;
	dev_dbg(shn->dev, "xmit_boot: mode %u offset %#x len %#x size %#x\n",
		mf.mode, mf.m_offset, mf.len, mf.size);
	if (mf.size > space || mf.len > space || mf.m_offset > space - mf.len)
		return -EINVAL;
	if (copy_from_user(base + mf.m_offset, u64_to_user_ptr(mf.binary),
			   mf.len))
		return -EFAULT;
	return 0;
}

/* vendor shmem_security_request() with CONFIG_CP_SECURE_BOOT */
static int shn_security_req(struct shannon *shn, void __user *arg)
{
	struct modem_sec_req req;
	unsigned long mode, p2, p3, ret;
	unsigned int tries = 0;

	if (copy_from_user(&req, arg, sizeof(req)))
		return -EFAULT;
	mode = req.mode;
	switch (mode) {
	case CP_BOOT_MODE_NORMAL:
		p2 = req.size_boot;
		p3 = req.size_main;
		/* use_mem_map_on_cp: the CP base goes with the mode */
		mode |= shn->shm_phys;
		break;
	case CP_BOOT_MODE_DUMP:
		p2 = req.size_boot;
		p3 = shn->ipc_phys;
		break;
	case CP_BOOT_RE_INIT:
		p2 = 0;
		p3 = 0;
		break;
	case CP_BOOT_MODE_MANUAL:
		p2 = shn->shm_phys + req.size_boot;
		p3 = req.size_main;
		break;
	case CP_BOOT_MODE_VSS:
		/* CONFIG_VERIFY_VSS: VSS size in the high half of p3 */
		p2 = shn->shm_phys + req.size_boot;
		p3 = ((unsigned long)SHM_VSS_SIZE << 32) | req.size_main;
		break;
	default:
		dev_err(shn->dev, "security request: bad mode %u\n", req.mode);
		return -EINVAL;
	}
	shn_smc(SMC_SSS_CLK, 0, 0, 0);
	ret = shn_smc(SMC_CP, mode, p2, p3);
	while (ret == CP_CHECK_SIGN_NOT_FINISH && tries++ < CP_SIGN_MAX_TRY)
		ret = shn_smc(SMC_CP, MODE_CP_CHECK_CONTINUE, 0, 0);
	shn_smc(SMC_SSS_CLK, 1, 0, 0);
	dev_info(shn->dev, "security request mode %#lx (%#lx, %#lx): %#lx%s\n",
		 mode, p2, p3, ret,
		 tries > CP_SIGN_MAX_TRY ? " (signature check not finished)" : "");

	/* pktproc_use_dedicated_baaw: open the PKTPROC window for the CP */
	if (req.mode == CP_BOOT_RE_INIT && shn->rmem1_size >=
	    SHM_PKTPROC_OFFSET + SHM_PKTPROC_SIZE) {
		unsigned long r;

		shn_smc(SMC_SSS_CLK, 0, 0, 0);
		r = shn_smc(SMC_CP, CP_BOOT_EXT_BAAW,
			    shn->ipc_phys + SHM_PKTPROC_OFFSET,
			    SHM_PKTPROC_SIZE);
		shn_smc(SMC_SSS_CLK, 1, 0, 0);
		if (r)
			dev_err(shn->dev, "PKTPROC BAAW request: %#lx\n", r);
	}
	return (int)ret;
}

static long shn_boot_ioctl(struct shannon *shn, unsigned int cmd,
			   void __user *uarg)
{
	u8 *srinfo = shn->ipc + (shn->sbd_active ? SHM_SRINFO_SBD_OFFSET :
						    SHM_SRINFO_OFFSET);
	u32 size, n;
	long ret;

	switch (cmd) {
	case IOCTL_MODEM_STATUS:
		return shn->state;
	case IOCTL_MODEM_XMIT_BOOT:
		return shn_xmit_boot(shn, uarg);
	case IOCTL_MODEM_GET_SHMEM_SRINFO:
		if (get_user(n, (u32 __user *)uarg))
			return -EFAULT;
		size = min_t(u32, n, SHM_SRINFO_SIZE);
		if (put_user(size, (u32 __user *)uarg) ||
		    copy_to_user(uarg + 4, srinfo, size))
			return -EFAULT;
		return 0;
	case IOCTL_MODEM_SET_SHMEM_SRINFO:
		if (get_user(n, (u32 __user *)uarg))
			return -EFAULT;
		if (copy_from_user(srinfo, uarg + 4,
				   min_t(u32, n, SHM_SRINFO_SIZE)))
			return -EFAULT;
		return 0;
	case IOCTL_MODEM_GET_CP_BOOTLOG:
		n = get_unaligned_le32(shn->ipc + SHM_BOOTLOG_BASE);
		if (n && n < SHM_BOOTLOG_SIZE - 4)
			dev_info(shn->dev, "CP boot log: %.*s\n", n,
				 shn->ipc + SHM_BOOTLOG_BASE + 4);
		return 0;
	case IOCTL_MODEM_CLR_CP_BOOTLOG:
		memset(shn->ipc + SHM_BOOTLOG_BASE, 0, SHM_BOOTLOG_SIZE);
		return 0;
	}

	mutex_lock(&shn->lock);
	switch (cmd) {
	case IOCTL_MODEM_ON:
		ret = shn_modem_on(shn);
		break;
	case IOCTL_MODEM_OFF:
		ret = shn_modem_off(shn);
		break;
	case IOCTL_MODEM_RESET:
		ret = shn_modem_reset(shn);
		break;
	case IOCTL_MODEM_BOOT_ON:
		ret = shn_boot_on(shn);
		break;
	case IOCTL_MODEM_BOOT_OFF:
		ret = shn_boot_off(shn);
		break;
	case IOCTL_MODEM_BOOT_DONE:
		ret = 0;
		break;
	case IOCTL_MODEM_DL_START:
		ret = shn_dl_start(shn);
		break;
	case IOCTL_MODEM_FW_UPDATE:
		ret = 0;
		break;
	case IOCTL_SECURITY_REQ:
		ret = shn_security_req(shn, uarg);
		break;
	case IOCTL_MODEM_AIRPLANE_MODE:
	case IOCTL_MODEM_CRASH_REASON:
		ret = 0;
		break;
	default:
		ret = -EINVAL;
		break;
	}
	mutex_unlock(&shn->lock);
	dev_info(shn->dev, "ioctl %#x (nr %#x) -> %ld\n", cmd, _IOC_NR(cmd), ret);
	return ret;
}

/* ------------------------------------------------------------ misc devices */

static int iod_open(struct inode *inode, struct file *filp)
{
	struct shn_iod *iod = container_of(filp->private_data, struct shn_iod,
					   misc);
	struct shannon *shn = iod->shn;
	u8 ch = iod->desc->ch;

	filp->private_data = iod;
	atomic_inc(&iod->opened);
	dev_info(shn->dev, "%s opened by %s (%d)\n", iod->desc->name,
		 current->comm, atomic_read(&iod->opened));

	if ((sipc5_fmt_ch(ch) || sipc5_rfs_ch(ch)) && shn->ipc_up &&
	    !shn->boot_done && rild_ready(shn)) {
		dev_info(shn->dev, "INIT_END -> CP\n");
		send_cmd(shn, CMD_INIT_END);
		shn->boot_done = true;
	}
	return 0;
}

static int iod_release(struct inode *inode, struct file *filp)
{
	struct shn_iod *iod = filp->private_data;
	int i;

	if (atomic_dec_and_test(&iod->opened)) {
		skb_queue_purge(&iod->rxq);
		for (i = 0; i < ARRAY_SIZE(iod->multi_q); i++)
			skb_queue_purge(&iod->multi_q[i]);
	}
	return 0;
}

static __poll_t iod_poll(struct file *filp, poll_table *wait)
{
	struct shn_iod *iod = filp->private_data;
	struct shannon *shn = iod->shn;

	poll_wait(filp, &iod->wq, wait);

	switch (shn->state) {
	case STATE_BOOTING:
	case STATE_ONLINE:
		if (!skb_queue_empty(&iod->rxq))
			return EPOLLIN | EPOLLRDNORM;
		return 0;
	case STATE_CRASH_EXIT:
	case STATE_CRASH_RESET:
	case STATE_NV_REBUILDING:
	case STATE_CRASH_WATCHDOG:
		if (iod->desc->format == SHN_FMT || iod->desc->format == SHN_BOOT)
			return EPOLLHUP;
		if (!skb_queue_empty(&iod->rxq))
			return EPOLLIN | EPOLLRDNORM;
		return 0;
	default:
		return 0;
	}
}

static ssize_t iod_read(struct file *filp, char __user *buf, size_t count,
			loff_t *ppos)
{
	struct shn_iod *iod = filp->private_data;
	struct sk_buff *skb;
	size_t n;

	if (skb_queue_empty(&iod->rxq))
		wait_event_interruptible_timeout(iod->wq,
						 !skb_queue_empty(&iod->rxq),
						 msecs_to_jiffies(100));
	skb = skb_dequeue(&iod->rxq);
	if (!skb)
		return 0;
	n = min_t(size_t, count, skb->len);
	if (copy_to_user(buf, skb->data, n)) {
		kfree_skb(skb);
		return -EFAULT;
	}
	if (skb->len > n) {
		skb_pull(skb, n);
		skb_queue_head(&iod->rxq, skb);
	} else {
		consume_skb(skb);
	}
	return n;
}

static int iod_send_frame(struct shannon *shn, struct shn_iod *iod,
			  const u8 *frame, unsigned int len)
{
	struct shn_rb *rb;
	u8 ch = iod->desc->ch;

	if (iod->desc->format == SHN_BOOT || iod->desc->format == SHN_DUMP)
		return tx_legacy(shn, frame, len);
	if (!shn->sbd_active || shn->ch2link[ch] >= shn->num_links)
		return -ENODEV;
	rb = &shn->links[shn->ch2link[ch]].rb[UL];
	return sbd_tx(shn, rb, frame, len, 0);
}

/* send @count bytes of a channel's data, in as many SIPC5 frames as needed */
static int iod_tx(struct shn_iod *iod, const u8 *data, size_t count)
{
	struct shannon *shn = iod->shn;
	unsigned int max = iod->desc->ul_size ?: 0x10000;
	unsigned int hlen, pad, chunk, copied = 0;
	bool multi;
	u8 *frame;
	int ret = 0;

	if (sipc5_ipc_ch(iod->desc->ch) && shn->state != STATE_ONLINE &&
	    shn->state != STATE_BOOTING)
		return -EPERM;

	multi = sipc5_fmt_ch(iod->desc->ch) && count + SIPC5_MIN_HDR > max;
	hlen = multi ? SIPC5_HDR_CTL : SIPC5_MIN_HDR;
	if (multi)
		iod->info_id = (iod->info_id + 1) & 0x7f;

	frame = kmalloc(min_t(size_t, count, max) + hlen + 8, GFP_KERNEL);
	if (!frame)
		return -ENOMEM;

	while (copied < count) {
		chunk = min_t(unsigned int, count - copied, max - hlen);
		memcpy(frame + hlen, data + copied, chunk);
		frame[0] = SIPC5_START_MASK;
		if (shn->aligned)
			frame[0] |= SIPC5_PADDING_EXIST;
		if (multi)
			frame[0] |= SIPC5_MULTI_FRAME_CFG;
		frame[1] = iod->desc->ch;
		put_unaligned_le16(hlen + chunk, frame + 2);
		if (multi)
			frame[4] = (copied + chunk < count ? 0x80 : 0) |
				   iod->info_id;
		pad = shn->aligned ? sipc5_pad(hlen + chunk) : 0;
		memset(frame + hlen + chunk, 0, pad);
		ret = iod_send_frame(shn, iod, frame, hlen + chunk + pad);
		if (ret < 0)
			break;
		copied += chunk;
	}
	kfree(frame);
	return ret < 0 ? ret : 0;
}

static ssize_t iod_write(struct file *filp, const char __user *data,
			 size_t count, loff_t *ppos)
{
	struct shn_iod *iod = filp->private_data;
	void *buf;
	int ret;

	if (!count)
		return 0;
	buf = memdup_user(data, count);
	if (IS_ERR(buf))
		return PTR_ERR(buf);
	ret = iod_tx(iod, buf, count);
	kfree(buf);
	return ret ?: count;
}

static long iod_ioctl(struct file *filp, unsigned int cmd, unsigned long arg)
{
	struct shn_iod *iod = filp->private_data;

	return shn_boot_ioctl(iod->shn, cmd, (void __user *)arg);
}

static const struct file_operations iod_fops = {
	.owner = THIS_MODULE,
	.open = iod_open,
	.release = iod_release,
	.poll = iod_poll,
	.read = iod_read,
	.write = iod_write,
	.unlocked_ioctl = iod_ioctl,
	.compat_ioctl = compat_ptr_ioctl,
	.llseek = noop_llseek,
};

/* ------------------------------------------------------------ net devices */

struct shn_netpriv {
	struct shn_iod *iod;
};

static netdev_tx_t shn_net_xmit(struct sk_buff *skb, struct net_device *ndev)
{
	struct shn_netpriv *priv = netdev_priv(ndev);
	struct shn_iod *iod = priv->iod;
	struct shannon *shn = iod->shn;
	struct shn_rb *rb;
	int ret;

	if (shn->state != STATE_ONLINE || !shn->sbd_active ||
	    shn->ch2link[QOS_NORMAL] >= shn->num_links)
		goto drop;
	if (skb_linearize(skb))
		goto drop;
	rb = &shn->links[shn->ch2link[QOS_NORMAL]].rb[UL];
	ret = sbd_tx(shn, rb, skb->data, skb->len, iod->desc->ch);
	if (ret == -ENOSPC) {
		ndev->stats.tx_fifo_errors++;
		goto drop;
	}
	if (ret < 0)
		goto drop;
	ndev->stats.tx_packets++;
	ndev->stats.tx_bytes += skb->len;
	consume_skb(skb);
	return NETDEV_TX_OK;
drop:
	ndev->stats.tx_dropped++;
	kfree_skb(skb);
	return NETDEV_TX_OK;
}

static int shn_net_open(struct net_device *ndev)
{
	struct shn_netpriv *priv = netdev_priv(ndev);

	if (priv->iod->shn->state == STATE_ONLINE)
		netif_carrier_on(ndev);
	else
		netif_carrier_off(ndev);
	netif_start_queue(ndev);
	return 0;
}

static int shn_net_stop(struct net_device *ndev)
{
	netif_stop_queue(ndev);
	return 0;
}

static const struct net_device_ops shn_net_ops = {
	.ndo_open = shn_net_open,
	.ndo_stop = shn_net_stop,
	.ndo_start_xmit = shn_net_xmit,
};

static void shn_net_setup(struct net_device *ndev)
{
	ndev->netdev_ops = &shn_net_ops;
	ndev->type = ARPHRD_RAWIP;
	ndev->flags = IFF_POINTOPOINT | IFF_NOARP;
	ndev->mtu = 1500;
	ndev->min_mtu = 68;
	ndev->max_mtu = 2000;
	ndev->hard_header_len = 0;
	ndev->addr_len = 0;
	ndev->tx_queue_len = 1000;
	ndev->needs_free_netdev = true;
}

/* ------------------------------------------------------------ debugfs */

static int shn_rings_show(struct seq_file *s, void *unused)
{
	struct shannon *shn = s->private;
	unsigned int i, d;

	seq_printf(s, "state %s sbd %d ipc_up %d boot_done %d\n",
		   state_names[shn->state], shn->sbd_active, shn->ipc_up,
		   shn->boot_done);
	seq_printf(s, "ap status %#x cp status %#x ap2cp msg %#x cp2ap msg %#x\n",
		   mbox_get(shn, MBX_AP2CP_STATUS), mbox_get(shn, MBX_CP2AP_STATUS),
		   mbox_get(shn, MBX_AP2CP_MSG), mbox_get(shn, MBX_CP2AP_MSG));
	if (!shn->sbd_active)
		return 0;
	for (i = 0; i < shn->num_links; i++) {
		for (d = UL; d <= DL; d++) {
			struct shn_rb *rb = &shn->links[i].rb[d];

			seq_printf(s, "%u %s ch %3u len %4u size %4u rp %4u wp %4u\n",
				   i, d == UL ? "UL" : "DL", rb->ch, rb->len,
				   rb->buff_size, le16_to_cpu(*rb->rp),
				   le16_to_cpu(*rb->wp));
		}
	}
	return 0;
}
DEFINE_SHOW_ATTRIBUTE(shn_rings);

/* ------------------------------------------------------------ probe */

/*
 * The AT channel as a WWAN port (/dev/wwanNat0), where ModemManager finds
 * it. While the port is open the channel's data goes there and not to the
 * umts_router device.
 */
static int shn_wwan_start(struct wwan_port *port)
{
	struct shn_iod *iod = wwan_port_get_drvdata(port);

	WRITE_ONCE(iod->wwan_on, true);
	return 0;
}

static void shn_wwan_stop(struct wwan_port *port)
{
	struct shn_iod *iod = wwan_port_get_drvdata(port);

	WRITE_ONCE(iod->wwan_on, false);
}

static int shn_wwan_tx(struct wwan_port *port, struct sk_buff *skb)
{
	struct shn_iod *iod = wwan_port_get_drvdata(port);
	int ret;

	if (iod->shn->state != STATE_ONLINE)
		return -ENODEV;
	ret = skb_linearize(skb);
	ret = ret ?: iod_tx(iod, skb->data, skb->len);
	if (!ret)
		consume_skb(skb);
	return ret;
}

static const struct wwan_port_ops shn_wwan_ops = {
	.start = shn_wwan_start,
	.stop = shn_wwan_stop,
	.tx = shn_wwan_tx,
};

/*
 * The AT port exists only while the CP is online, so that ModemManager
 * probes it when it can answer.
 */
static void shn_wwan_work(struct work_struct *work)
{
	struct shannon *shn = container_of(work, struct shannon, wwan_work);
	bool online = READ_ONCE(shn->state) == STATE_ONLINE;
	int i;

	for (i = 0; i < ARRAY_SIZE(shn->iods); i++) {
		struct shn_iod *iod = &shn->iods[i];
		struct wwan_port *port;

		if (!iod->desc || !iod->desc->wwan_at || online == !!iod->wwan)
			continue;
		if (!online) {
			WRITE_ONCE(iod->wwan_on, false);
			wwan_remove_port(iod->wwan);
			iod->wwan = NULL;
			continue;
		}
		port = wwan_create_port(shn->dev, WWAN_PORT_AT, &shn_wwan_ops,
					NULL, iod);
		if (IS_ERR(port))
			dev_err(shn->dev, "%s: WWAN port: %pe\n",
				iod->desc->name, port);
		else
			iod->wwan = port;
	}
}

static void shn_unregister(struct shannon *shn)
{
	int i;

	cancel_work_sync(&shn->wwan_work);
	for (i = 0; i < ARRAY_SIZE(shn->iods); i++) {
		struct shn_iod *iod = &shn->iods[i];

		if (iod->wwan) {
			WRITE_ONCE(iod->wwan_on, false);
			wwan_remove_port(iod->wwan);
			iod->wwan = NULL;
		}
	}

	for (i = 0; i < ARRAY_SIZE(shn->iods); i++) {
		struct shn_iod *iod = &shn->iods[i];

		if (iod->misc.fops)
			misc_deregister(&iod->misc);
		iod->misc.fops = NULL;
		if (iod->ndev)
			unregister_netdev(iod->ndev);
		iod->ndev = NULL;
		skb_queue_purge(&iod->rxq);
	}
	for (i = 0; i < shn->num_links; i++) {
		kfree_skb(shn->links[i].rb[DL].more_skb);
		shn->links[i].rb[DL].more_skb = NULL;
	}
}

static int shn_register(struct shannon *shn)
{
	int i, j, ret;

	memset(shn->ch2link, 0xff, sizeof(shn->ch2link));
	for (i = 0; i < ARRAY_SIZE(shn_iods); i++) {
		const struct shn_iod_desc *d = &shn_iods[i];
		struct shn_iod *iod = &shn->iods[i];
		u8 ch = d->ch;

		iod->desc = d;
		iod->shn = shn;
		skb_queue_head_init(&iod->rxq);
		for (j = 0; j < ARRAY_SIZE(iod->multi_q); j++)
			skb_queue_head_init(&iod->multi_q[j]);
		init_waitqueue_head(&iod->wq);
		if (ch)
			shn->ch2iod[ch] = iod;

		if ((sipc5_ipc_ch(ch) && !sipc_ps_ch(ch)) ||
		    d->format == SHN_MULTI_RAW) {
			struct shn_link *l = &shn->links[shn->num_links];

			/* the first multipdp ring is the high priority one */
			if (d->format == SHN_MULTI_RAW)
				ch = shn->ch2link[QOS_HIPRIO] == 0xff ?
					QOS_HIPRIO : QOS_NORMAL;
			l->ch = ch;
			l->desc = d;
			spin_lock_init(&l->rb[UL].lock);
			spin_lock_init(&l->rb[DL].lock);
			shn->ch2link[ch] = shn->num_links++;
		}
	}

	for (i = 0; i < ARRAY_SIZE(shn_iods); i++) {
		struct shn_iod *iod = &shn->iods[i];

		if (iod->desc->io == SHN_IO_MISC) {
			iod->misc.minor = MISC_DYNAMIC_MINOR;
			iod->misc.name = iod->desc->name;
			iod->misc.fops = &iod_fops;
			iod->misc.mode = 0660;
			ret = misc_register(&iod->misc);
			if (ret) {
				iod->misc.fops = NULL;
				goto err;
			}

		} else if (iod->desc->io == SHN_IO_NET) {
			struct net_device *ndev;
			struct shn_netpriv *priv;

			ndev = alloc_netdev(sizeof(*priv), iod->desc->name,
					    NET_NAME_PREDICTABLE, shn_net_setup);
			if (!ndev) {
				ret = -ENOMEM;
				goto err;
			}
			priv = netdev_priv(ndev);
			priv->iod = iod;
			SET_NETDEV_DEV(ndev, shn->dev);
			ret = register_netdev(ndev);
			if (ret) {
				free_netdev(ndev);
				goto err;
			}
			netif_carrier_off(ndev);
			iod->ndev = ndev;
		}
	}
	return 0;
err:
	shn_unregister(shn);
	return ret;
}

static int shn_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct gpio_descs *revs;
	struct shannon *shn;
	struct resource res;
	int i, ret;

	shn = devm_kzalloc(dev, sizeof(*shn), GFP_KERNEL);
	if (!shn)
		return -ENOMEM;
	shn->dev = dev;
	spin_lock_init(&shn->mbox_lock);
	spin_lock_init(&shn->msgq_lock);
	INIT_KFIFO(shn->msgq);
	mutex_init(&shn->lock);
	init_completion(&shn->init_cmpl);
	platform_set_drvdata(pdev, shn);

	shn->mbox = devm_platform_ioremap_resource(pdev, 0);
	if (IS_ERR(shn->mbox))
		return PTR_ERR(shn->mbox);

	shn->pmu = syscon_regmap_lookup_by_phandle(dev->of_node,
						   "samsung,pmu-syscon");
	if (IS_ERR(shn->pmu))
		return dev_err_probe(dev, PTR_ERR(shn->pmu), "no PMU\n");

	shn->ap2cp_cfg = devm_platform_ioremap_resource_byname(pdev, "ap2cp-cfg");
	if (IS_ERR(shn->ap2cp_cfg))
		return PTR_ERR(shn->ap2cp_cfg);

	/* cp_rmem: CP + VSS images */
	ret = of_reserved_mem_region_to_resource(dev->of_node, 0, &res);
	if (ret)
		return dev_err_probe(dev, ret, "no memory-region 0\n");
	shn->shm_phys = res.start;
	shn->shm_size = resource_size(&res);
	if (shn->shm_size < SHM_BOOT_SIZE)
		return dev_err_probe(dev, -EINVAL, "memory region 0 too small\n");
	shn->shm = devm_memremap(dev, res.start, shn->shm_size, MEMREMAP_WC);
	if (IS_ERR(shn->shm))
		return PTR_ERR(shn->shm);

	/* cp_rmem1: the IPC region at its start (PKTPROC etc. follow) */
	ret = of_reserved_mem_region_to_resource(dev->of_node, 1, &res);
	if (ret)
		return dev_err_probe(dev, ret, "no memory-region 1\n");
	shn->ipc_phys = res.start;
	shn->rmem1_size = resource_size(&res);
	if (shn->rmem1_size < SHM_IPC_SIZE)
		return dev_err_probe(dev, -EINVAL, "memory region 1 too small\n");
	shn->ipc = devm_memremap(dev, res.start, SHM_IPC_SIZE, MEMREMAP_WC);
	if (IS_ERR(shn->ipc))
		return PTR_ERR(shn->ipc);

	revs = devm_gpiod_get_array_optional(dev, "hw-rev", GPIOD_IN);
	if (IS_ERR(revs))
		return PTR_ERR(revs);
	if (revs) {
		for (i = 0; i < revs->ndescs; i++)
			if (gpiod_get_value_cansleep(revs->desc[i]) > 0)
				shn->hw_rev |= BIT(i);
	}

	shn->irq_mbox = platform_get_irq_byname(pdev, "mailbox");
	if (shn->irq_mbox < 0)
		return shn->irq_mbox;
	shn->irq_cp_active = platform_get_irq_byname_optional(pdev, "cp-active");
	shn->irq_cp_reset_req = platform_get_irq_byname_optional(pdev,
								 "cp-reset-req");

	INIT_WORK(&shn->wwan_work, shn_wwan_work);
	ret = shn_register(shn);
	if (ret)
		return ret;

	mbox_hw_init(shn);
	ret = devm_request_threaded_irq(dev, shn->irq_mbox, mbox_hardirq,
					mbox_thread, IRQF_ONESHOT,
					dev_name(dev), shn);
	if (ret)
		goto err;
	if (shn->irq_cp_active > 0) {
		ret = devm_request_threaded_irq(dev, shn->irq_cp_active, NULL,
						cp_active_irq,
						IRQF_ONESHOT | IRQF_NO_AUTOEN,
						"cp-active", shn);
		if (ret)
			goto err;
	}
	if (shn->irq_cp_reset_req > 0) {
		ret = devm_request_threaded_irq(dev, shn->irq_cp_reset_req,
						NULL, cp_reset_req_irq,
						IRQF_ONESHOT | IRQF_NO_AUTOEN,
						"cp-reset-req", shn);
		if (ret)
			goto err;
	}

	shn->debugfs = debugfs_create_dir("shannon", NULL);
	debugfs_create_file("rings", 0400, shn->debugfs, shn, &shn_rings_fops);

	dev_info(dev, "CP images %pa + %#zx, IPC %pa, hw rev %#x, %u SBD channels\n",
		 &shn->shm_phys, shn->shm_size, &shn->ipc_phys, shn->hw_rev,
		 shn->num_links);
	/* read-only at probe: PMU registers, no secure monitor call */
	cp_print_pmu(shn);
	if (cp_get_power_status(shn) > 0)
		dev_warn(dev, "CP is powered at probe; left as it is\n");
	return 0;
err:
	shn_unregister(shn);
	return ret;
}

static void shn_remove(struct platform_device *pdev)
{
	struct shannon *shn = platform_get_drvdata(pdev);

	debugfs_remove_recursive(shn->debugfs);
	if (shn->state != STATE_OFFLINE && cp_get_power_status(shn) > 0) {
		/* leave it in reset: the next MODEM_ON powers it up again */
		mbox_int(shn, INT_AP2CP_WAKEUP);
		fsleep(5000);
		cp_power_off(shn);
	}
	writel(readl(shn->mbox + MCU_IPC_INTMR0) | (CP2AP_IRQS << 16),
	       shn->mbox + MCU_IPC_INTMR0);
	shn_unregister(shn);
}

static const struct of_device_id shn_of_match[] = {
	{ .compatible = "samsung,exynos2100-shannon-modem" },
	{ }
};
MODULE_DEVICE_TABLE(of, shn_of_match);

static struct platform_driver shn_driver = {
	.probe = shn_probe,
	.remove = shn_remove,
	.driver = {
		.name = "samsung-shannon-e2100",
		.of_match_table = shn_of_match,
	},
};
module_platform_driver(shn_driver);

MODULE_DESCRIPTION("Samsung Shannon modem (Exynos 2100) shared memory interface");
MODULE_LICENSE("GPL");
