# SPDX-License-Identifier: GPL-2.0-only
#
# Two ways to use this module:
#
#   make                 build for the running kernel (compile check)
#   sudo make dkms-install
#                        install into DKMS + udev + systemd;
#                        rebuilds automatically on kernel updates
#
#   sudo make dkms-uninstall
#                        remove DKMS entry, module and config files
#
# The manual install/uninstall pair is deliberately separate from DKMS.
# Do not mix them: the two targets refuse to run when the other's files are
# present.
#
DKMS_NAME := colorful-center-p16ta24
MODULE    := clevo_dsm
GROUP     := clevo
# Kernel's default is "extra" upstream, but some distro kernels (CachyOS)
# default modules_install to "updates".  Pin it so install/uninstall agree.
INSTALL_MOD_DIR ?= extra

ifneq ($(KERNELRELEASE),)

obj-m := $(MODULE).o

else

# Version comes from dkms.conf so the DKMS package and this Makefile cannot
# drift.  clevo_dsm.c is checked against it by check-version.
VERSION := $(shell sed -n 's/^PACKAGE_VERSION="\([^"]*\)"/\1/p' dkms.conf)
ifeq ($(VERSION),)
$(error cannot read PACKAGE_VERSION from dkms.conf)
endif
DKMS_DIR  := /usr/src/$(DKMS_NAME)-$(VERSION)

KVER ?= $(shell uname -r)
KDIR ?= /lib/modules/$(shell uname -r)/build
PWD  := $(shell pwd)
# Some headers packages omit .config; fall back to the running kernel's
# /boot/config-* just like dkms-build.sh does.
# The kernel Makefile treats any non-empty LLVM= value as "use clang",
# including LLVM=0.  Normalize 0 to empty so gcc kernels really use gcc.
LLVM ?= $(shell \
	cfg=$(KDIR)/.config; \
	[ -r "$$cfg" ] || cfg=/boot/config-$(shell uname -r); \
	grep -qs '^CONFIG_CC_IS_CLANG=y' "$$cfg" && echo 1 || echo 0)
ifeq ($(LLVM),0)
LLVM :=
endif

.PHONY: all clean check-version install uninstall dkms-install dkms-uninstall dkms-rebuild

all: check-version
	$(MAKE) -C $(KDIR) M=$(PWD) LLVM=$(LLVM) modules

check-version:
	@if ! grep -q 'MODULE_VERSION("$(VERSION)")' clevo_dsm.c; then \
		echo "error: MODULE_VERSION in clevo_dsm.c does not match $(VERSION)" >&2; \
		exit 1; \
	fi

clean:
	$(MAKE) -C $(KDIR) M=$(PWD) clean

# Manual install (no DKMS): persistent, but does not survive kernel updates.
install: check-version
	@[ "$$(id -u)" = 0 ] || { echo "run as root: sudo make install" >&2; exit 1; }
	@if command -v dkms >/dev/null 2>&1 && dkms status -m $(DKMS_NAME) 2>/dev/null | grep -q .; then \
		echo "error: DKMS entry $(DKMS_NAME) exists; use sudo make dkms-install / dkms-uninstall" >&2; \
		exit 1; \
	fi
	@if lsmod | grep -q '^$(MODULE) '; then \
		modprobe -r $(MODULE) 2>/dev/null || rmmod $(MODULE) 2>/dev/null || true; \
	fi
	@if lsmod | grep -q '^$(MODULE) '; then \
		echo "error: $(MODULE) is loaded; close the GUI and retry" >&2; \
		exit 1; \
	fi
	@getent group $(GROUP) >/dev/null 2>&1 || groupadd --system $(GROUP)
	@if [ -n "$${SUDO_USER:-}" ] && [ "$${SUDO_USER}" != root ]; then \
		usermod -aG $(GROUP) "$${SUDO_USER}"; \
	else \
		echo "WARNING: SUDO_USER is unset; add your user manually: sudo usermod -aG $(GROUP) <user>" >&2; \
	fi
	$(MAKE) -C $(KDIR) M=$(PWD) LLVM=$(LLVM) modules_install INSTALL_MOD_DIR=$(INSTALL_MOD_DIR)
	install -Dm644 udev/70-clevo-dsm.rules /usr/lib/udev/rules.d/70-clevo-dsm.rules
	install -Dm755 helper/helper /usr/libexec/colorful-center-p16ta24/helper
	install -Dm644 systemd/clevo-dsm-sync.service /usr/lib/systemd/system/clevo-dsm-sync.service
	@if command -v systemctl >/dev/null 2>&1; then \
		systemctl daemon-reload 2>/dev/null || true; \
		systemctl enable clevo-dsm-sync.service 2>/dev/null || \
			echo "WARNING: could not enable clevo-dsm-sync.service" >&2; \
	fi
	modprobe $(MODULE)
	-udevadm control --reload-rules
	-udevadm trigger --action=add --sysname-match=clevo_dsm
	-udevadm settle
	@if [ -e /dev/clevo_dsm ]; then \
		ls -l /dev/clevo_dsm; \
		[ "$$(stat -c %G /dev/clevo_dsm)" = "$(GROUP)" ] || \
			echo "WARNING: /dev/clevo_dsm is not in group $(GROUP); reload udev or check the rule" >&2; \
	fi

