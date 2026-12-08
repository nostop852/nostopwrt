#!/bin/bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OPENWRT_DIR="${OPENWRT_DIR:-$HOME/openwrt}"
OPENWRT_DL_DIR="${OPENWRT_DL_DIR:-$HOME/openwrt_dl}"
SKIP_MENUCONFIG="${SKIP_MENUCONFIG:-0}"
CLI_VERSION=""
SEED_CONFIG="${SEED_CONFIG:-}"
USE_SEED_CONFIG=1

usage() {
    cat <<EOF
Usage: $0 [options]
  --version <x.y.z>      OpenWrt release version to build (overrides OPENWRT_VERSION)
  --seed-config <path>   Seed .config path (default: \$SCRIPT_DIR/configs/x86_64.seed if present)
  --no-seed-config       Do not apply default seed .config
  --dl-dir <path>        Persistent download cache directory (default: \$HOME/openwrt_dl)
  --no-menuconfig        Skip interactive 'make menuconfig' at the end
  -h, --help             Show this help message
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --version)
            [ $# -ge 2 ] || { echo "Missing value for --version" >&2; exit 1; }
            CLI_VERSION="$2"
            shift 2
            ;;
        --version=*)
            CLI_VERSION="${1#*=}"
            shift
            ;;
        --seed-config)
            [ $# -ge 2 ] || { echo "Missing value for --seed-config" >&2; exit 1; }
            SEED_CONFIG="$2"
            USE_SEED_CONFIG=1
            shift 2
            ;;
        --seed-config=*)
            SEED_CONFIG="${1#*=}"
            USE_SEED_CONFIG=1
            shift
            ;;
        --no-seed-config)
            USE_SEED_CONFIG=0
            shift
            ;;
        --dl-dir)
            [ $# -ge 2 ] || { echo "Missing value for --dl-dir" >&2; exit 1; }
            OPENWRT_DL_DIR="$2"
            shift 2
            ;;
        --dl-dir=*)
            OPENWRT_DL_DIR="${1#*=}"
            shift
            ;;
        --no-menuconfig|--skip-menuconfig)
            SKIP_MENUCONFIG=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

resolve_version() {
    local v=""
    if [ -n "$CLI_VERSION" ]; then
        v="$CLI_VERSION"
    elif [ -n "${OPENWRT_VERSION:-}" ]; then
        v="$OPENWRT_VERSION"
    elif [ -f "$SCRIPT_DIR/OPENWRT_VERSION" ]; then
        v="$(tr -d ' \t\r\n' < "$SCRIPT_DIR/OPENWRT_VERSION")"
    fi
    v="${v#v}"
    if [ -z "$v" ]; then
        echo "Failed to resolve OpenWrt version. Set --version, OPENWRT_VERSION, or $SCRIPT_DIR/OPENWRT_VERSION." >&2
        exit 1
    fi
    echo "$v"
}

parse_manifest_kernel_info() {
    awk '/^kernel - / {
        v = $3
        if (index(v, "~") > 0) {
            split(v, p, "~")
            if (match(p[2], /-r[0-9]+$/)) {
                hash = substr(p[2], 1, RSTART - 1)
                abi = substr(p[2], RSTART + 2)
                print p[1] "-" abi "-" hash, hash
            }
        } else {
            split(v, a, "-")
            if (a[1] != "" && a[2] != "" && a[3] != "") {
                print a[1] "-" a[2] "-" a[3], a[3]
            }
        }
        exit
    }'
}

configure_custom_kmods_feed() {
    local base_url="$1"
    local ver="$2"
    local abi="$3"
    mkdir -p files/etc/opkg
    cat > files/etc/opkg/customfeeds.conf <<EOF
src/gz kmods_custom ${base_url}/releases/${ver}/targets/x86/64/kmods/${abi}
EOF
}

retry_feeds_update() {
    local attempt=0
    local max_attempts=5

    while [ $attempt -lt $max_attempts ]; do
        echo "Attempting to run ./scripts/feeds update -a (Attempt: $((attempt + 1)))..."
        if ./scripts/feeds update -a; then
            echo "Feeds updated successfully."
            return 0
        fi
        attempt=$((attempt + 1))
        echo "Feeds update failed, retrying in 2 seconds..."
        sleep 2
    done

    echo "Failed to run ./scripts/feeds update -a after $max_attempts attempts, exiting script." >&2
    exit 1
}

