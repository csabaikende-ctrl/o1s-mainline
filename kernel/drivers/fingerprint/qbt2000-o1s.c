// SPDX-License-Identifier: GPL-2.0
/*
 * Qualcomm QBT2000/QBT2608 ultrasonic fingerprint sensor, Galaxy S21 (o1s).
 *
 * Port of Samsung's qbt2000_common.c (Copyright (C) 2018 Samsung
 * Electronics, GPL-2.0, from the SM-G991B kernel source) to current
 * kernel APIs. It keeps the user interface the stock fingerprint HAL and
 * TEEGRIS trusted app expect:
 *
 *   /dev/qbt2000_fd   finger down/up events from the WUHB line
 *   /dev/qbt2000_ipc  "firmware needs attention" events from the IPC line
 *   ioctls 21..38, 105 (same numbers and argument layout as stock)
 *   /sys/class/fingerprint/fingerprint/{vendor,name,position,...}
 *
 * The sensor's SPI bus belongs to the secure world (TEEGRIS); this driver
 * never touches it. It only switches the sensor's 1.8 V supply, the SPI
 * clocks when they are described (the TA asks for them), the pin states,
 * and forwards the two interrupt lines. Without TEEGRIS (tzdev) and the
 * stock trusted app nothing can read a fingerprint image.
 *
 * Differences from stock: descriptor GPIOs, devm resources, optional
 * clocks/pinctrl (the o1s port has no driver for the 0x1a330000 clock
 * controller yet), no CPU boost hooks (FP_CPU_SPEEDUP returns 0), no
 * spidev factory node, no debug timer, no battery-driver hooks.
 */
#include <linux/atomic.h>
#include <linux/cdev.h>
#include <linux/clk.h>
#include <linux/delay.h>
#include <linux/device.h>
#include <linux/fs.h>
#include <linux/gpio/consumer.h>
#include <linux/interrupt.h>
#include <linux/kfifo.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/of.h>
#include <linux/pinctrl/consumer.h>
#include <linux/platform_device.h>
#include <linux/pm_wakeup.h>
#include <linux/poll.h>
#include <linux/regulator/consumer.h>
#include <linux/slab.h>
#include <linux/uaccess.h>
#include <linux/wait.h>
#include <linux/workqueue.h>

#define QBT_DEV			"qbt2000"
#define QBT_VENDOR		"QCOM"
#define QBT_MAX_EVENTS		128
#define QBT_WAKE_MS		500
#define QBT_SPI_SPEED_DEFAULT	35000000

#define MINOR_NUM_FD		0
#define MINOR_NUM_IPC		1

/* ioctl numbers, unchanged from the stock driver (plain numbers, no _IO) */
enum qbt_cmd {
	QBT2000_POWER_CONTROL = 21,
	QBT2000_ENABLE_SPI_CLOCK = 22,
	QBT2000_DISABLE_SPI_CLOCK = 23,
	QBT2000_ENABLE_IPC = 24,
	QBT2000_DISABLE_IPC = 25,
	QBT2000_ENABLE_WUHB = 26,
	QBT2000_DISABLE_WUHB = 27,
	QBT2000_CPU_SPEEDUP = 28,
	QBT2000_SET_SENSOR_TYPE = 29,
	QBT2000_SET_LOCKSCREEN = 30,
	QBT2000_SENSOR_RESET = 31,
	QBT2000_SENSOR_TEST = 32,
	QBT2000_NOISE_REQUEST_STOP = 33,
	QBT2000_NOISE_REQUEST_START = 34,
	QBT2000_NOISE_STATUS_GET = 35,
	QBT2000_NOISE_I2C_RESULT_GET = 36,
	QBT2000_NOISE_REQUEST_STATUS = 37,
	QBT2000_GET_MODELINFO = 38,
	QBT2000_IS_WHUB_CONNECTED = 105,
};

enum qbt_fw_event {
	FW_EVENT_FINGER_DOWN = 1,
	FW_EVENT_FINGER_UP = 2,
	FW_EVENT_CBGE_REQUIRED = 3,
};

/* sensor type values the HAL reports back (stock fingerprint.h) */
enum { SENSOR_OOO = -2, SENSOR_UNKNOWN, SENSOR_FAILED, SENSOR_OK };
static const char * const sensor_status[] = { "ooo", "unknown", "failed", "okay" };

