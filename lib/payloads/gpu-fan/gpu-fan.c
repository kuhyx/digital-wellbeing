// SPDX-License-Identifier: GPL-2.0
/*
 * Fans, power limit and temperatures of an NVIDIA card that nouveau runs through the GSP
 * firmware, as a normal hwmon device ("gpufan").
 *
 * nouveau has no fan control for these cards: the firmware owns the fans.
 * The firmware does take fan commands, but nouveau never sends them. This
 * module sends them over nouveau's own channel to the firmware.
 *
 * NVIDIA does not publish these commands. Numbers and layouts were read out of
 * libnvidia-ml 570.144 and belong to exactly that firmware, so load.sh checks
 * the version. offsets.h holds nouveau's private struct offsets; load.sh takes
 * them from the running nouveau, so they always fit the kernel.
 */
#include <linux/hwmon.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/pci.h>
#include <linux/slab.h>

#include "offsets.h"

#define THERMAL_STATUS	0x2080852b
#define POWER_GET	0x2080a61a
#define POWER_SET	0x2080e61b
#define FAN_STATUS	0x2080852f
#define FAN_GET		0x20808530
#define FAN_SET		0x2080c531

#define THERMAL_POLICIES 0x1f	/* GPU, hot spot, target, hot spot, memory */
#define FANS		0x3
#define BOARD_POLICY	2	/* the whole card; the clocks give way to it */
#define POWER_MIN_MW	100000
#define POWER_MAX_MW	350000

struct thermal_status {
	u32 unused0[2], mask;
	u8 unused1[0x114 - 0xc];
	struct { u32 type, temp; u8 unused[0xa0 - 8]; } policy[16];
};

struct power_control {
	u32 unused0[4], mask;
	struct { u32 type, limit_mw; u8 unused[0x7c - 8]; } policy[32];
	u8 unused1[0x1150 - 0xf94];
};

struct fan_status {
	u32 unused0, mask;
	struct { u32 type, rpm, min, max, level; u8 unused[0x30 - 20]; } fan[16];
};

struct fan_control {
	u32 unused0[2], mask;
	u8 defaults, unused1[3];
	struct {
		u32 unused0[3];
		u8 manual, unused1[3];
		u32 level;
		u8 unused2[0x38 - 20];
	} fan[16];
};

/* The start of nouveau's structs; the rest is reached through offsets.h. */
struct rm_object {
	void *client;
	struct rm_object *parent;
	u32 handle;
};

struct rm_ctrl {
	void *(*get)(struct rm_object *object, u32 cmd, u32 size);
	int (*push)(struct rm_object *object, void **argv, u32 repc);
	void (*done)(struct rm_object *object, void *repv);
};

#define AT(p, offset, type) (*(type *)((u8 *)(p) + (offset)))

static struct pci_dev *pdev;
static struct module *nouveau;
static struct device *hwmon;
static void *gsp;
static struct rm_object *subdevice;
static const struct rm_ctrl *ctrl;
static u32 power_at_load;
/* A get-change-set of the control structs must not mix with another one. */
static DEFINE_MUTEX(lock);

/* One firmware command; @buf holds the parameters and receives the answer. */
static int command(u32 cmd, void *buf, u32 size)
{
	void *argv;
	int ret;

	if (!AT(gsp, GSP_RUNNING, bool))
		return -ENODEV;
	argv = ctrl->get(subdevice, cmd, size);
	if (IS_ERR_OR_NULL(argv))
		return argv ? PTR_ERR(argv) : -EIO;
	memcpy(argv, buf, size);
	ret = ctrl->push(subdevice, &argv, size);
	if (!argv)
		return ret ?: -EIO;
	if (!ret)
		memcpy(buf, argv, size);
	ctrl->done(subdevice, argv);
	return ret;
}

static int fan_get(struct fan_control *c, bool defaults)
{
	memset(c, 0, sizeof(*c));
	c->mask = FANS;
	c->defaults = defaults;
	return command(FAN_GET, c, sizeof(*c));
}

