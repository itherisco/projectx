#!/bin/bash
set -e

echo "Setting up ITHERIS system directories..."

# Create /run/itheris/ with 0755 permissions, owned by badra:badra
echo "Creating /run/itheris/..."
if mkdir -p /run/itheris; then
    chmod 0755 /run/itheris
    chown badra:badra /run/itheris 2>/dev/null || true
    echo "  /run/itheris/ created with permissions 0755"
else
    echo "  Error: Failed to create /run/itheris/" >&2
    exit 1
fi

# Create /home/badra/.itheris/run/
echo "Creating /home/badra/.itheris/run/..."
if mkdir -p /home/badra/.itheris/run; then
    chmod 0755 /home/badra/.itheris/run
    chown badra:badra /home/badra/.itheris/run 2>/dev/null || true
    echo "  /home/badra/.itheris/run/ created"
else
    echo "  Error: Failed to create /home/badra/.itheris/run/" >&2
    exit 1
fi

# Create /var/log/itheris/
echo "Creating /var/log/itheris/..."
if mkdir -p /var/log/itheris; then
    chmod 0755 /var/log/itheris
    chown badra:badra /var/log/itheris 2>/dev/null || true
    echo "  /var/log/itheris/ created"
else
    echo "  Error: Failed to create /var/log/itheris/" >&2
    exit 1
fi

echo "All system directories created successfully."