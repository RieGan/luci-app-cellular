#
# Copyright (C) 2026 RieGan <riegan@riegan.dev>
#
# Licensed under the Apache License, Version 2.0.
#

include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-cellular-voip
PKG_VERSION:=1.0.0
PKG_RELEASE:=1
PKG_LICENSE:=Apache-2.0
PKG_MAINTAINER:=RieGan <riegan@riegan.dev>

LUCI_TITLE:=SIP phones for luci-app-cellular (optional)
LUCI_DESCRIPTION:=Configures Asterisk as a small SIP server for phones on the LAN, with one SIP provider as trunk.
LUCI_DEPENDS:=+luci-base +rpcd-mod-ucode
# Runtime only: keeps the SDK from compiling Asterisk
LUCI_EXTRA_DEPENDS:=luci-app-cellular (>=1.0.0), asterisk (>=20), asterisk-pjsip (>=20), asterisk-res-rtp-asterisk (>=20), asterisk-codec-alaw (>=20), asterisk-codec-ulaw (>=20), asterisk-bridge-simple (>=20), asterisk-bridge-native-rtp (>=20)
LUCI_PKGARCH:=all
LUCI_URL:=https://github.com/RieGan/luci-app-cellular
LUCI_MAINTAINER:=$(PKG_MAINTAINER)

define Package/luci-app-cellular-voip/conffiles
/etc/config/cellular_voip
endef

define Package/$(PKG_NAME)/prerm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || [ "$${PKG_UPGRADE}" = "1" ] || /usr/libexec/cellular-voip/remove
exit 0
endef

include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