/* Hold @fan at @pwm (0-255); a negative @pwm gives every fan back. */
static int fan_set(int fan, int pwm)
{
	struct fan_control *c = kmalloc(sizeof(*c), GFP_KERNEL);
	int ret;

	if (!c)
		return -ENOMEM;
	mutex_lock(&lock);
	ret = fan_get(c, pwm < 0);
	if (!ret && pwm >= 0) {
		c->fan[fan].manual = 1;
		c->fan[fan].level = DIV_ROUND_CLOSEST(pwm << 16, 255);
	}
	if (!ret)
		ret = command(FAN_SET, c, sizeof(*c));
	mutex_unlock(&lock);
	kfree(c);
	return ret;
}

/* Read the power limit into @now, or with @now NULL set it to @mw. */
static int power_limit(u32 *now, long mw)
{
	struct power_control *c = kzalloc(sizeof(*c), GFP_KERNEL);
	int ret;

	if (!c)
		return -ENOMEM;
	mutex_lock(&lock);
	c->mask = BIT(BOARD_POLICY);
	ret = command(POWER_GET, c, sizeof(*c));
	if (!ret && now) {
		*now = c->policy[BOARD_POLICY].limit_mw;
	} else if (!ret) {
		c->policy[BOARD_POLICY].limit_mw = clamp(mw, POWER_MIN_MW, POWER_MAX_MW);
		ret = command(POWER_SET, c, sizeof(*c));
	}
	mutex_unlock(&lock);
	kfree(c);
	return ret;
}

static int read_temp(int channel, long *val)
{
	static const u8 policy[] = { 0, 1, 4 };
	struct thermal_status *s = kzalloc(sizeof(*s), GFP_KERNEL);
	int ret;

	if (!s)
		return -ENOMEM;
	s->mask = THERMAL_POLICIES;
	ret = command(THERMAL_STATUS, s, sizeof(*s));
	if (!ret)
		*val = (s32)s->policy[policy[channel]].temp * 1000L / 256;
	kfree(s);
	return ret;
}

static int read_fan(enum hwmon_sensor_types type, u32 attr, int channel, long *val)
{
	struct fan_status *s;
	struct fan_control *c;
	int ret;

	if (type == hwmon_pwm && attr == hwmon_pwm_enable) {
		c = kmalloc(sizeof(*c), GFP_KERNEL);
		if (!c)
			return -ENOMEM;
		ret = fan_get(c, false);
		if (!ret)
			*val = c->fan[channel].manual ? 1 : 2;
		kfree(c);
		return ret;
	}
	s = kzalloc(sizeof(*s), GFP_KERNEL);
	if (!s)
		return -ENOMEM;
	s->mask = FANS;
	ret = command(FAN_STATUS, s, sizeof(*s));
	if (!ret)
		*val = type == hwmon_fan ? s->fan[channel].rpm :
			DIV_ROUND_CLOSEST(s->fan[channel].level * 255, 1 << 16);
	kfree(s);
	return ret;
}

static int gpu_read(struct device *dev, enum hwmon_sensor_types type, u32 attr,
		    int channel, long *val)
{
	u32 now;
	int ret;

	if (type == hwmon_temp)
		return read_temp(channel, val);
	if (type == hwmon_power) {
		ret = power_limit(&now, 0);
		if (!ret)
			*val = now * 1000L;
		return ret;
	}
	return read_fan(type, attr, channel, val);
}

static int gpu_write(struct device *dev, enum hwmon_sensor_types type, u32 attr,
		     int channel, long val)
{
	if (type == hwmon_power)
		return power_limit(NULL, val / 1000);
	if (attr == hwmon_pwm_input)
		return val < 0 || val > 255 ? -EINVAL : fan_set(channel, val);
	/* 2 = automatic, for both fans. Manual (1) starts by writing pwmN. */
	return val == 2 ? fan_set(0, -1) : -EINVAL;
}