version="$(resolve_version)"
tag="v${version}"

if [ "$USE_SEED_CONFIG" = "1" ] && [ -z "$SEED_CONFIG" ] && [ -f "$SCRIPT_DIR/configs/x86_64.seed" ]; then
    SEED_CONFIG="$SCRIPT_DIR/configs/x86_64.seed"
fi

echo "script_dir  $SCRIPT_DIR"
echo "openwrt_dir $OPENWRT_DIR"
echo "dl_dir      ${OPENWRT_DL_DIR:-disabled}"
echo "version     $version ($tag)"
echo "seed_config ${SEED_CONFIG:-none}"

cd "$HOME" || exit 1

# Preserve an existing unlinked dl/ directory on first migration if OPENWRT_DL_DIR does not exist yet
if [ -n "$OPENWRT_DL_DIR" ] && [ ! -e "$OPENWRT_DL_DIR" ] && [ -d "$OPENWRT_DIR/dl" ] && [ ! -L "$OPENWRT_DIR/dl" ]; then
    echo "Migrating existing $OPENWRT_DIR/dl to $OPENWRT_DL_DIR..."
    mkdir -p "$(dirname "$OPENWRT_DL_DIR")"
    mv "$OPENWRT_DIR/dl" "$OPENWRT_DL_DIR" || exit 1
fi

# Check if the openwrt folder exists, and if it does, delete it
if [ -d "$OPENWRT_DIR" ]; then
    echo "Detected openwrt folder, deleting..."
    rm -rf "$OPENWRT_DIR" || { echo "Failed to delete openwrt folder, exiting script." >&2; exit 1; }
    echo "openwrt folder deleted."
fi

# Download the official OpenWrt repository
echo "Downloading the official OpenWrt repository ($tag)..."
git clone -b "$tag" --single-branch --depth=1 https://github.com/openwrt/openwrt.git "$OPENWRT_DIR" || {
    echo "Failed to download the OpenWrt repository ($tag), exiting script." >&2
    exit 1
}
echo "OpenWrt repository downloaded successfully."

cd "$OPENWRT_DIR" || exit 1

if [ -n "$OPENWRT_DL_DIR" ]; then
    mkdir -p "$OPENWRT_DL_DIR" || exit 1
    rm -rf "$OPENWRT_DIR/dl"
    ln -s "$OPENWRT_DL_DIR" "$OPENWRT_DIR/dl" || exit 1
fi

# Fetch kernel_abi and vermagic from official release manifest (with archive fallback)
kernel_abi=""
vermagic=""
kmods_base_url=""
for base_url in "https://downloads.openwrt.org" "https://archive.openwrt.org"; do
    manifest_url="${base_url}/releases/${version}/targets/x86/64/openwrt-${version}-x86-64.manifest"
    read -r kernel_abi vermagic <<< "$(curl -fsSL --connect-timeout 15 --max-time 60 "$manifest_url" | parse_manifest_kernel_info)"
    if [ -n "$kernel_abi" ] && [ -n "$vermagic" ]; then
        kmods_base_url="$base_url"
        break
    fi
done

if [ -z "$kernel_abi" ] || [ -z "$vermagic" ]; then
    echo "Failed to fetch kernel_abi/vermagic from OpenWrt manifest for $version, exiting script." >&2
    exit 1
fi

echo "Detected kernel_abi=$kernel_abi vermagic=$vermagic from $kmods_base_url"
echo "$vermagic" > vermagic

# Reuse official vermagic in kernel-defaults.mk
sed -i "/.vermagic/ s/^/# /" include/kernel-defaults.mk
sed -i "/.vermagic/ a \cp \$(TOPDIR)/vermagic \$(LINUX_DIR)/.vermagic" include/kernel-defaults.mk
sed -i "s/^cp \$(TOPDIR)\/vermagic \$(LINUX_DIR)\/.vermagic$/\tcp \$(TOPDIR)\/vermagic \$(LINUX_DIR)\/.vermagic/" include/kernel-defaults.mk

