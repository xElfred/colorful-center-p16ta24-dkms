// SPDX-License-Identifier: GPL-2.0
/*
 * clevo_dsm - generic ACPI _DSM bridge for Clevo/Colorful laptops
 *
 * The vendor ControlCenter stack talks to the EC through the ACPI device
 * CLV0001 (_SB.DCHU) and its _DSM method:
 *
 *     _DSM(UUID 93f224e4-fbdc-4bbf-add6-db71bdc0afad,
 *          Revision = 0, Function = command, Arg3 = package{value})
 *
 * This module only transports the call.  All policy and buffer layouts
 * live in userspace (ccctl), so a wrong guess cannot brick a fan curve
 * without an explicit write.
 *
 * Userspace ABI:
 *   /dev/clevo_dsm  (created 0600; udev assigns group clevo, mode 0660)
 *   CLEVO_DSM_IOC_INT  struct clevo_dsm_int_req
 *   CLEVO_DSM_IOC_BUF  struct clevo_dsm_buf_req
 */

#include <linux/acpi.h>
#include <linux/fs.h>
#include <linux/uuid.h>
#include <linux/ioctl.h>
#include <linux/miscdevice.h>
#include <linux/module.h>
#include <linux/platform_device.h>
#include <linux/version.h>
#include <linux/uaccess.h>

#define CLEVO_DSM_UUID_STR "93f224e4-fbdc-4bbf-add6-db71bdc0afad"
#define CLEVO_DSM_MAX_BUF  256

struct clevo_dsm_int_req {
	__u32 cmd;	/* _DSM function index */
	__u32 arg;	/* 32-bit argument, little endian on the wire */
	__u32 result;
};

struct clevo_dsm_buf_req {
	__u32 cmd;
	__u32 in_len;	/* 0..256 */
	__u32 out_len;	/* filled by the kernel */
	__u8  in[CLEVO_DSM_MAX_BUF];
	__u8  out[CLEVO_DSM_MAX_BUF];
};

#define CLEVO_DSM_IOC_INT _IOWR('C', 0x01, struct clevo_dsm_int_req)
#define CLEVO_DSM_IOC_BUF _IOWR('C', 0x02, struct clevo_dsm_buf_req)

static struct acpi_device *clevo_adev;
static guid_t clevo_dsm_guid;

static union acpi_object *clevo_call_int(u8 cmd, u32 arg)
{
	union acpi_object elem;
	union acpi_object pkg;

	memset(&elem, 0, sizeof(elem));
	elem.type = ACPI_TYPE_INTEGER;
	elem.integer.value = arg;

	memset(&pkg, 0, sizeof(pkg));
	pkg.type = ACPI_TYPE_PACKAGE;
	pkg.package.count = 1;
	pkg.package.elements = &elem;

	return acpi_evaluate_dsm(acpi_device_handle(clevo_adev),
				 &clevo_dsm_guid, 0, cmd, &pkg);
}

static union acpi_object *clevo_call_buf(u8 cmd, u8 *buf, u32 len)
{
	union acpi_object elem;
	union acpi_object pkg;

	memset(&elem, 0, sizeof(elem));
	elem.type = ACPI_TYPE_BUFFER;
	elem.buffer.length = len;
	elem.buffer.pointer = buf;

	memset(&pkg, 0, sizeof(pkg));
	pkg.type = ACPI_TYPE_PACKAGE;
	pkg.package.count = 1;
	pkg.package.elements = &elem;

	return acpi_evaluate_dsm(acpi_device_handle(clevo_adev),
				 &clevo_dsm_guid, 0, cmd, &pkg);
}

/*
 * Probe-time sanity check: function 0x0C returns PK0C's 256-byte buffer
 * when the vendor UUID is implemented.  A different firmware / UUID
 * returns 0x80000002 (ACPI_TYPE_INTEGER), so do not create the device
 * node just because the ACPI HID is CLV0001.
 */
static int clevo_dsm_check(void)
{
	union acpi_object elem;
	union acpi_object pkg;
	union acpi_object *obj;
	int ret = -ENODEV;

	memset(&elem, 0, sizeof(elem));
	elem.type = ACPI_TYPE_INTEGER;
	elem.integer.value = 0;

	memset(&pkg, 0, sizeof(pkg));
	pkg.type = ACPI_TYPE_PACKAGE;
	pkg.package.count = 1;
	pkg.package.elements = &elem;

	obj = acpi_evaluate_dsm(acpi_device_handle(clevo_adev),
				&clevo_dsm_guid, 0, 0x0C, &pkg);
	if (!obj)
		return -ENODEV;

	if (obj->type == ACPI_TYPE_BUFFER)
		ret = 0;

	ACPI_FREE(obj);
	return ret;
}

static long clevo_ioctl_int(struct clevo_dsm_int_req *req)
{
	union acpi_object *obj;

	obj = clevo_call_int((u8)req->cmd, req->arg);
	if (!obj)
		return -EIO;

	if (obj->type == ACPI_TYPE_INTEGER) {
		req->result = (__u32)obj->integer.value;
	} else if (obj->type == ACPI_TYPE_BUFFER && obj->buffer.length >= 4) {
		memcpy(&req->result, obj->buffer.pointer, 4);
	} else {
		ACPI_FREE(obj);
		return -ENODATA;
	}

	ACPI_FREE(obj);
	return 0;
}

