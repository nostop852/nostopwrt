# NostopWrt (`openwrt_custom_build.sh`)

> **Notice:** Please log in and run this workflow as a normal non-root user.

This repository provides an automated customization and pre-build script for building OpenWrt firmware from official OpenWrt stable releases together with curated third-party packages and LuCI applications.

---

## Branch & Tag Architecture

- **`main`**: Shared baseline branch containing the parameterized build script, default `x86_64` seed config (`configs/x86_64.seed`), shared AI Skill, and documentation.
- **`openwrt-YY.MM`** (e.g., `openwrt-23.05`, `openwrt-24.10`, `openwrt-25.12`): Series-specific branches cut from `main`, each tracking its corresponding `OPENWRT_VERSION` and maintaining **a single annotated Tag** pointing to the latest verified official release for that series.

---

## Overview

1. **Parameterized Base Source**: Reads the target OpenWrt release from `--version <x.y.z>`, `OPENWRT_VERSION` env var, or `OPENWRT_VERSION` file in the repository root.
2. **Included Packages & Apps**: Bundles `vlmcsd`, `ipv6-helper`, `adbyby`, `luci-theme-argon`, and custom `luci-app-*` modules from public repositories, with menu placement and display adjustments. On `openwrt-25.12`, native `golang` (`1.26`+) is retained, `luci-app-turboacc` is excluded due to Kernel 6.12 incompatibility, and `luci-app-adbyby-plus` / `luci-app-zerotier` are disabled in `configs/x86_64.seed`.
3. **Seed `.config` & Persistent `dl/` Cache**: Automatically applies `configs/x86_64.seed` (running `make defconfig`) and links `$HOME/openwrt/dl` to `$HOME/openwrt_dl` (`OPENWRT_DL_DIR`) so source tarballs persist across rebuilds.
4. **Runtime Compatibility Patch**: Sets the default hostname to `NostopWrt` in `package/base-files/files/bin/config_generate` (and comments out `select PACKAGE_cgroupfs-mount` in `dockerd/Config.in` when present).
5. **Configuration & Build**: After running `openwrt_custom_build.sh` in an interactive terminal, `make menuconfig` launches automatically so you can adjust your target/packages, save `.config`, and run `make`.

---

## Standard Usage

### Interactive Terminal

```shell
chmod +x openwrt_custom_build.sh
./openwrt_custom_build.sh
```

Then build the firmware:

```shell
cd ~/openwrt
make -j"$(nproc)"
```

### Non-Interactive / Automated Pre-Build

Use `--no-menuconfig` (or `--skip-menuconfig`) to skip the interactive `make menuconfig` step (also skipped automatically when no TTY is attached), and optionally override `--version`, `--seed-config`, `--no-seed-config`, or `--dl-dir`:

```shell
./openwrt_custom_build.sh --no-menuconfig
# Or override version / dl cache:
./openwrt_custom_build.sh --no-menuconfig --version 23.05.6 --dl-dir "$HOME/openwrt_dl"
```

When `configs/x86_64.seed` is applied, `make defconfig` is already executed with `dnsmasq` disabled so you can proceed directly to `make download` and `make`.

---

## Recent Optimizations with AGY (Antigravity)

The build script and repository workflow were audited, tested end-to-end, and enhanced using **AGY (Antigravity)**:

### Key Improvements

1. **Parameterized Version, Seed Config & Persistent Cache**
   - Replaced relative working-directory assumptions with `SCRIPT_DIR`, `OPENWRT_DIR` (`$HOME/openwrt`), and `OPENWRT_DL_DIR` (`$HOME/openwrt_dl`), plus `OPENWRT_VERSION` / `--version` parameterization.
   - Added `configs/x86_64.seed` automatic seeding (`--seed-config` / `--no-seed-config`), `--no-menuconfig` / `--skip-menuconfig` flags, `-h` / `--help` usage output, and automatic non-TTY detection.

