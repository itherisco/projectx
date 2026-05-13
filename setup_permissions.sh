#!/bin/bash
# setup_permissions.sh - Grant user access to /dev/watchdog and GPIO pins
# for ITHERIS hardware monitoring capabilities

set -e

# Configuration - can be overridden via environment variables
USER="${USER:-badra}"
WATCHDOG_DEVICE="${WATCHDOG_DEVICE:-/dev/watchdog}"
GPIO_GROUP="${GPIO_GROUP:-gpio}"

# Show usage if requested
if [ "$1" = "-h" ] || [ "$1" = "--help" ]; then
    echo "Usage: $0 [USER] [WATCHDOG_DEVICE] [GPIO_GROUP]"
    echo ""
    echo "Environment variables (default values shown):"
    echo "  USER=$USER"
    echo "  WATCHDOG_DEVICE=$WATCHDOG_DEVICE"
    echo "  GPIO_GROUP=$GPIO_GROUP"
    echo ""
    echo "Example:"
    echo "  USER=myuser $0"
    exit 0
fi

# Allow command-line override
[ -n "$1" ] && USER="$1"
[ -n "$2" ] && WATCHDOG_DEVICE="$2"
[ -n "$3" ] && GPIO_GROUP="$3"

# Verify user exists
if ! id "$USER" >/dev/null 2>&1; then
    echo "Error: User '$USER' does not exist"
    echo "Create the user first or specify a different user:"
    echo "  USER=existinguser $0"
    exit 1
fi

echo "Setting up hardware permissions for user $USER..."

# Create gpio group if it doesn't exist
if ! getent group "$GPIO_GROUP" >/dev/null; then
    echo "Creating $GPIO_GROUP group..."
    groupadd "$GPIO_GROUP"
fi

# Add user to gpio group
if ! groups "$USER" | grep -q "\b$GPIO_GROUP\b"; then
    echo "Adding $USER to $GPIO_GROUP group..."
    usermod -a -G "$GPIO_GROUP" "$USER"
fi

# Set permissions for watchdog device
if [ -e "$WATCHDOG_DEVICE" ]; then
    echo "Setting permissions for $WATCHDOG_DEVICE..."
    chown root:"$GPIO_GROUP" "$WATCHDOG_DEVICE" 2>/dev/null || true
    chmod 660 "$WATCHDOG_DEVICE" 2>/dev/null || true
else
    echo "Warning: $WATCHDOG_DEVICE not found (may not be present on this system)"
fi

# Set permissions for GPIO devices
for gpio_dev in /dev/gpiomem /dev/gpiochip*; do
    if [ -e "$gpio_dev" ]; then
        echo "Setting permissions for $gpio_dev..."
        chown root:"$GPIO_GROUP" "$gpio_dev" 2>/dev/null || true
        chmod 660 "$gpio_dev" 2>/dev/null || true
    fi
done

# GPIO sysfs permissions (alternative access method)
GPIO_SYSFS="/sys/class/gpio"
if [ -d "$GPIO_SYSFS" ]; then
    echo "Setting permissions for GPIO sysfs..."
    # Export/unexport files
    chown root:"$GPIO_GROUP" "$GPIO_SYSFS/export" 2>/dev/null || true
    chown root:"$GPIO_SYSFS/unexport" 2>/dev/null || true
    chmod 660 "$GPIO_SYSFS/export" 2>/dev/null || true
    chmod 660 "$GPIO_SYSFS/unexport" 2>/dev/null || true

    # Individual GPIO pin directories will be handled by udev rules
fi

echo "Permissions setup complete."
echo "Note: You may need to log out and back in for group changes to take effect."
echo "Alternatively, run 'newgrp $GPIO_GROUP' in your current session."
echo ""
echo "To install udev rules for automatic permission management:"
echo "  sudo cp 99-itheris-hardware.rules /etc/udev/rules.d/"
echo "  sudo udevadm control --reload-rules"
echo "  sudo udevadm trigger"
echo ""
echo "This will automatically set permissions when devices are detected."