struct qbt_line {
	struct gpio_desc *gpio;
	int irq;
	bool enabled;
};

struct qbt {
	struct device *dev;
	struct device *fp_dev;
	struct class *cls;
	dev_t devt;
	struct cdev cdev_fd, cdev_ipc;
	atomic_t fd_available, ipc_available;

	struct mutex ioctl_lock;
	struct mutex fd_lock, ipc_lock;
	DECLARE_KFIFO(fd_events, enum qbt_fw_event, QBT_MAX_EVENTS);
	DECLARE_KFIFO(ipc_events, enum qbt_fw_event, QBT_MAX_EVENTS);
	wait_queue_head_t wq_fd, wq_ipc;

	struct qbt_line wuhb, ipc;
	struct work_struct wuhb_work;
	int last_finger_state;

	struct regulator *vdd;
	bool ldo_on;
	struct clk *pclk, *sclk;
	bool clk_on;
	u32 spi_speed;
	struct pinctrl *pinctrl;
	struct pinctrl_state *pins_on, *pins_off;

	struct wakeup_source *ws_signal, *ws_spi;

	int sensortype;
	int cbge_count, wuhb_count, reset_count;
	const char *position, *model_info, *chipid;
};

/* ---- power, clocks, lines ---------------------------------------------- */

static void qbt_select_pins(struct qbt *q, bool on)
{
	struct pinctrl_state *s = on ? q->pins_on : q->pins_off;

	if (s && pinctrl_select_state(q->pinctrl, s))
		dev_warn(q->dev, "pin state %s failed\n", on ? "on" : "off");
}

static int qbt_power(struct qbt *q, bool on)
{
	int ret = 0;

	if (q->ldo_on == on)
		return 0;
	if (q->vdd) {
		ret = on ? regulator_enable(q->vdd) : regulator_disable(q->vdd);
		if (ret) {
			dev_err(q->dev, "supply %s failed: %d\n", on ? "on" : "off", ret);
			return ret;
		}
		if (on)
			usleep_range(2000, 2050);
	}
	qbt_select_pins(q, on);
	q->ldo_on = on;
	dev_info(q->dev, "power %s\n", on ? "on" : "off");
	return 0;
}

static int qbt_spi_clock(struct qbt *q, bool on)
{
	int ret;

	qbt_select_pins(q, on);
	if (q->clk_on == on)
		return 0;
	if (on) {
		ret = clk_prepare_enable(q->pclk);
		if (ret)
			return ret;
		ret = clk_prepare_enable(q->sclk);
		if (ret) {
			clk_disable_unprepare(q->pclk);
			return ret;
		}
		/* the SPI block divides its input clock by 4 */
		if (q->sclk && clk_get_rate(q->sclk) != q->spi_speed * 4UL &&
		    clk_set_rate(q->sclk, q->spi_speed * 4UL))
			dev_warn(q->dev, "could not set SPI clock to %u\n", q->spi_speed);
		__pm_stay_awake(q->ws_spi);
	} else {
		clk_disable_unprepare(q->sclk);
		clk_disable_unprepare(q->pclk);
		__pm_relax(q->ws_spi);
	}
	q->clk_on = on;
	return 0;
}

static int qbt_line_set(struct qbt *q, struct qbt_line *l, bool on)
{
	if (!l->gpio)
		return 0;
	if (l->enabled == on)
		return -EINVAL;		/* stock returns EINVAL on a repeat */
	if (on) {
		enable_irq(l->irq);
		enable_irq_wake(l->irq);
	} else {
		disable_irq_wake(l->irq);
		disable_irq(l->irq);
	}
	l->enabled = on;
	return 0;
}

static int qbt_finger_state(struct qbt *q)
{
	/* gpiod applies ACTIVE_LOW from the device tree */
	return gpiod_get_value_cansleep(q->wuhb.gpio) ? 1 : 0;
}

static void qbt_report_finger(struct qbt *q)
{
	int state = qbt_finger_state(q);
	enum qbt_fw_event ev;

	if (state == q->last_finger_state)
		return;
	q->last_finger_state = state;
	ev = state ? FW_EVENT_FINGER_DOWN : FW_EVENT_FINGER_UP;

	mutex_lock(&q->fd_lock);
	kfifo_reset(&q->fd_events);	/* only the latest state matters */
	kfifo_put(&q->fd_events, ev);
	mutex_unlock(&q->fd_lock);
	wake_up_interruptible(&q->wq_fd);
	dev_dbg(q->dev, "finger %s\n", state ? "down" : "up");
}