static int gpu_label(struct device *dev, enum hwmon_sensor_types type, u32 attr,
		     int channel, const char **str)
{
	static const char * const names[] = { "GPU", "Hot spot", "Memory" };

	*str = names[channel];
	return 0;
}

static umode_t gpu_visible(const void *data, enum hwmon_sensor_types type,
			   u32 attr, int channel)
{
	return type == hwmon_pwm || type == hwmon_power ? 0644 : 0444;
}

static const struct hwmon_channel_info * const channels[] = {
	HWMON_CHANNEL_INFO(temp, HWMON_T_INPUT | HWMON_T_LABEL,
			   HWMON_T_INPUT | HWMON_T_LABEL,
			   HWMON_T_INPUT | HWMON_T_LABEL),
	HWMON_CHANNEL_INFO(power, HWMON_P_MAX),
	HWMON_CHANNEL_INFO(fan, HWMON_F_INPUT, HWMON_F_INPUT),
	HWMON_CHANNEL_INFO(pwm, HWMON_PWM_INPUT | HWMON_PWM_ENABLE,
			   HWMON_PWM_INPUT | HWMON_PWM_ENABLE),
	NULL
};

static const struct hwmon_ops ops = {
	.is_visible = gpu_visible,
	.read = gpu_read,
	.write = gpu_write,
	.read_string = gpu_label,
};

static const struct hwmon_chip_info chip = { .ops = &ops, .info = channels };

static int __init gpu_fan_init(void)
{
	void *drm, *device, *rm, *api;
	int ret = -ENODEV;

	BUILD_BUG_ON(sizeof(struct thermal_status) != 0xb14);
	BUILD_BUG_ON(sizeof(struct power_control) != 0x1150);
	BUILD_BUG_ON(sizeof(struct fan_status) != 0x308);
	BUILD_BUG_ON(sizeof(struct fan_control) != 0x390);

	pdev = pci_get_device(PCI_VENDOR_ID_NVIDIA, PCI_ID, NULL);
	if (!pdev)
		return ret;
	device_lock(&pdev->dev);
	/* nouveau must stay loaded while its channel is in use here. */
	if (pdev->driver && !strcmp(pdev->driver->name, "nouveau") &&
	    try_module_get(pdev->driver->driver.owner))
		nouveau = pdev->driver->driver.owner;
	device_unlock(&pdev->dev);
	drm = pci_get_drvdata(pdev);
	if (!nouveau || !drm)
		goto fail;
	device = AT(drm, DRM_NVKM, void *);
	gsp = AT(device, DEVICE_GSP, void *);
	if (!gsp || !AT(gsp, GSP_RUNNING, bool))
		goto fail;
	rm = AT(gsp, GSP_RM, void *);
	api = AT(rm, RM_API, void *);
	ctrl = AT(api, API_CTRL, void *);
	subdevice = &AT(gsp, GSP_DEVICE + GSP_DEVICE_SUBDEVICE, struct rm_object);
	/* The offsets are wrong unless the object points back to its owner. */
	if (AT(subdevice->client, GSP_CLIENT_GSP, void *) != gsp)
		goto fail;
	ret = power_limit(&power_at_load, 0);
	if (ret)
		goto fail;
	hwmon = hwmon_device_register_with_info(&pdev->dev, "gpufan", NULL,
						&chip, NULL);
	if (!IS_ERR(hwmon))
		return 0;
	ret = PTR_ERR(hwmon);
fail:
	module_put(nouveau);
	pci_dev_put(pdev);
	return ret;
}

static void __exit gpu_fan_exit(void)
{
	hwmon_device_unregister(hwmon);
	fan_set(0, -1);
	power_limit(NULL, power_at_load);
	module_put(nouveau);
	pci_dev_put(pdev);
}

module_init(gpu_fan_init);
module_exit(gpu_fan_exit);
MODULE_DESCRIPTION("Fan and power control for NVIDIA GSP cards under nouveau");
MODULE_LICENSE("GPL");