uninstall:
	@[ "$$(id -u)" = 0 ] || { echo "run as root: sudo make uninstall" >&2; exit 1; }
	@if command -v dkms >/dev/null 2>&1 && dkms status -m $(DKMS_NAME) 2>/dev/null | grep -q .; then \
		echo "error: DKMS entry $(DKMS_NAME) exists; use sudo make dkms-uninstall" >&2; \
		exit 1; \
	fi
	@if lsmod | grep -q '^$(MODULE) '; then \
		modprobe -r $(MODULE) 2>/dev/null || rmmod $(MODULE) 2>/dev/null || true; \
	fi
	@if lsmod | grep -q '^$(MODULE) '; then \
		echo "error: $(MODULE) is loaded; close the GUI and retry" >&2; \
		exit 1; \
	fi
	rm -f /lib/modules/$(shell uname -r)/$(INSTALL_MOD_DIR)/$(MODULE).ko*
	rm -f /usr/lib/udev/rules.d/70-clevo-dsm.rules
	@if command -v systemctl >/dev/null 2>&1; then \
		systemctl disable --now clevo-dsm-sync.service 2>/dev/null || true; \
		systemctl daemon-reload 2>/dev/null || true; \
	fi
	rm -f /usr/lib/systemd/system/clevo-dsm-sync.service
	rm -rf /usr/libexec/colorful-center-p16ta24
	depmod -a
	-udevadm control --reload-rules

# DKMS install: this is the recommended path in README.
dkms-install: check-version
	@[ "$$(id -u)" = 0 ] || { echo "run as root: sudo make dkms-install" >&2; exit 1; }
	@if lsmod | grep -q '^$(MODULE) '; then \
		modprobe -r $(MODULE) 2>/dev/null || rmmod $(MODULE) 2>/dev/null || true; \
	fi
	@if lsmod | grep -q '^$(MODULE) '; then \
		echo "error: $(MODULE) is loaded; close the GUI and retry" >&2; \
		exit 1; \
	fi
	@getent group $(GROUP) >/dev/null 2>&1 || groupadd --system $(GROUP)
	@if [ -n "$${SUDO_USER:-}" ] && [ "$${SUDO_USER}" != root ]; then \
		usermod -aG $(GROUP) "$${SUDO_USER}"; \
	else \
		echo "WARNING: SUDO_USER is unset; add your user manually: sudo usermod -aG $(GROUP) <user>" >&2; \
	fi
	install -d $(DKMS_DIR)
	install -m644 clevo_dsm.c Makefile dkms.conf LICENSE $(DKMS_DIR)/
	install -m755 dkms-build.sh $(DKMS_DIR)/
	install -Dm644 udev/70-clevo-dsm.rules /usr/lib/udev/rules.d/70-clevo-dsm.rules
	install -Dm755 helper/helper /usr/libexec/colorful-center-p16ta24/helper
	install -Dm644 systemd/clevo-dsm-sync.service /usr/lib/systemd/system/clevo-dsm-sync.service
	@if command -v systemctl >/dev/null 2>&1; then \
		systemctl daemon-reload 2>/dev/null || true; \
		systemctl enable clevo-dsm-sync.service 2>/dev/null || \
			echo "WARNING: could not enable clevo-dsm-sync.service" >&2; \
	fi
	@if ! dkms status -m $(DKMS_NAME) -v $(VERSION) 2>/dev/null | grep -q .; then \
		dkms add -m $(DKMS_NAME) -v $(VERSION); \
	fi
	dkms build -m $(DKMS_NAME) -v $(VERSION) -k "$$(uname -r)"
	dkms install -m $(DKMS_NAME) -v $(VERSION) -k "$$(uname -r)" --force
	modprobe $(MODULE)
	-udevadm control --reload-rules
	-udevadm trigger --action=add --sysname-match=clevo_dsm
	-udevadm settle
	@if [ -e /dev/clevo_dsm ]; then \
		ls -l /dev/clevo_dsm; \
		[ "$$(stat -c %G /dev/clevo_dsm)" = "$(GROUP)" ] || \
			echo "WARNING: /dev/clevo_dsm is not in group $(GROUP); reload udev or check the rule" >&2; \
	fi

