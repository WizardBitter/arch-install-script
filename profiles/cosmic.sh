# shellcheck shell=bash disable=SC2034
# COSMIC is still young: expect rough edges.
PROFILE_TITLE="COSMIC (alpha)"
PROFILE_PACKAGES=(cosmic power-profiles-daemon bluez bluez-utils ntfs-3g file-roller)
PROFILE_SERVICES=(cosmic-greeter.service bluetooth.service power-profiles-daemon.service)
