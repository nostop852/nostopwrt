---
name: openwrt-nostopwrt-build
description: >-
  Standardized workflow, conflict resolution, and troubleshooting runbook for
  preparing and building NostopWrt (OpenWrt x86_64) across release branches.
  Use when running openwrt_custom_build.sh, generating .config, resolving
  dnsmasq/dockerd/vermagic issues, speeding up downloads, or running parallel make.
---

# NostopWrt OpenWrt Build Skill

Use this runbook whenever setting up, customizing, troubleshooting, or compiling
OpenWrt from [openwrt_custom_build.sh](../../../openwrt_custom_build.sh).

## 1. Pre-build Script Execution

- In non-interactive shells or agent environments (no TTY), pass `--no-menuconfig` from the repository root:
  ```bash
  bash ./openwrt_custom_build.sh --no-menuconfig
  ```
- Target version resolution order: `--version <x.y.z>` > `OPENWRT_VERSION` env var > `OPENWRT_VERSION` file in the repository root.
- The script clones the target OpenWrt tag into `$HOME/openwrt` (`OPENWRT_DIR`, removing any previous `$HOME/openwrt`), links `$OPENWRT_DIR/dl` to `$HOME/openwrt_dl` (`OPENWRT_DL_DIR`) so cached tarballs survive rebuilds, copies local packages (`vlmcsd`, `ipv6-helper`, `adbyby`, `luci/*`) from `SCRIPT_DIR`, and applies `configs/x86_64.seed` + `make defconfig` (unless `--no-seed-config` is passed).
- **Manifest & `vermagic` resilience**: `downloads.openwrt.org` intermittently returns HTTP `503`. The script tries `downloads.openwrt.org` first and falls back to `archive.openwrt.org`, parsing both `23.05` (`<kver>-<abi>-<hash>`) and `24.10+` (`<kver>~<hash>-r<abi>`) manifest formats, and failing fast if `kernel_abi` or `vermagic` is empty.
- **`dockerd` dependency patch**: `feeds/packages/utils/dockerd/Config.in` indents `select PACKAGE_cgroupfs-mount` with a leading tab. Any `sed` rule must match `^[[:space:]]*select PACKAGE_cgroupfs-mount`.

## 2. `.config` Preparation & Package Conflicts

- Match the manifest target (`x86` / `64` / `DEVICE_generic`).
- **`dnsmasq` vs `dnsmasq-full` clash**: `luci-app-adbyby-plus` selects `dnsmasq-full`. Target defaults keep `CONFIG_PACKAGE_dnsmasq=y`, which causes `check_data_file_clashes` in `package/install`. Always disable `dnsmasq` before `make defconfig`:
  ```bash
  sed -i 's/^CONFIG_PACKAGE_dnsmasq=y/# CONFIG_PACKAGE_dnsmasq is not set/' "$HOME/openwrt/.config"
  make -C "$HOME/openwrt" defconfig
  ```
- **Target filtering**: `luci-app-cpufreq` is not built for `x86_64` and is automatically dropped by `make defconfig`.

## 3. Source Downloads (`make download`)

- **Do not set `CONFIG_LOCALMIRROR="https://sources.openwrt.org..."` globally**: `sources.openwrt.org` may be heavily rate-limited compared to upstream origins (`cdn.kernel.org`, GitHub, etc.). Let `scripts/download.pl` try upstream URLs first and fall back to OpenWrt mirrors automatically.
- Before retrying an interrupted `make download`, clean stale partial files:
  ```bash
  rm -f "$HOME/openwrt/dl/"*.dl "$HOME/openwrt/dl/"*.hash
  ```

## 4. Parallel Compilation (`make -jN`) & FD Leak Fix

- Agent/daemon shells may pass extra open file descriptors (`FD 3..10`) without `FD_CLOEXEC`. GNU Make 4.3 then allocates `--jobserver-auth=7,9`, and OpenWrt's top-level `Makefile` (`8>&1 9>&2`) clobbers `FD 9`, silently forcing a single-threaded `-j1` build.
- **Always close FDs > 2 before invoking parallel `make`**:
  ```bash
  cd "$HOME/openwrt" && bash -c '
    for fd in /proc/$$/fd/*; do
      b=${fd##*/}
      [ "$b" -gt 2 ] && eval "exec ${b}>&-" 2>/dev/null || true
    done
    exec make -j"${JOBS:-$(nproc)}"
  '
  ```
- On memory-constrained hosts, cap `JOBS` (e.g. `JOBS=4`) to avoid OOM during heavy C++/Go link steps.

## 5. Fast Incremental Rebuild (Kernel / `vermagic` / `files/`)

When updating `vermagic`, `files/etc/opkg/customfeeds.conf`, or kernel patches without needing a full toolchain rebuild:

```bash
cd "$HOME/openwrt"
rm -rf bin/ build_dir/target-x86_64_musl/root-x86/
make target/linux/clean package/kernel/linux/clean \
  package/kernel/button-hotplug/clean package/kernel/gpio-button-hotplug/clean \
  package/turboacc/nft-fullcone/clean package/base-files/clean
```
Then run parallel `make` with FDs > 2 closed.

## 6. Post-Build Verification Checklist

1. **Kernel `vermagic`**: `grep "^kernel " "$HOME/openwrt/bin/targets/x86/64/"*.manifest` matches `$(cat "$HOME/openwrt/vermagic")` (and never `unknown`).
2. **`kmods_custom` feed**: `$HOME/openwrt/build_dir/target-x86_64_musl/root-x86/etc/opkg/customfeeds.conf` includes the full `$kernel_abi` path.
3. **`kmod-*` dependencies**: `grep -E "^(Package: kmod-|Depends: kernel)" "$HOME/openwrt/build_dir/target-x86_64_musl/root-x86/usr/lib/opkg/status"` matches the exact kernel ABI.
4. **Hostname & `dockerd` patch**: `config_generate` in rootfs sets `hostname='NostopWrt'`, and `feeds/packages/utils/dockerd/Config.in` comments out `select PACKAGE_cgroupfs-mount`.
5. **Images**: Verify `.img.gz` outputs exist in `$HOME/openwrt/bin/targets/x86/64/`.
