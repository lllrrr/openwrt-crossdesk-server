#
# Copyright (C) 2026 OpenWrt CrossDesk Server Contributors
#
# This is free software, licensed under the GNU Lesser General Public License v3.0 only.
# The bundled upstream crossdesk-server sources are LGPL-3.0-only as well.
#

include $(TOPDIR)/rules.mk

PKG_NAME:=crossdesk-server
PKG_VERSION:=$(if $(CROSSDESK_PKG_VERSION),$(CROSSDESK_PKG_VERSION),1.1.42)
PKG_RELEASE:=$(if $(CROSSDESK_PKG_RELEASE),$(CROSSDESK_PKG_RELEASE),3)

PKG_SOURCE:=$(PKG_NAME)-$(PKG_VERSION).tar.gz
PKG_SOURCE_URL:=https://codeload.github.com/kunkundi/crossdesk-server/tar.gz/v$(PKG_VERSION)?
ifeq ($(PKG_VERSION),1.1.42)
  PKG_HASH:=86ea3f63fb354e0951e6fe910e1a653806c6dc57ff2e7deb3f0920cc60ef1f4d
else
  PKG_HASH:=skip
endif
PKG_BUILD_DIR:=$(BUILD_DIR)/crossdesk-server-$(PKG_VERSION)

PKG_LICENSE:=LGPL-3.0-only
PKG_LICENSE_FILES:=LICENSE
PKG_MAINTAINER:=OpenWrt CrossDesk Contributors
PKG_BUILD_DEPENDS:=nlohmannjson websocketpp

include $(INCLUDE_DIR)/package.mk

define Package/crossdesk-server
  SECTION:=net
  CATEGORY:=Network
  TITLE:=CrossDesk signaling server and coturn integration
  URL:=https://github.com/kunkundi/crossdesk-server
  DEPENDS:=@(aarch64||x86_64) +ca-bundle +openssl-util +curl +jsonfilter \
	+libstdcpp +libsqlite3 +libopenssl
endef

define Package/crossdesk-server/description
  OpenWrt native service package for CrossDesk Server (signaling, admin web UI,
  and coturn integration). Supports persistent storage outside tmpfs /var,
  custom ACME or self-signed TLS certificates, dynamic WAN IP synchronization,
  and fw4/fw3 procd firewall rules. Install 'coturn' for local STUN/TURN relay.
endef

define Package/crossdesk-server/conffiles
/etc/config/crossdesk
endef

define Build/Prepare
	$(call Build/Prepare/Default)
endef

define Build/Configure
endef

ifneq ($(strip $(CROSSDESK_PREBUILT_BIN)),)
define Build/Compile
	$(INSTALL_DIR) $(PKG_BUILD_DIR)/build
	test -s "$(CROSSDESK_PREBUILT_BIN)"
	$(CP) "$(CROSSDESK_PREBUILT_BIN)" $(PKG_BUILD_DIR)/build/crossdesk_server
	chmod 0755 $(PKG_BUILD_DIR)/build/crossdesk_server
