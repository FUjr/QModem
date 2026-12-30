include $(TOPDIR)/rules.mk

# Include unified version
include ../../version.mk

PKG_NAME:=qmodem_monitor
PKG_RELEASE:=$(QMODEM_RELEASE)
PKG_VERSION:=$(QMODEM_VERSION)

include $(INCLUDE_DIR)/package.mk

define Package/$(PKG_NAME)
  PKGARCH:=all
  SECTION:=utils
  CATEGORY:=Utilities
  TITLE:=QModem Network Monitor scripts
  DEPENDS:=+qmodem +flock +jq
endef

define Package/$(PKG_NAME)/description
	QModem Network Monitor scripts
endef

define Build/Prepare
endef

define Build/Compile
endef

define Package/$(PKG_NAME)/install
		$(CP) ./files/* $(1)/
		$(INSTALL_DIR) $(1)/usr/share/qmodem/user_scripts
endef

$(eval $(call BuildPackage,$(PKG_NAME)))