static int qbt_wuhb_enable(struct qbt *q, bool on)
{
	int ret = qbt_line_set(q, &q->wuhb, on);

	/* a finger that left while the line was off still needs an UP event */
	if (!ret && on && q->last_finger_state == 1 && qbt_finger_state(q) == 0) {
		pm_wakeup_ws_event(q->ws_signal, QBT_WAKE_MS, false);
		schedule_work(&q->wuhb_work);
	}
	return ret;
}

static void qbt_wuhb_work(struct work_struct *work)
{
	qbt_report_finger(container_of(work, struct qbt, wuhb_work));
}

static irqreturn_t qbt_wuhb_irq(int irq, void *data)
{
	struct qbt *q = data;

	q->wuhb_count++;
	pm_wakeup_ws_event(q->ws_signal, QBT_WAKE_MS, false);
	schedule_work(&q->wuhb_work);
	return IRQ_HANDLED;
}

static irqreturn_t qbt_ipc_irq(int irq, void *data)
{
	struct qbt *q = data;

	pm_wakeup_ws_event(q->ws_signal, QBT_WAKE_MS, false);
	mutex_lock(&q->ipc_lock);
	if (!kfifo_put(&q->ipc_events, FW_EVENT_CBGE_REQUIRED))
		dev_warn_ratelimited(q->dev, "ipc event queue full\n");
	q->cbge_count++;
	mutex_unlock(&q->ipc_lock);
	wake_up_interruptible(&q->wq_ipc);
	return IRQ_HANDLED;
}

/* ---- character devices --------------------------------------------------- */

static int qbt_open(struct inode *inode, struct file *f)
{
	struct qbt *q;
	atomic_t *avail;

	switch (iminor(inode)) {
	case MINOR_NUM_FD:
		q = container_of(inode->i_cdev, struct qbt, cdev_fd);
		avail = &q->fd_available;
		break;
	case MINOR_NUM_IPC:
		q = container_of(inode->i_cdev, struct qbt, cdev_ipc);
		avail = &q->ipc_available;
		break;
	default:
		return -EINVAL;
	}
	if (!atomic_dec_and_test(avail)) {	/* one opener at a time */
		atomic_inc(avail);
		return -EBUSY;
	}
	f->private_data = q;
	return 0;
}

static int qbt_release(struct inode *inode, struct file *f)
{
	struct qbt *q = f->private_data;

	atomic_inc(iminor(inode) == MINOR_NUM_FD ? &q->fd_available : &q->ipc_available);
	return 0;
}

