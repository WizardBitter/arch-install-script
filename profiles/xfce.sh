# shellcheck shell=bash disable=SC2034
PROFILE_TITLE="XFCE"
PROFILE_PACKAGES=(xorg-server xfce4 xfce4-goodies lightdm lightdm-gtk-greeter network-manager-applet
                  power-profiles-daemon bluez bluez-utils blueman pavucontrol gvfs ark
                  firefox firefox-ublock-origin ntfs-3g)
PROFILE_SERVICES=(lightdm.service bluetooth.service power-profiles-daemon.service)
