#!/bin/bash

SKIP_MENUCONFIG=${SKIP_MENUCONFIG:-0}
for arg in "$@"; do
    case "$arg" in
        --no-menuconfig|--skip-menuconfig)
            SKIP_MENUCONFIG=1
            ;;
        -h|--help)
            echo "Usage: $0 [--no-menuconfig]"
            echo "  --no-menuconfig  Skip interactive 'make menuconfig' at the end"
            exit 0
            ;;
        *)
            echo "Unknown option: $arg" >&2
            exit 1
            ;;
    esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OPENWRT_DIR="$HOME/openwrt"
echo "script_dir  $SCRIPT_DIR"
echo "openwrt_dir $OPENWRT_DIR"

echo "Enter home directory"
cd "$HOME" || exit

# Check if the openwrt folder exists, and if it does, delete it
if [ -d "$OPENWRT_DIR" ]; then
    echo "Detected openwrt folder, deleting..."
    rm -rf "$OPENWRT_DIR"
    if [ $? -ne 0 ]; then
        echo "Failed to delete openwrt folder, exiting script."
        exit 1
    fi
    echo "openwrt folder deleted."
fi

# Download the official OpenWrt repository
echo "Downloading the official OpenWrt repository..."
git clone -b v23.05.5 --single-branch --depth=1 https://github.com/openwrt/openwrt.git "$OPENWRT_DIR"

# Check if the repository was downloaded correctly
if [ $? -ne 0 ]; then
    echo "Failed to download the OpenWrt repository, exiting script."
    exit 1
fi
echo "OpenWrt repository downloaded successfully."

cd "$OPENWRT_DIR" || exit
# Set magic value
version="23.05.5"
kernel_abi=""
vermagic=""
kmods_base_url=""
for base_url in "https://downloads.openwrt.org" "https://archive.openwrt.org"; do
    manifest_url="${base_url}/releases/${version}/targets/x86/64/openwrt-${version}-x86-64.manifest"
    read -r kernel_abi vermagic <<< "$(curl -fsSL --connect-timeout 15 --max-time 60 "$manifest_url" | awk '/^kernel - / { split($3, a, "-"); print a[1] "-" a[2] "-" a[3], a[3]; exit }')"
    if [ -n "$kernel_abi" ] && [ -n "$vermagic" ]; then
        kmods_base_url="$base_url"
        break
    fi
done

if [ -z "$kernel_abi" ] || [ -z "$vermagic" ]; then
    echo "Failed to fetch kernel_abi/vermagic from OpenWrt manifest, exiting script." >&2
    exit 1
fi

echo "Detected kernel_abi=$kernel_abi vermagic=$vermagic from $kmods_base_url"
echo "$vermagic" > vermagic
# Modify the kernel configuration file by commenting out a specific line and adding a new line below it.
# Comment out the line: grep '=[ym]' $(LINUX_DIR)/.config.set | LC_ALL=C sort | $(MKHASH) md5 > $(LINUX_DIR)/.vermagic
sed -i "/.vermagic/ s/^/# /" include/kernel-defaults.mk
# Insert a new line below the commented line: cp $(TOPDIR)/vermagic $(LINUX_DIR)/.vermagic
sed -i "/.vermagic/ a \cp \$(TOPDIR)/vermagic \$(LINUX_DIR)/.vermagic" include/kernel-defaults.mk
# Insert a tab at the beginning of the new line to ensure proper indentation, otherwise the `make` command will fail
sed -i "s/^cp \$(TOPDIR)\/vermagic \$(LINUX_DIR)\/.vermagic$/\tcp \$(TOPDIR)\/vermagic \$(LINUX_DIR)\/.vermagic/" include/kernel-defaults.mk

# Setting up kmod software source
mkdir -p files/etc/opkg
cat > files/etc/opkg/customfeeds.conf <<EOF
src/gz kmods_custom ${kmods_base_url}/releases/$version/targets/x86/64/kmods/$kernel_abi
EOF