dkms-rebuild:
	@[ "$$(id -u)" = 0 ] || { echo "run as root: sudo make dkms-rebuild KVER=<kernel>" >&2; exit 1; }
	@if ! dkms status -m $(DKMS_NAME) 2>/dev/null | grep -q .; then \
		echo "error: DKMS entry $(DKMS_NAME) not found; run sudo make dkms-install first" >&2; \
		exit 1; \
	fi
	@if [ "$(KVER)" = "$$(uname -r)" ] && lsmod | grep -q '^$(MODULE) '; then \
		modprobe -r $(MODULE) 2>/dev/null || rmmod $(MODULE) 2>/dev/null || true; \
	fi
	@if [ "$(KVER)" = "$$(uname -r)" ] && lsmod | grep -q '^$(MODULE) '; then \
		echo "error: $(MODULE) is loaded; close the GUI and retry" >&2; \
		exit 1; \
	fi
	@if dkms status -m $(DKMS_NAME) -v $(VERSION) -k "$(KVER)" 2>/dev/null | grep -q .; then \
		dkms remove -m $(DKMS_NAME) -v $(VERSION) -k "$(KVER)"; \
	fi
	dkms install -m $(DKMS_NAME) -v $(VERSION) -k "$(KVER)" --force
	@if [ "$(KVER)" = "$$(uname -r)" ]; then \
		modprobe $(MODULE); \
		-udevadm control --reload-rules; \
		-udevadm trigger --action=add --sysname-match=clevo_dsm; \
		-udevadm settle; \
	fi

dkms-uninstall:
	@[ "$$(id -u)" = 0 ] || { echo "run as root: sudo make dkms-uninstall" >&2; exit 1; }
	@modprobe -r $(MODULE) 2>/dev/null || rmmod $(MODULE) 2>/dev/null || true
	@if lsmod | grep -q '^$(MODULE) '; then \
		echo "error: $(MODULE) is still loaded; close the GUI and retry" >&2; \
		exit 1; \
	fi
	@if command -v dkms >/dev/null 2>&1 && \
		dkms status -m $(DKMS_NAME) -v $(VERSION) 2>/dev/null | grep -q .; then \
		dkms remove -m $(DKMS_NAME) -v $(VERSION) --all; \
	fi
	rm -rf $(DKMS_DIR)
	rm -f /usr/lib/udev/rules.d/70-clevo-dsm.rules
	@if command -v systemctl >/dev/null 2>&1; then \
		systemctl disable --now clevo-dsm-sync.service 2>/dev/null || true; \
		systemctl daemon-reload 2>/dev/null || true; \
	fi
	rm -f /usr/lib/systemd/system/clevo-dsm-sync.service
	rm -rf /usr/libexec/colorful-center-p16ta24
	depmod -a
	-udevadm control --reload-rules

endif
