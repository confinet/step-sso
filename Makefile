.DELETE_ON_ERROR:

STEP_ARCH := $(subst armhf,armv7,$(subst i386,386,$(shell dpkg --print-architecture)))
BUILD_DIR := .
STEP_TAG := v0.31.1
STEP_CHECKSUMS_SHA256 := 323d58302f10aa6922013610047c1afc8da518071a1c234eb2d793fb29be45c5
STEP_VERSION := $(STEP_TAG:v%=%)
STEP_RELEASE_URL := https://github.com/smallstep/cli/releases/download/$(STEP_TAG)
STEP_TARBALL := step_linux_$(STEP_VERSION)_$(STEP_ARCH).tar.gz
STEP_BIN := $(BUILD_DIR)/data/step_$(STEP_VERSION)/bin/step
CONFIGS_CIPHER_DIR := configs-cipher
CONFIGS_PLAIN_DIR := configs-plain
VPN_NAME := confinet-pfext01-step
NETWORKMANAGER_PACKAGE := network-manager-openvpn-gnome
NSS_PACKAGE := libnss3-tools
RENEW_BEFORE := 2h
OIDC_PROVIDER := https://login.microsoftonline.com/27127ba5-4915-486d-bf19-84c2ff90b172/v2.0

CHECKMARK=\033[0;32m✔\033[0m
QUESTIONMARK=\033[1;41m?\033[0m

DOT_STEP_DIR=data/user
TLS_CERTS_DIR=$(DOT_STEP_DIR)/tls_user_certs
SSH_CERTS_DIR=$(DOT_STEP_DIR)/ssh_user_certs
export STEPPATH=$(BUILD_DIR)/$(DOT_STEP_DIR)

.INTERMEDIATE: $(DOT_STEP_DIR)/TLS_TOKEN $(DOT_STEP_DIR)/SSH_TOKEN

.PHONY: all
all: git-pull
	@$(MAKE) --no-print-directory everything

.PHONY: everything
everything: $(STEP_BIN) add-ssh-certificate-to-agent add-user-certificate-to-browsers add-vpn-config-to-system

.PHONY: private-dirs
private-dirs:
	@mkdir -p $(BUILD_DIR)/$(DOT_STEP_DIR) $(BUILD_DIR)/$(CONFIGS_PLAIN_DIR)
	@chmod 700 $(BUILD_DIR)/$(DOT_STEP_DIR) $(BUILD_DIR)/$(CONFIGS_PLAIN_DIR)

.PHONY: git-pull
git-pull:
	git pull --ff-only

data/step-$(STEP_VERSION).tgz:
	@echo -n "$(CHECKMARK) Downloading $(BUILD_DIR)/$@ ... "
	@rm -fr $(BUILD_DIR)/data/step_* $(BUILD_DIR)/data/step-*.tgz*
	@wget -q -O $(BUILD_DIR)/$@.checksums $(STEP_RELEASE_URL)/checksums.txt
	@echo "$(STEP_CHECKSUMS_SHA256)  $(BUILD_DIR)/$@.checksums" | sha256sum --check --quiet
	@wget -q -O $(BUILD_DIR)/$@ $(STEP_RELEASE_URL)/$(STEP_TARBALL)
	@echo "$$(grep ' $(STEP_TARBALL)$$' $(BUILD_DIR)/$@.checksums | cut -d ' ' -f 1)  $(BUILD_DIR)/$@" | sha256sum --check --quiet
	@rm $(BUILD_DIR)/$@.checksums
	@tar -C $(BUILD_DIR)/data -xf $(BUILD_DIR)/$@
	@echo "done."

$(STEP_BIN): data/step-$(STEP_VERSION).tgz
	@echo "$(CHECKMARK) smallstep/cli version used: $(STEP_VERSION)"

$(CONFIGS_PLAIN_DIR)/files.tar: $(CONFIGS_CIPHER_DIR)/files.tar.jwe | private-dirs
	@echo "$(QUESTIONMARK) $@ missing, trying to decrypt it"
	@$(STEP_BIN) crypto jwe decrypt \
		< $(BUILD_DIR)/$(CONFIGS_CIPHER_DIR)/files.tar.jwe \
		> $(BUILD_DIR)/$@
	@echo "$(CHECKMARK) Password ok"
	@tar x \
		--directory $(BUILD_DIR)/$(CONFIGS_PLAIN_DIR)/ \
		--file $(BUILD_DIR)/$@

$(DOT_STEP_DIR)/config/defaults.json: $(STEP_BIN) $(CONFIGS_PLAIN_DIR)/files.tar | private-dirs
	@echo -n "$(CHECKMARK) "
	@$(STEP_BIN) ca bootstrap --force \
		--ca-url $(shell cat $(BUILD_DIR)/$(CONFIGS_PLAIN_DIR)/ca-url) \
		--fingerprint  $(shell cat $(BUILD_DIR)/$(CONFIGS_PLAIN_DIR)/ca-fingerprint)

$(DOT_STEP_DIR)/user_email: | private-dirs
	@mkdir -p $(DOT_STEP_DIR)
	@echo -n "$(QUESTIONMARK) "
	@systemd-ask-password --echo "Identity missing, please insert your company e-mail:" > $(BUILD_DIR)/$@

$(DOT_STEP_DIR)/TLS_TOKEN: $(DOT_STEP_DIR)/config/defaults.json $(CONFIGS_PLAIN_DIR)/files.tar $(DOT_STEP_DIR)/user_email
	@mkdir -p $(TLS_CERTS_DIR)
	@echo "$(CHECKMARK) A token is required to generate the user certificate."
	@echo -n "$(CHECKMARK) "
	@$(STEP_BIN) oauth \
		--oidc \
		--bare \
		--provider $(OIDC_PROVIDER) \
		--listen localhost:0 \
		--client-id $(shell cat $(BUILD_DIR)/$(CONFIGS_PLAIN_DIR)/client-id) \
		--client-secret $(shell cat $(BUILD_DIR)/$(CONFIGS_PLAIN_DIR)/client-secret) \
		--email $(shell cat $(BUILD_DIR)/$(DOT_STEP_DIR)/user_email) \
		--prompt=select_account \
		> $(BUILD_DIR)/$@

$(TLS_CERTS_DIR)/user.crt: $(DOT_STEP_DIR)/user_email $(DOT_STEP_DIR)/TLS_TOKEN
	@$(STEP_BIN) ca certificate --force \
		--token $(shell cat $(BUILD_DIR)/$(DOT_STEP_DIR)/TLS_TOKEN) \
		$(shell cat $(BUILD_DIR)/$(DOT_STEP_DIR)/user_email) \
		$(BUILD_DIR)/$@ \
		$(BUILD_DIR)/$(patsubst %.crt,%.key,$@)
	@openssl pkcs12 \
		-passout pass: \
		-inkey $(BUILD_DIR)/$(TLS_CERTS_DIR)/user.key \
		-in $(BUILD_DIR)/$@ \
		-export \
		-out $(BUILD_DIR)/$@.p12
	@echo "$(CHECKMARK) PKCS #12: $(BUILD_DIR)/$@.p12"

$(DOT_STEP_DIR)/SSH_TOKEN: $(DOT_STEP_DIR)/user_email $(TLS_CERTS_DIR)/user.crt
	@mkdir -p $(SSH_CERTS_DIR)
	@echo "$(CHECKMARK) A token is required to generate the ssh certificate."
	@$(STEP_BIN) ca token \
		$(shell cat $(BUILD_DIR)/$(DOT_STEP_DIR)/user_email) \
		--ssh \
		--provisioner "x5c-for-ssh" \
		--x5c-cert $(BUILD_DIR)/$(TLS_CERTS_DIR)/user.crt \
		--x5c-key $(BUILD_DIR)/$(TLS_CERTS_DIR)/user.key \
		> $(BUILD_DIR)/$@

$(SSH_CERTS_DIR)/ssh_user_key-cert.pub: $(DOT_STEP_DIR)/user_email $(TLS_CERTS_DIR)/user.crt $(DOT_STEP_DIR)/SSH_TOKEN
	@rm -f $(BUILD_DIR)/$(SSH_CERTS_DIR)/ssh_user_key*
	@ssh-keygen \
		-t ed25519 \
		-N '' \
		-f $(BUILD_DIR)/$(SSH_CERTS_DIR)/ssh_user_key \
		> /dev/null
	@echo "$(CHECKMARK) SSH private key: $(BUILD_DIR)/$(SSH_CERTS_DIR)/ssh_user_key"
	@echo "$(CHECKMARK) SSH public key:  $(BUILD_DIR)/$(SSH_CERTS_DIR)/ssh_user_key.pub"
	@$(STEP_BIN) ssh certificate \
		$(shell cat $(BUILD_DIR)/$(DOT_STEP_DIR)/user_email) \
		$(BUILD_DIR)/$(SSH_CERTS_DIR)/ssh_user_key.pub \
		--token "$(shell cat $(BUILD_DIR)/$(DOT_STEP_DIR)/SSH_TOKEN)" \
		--sign

.PHONY: check-expiration
check-expiration: $(STEP_BIN)
	@if grep -qi '@confinet\.it' $(BUILD_DIR)/$(DOT_STEP_DIR)/user_email 2> /dev/null; then \
		ssh-add -d $(BUILD_DIR)/$(SSH_CERTS_DIR)/ssh_user_key > /dev/null 2>&1 || true; \
		rm -f $(BUILD_DIR)/$(DOT_STEP_DIR)/user_email $(BUILD_DIR)/$(TLS_CERTS_DIR)/* $(BUILD_DIR)/$(DOT_STEP_DIR)/TLS_TOKEN; \
		echo "$(CHECKMARK) Company e-mails are now @galileonetwork.it: old identity and certificates removed"; \
	fi;
	@$(STEP_BIN) certificate needs-renewal --expires-in $(RENEW_BEFORE) $(BUILD_DIR)/$(TLS_CERTS_DIR)/user.crt > /dev/null 2>&1; \
	if [ $$? -ne 1 ]; then \
		ssh-add -d $(BUILD_DIR)/$(SSH_CERTS_DIR)/ssh_user_key > /dev/null 2>&1 || true; \
		rm -f $(BUILD_DIR)/$(TLS_CERTS_DIR)/* $(BUILD_DIR)/$(DOT_STEP_DIR)/TLS_TOKEN; \
		echo "$(CHECKMARK) User certificates expired or expiring within $(RENEW_BEFORE): removed"; \
	else \
		echo "$(CHECKMARK) User certificates still valid"; \
	fi;

.PHONY: create-ssh-certificate
create-ssh-certificate: check-expiration $(SSH_CERTS_DIR)/ssh_user_key-cert.pub

.PHONY: add-ssh-certificate-to-agent
add-ssh-certificate-to-agent: check-expiration $(SSH_CERTS_DIR)/ssh_user_key-cert.pub
	@ssh-add \
		-t $$(( $$(date +%s -d "$$(ssh-keygen -L -f $(BUILD_DIR)/$(SSH_CERTS_DIR)/ssh_user_key-cert.pub | sed -n 's/^\s*Valid: from .* to //p')") - $$(date +%s) )) \
		$(BUILD_DIR)/$(SSH_CERTS_DIR)/ssh_user_key

.PHONY: create-user-certificate
create-user-certificate: check-expiration $(TLS_CERTS_DIR)/user.crt

.PHONY: check-nss
check-nss:
	@if ! dpkg-query -W -f='$${Status}' $(NSS_PACKAGE) 2> /dev/null | grep -q "install ok installed"; then \
		echo "$(QUESTIONMARK) Package $(NSS_PACKAGE) is required to add certificates to browsers but is missing from your system"; \
		echo -n "$(QUESTIONMARK) Do you want to run \`sudo apt install $(NSS_PACKAGE)\` to install it? [y/N] " && read ans && [ $${ans:-N} != y ] && echo "Aborted" && exit 1; \
		sudo apt install $(NSS_PACKAGE); \
	fi;
	@echo "$(CHECKMARK) Package \`$(NSS_PACKAGE)\` present in the system"; \

.PHONY: add-user-certificate-to-browsers
add-user-certificate-to-browsers: check-nss check-expiration $(TLS_CERTS_DIR)/user.crt
	@$(foreach profile,$(shell ls $(HOME)/.mozilla/firefox/*/cert9.db $(HOME)/snap/firefox/common/.mozilla/firefox/*/cert9.db $(HOME)/.pki/nssdb/cert9.db $(HOME)/.local/share/pki/nssdb/cert9.db 2> /dev/null), \
		certutil -D -d $(shell dirname "$(profile)")/ -n $(shell cat $(BUILD_DIR)/$(DOT_STEP_DIR)/user_email) > /dev/null; \
		for key in $$(certutil -K -d $(shell dirname "$(profile)")/ < /dev/null 2> /dev/null \
			| sed -n 's/^<[ 0-9]*> [a-z]* *\([0-9a-f]*\) *$(shell cat $(BUILD_DIR)/$(DOT_STEP_DIR)/user_email)$$/\1/p'); do \
			certutil -F -d $(shell dirname "$(profile)")/ -k $$key; \
		done; \
		pk12util -i $(BUILD_DIR)/$(TLS_CERTS_DIR)/user.crt.p12 -d $(shell dirname "$(profile)")/ -W ""  > /dev/null; \
		echo "$(CHECKMARK) User certificate added to: $(profile)"; \
	)

$(DOT_STEP_DIR)/$(VPN_NAME).ovpn: $(DOT_STEP_DIR)/config/defaults.json $(TLS_CERTS_DIR)/user.crt $(CONFIGS_PLAIN_DIR)/files.tar
	@cp -a $(BUILD_DIR)/$(CONFIGS_PLAIN_DIR)/pfext01-step.ovpn  $(BUILD_DIR)/$@.tmp
	@echo "<ca>"                                      	>> $(BUILD_DIR)/$@.tmp
	@cat $(BUILD_DIR)/$(DOT_STEP_DIR)/certs/root_ca.crt	>> $(BUILD_DIR)/$@.tmp
	@echo "</ca>"                                     	>> $(BUILD_DIR)/$@.tmp
	@echo "<cert>"                                    	>> $(BUILD_DIR)/$@.tmp
	@cat $(BUILD_DIR)/$(TLS_CERTS_DIR)/user.crt      	>> $(BUILD_DIR)/$@.tmp
	@echo "</cert>"                                   	>> $(BUILD_DIR)/$@.tmp
	@echo "<key>"                                     	>> $(BUILD_DIR)/$@.tmp
	@cat $(BUILD_DIR)/$(TLS_CERTS_DIR)/user.key      	>> $(BUILD_DIR)/$@.tmp
	@echo "</key>"                                    	>> $(BUILD_DIR)/$@.tmp
	@mv $(BUILD_DIR)/$@.tmp $(BUILD_DIR)/$@
	@echo "$(CHECKMARK) OpenVPN config: $(BUILD_DIR)/$@"

.PHONY: check-networkmanager
check-networkmanager:
	@if ! dpkg-query -W -f='$${Status}' $(NETWORKMANAGER_PACKAGE) 2> /dev/null | grep -q "install ok installed"; then \
		echo "$(QUESTIONMARK) Package $(NETWORKMANAGER_PACKAGE) is required to add OpenVPN config to system but is missing from your system"; \
		echo -n "$(QUESTIONMARK) Do you want to run \`sudo apt install $(NETWORKMANAGER_PACKAGE)\` to install it? [y/N] " && read ans && [ $${ans:-N} != y ] && echo "Aborted" && exit 1; \
		sudo apt install $(NETWORKMANAGER_PACKAGE); \
	fi;
	@echo "$(CHECKMARK) Package \`$(NETWORKMANAGER_PACKAGE)\` present in the system"; \

.PHONY: create-vpn-config
create-vpn-config: check-expiration $(DOT_STEP_DIR)/$(VPN_NAME).ovpn

$(DOT_STEP_DIR)/$(VPN_NAME).imported: $(DOT_STEP_DIR)/$(VPN_NAME).ovpn
	@nmcli connection delete $(VPN_NAME) > /dev/null 2> /dev/null || true
	@echo -n "$(CHECKMARK) "
	@nmcli connection import type openvpn file $(BUILD_DIR)/$<
	@nmcli connection modify $(VPN_NAME) ipv4.never-default yes
	@touch $(BUILD_DIR)/$@

.PHONY: check-vpn-connection
check-vpn-connection:
	@nmcli connection show $(VPN_NAME) > /dev/null 2>&1 \
		|| rm -f $(BUILD_DIR)/$(DOT_STEP_DIR)/$(VPN_NAME).imported

.PHONY: add-vpn-config-to-system
add-vpn-config-to-system: check-expiration check-networkmanager check-vpn-connection $(DOT_STEP_DIR)/$(VPN_NAME).imported
	@echo "$(CHECKMARK) Type \`nmcli connection up $(VPN_NAME)\` to start the VPN from cli"

.PHONY: encrypt-configs
encrypt-configs: data/step-$(STEP_VERSION).tgz
	tar cvp \
		--directory $(BUILD_DIR)/$(CONFIGS_PLAIN_DIR)/ \
		--file $(BUILD_DIR)/$(CONFIGS_PLAIN_DIR)/files.tar \
		--exclude ./files.tar \
		--exclude ./.gitignore \
		./
	$(STEP_BIN) crypto jwe encrypt --alg PBES2-HS512+A256KW \
		< $(BUILD_DIR)/$(CONFIGS_PLAIN_DIR)/files.tar \
		> $(BUILD_DIR)/$(CONFIGS_CIPHER_DIR)/files.tar.jwe
	rm $(BUILD_DIR)/$(CONFIGS_PLAIN_DIR)/files.tar

.PHONY: clean
clean:
	rm -fr $(BUILD_DIR)/data/*