2. **Resilient Cross-Version `vermagic` & `kmods` Feed Fetching**
   - Fixed silent failures when `downloads.openwrt.org` returns HTTP `503` (Varnish backend unavailable), which previously produced an empty `vermagic` file and caused OpenWrt to fall back to `unknown`.
   - Added `curl -fsSL` timeouts, automatic fallback from `downloads.openwrt.org` to `archive.openwrt.org`, and compatible manifest `kernel` parsing for both `23.05` (`<kver>-<abi>-<hash>`) and `24.10+` (`<kver>~<hash>-r<abi>`).
   - Updated `files/etc/apk/repositories.d/customfeeds.list` (for `apk` in `25.12+`) or `files/etc/opkg/customfeeds.conf` (for `opkg`) generation to dynamically use the verified base URL and full `kernel_abi` path.

3. **Fixed `dockerd` `Config.in` Patch**
   - Fixed the `sed` pattern in `openwrt_custom_build.sh` from `^select PACKAGE_cgroupfs-mount` to `^[[:space:]]*select PACKAGE_cgroupfs-mount` so the tab-indented line in `feeds/packages/utils/dockerd/Config.in` is reliably commented out.

4. **Codified Build Safeguards & Parallelism Fixes**
   - **`dnsmasq` vs `dnsmasq-full` conflict**: Documented that enabling `luci-app-adbyby-plus` selects `dnsmasq-full`, so `CONFIG_PACKAGE_dnsmasq` must be unset before `make defconfig` to prevent `opkg` file clashes during `package/install`.
   - **Download mirror performance**: Documented avoiding global `CONFIG_LOCALMIRROR="https://sources.openwrt.org..."` overrides so OpenWrt uses fast upstream mirrors first and falls back automatically.
   - **Daemon/agent jobserver fix**: Documented closing inherited file descriptors `> 2` before running parallel `make` under agent/daemon shells, preventing OpenWrt's `8>&1 9>&2` redirection from clobbering GNU Make's jobserver pipe and degrading builds to `-j1`.

### Verified Outcomes

- **End-to-End Compilation**: Successfully verified a complete OpenWrt `23.05.5` (`x86/64` Generic) build producing `squashfs` and `ext4` (`combined` and `combined-efi`) images with `adbyby`, `vlmcsd`, `ipv6helper`, `luci-theme-argon`, `luci-app-turboacc`, and all bundled `luci-app-*` packages.
- **Official Kernel ABI Alignment**: Confirmed the built manifest and rootfs `opkg/status` `kmod-*` dependencies match the official release `kernel_abi` / `vermagic` (instead of `unknown`), with `files/etc/opkg/customfeeds.conf` pointing to the matching `kmods` repository and default hostname set to `NostopWrt`.
- **Fast Incremental Rebuilds**: Validated targeted cleanup (`target/linux`, `package/kernel/*`, `nft-fullcone`, `base-files`) for rapid kernel/`vermagic` rebuilds without recompiling the toolchain.

---

## Using This Project with AI Tools (AGY / Skill-Aware Agents)

This repository includes a project-level skill at:

```text
.agents/skills/openwrt-nostopwrt-build/SKILL.md
```

### How to Use It

1. **Clone and Open in AGY (or another `.agents/skills`-compatible AI tool)**:
   ```shell
   git clone https://github.com/nostop852/nostopwrt.git
   cd nostopwrt
   ```
   AGY automatically discovers `.agents/skills/openwrt-nostopwrt-build/SKILL.md` from the repository root using progressive disclosure (no manual setup required).

2. **Prompt the Agent Naturally**:
   Ask AGY to run pre-build preparation, resolve `.config` conflicts, compile firmware, or verify `vermagic` outputs—for example:
   - *"Run the pre-build script with `--no-menuconfig`, configure an `x86/64` build with the custom LuCI apps, and compile OpenWrt."*
   - *"Use the `openwrt-nostopwrt-build` skill to rebuild the kernel and images after updating `vermagic` and verify the output manifest."*

3. **What the Skill Automates**:
   - Runs `./openwrt_custom_build.sh --no-menuconfig` cleanly in non-interactive shells.
   - Prevents `dnsmasq` / `dnsmasq-full` package clashes when `luci-app-adbyby-plus` is enabled.
   - Closes leaked file descriptors `> 2` before `make` so multi-core compilation runs at full concurrency.
   - Executes incremental kernel/image rebuilds and runs post-build verification checks (`vermagic`, `customfeeds.conf`, `kmod-*` dependencies, hostname, and image outputs).
