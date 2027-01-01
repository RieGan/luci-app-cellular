#
# Copyright (C) 2026 RieGan <riegan@riegan.dev>
#
# Licensed under the Apache License, Version 2.0.
#

include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-cellular
PKG_VERSION:=1.6.0
PKG_RELEASE:=1
PKG_LICENSE:=Apache-2.0
PKG_MAINTAINER:=RieGan <riegan@riegan.dev>

LUCI_TITLE:=LuCI app for 4G/5G modems on ModemManager
LUCI_DESCRIPTION:=Status, network mode, bands, operator, APN, SIM and eSIM settings with automatic rollback, plus SMS, USSD and voice calls for modems managed by ModemManager.
LUCI_DEPENDS:=+luci-base +ucode-mod-uloop +ucode-mod-log +ucode-mod-math +ucode-mod-io +ucode-mod-socket
# Runtime only: keeps the SDK from compiling them
LUCI_EXTRA_DEPENDS:=modemmanager (>=1.20), luci-proto-modemmanager (>=0), sms-tool (>=2022), qmi-utils (>=1.36), kmod-usb-serial-option (>=5), tc-tiny (>=6), kmod-sched-cake (>=6)
LUCI_PKGARCH:=all
LUCI_URL:=https://github.com/RieGan/luci-app-cellular
LUCI_MAINTAINER:=$(PKG_MAINTAINER)

define Package/luci-app-cellular/conffiles
/etc/config/cellular
endef

include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
