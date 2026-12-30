include $(TOPDIR)/rules.mk

# Include unified version
include ../../version.mk

PKG_NAME:=qmodem-voip
PKG_VERSION:=$(QMODEM_VERSION)
PKG_RELEASE:=$(QMODEM_RELEASE)
PKG_LICENSE:=GPL-2.0-or-later
PKG_BUILD_DIR:=$(BUILD_DIR)/$(PKG_NAME)-$(PKG_VERSION)
PKG_FILE_DEPENDS:=$(CURDIR)/../qmodem_media_common/include

PKG_ASLR_PIE_REGULAR:=1

include $(INCLUDE_DIR)/package.mk

define Package/$(PKG_NAME)
  SECTION:=utils
  CATEGORY:=Utilities
  TITLE:=QModem VoIP daemon (experimental)
  DEPENDS:=+libubus +libubox +libblobmsg-json +libjson-c +libuci +uci +ubus +ubus-at-daemon +jsonfilter +jshn \
	+alsa-lib +libsoxr \
	+PACKAGE_libwebsockets-full:libwebsockets-full \
	+!PACKAGE_libwebsockets-full:libwebsockets-openssl +libopenssl +px5g-mbedtls \
	+kmod-usb-serial +kmod-usb-serial-option +kmod-usb-audio +flock
endef

define Package/$(PKG_NAME)/description
  Experimental QModem voice daemon. Owns the exclusive modem audio PCM fd and
  drives call control through module profiles. SIP and web consumers attach to
  the daemon's media socket.
endef

define Package/$(PKG_NAME)/conffiles
/etc/config/qmodem_voip
endef

define Build/Prepare
	$(RM) -r $(PKG_BUILD_DIR)
	mkdir -p $(PKG_BUILD_DIR)
	$(CP) ./src/* $(PKG_BUILD_DIR)/
	$(CP) ../qmodem_media_common/include/* $(PKG_BUILD_DIR)/
endef

define Build/Compile
	$(TARGET_CC) $(TARGET_CPPFLAGS) $(TARGET_CFLAGS) -std=gnu11 -Wall -Wextra -Werror \
		-o $(PKG_BUILD_DIR)/qmodem_voip_control $(PKG_BUILD_DIR)/voice_control.c \
		$(TARGET_LDFLAGS) -lubus -lubox -lblobmsg_json -luci
	$(TARGET_CC) $(TARGET_CPPFLAGS) $(TARGET_CFLAGS) -std=gnu11 -Wall -Wextra -Werror \
		-o $(PKG_BUILD_DIR)/qmodem_voip_adb_unlock \
		$(PKG_BUILD_DIR)/adb_unlock.c $(TARGET_LDFLAGS) -lcrypt
	$(TARGET_CC) $(TARGET_CPPFLAGS) $(TARGET_CFLAGS) -std=gnu11 -Wall -Wextra -Werror \
		-o $(PKG_BUILD_DIR)/qmodem_voip \
		$(PKG_BUILD_DIR)/main.c $(PKG_BUILD_DIR)/daemon_core.c \
		$(PKG_BUILD_DIR)/media_manager.c $(PKG_BUILD_DIR)/call_state.c \
		$(PKG_BUILD_DIR)/modem_profile.c $(PKG_BUILD_DIR)/at_direct.c \
		$(PKG_BUILD_DIR)/call_history.c \
		$(PKG_BUILD_DIR)/media_core.c $(PKG_BUILD_DIR)/media_alsa.c \
		$(PKG_BUILD_DIR)/media_serial.c $(PKG_BUILD_DIR)/media_pcm_socket.c \
		$(PKG_BUILD_DIR)/browser_media.c \
		$(PKG_BUILD_DIR)/media_socket.c \
		$(PKG_BUILD_DIR)/rtp_transport.c \
		$(TARGET_LDFLAGS) \
		-lubus -lubox -lblobmsg_json -ljson-c -lsoxr -lasound \
		-lwebsockets -lssl -lcrypto -luci -lm -lpthread
endef

define Package/$(PKG_NAME)/install
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/qmodem_voip $(1)/usr/bin/
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/qmodem_voip_adb_unlock $(1)/usr/bin/
	$(INSTALL_DIR) $(1)/usr/lib/qmodem_voip/vendors $(1)/usr/share/qmodem $(1)/usr/sbin \
		$(1)/usr/share/qmodem_voip/profiles.d $(1)/etc/init.d $(1)/etc/config \
		$(1)/etc/qmodem_voip $(1)/etc/uci-defaults $(1)/etc/hotplug.d/usb
	$(INSTALL_BIN) ./files/usr/lib/qmodem_voip/*.sh $(1)/usr/lib/qmodem_voip/
	$(INSTALL_BIN) ./files/usr/lib/qmodem_voip/vendors/*.sh $(1)/usr/lib/qmodem_voip/vendors/
	$(INSTALL_DATA) ./files/usr/share/qmodem/modem_supports.json $(1)/usr/share/qmodem/
	$(INSTALL_DATA) ./files/usr/share/qmodem_voip/modem_profiles.json $(1)/usr/share/qmodem_voip/
	$(INSTALL_DATA) ./files/usr/share/qmodem_voip/profiles.d/*.json $(1)/usr/share/qmodem_voip/profiles.d/
	$(INSTALL_BIN) ./files/usr/sbin/qmodem_voip_modem_safety $(1)/usr/sbin/
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/qmodem_voip_control $(1)/usr/sbin/
	$(INSTALL_BIN) ./files/usr/sbin/qmodem_voip_daemon_wait $(1)/usr/sbin/
	$(INSTALL_BIN) ./files/usr/sbin/qmodem_voip_web $(1)/usr/sbin/
	$(INSTALL_BIN) ./files/etc/init.d/qmodem_voip $(1)/etc/init.d/
	$(INSTALL_CONF) ./files/etc/config/qmodem_voip $(1)/etc/config/
	$(INSTALL_BIN) ./files/etc/hotplug.d/usb/21-qmodem-voip-audio $(1)/etc/hotplug.d/usb/
endef

$(eval $(call BuildPackage,$(PKG_NAME)))