endef
else
define Build/Compile
	$(INSTALL_DIR) $(PKG_BUILD_DIR)/build
	@missing_headers=""; \
	for h in asio.hpp spdlog/spdlog.h nlohmann/json.hpp websocketpp/config/asio_no_tls.hpp sqlite3.h openssl/opensslv.h; do \
		[ -f "$(STAGING_DIR)/usr/include/$$h" ] || missing_headers="$$missing_headers $$h"; \
	done; \
	if [ -n "$$missing_headers" ]; then \
		echo "ERROR: crossdesk-server: missing staging headers:$$missing_headers"; \
		echo "  Provide header-only asio and spdlog (not available in the OpenWrt feed), and enable nlohmannjson/websocketpp/libsqlite3/libopenssl."; \
		echo "  See crossdesk-server/BUILD.md; alternatively pass CROSSDESK_PREBUILT_BIN=/path/to/crossdesk_server."; \
		exit 1; \
	fi
	@missing_libs=""; \
	for l in libsqlite3.so libssl.so libcrypto.so; do \
		[ -e "$(STAGING_DIR)/usr/lib/$$l" ] || missing_libs="$$missing_libs $$l"; \
	done; \
	if [ -n "$$missing_libs" ]; then \
		echo "ERROR: crossdesk-server: missing staged libraries:$$missing_libs"; \
		echo "  Ensure libsqlite3 and libopenssl are enabled in the SDK configuration."; \
		exit 1; \
	fi
	@hdr="$(STAGING_DIR)/usr/include/openssl/opensslv.h"; \
	major="$$(awk '/^#[[:space:]]*define[[:space:]]+OPENSSL_VERSION_MAJOR[[:space:]]+/ { print $$NF; exit }' "$$hdr" 2>/dev/null | tr -d '\r')"; \
	minor="$$(awk '/^#[[:space:]]*define[[:space:]]+OPENSSL_VERSION_MINOR[[:space:]]+/ { print $$NF; exit }' "$$hdr" 2>/dev/null | tr -d '\r')"; \
	legacy="$$(awk '/^#[[:space:]]*define[[:space:]]+OPENSSL_VERSION_NUMBER[[:space:]]+0x/ { print $$NF; exit }' "$$hdr" 2>/dev/null | tr -d 'Ll \t\r')"; \
	openssl_ok=0; \
	case "$$major:$$minor" in \
		[0-9]*:[0-9]*) \
			if [ "$$major" -gt 3 ] 2>/dev/null || { [ "$$major" -eq 3 ] 2>/dev/null && [ "$$minor" -ge 2 ] 2>/dev/null; }; then \
				openssl_ok=1; \
			fi; \
			;; \
	esac; \
	if [ "$$openssl_ok" -ne 1 ]; then \
		case "$$legacy" in \
			0x[0-9A-Fa-f]*) \
				if [ "$$((legacy))" -ge 807403520 ]; then openssl_ok=1; fi; \
				;; \
		esac; \
	fi; \
	if [ "$$openssl_ok" -ne 1 ]; then \
		echo "ERROR: crossdesk-server requires OpenSSL >= 3.2 for Argon2id (EVP_KDF ARGON2ID), but staged opensslv.h reports major='$$major' minor='$$minor' version='$$legacy'"; \
		exit 1; \
	fi
	@echo "Compiling crossdesk_server with SDK toolchain (header-only spdlog, OpenSSL >= 3.2 Argon2id, sqlite3, asio, nlohmann_json, websocketpp)..."
	$(TARGET_CXX) $(TARGET_CXXFLAGS) $(TARGET_CPPFLAGS) -std=c++17 -O2 -DNDEBUG -fPIC -pthread \
		-DASIO_STANDALONE -DASIO_HAS_STD_TYPE_TRAITS \
		-DASIO_HAS_STD_SHARED_PTR -DASIO_HAS_STD_ADDRESSOF -DASIO_HAS_STD_ATOMIC \
		-DASIO_HAS_STD_CHRONO -DASIO_HAS_CSTDINT -DASIO_HAS_STD_ARRAY \
		-DASIO_HAS_STD_SYSTEM_ERROR -D_WEBSOCKETPP_CPP11_STL_ -DSIGNAL_LOGGER \
		-DCROSSDESK_SERVER_VERSION=\"v$(PKG_VERSION)\" \
		-I$(PKG_BUILD_DIR)/src \
		-I$(PKG_BUILD_DIR)/src/common \
		-I$(PKG_BUILD_DIR)/src/log \
		-I$(PKG_BUILD_DIR)/src/device_db_manager \
		-I$(PKG_BUILD_DIR)/src/notification \
		-I$(PKG_BUILD_DIR)/src/admin \
		$(PKG_BUILD_DIR)/src/main.cpp \
		$(PKG_BUILD_DIR)/src/log/log.cpp \
		$(PKG_BUILD_DIR)/src/device_db_manager/*.cpp \
		$(PKG_BUILD_DIR)/src/transmission_manager.cpp \
		$(PKG_BUILD_DIR)/src/notification/*.cpp \
		$(PKG_BUILD_DIR)/src/admin/*.cpp \
		$(PKG_BUILD_DIR)/src/signal_negotiation.cpp \
		$(PKG_BUILD_DIR)/src/device_login.cpp \
		$(PKG_BUILD_DIR)/src/device_auth_limiter.cpp \
		$(PKG_BUILD_DIR)/src/turn_credentials.cpp \
		$(PKG_BUILD_DIR)/src/ice_server_config_issuer.cpp \
		$(PKG_BUILD_DIR)/src/session_recovery.cpp \
		$(PKG_BUILD_DIR)/src/presence_manager.cpp \
		$(PKG_BUILD_DIR)/src/signal_server.cpp \
		$(PKG_BUILD_DIR)/src/resource_monitor.cpp \
		$(TARGET_LDFLAGS) -lsqlite3 -lssl -lcrypto -pthread \
		-o $(PKG_BUILD_DIR)/build/crossdesk_server