static long clevo_ioctl_buf(struct clevo_dsm_buf_req *req)
{
	union acpi_object *obj;
	u32 len;

	if (req->in_len > CLEVO_DSM_MAX_BUF)
		return -EINVAL;

	obj = clevo_call_buf((u8)req->cmd, req->in, req->in_len);
	if (!obj)
		return -EIO;

	if (obj->type == ACPI_TYPE_BUFFER) {
		len = min_t(u32, obj->buffer.length, CLEVO_DSM_MAX_BUF);
		memcpy(req->out, obj->buffer.pointer, len);
		req->out_len = len;
	} else if (obj->type == ACPI_TYPE_INTEGER) {
		u32 v = (__u32)obj->integer.value;

		memcpy(req->out, &v, 4);
		req->out_len = 4;
	} else {
		ACPI_FREE(obj);
		return -ENODATA;
	}

	ACPI_FREE(obj);
	return 0;
}

static long clevo_dsm_ioctl(struct file *file, unsigned int cmd,
			    unsigned long arg)
{
	struct clevo_dsm_int_req ireq;
	struct clevo_dsm_buf_req breq;
	long ret;

	if (!clevo_adev)
		return -ENODEV;

	switch (cmd) {
	case CLEVO_DSM_IOC_INT:
		if (copy_from_user(&ireq, (void __user *)arg, sizeof(ireq)))
			return -EFAULT;
		ret = clevo_ioctl_int(&ireq);
		if (!ret && copy_to_user((void __user *)arg, &ireq, sizeof(ireq)))
			return -EFAULT;
		return ret;
	case CLEVO_DSM_IOC_BUF:
		if (copy_from_user(&breq, (void __user *)arg, sizeof(breq)))
			return -EFAULT;
		ret = clevo_ioctl_buf(&breq);
		if (!ret && copy_to_user((void __user *)arg, &breq, sizeof(breq)))
			return -EFAULT;
		return ret;
	default:
		return -ENOTTY;
	}
}

static const struct file_operations clevo_dsm_fops = {
	.owner		= THIS_MODULE,
	.unlocked_ioctl	= clevo_dsm_ioctl,
};

static struct miscdevice clevo_dsm_misc = {
	.minor	= MISC_DYNAMIC_MINOR,
	.name	= "clevo_dsm",
	.fops	= &clevo_dsm_fops,
	.mode	= 0600,
};

static int clevo_dsm_probe(struct platform_device *pdev)
{
	struct acpi_device *adev = ACPI_COMPANION(&pdev->dev);
	int ret;

	if (!adev)
		return -ENODEV;

	ret = guid_parse(CLEVO_DSM_UUID_STR, &clevo_dsm_guid);
	if (ret)
		return ret;

	clevo_adev = adev;
	ret = clevo_dsm_check();
	if (ret) {
		clevo_adev = NULL;
		return ret;
	}

	ret = misc_register(&clevo_dsm_misc);
	if (ret) {
		clevo_adev = NULL;
		return ret;
	}

	dev_info(&pdev->dev, "clevo_dsm: CLV0001 _DSM bridge registered\n");
	return 0;
}

/* platform_driver.remove returned int before 6.11, void afterwards. */
#if LINUX_VERSION_CODE < KERNEL_VERSION(6, 11, 0)
static int clevo_dsm_remove(struct platform_device *pdev)
#else
static void clevo_dsm_remove(struct platform_device *pdev)
#endif
{
	misc_deregister(&clevo_dsm_misc);
	clevo_adev = NULL;
#if LINUX_VERSION_CODE < KERNEL_VERSION(6, 11, 0)
	return 0;
#endif
}

static const struct acpi_device_id clevo_dsm_ids[] = {
	{ "CLV0001", 0 },
	{ "", 0 }
};
MODULE_DEVICE_TABLE(acpi, clevo_dsm_ids);

/*
 * Kernels >= 7.3 removed struct acpi_driver/acpi_bus_register_driver().
 * The ACPI core already scans CLV0001 into a platform device
 * (/sys/bus/platform/devices/CLV0001:00, firmware_node -> \_SB.DCHU),
 * so a plain platform driver with an ACPI match table binds it.
 */
static struct platform_driver clevo_dsm_driver = {
	.probe	= clevo_dsm_probe,
	.remove	= clevo_dsm_remove,
	.driver	= {
		.name		= "clevo_dsm",
		.acpi_match_table = ACPI_PTR(clevo_dsm_ids),
	},
};

module_platform_driver(clevo_dsm_driver);

MODULE_AUTHOR("xElfred");
MODULE_DESCRIPTION("Raw ACPI _DSM bridge for Clevo CLV0001 (ControlCenter)");
MODULE_VERSION("1.0.0");
MODULE_LICENSE("GPL");