static long qbt_ioctl(struct file *f, unsigned int cmd, unsigned long arg)
{
	struct qbt *q = f->private_data;
	void __user *uarg = (void __user *)arg;
	char model[10] = { };
	int data = 0;
	long ret = 0;

	switch (cmd) {
	case QBT2000_POWER_CONTROL:
	case QBT2000_CPU_SPEEDUP:
	case QBT2000_SET_SENSOR_TYPE:
	case QBT2000_SENSOR_TEST:
		if (copy_from_user(&data, uarg, sizeof(data)))
			return -EFAULT;
		break;
	}

	mutex_lock(&q->ioctl_lock);
	switch (cmd) {
	case QBT2000_IS_WHUB_CONNECTED:
	case QBT2000_SET_LOCKSCREEN:
	case QBT2000_CPU_SPEEDUP:		/* no boost hook on this port */
	case QBT2000_SENSOR_TEST:
	case QBT2000_NOISE_REQUEST_STOP:
	case QBT2000_NOISE_REQUEST_START:
	case QBT2000_NOISE_STATUS_GET:
	case QBT2000_NOISE_I2C_RESULT_GET:
	case QBT2000_NOISE_REQUEST_STATUS:
		break;
	case QBT2000_POWER_CONTROL:
		qbt_power(q, !!data);	/* stock ignores the result here too */
		break;
	case QBT2000_ENABLE_SPI_CLOCK:
		ret = qbt_spi_clock(q, true);
		break;
	case QBT2000_DISABLE_SPI_CLOCK:
		ret = qbt_spi_clock(q, false);
		break;
	case QBT2000_ENABLE_IPC:
		ret = qbt_line_set(q, &q->ipc, true);
		break;
	case QBT2000_DISABLE_IPC:
		ret = qbt_line_set(q, &q->ipc, false);
		break;
	case QBT2000_ENABLE_WUHB:
		ret = qbt_wuhb_enable(q, true);
		break;
	case QBT2000_DISABLE_WUHB:
		ret = qbt_line_set(q, &q->wuhb, false);
		break;
	case QBT2000_SET_SENSOR_TYPE:
		if (data < SENSOR_OOO) {
			q->sensortype = SENSOR_UNKNOWN;
		} else if (!(data == SENSOR_OOO && q->sensortype == SENSOR_FAILED)) {
			q->sensortype = data;
		}
		dev_info(q->dev, "sensor type: %s\n", q->sensortype > 0 ? q->chipid :
			 sensor_status[q->sensortype + 2]);
		break;
	case QBT2000_SENSOR_RESET:
		q->reset_count++;
		dev_warn(q->dev, "sensor reset requested\n");
		break;
	case QBT2000_GET_MODELINFO:
		/* stock copies exactly 10 bytes */
		strscpy_pad(model, q->model_info, sizeof(model));
		if (copy_to_user(uarg, model, sizeof(model)))
			ret = -EFAULT;
		break;
	default:
		ret = -ENOIOCTLCMD;
	}
	mutex_unlock(&q->ioctl_lock);
	return ret;
}

static bool qbt_has_event(struct qbt *q, int minor)
{
	bool ret;

	if (minor == MINOR_NUM_FD) {
		mutex_lock(&q->fd_lock);
		ret = !kfifo_is_empty(&q->fd_events);
		mutex_unlock(&q->fd_lock);
	} else {
		mutex_lock(&q->ipc_lock);
		ret = !kfifo_is_empty(&q->ipc_events);
		mutex_unlock(&q->ipc_lock);
	}
	return ret;
}

static ssize_t qbt_read(struct file *f, char __user *buf, size_t cnt, loff_t *ppos)
{
	struct qbt *q = f->private_data;
	int minor = iminor(file_inode(f));
	wait_queue_head_t *wq = minor == MINOR_NUM_FD ? &q->wq_fd : &q->wq_ipc;
	enum qbt_fw_event ev;
	int got;

	if (cnt < sizeof(ev))
		return -EINVAL;

	while (!qbt_has_event(q, minor)) {
		if (f->f_flags & O_NONBLOCK)
			return -EAGAIN;
		if (wait_event_interruptible(*wq, qbt_has_event(q, minor)))
			return -ERESTARTSYS;
	}

	if (minor == MINOR_NUM_FD) {
		mutex_lock(&q->fd_lock);
		got = kfifo_get(&q->fd_events, &ev);
		mutex_unlock(&q->fd_lock);
	} else {
		mutex_lock(&q->ipc_lock);
		got = kfifo_get(&q->ipc_events, &ev);
		mutex_unlock(&q->ipc_lock);
	}
	if (!got)
		return -EAGAIN;		/* another reader took it */
	if (copy_to_user(buf, &ev, sizeof(ev)))
		return -EFAULT;
	/* stock returns 0 (not the byte count) on success; the HAL relies on it */
	return 0;
}

static __poll_t qbt_poll(struct file *f, struct poll_table_struct *wait)
{
	struct qbt *q = f->private_data;
	int minor = iminor(file_inode(f));

	poll_wait(f, minor == MINOR_NUM_FD ? &q->wq_fd : &q->wq_ipc, wait);
	return qbt_has_event(q, minor) ? EPOLLIN | EPOLLRDNORM : 0;
}

static const struct file_operations qbt_fops = {
	.owner = THIS_MODULE,
	.open = qbt_open,
	.release = qbt_release,
	.unlocked_ioctl = qbt_ioctl,
	.compat_ioctl = compat_ptr_ioctl,
	.read = qbt_read,
	.poll = qbt_poll,
};

/* ---- sysfs (/sys/class/fingerprint/fingerprint) -------------------------- */