# Prompt completion
echo "Kernel configuration file has been automatically modified."

# Function: Run ./scripts/feeds update -a and retry if it fails
retry_feeds_update() {
    local attempt=0
    local max_attempts=5
    local success=0

    while [ $attempt -lt $max_attempts ]; do
        echo "Attempting to run ./scripts/feeds update -a (Attempt: $((attempt + 1)))..."
        ./scripts/feeds update -a

        # Exit the loop if successful
        if [ $? -eq 0 ]; then
            echo "Feeds updated successfully."
            success=1
            break
        fi

        attempt=$((attempt + 1))
        echo "Feeds update failed, retrying in 2 seconds..."
        sleep 2
    done

    # If all 5 attempts fail, exit the script
    if [ $success -ne 1 ]; then
        echo "Failed to run ./scripts/feeds update -a after 5 attempts, exiting script."
        exit 1
    fi
}

# Add third-party sources to feeds.conf.default
echo "Adding third-party sources"

# Download and update all feeds
retry_feeds_update

# Install all feeds
./scripts/feeds install -a
# Install feeds again
./scripts/feeds install -a

# Remove conflicting apps

# Enter "$SCRIPT_DIR" directory and copy files to source directory
cd "$SCRIPT_DIR" || exit
cp -r vlmcsd "$OPENWRT_DIR/feeds/packages/net/"
cp -r ipv6-helper adbyby "$OPENWRT_DIR/package/"
cp -r luci/* "$OPENWRT_DIR/feeds/luci/applications/"

# Return to the openwrt directory
cd "$OPENWRT_DIR" || exit

# Remove the lower version of golang
rm -rf feeds/packages/lang/golang

# Download the higher version of golang
git clone https://github.com/kenzok8/golang feeds/packages/lang/golang
# Wait for 2 seconds
echo "Waiting for 2 seconds..."
sleep 2

# Download the turboacc plugin and install it
curl -sSL https://raw.githubusercontent.com/chenmozhijin/turboacc/luci/add_turboacc.sh -o add_turboacc.sh && bash add_turboacc.sh


# Modify dockerd build dependencies
# Specify the Config.in file path
CONFIG_IN_PATH="feeds/packages/utils/dockerd/Config.in"
# Comment out the line 'select PACKAGE_cgroupfs-mount'
echo "Commenting out 'select PACKAGE_cgroupfs-mount' in the Config.in file..."
sed -i '/^[[:space:]]*select PACKAGE_cgroupfs-mount/s/^/# /' "$CONFIG_IN_PATH"

# Modify the hostname
CONFIG_GENERATE="package/base-files/files/bin/config_generate"
sed -i "s/\(hostname=\)'OpenWrt'/\1'NostopWrt'/" "$CONFIG_GENERATE"
echo "Default hostname have been modified. Starting to update and install feeds again..."


# Update all feeds again
./scripts/feeds update -a

# Check if the feeds update was successful
if [ $? -ne 0 ]; then
    echo "Feeds update failed, exiting script."
    exit 1
fi

echo "Feeds updated successfully, proceeding with installation..."

# Install all feeds
./scripts/feeds install -a

# Check if the feeds installation was successful
if [ $? -ne 0 ]; then
    echo "Feeds installation failed, exiting script."
    exit 1
fi

# Update all feeds and install them again
./scripts/feeds update -a
./scripts/feeds install -a

echo "Feeds installation successful, all customizations are complete."

# echo "back script_dir $SCRIPT_DIR"
# cd "$SCRIPT_DIR" || exit
echo "Starting configuration for build requirements."
#cp "$SCRIPT_DIR/.config" "$OPENWRT_DIR"
if [ "$SKIP_MENUCONFIG" = "1" ] || [ ! -t 0 ] || [ ! -t 1 ]; then
    echo "Skipping interactive 'make menuconfig'."
    echo "Next step: run 'cd $OPENWRT_DIR && make menuconfig' in your terminal to configure and save .config."
else
    make menuconfig
fi