configure_custom_kmods_feed "$kmods_base_url" "$version" "$kernel_abi"
echo "Kernel configuration file has been automatically modified."

# Update and install feeds
retry_feeds_update
./scripts/feeds install -a
./scripts/feeds install -a

# Copy local custom packages and LuCI apps
cd "$SCRIPT_DIR" || exit 1
cp -r vlmcsd "$OPENWRT_DIR/feeds/packages/net/"
cp -r ipv6-helper adbyby "$OPENWRT_DIR/package/"
cp -r luci/* "$OPENWRT_DIR/feeds/luci/applications/"

cd "$OPENWRT_DIR" || exit 1

# Replace golang feed with kenzok8/golang
rm -rf feeds/packages/lang/golang
git clone https://github.com/kenzok8/golang feeds/packages/lang/golang || {
    echo "Failed to clone kenzok8/golang, exiting script." >&2
    exit 1
}
echo "Waiting for 2 seconds..."
sleep 2

# Install turboacc plugin
curl -fsSL https://raw.githubusercontent.com/chenmozhijin/turboacc/luci/add_turboacc.sh -o add_turboacc.sh && bash add_turboacc.sh || {
    echo "Failed to install turboacc plugin, exiting script." >&2
    exit 1
}

# Modify dockerd build dependencies (handle leading tabs/spaces)
CONFIG_IN_PATH="feeds/packages/utils/dockerd/Config.in"
if [ -f "$CONFIG_IN_PATH" ]; then
    echo "Commenting out 'select PACKAGE_cgroupfs-mount' in $CONFIG_IN_PATH..."
    sed -i '/^[[:space:]]*select PACKAGE_cgroupfs-mount/s/^/# /' "$CONFIG_IN_PATH"
fi

# Modify default hostname
CONFIG_GENERATE="package/base-files/files/bin/config_generate"
sed -i "s/\(hostname=\)'OpenWrt'/\1'NostopWrt'/" "$CONFIG_GENERATE"
echo "Default hostname has been modified. Starting to update and install feeds again..."

./scripts/feeds update -a || { echo "Feeds update failed, exiting script." >&2; exit 1; }
./scripts/feeds install -a || { echo "Feeds installation failed, exiting script." >&2; exit 1; }
./scripts/feeds update -a || { echo "Second feeds update failed, exiting script." >&2; exit 1; }
./scripts/feeds install -a || { echo "Second feeds installation failed, exiting script." >&2; exit 1; }

echo "Feeds installation successful, all customizations are complete."

if [ "$USE_SEED_CONFIG" = "1" ] && [ -n "$SEED_CONFIG" ]; then
    if [ ! -f "$SEED_CONFIG" ]; then
        echo "Seed config file not found: $SEED_CONFIG" >&2
        exit 1
    fi
    echo "Applying seed config from $SEED_CONFIG..."
    cp "$SEED_CONFIG" "$OPENWRT_DIR/.config" || exit 1
    if grep -qE '^CONFIG_PACKAGE_(dnsmasq-full|luci-app-adbyby-plus)=y' "$OPENWRT_DIR/.config"; then
        if grep -q '^CONFIG_PACKAGE_dnsmasq=y' "$OPENWRT_DIR/.config"; then
            sed -i 's/^CONFIG_PACKAGE_dnsmasq=y/# CONFIG_PACKAGE_dnsmasq is not set/' "$OPENWRT_DIR/.config"
        elif ! grep -q 'CONFIG_PACKAGE_dnsmasq' "$OPENWRT_DIR/.config"; then
            echo "# CONFIG_PACKAGE_dnsmasq is not set" >> "$OPENWRT_DIR/.config"
        fi
    fi
    make defconfig || { echo "make defconfig failed, exiting script." >&2; exit 1; }
fi

echo "Starting configuration for build requirements."
if [ "$SKIP_MENUCONFIG" = "1" ] || [ ! -t 0 ] || [ ! -t 1 ]; then
    echo "Skipping interactive 'make menuconfig'."
    echo "Next step: run 'cd $OPENWRT_DIR && make menuconfig' (or proceed directly to 'make download' / 'make') in your terminal."
else
    make menuconfig
fi