static ssize_t vendor_show(struct device *d, struct device_attribute *a, char *buf)
{
	return sysfs_emit(buf, "%s\n", QBT_VENDOR);
}

static ssize_t name_show(struct device *d, struct device_attribute *a, char *buf)
{
	struct qbt *q = dev_get_drvdata(d);

	return sysfs_emit(buf, "%s\n", q->chipid);
}

static ssize_t adm_show(struct device *d, struct device_attribute *a, char *buf)
{
	return sysfs_emit(buf, "1\n");		/* DETECT_ADM */
}

static ssize_t bfs_values_show(struct device *d, struct device_attribute *a, char *buf)
{
	struct qbt *q = dev_get_drvdata(d);

	return sysfs_emit(buf, "\"FP_SPICLK\":\"%u\"\n", q->spi_speed);
}

static ssize_t type_check_show(struct device *d, struct device_attribute *a, char *buf)
{
	struct qbt *q = dev_get_drvdata(d);

	return sysfs_emit(buf, "%d\n", q->sensortype);
}

static ssize_t position_show(struct device *d, struct device_attribute *a, char *buf)
{
	struct qbt *q = dev_get_drvdata(d);

	return sysfs_emit(buf, "%s\n", q->position);
}

static ssize_t wuhbtest_show(struct device *d, struct device_attribute *a, char *buf)
{
	struct qbt *q = dev_get_drvdata(d);

	/* 1 = line reads "no finger", as the factory test expects */
	return sysfs_emit(buf, "%d\n", qbt_finger_state(q) == 0);
}

#define QBT_COUNTER_ATTR(_name, _field)						\
static ssize_t _name##_show(struct device *d, struct device_attribute *a,	\
			    char *buf)						\
{										\
	struct qbt *q = dev_get_drvdata(d);					\
	return sysfs_emit(buf, "%d\n", q->_field);				\
}										\
static ssize_t _name##_store(struct device *d, struct device_attribute *a,	\
			     const char *buf, size_t n)				\
{										\
	struct qbt *q = dev_get_drvdata(d);					\
	if (sysfs_streq(buf, "c"))						\
		q->_field = 0;							\
	return n;								\
}										\
static DEVICE_ATTR_RW(_name)

QBT_COUNTER_ATTR(cbgecnt, cbge_count);
QBT_COUNTER_ATTR(intcnt, wuhb_count);
QBT_COUNTER_ATTR(resetcnt, reset_count);
static DEVICE_ATTR_RO(vendor);
static DEVICE_ATTR_RO(name);
static DEVICE_ATTR_RO(adm);
static DEVICE_ATTR_RO(bfs_values);
static DEVICE_ATTR_RO(type_check);
static DEVICE_ATTR_RO(position);
static DEVICE_ATTR_RO(wuhbtest);

static struct attribute *qbt_attrs[] = {
	&dev_attr_vendor.attr, &dev_attr_name.attr, &dev_attr_adm.attr,
	&dev_attr_bfs_values.attr, &dev_attr_type_check.attr,
	&dev_attr_position.attr, &dev_attr_cbgecnt.attr, &dev_attr_intcnt.attr,
	&dev_attr_resetcnt.attr, &dev_attr_wuhbtest.attr, NULL,
};
ATTRIBUTE_GROUPS(qbt);

static const struct class fingerprint_class = {
	.name = "fingerprint",
};

/* ---- probe --------------------------------------------------------------- */

static int qbt_setup_line(struct qbt *q, struct qbt_line *l, const char *con,
			  irq_handler_t thread, unsigned long flags)
{
	int ret;

	l->gpio = devm_gpiod_get(q->dev, con, GPIOD_IN);
	if (IS_ERR(l->gpio))
		return dev_err_probe(q->dev, PTR_ERR(l->gpio), "no %s gpio\n", con);
	l->irq = gpiod_to_irq(l->gpio);
	if (l->irq < 0)
		return dev_err_probe(q->dev, l->irq, "no irq for %s\n", con);
	/* stays off until the HAL enables it, as on stock */
	ret = devm_request_threaded_irq(q->dev, l->irq, NULL, thread,
					flags | IRQF_ONESHOT | IRQF_NO_AUTOEN,
					con, q);
	if (ret)
		return dev_err_probe(q->dev, ret, "irq for %s\n", con);
	l->enabled = false;
	return 0;
}