endef
endif

define Package/crossdesk-server/install
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/build/crossdesk_server $(1)/usr/bin/crossdesk_server

	$(INSTALL_DIR) $(1)/usr/share/crossdesk/admin
	$(CP) $(PKG_BUILD_DIR)/src/admin/web/. $(1)/usr/share/crossdesk/admin/
	$(INSTALL_BIN) ./files/generate-certs.sh $(1)/usr/share/crossdesk/generate-certs.sh
	$(INSTALL_BIN) ./files/crossdesk-ip-sync.sh $(1)/usr/share/crossdesk/crossdesk-ip-sync.sh

	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_CONF) ./files/crossdesk.config $(1)/etc/config/crossdesk

	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./files/crossdesk.init $(1)/etc/init.d/crossdesk

	$(INSTALL_DIR) $(1)/etc/hotplug.d/iface
	$(INSTALL_BIN) ./files/crossdesk.hotplug $(1)/etc/hotplug.d/iface/90-crossdesk
endef

define Package/crossdesk-server/postinst
#!/bin/sh
if [ -z "$${IPKG_INSTROOT}" ]; then
	/etc/init.d/crossdesk enable >/dev/null 2>&1 || true
	if ! command -v turnserver >/dev/null 2>&1; then
		echo "NOTE: 'turnserver' is not installed. Install 'coturn' for local STUN/TURN, or set crossdesk.coturn.enabled='0'."
	fi
	echo "crossdesk-server installed. Review /etc/config/crossdesk, set enabled='1', then run /etc/init.d/crossdesk start"
fi
exit 0
endef

define Package/crossdesk-server/prerm
#!/bin/sh
if [ -z "$${IPKG_INSTROOT}" ]; then
	/etc/init.d/crossdesk stop >/dev/null 2>&1 || true
	/etc/init.d/crossdesk disable >/dev/null 2>&1 || true
	if [ -f /etc/crontabs/root ] && grep -q -F '# openwrt-crossdesk-server' /etc/crontabs/root 2>/dev/null; then
		old_umask="$$(umask)"
		umask 077
		tmp_cron="/etc/crontabs/root.tmp.$$$$"
		rc=0
		grep -v -F '# openwrt-crossdesk-server' /etc/crontabs/root > "$$tmp_cron" 2>/dev/null || rc=$$?
		if [ "$$rc" -le 1 ]; then
			chmod 0600 "$$tmp_cron" 2>/dev/null || true
			mv -f "$$tmp_cron" /etc/crontabs/root
			/etc/init.d/cron reload >/dev/null 2>&1 || /etc/init.d/cron restart >/dev/null 2>&1 || true
		else
			rm -f "$$tmp_cron"
		fi
		umask "$$old_umask"
	fi
fi
exit 0
endef

$(eval $(call BuildPackage,crossdesk-server))