static void qbt_chrdev_cleanup(void *data)
{
	struct qbt *q = data;

	device_destroy(q->cls, MKDEV(MAJOR(q->devt), MINOR_NUM_IPC));
	device_destroy(q->cls, MKDEV(MAJOR(q->devt), MINOR_NUM_FD));
	class_destroy(q->cls);
	cdev_del(&q->cdev_ipc);
	cdev_del(&q->cdev_fd);
	unregister_chrdev_region(q->devt, 2);
}

static int qbt_chrdev_init(struct qbt *q)
{
	struct device *d;
	int ret;

	ret = alloc_chrdev_region(&q->devt, 0, 2, QBT_DEV);
	if (ret)
		return ret;
	cdev_init(&q->cdev_fd, &qbt_fops);
	cdev_init(&q->cdev_ipc, &qbt_fops);
	q->cdev_fd.owner = q->cdev_ipc.owner = THIS_MODULE;
	ret = cdev_add(&q->cdev_fd, MKDEV(MAJOR(q->devt), MINOR_NUM_FD), 1);
	if (ret)
		goto err_region;
	ret = cdev_add(&q->cdev_ipc, MKDEV(MAJOR(q->devt), MINOR_NUM_IPC), 1);
	if (ret)
		goto err_fd;
	q->cls = class_create(QBT_DEV);
	if (IS_ERR(q->cls)) {
		ret = PTR_ERR(q->cls);
		goto err_ipc;
	}
	d = device_create(q->cls, q->dev, MKDEV(MAJOR(q->devt), MINOR_NUM_FD),
			  q, "%s_fd", QBT_DEV);
	if (IS_ERR(d)) {
		ret = PTR_ERR(d);
		goto err_class;
	}
	d = device_create(q->cls, q->dev, MKDEV(MAJOR(q->devt), MINOR_NUM_IPC),
			  q, "%s_ipc", QBT_DEV);
	if (IS_ERR(d)) {
		ret = PTR_ERR(d);
		device_destroy(q->cls, MKDEV(MAJOR(q->devt), MINOR_NUM_FD));
		goto err_class;
	}
	return devm_add_action_or_reset(q->dev, qbt_chrdev_cleanup, q);

err_class:
	class_destroy(q->cls);
err_ipc:
	cdev_del(&q->cdev_ipc);
err_fd:
	cdev_del(&q->cdev_fd);
err_region:
	unregister_chrdev_region(q->devt, 2);
	return ret;
}

static void qbt_wakeup_cleanup(void *data)
{
	struct qbt *q = data;

	wakeup_source_unregister(q->ws_spi);
	wakeup_source_unregister(q->ws_signal);
}

static void qbt_fpdev_cleanup(void *data)
{
	struct qbt *q = data;

	device_unregister(q->fp_dev);
}

static int qbt_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct device_node *np = dev->of_node;
	struct qbt *q;
	int ret;

	q = devm_kzalloc(dev, sizeof(*q), GFP_KERNEL);
	if (!q)
		return -ENOMEM;
	q->dev = dev;
	platform_set_drvdata(pdev, q);
	atomic_set(&q->fd_available, 1);
	atomic_set(&q->ipc_available, 1);
	mutex_init(&q->ioctl_lock);
	mutex_init(&q->fd_lock);
	mutex_init(&q->ipc_lock);
	INIT_KFIFO(q->fd_events);
	INIT_KFIFO(q->ipc_events);
	init_waitqueue_head(&q->wq_fd);
	init_waitqueue_head(&q->wq_ipc);
	INIT_WORK(&q->wuhb_work, qbt_wuhb_work);
	q->sensortype = SENSOR_UNKNOWN;

	if (of_property_read_string(np, "samsung,position", &q->position))
		q->position = "13.77,0.00,9.00,4.00,14.80,14.80,11.00,11.00,5.00";
	if (of_property_read_string(np, "samsung,modelinfo", &q->model_info))
		q->model_info = "NONE";
	if (of_property_read_string(np, "samsung,chipid", &q->chipid))
		q->chipid = "QBT2608";
	if (of_property_read_u32(np, "spi-max-frequency", &q->spi_speed))
		q->spi_speed = QBT_SPI_SPEED_DEFAULT;

	q->vdd = devm_regulator_get_optional(dev, "vdd-btp");
	if (IS_ERR(q->vdd)) {
		if (PTR_ERR(q->vdd) != -ENODEV)
			return dev_err_probe(dev, PTR_ERR(q->vdd), "vdd-btp supply\n");
		q->vdd = NULL;
	}
	q->pclk = devm_clk_get_optional(dev, "gate_spi_clk");
	if (IS_ERR(q->pclk))
		return dev_err_probe(dev, PTR_ERR(q->pclk), "gate_spi_clk\n");
	q->sclk = devm_clk_get_optional(dev, "ipclk_spi");
	if (IS_ERR(q->sclk))
		return dev_err_probe(dev, PTR_ERR(q->sclk), "ipclk_spi\n");

	q->pinctrl = devm_pinctrl_get(dev);
	if (IS_ERR(q->pinctrl)) {
		if (PTR_ERR(q->pinctrl) == -EPROBE_DEFER)
			return -EPROBE_DEFER;
		q->pinctrl = NULL;
	} else {
		q->pins_on = pinctrl_lookup_state(q->pinctrl, "pins_poweron");
		q->pins_off = pinctrl_lookup_state(q->pinctrl, "pins_poweroff");
		if (IS_ERR(q->pins_on))
			q->pins_on = NULL;
		if (IS_ERR(q->pins_off))
			q->pins_off = NULL;
	}

	ret = qbt_setup_line(q, &q->wuhb, "wuhb", qbt_wuhb_irq,
			     IRQF_TRIGGER_RISING | IRQF_TRIGGER_FALLING);
	if (ret)
		return ret;
	ret = qbt_setup_line(q, &q->ipc, "ipc", qbt_ipc_irq, IRQF_TRIGGER_FALLING);
	if (ret)
		return ret;

	q->ws_signal = wakeup_source_register(dev, "qbt2000_signal_lock");
	q->ws_spi = wakeup_source_register(dev, "qbt2000_spi_lock");
	ret = devm_add_action_or_reset(dev, qbt_wakeup_cleanup, q);
	if (ret)
		return ret;
	device_init_wakeup(dev, true);

	ret = qbt_chrdev_init(q);
	if (ret)
		return dev_err_probe(dev, ret, "char devices\n");

	q->fp_dev = device_create_with_groups(&fingerprint_class, dev, 0, q,
					      qbt_groups, "fingerprint");
	if (IS_ERR(q->fp_dev))
		return dev_err_probe(dev, PTR_ERR(q->fp_dev), "fingerprint class\n");
	ret = devm_add_action_or_reset(dev, qbt_fpdev_cleanup, q);
	if (ret)
		return ret;

	dev_info(dev, "%s ready (supply %s, spi clocks %s, model %s)\n", q->chipid,
		 q->vdd ? "yes" : "none", q->sclk ? "yes" : "none", q->model_info);
	return 0;
}

static void qbt_remove(struct platform_device *pdev)
{
	struct qbt *q = platform_get_drvdata(pdev);

	if (q->wuhb.enabled)
		qbt_line_set(q, &q->wuhb, false);
	if (q->ipc.enabled)
		qbt_line_set(q, &q->ipc, false);
	cancel_work_sync(&q->wuhb_work);
	qbt_spi_clock(q, false);
	qbt_power(q, false);
}

static const struct of_device_id qbt_of_match[] = {
	{ .compatible = "qcom,qbt2000" },
	{ }
};
MODULE_DEVICE_TABLE(of, qbt_of_match);

static struct platform_driver qbt_driver = {
	.probe = qbt_probe,
	.remove = qbt_remove,
	.driver = {
		.name = "qbt2000-o1s",
		.of_match_table = qbt_of_match,
	},
};

static int __init qbt_init(void)
{
	int ret = class_register(&fingerprint_class);

	if (ret)
		return ret;
	ret = platform_driver_register(&qbt_driver);
	if (ret)
		class_unregister(&fingerprint_class);
	return ret;
}
module_init(qbt_init);

static void __exit qbt_exit(void)
{
	platform_driver_unregister(&qbt_driver);
	class_unregister(&fingerprint_class);
}
module_exit(qbt_exit);

MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("QBT2000/QBT2608 fingerprint sensor control (Galaxy S21), port of Samsung's qbt2000 driver");
