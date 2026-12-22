# luci-app-fan-bpir4

[中文文档](README.zh-CN.md)

LuCI fan control application for **Banana Pi BPI-R4** (MediaTek MT7988A / Filogic 880).

## Features

- **Real-time dashboard** — animated PC-style fan icon with PWM ring, per-core CPU frequency & usage, load averages, temperature for CPU/SoC and all three Wi-Fi chips, memory usage bar
- **Auto mode** — leverages the kernel `step_wise` thermal governor; configurable trip-point temperatures (low / medium / full speed)
- **Manual mode** — fixed PWM duty cycle with dead-zone warnings (start threshold 66/255, stop threshold 43/255) and quick preset buttons
- **Safe governor switching** — pre-sets the correct PWM based on current temperature before handing off to `step_wise`, preventing the fan from staying stopped after returning from manual mode
- **i18n** — English and Simplified Chinese (zh-cn / zh_Hans)

## Screenshot

![Dashboard](screenshots/dashboard.png)

## Requirements

- OpenWrt 23.05+ / ImmortalWrt 24.10+ (opkg) or OpenWrt 25.12+ (apk)
- Target: `mediatek/filogic` (BPI-R4)
- Package dependencies: `luci-base`; the kernel module `kmod-hwmon-pwmfan` must be present

## Installation

### Build from source

Place this package under `package/` in your OpenWrt build tree, then:

```bash
make menuconfig   # Network → Web Servers/Proxies → luci-app-fan-bpir4
make package/luci-app-fan-bpir4/compile V=s
```

### Install on device

```bash
opkg install luci-app-fan-bpir4_*.ipk                  # OpenWrt <= 24.10
apk add --allow-untrusted luci-app-fan-bpir4-*.apk     # OpenWrt 25.12+
/etc/init.d/fan-bpir4 enable
/etc/init.d/fan-bpir4 start
/etc/init.d/rpcd restart                               # then reload the LuCI page
```

## Configuration

UCI config is stored in `/etc/config/fan-bpir4`:

```
config fan-bpir4
    option mode        'auto'     # auto | manual
    option pwm         '128'      # manual mode PWM value (0-255)
    option temp_low    '40'       # °C, triggers state1 PWM=80  (31%)
    option temp_med    '85'       # °C, triggers state2 PWM=128 (50%)
    option temp_high   '115'      # °C, triggers state3 PWM=255 (100%)
```

## Fan Hardware Notes

Tested on BPI-R4 onboard fan (3-pin, no tach):

| PWM | Duty | Behavior |
|-----|------|----------|
| 0   | 0%   | Stopped |
| ≤ 43 | ≤ 17% | **Stop threshold** — fan stops even if spinning |
| 44–65 | 17–25% | **Dead zone** — cannot start from rest, sustains if already spinning |
| ≥ 66 | ≥ 26% | **Start threshold** — minimum PWM to start from rest |
| 255 | 100% | Full speed |

## License

GPL-2.0

## Device discovery and validation (1.1)

Nothing is addressed by hwmon / trip index any more. Both the init script and the
LuCI page find the devices by what they are:

| What | How it is found |
|---|---|
| Fan PWM | hwmon whose `name` is `pwmfan` |
| CPU temperature | hwmon `cpu_thermal` (zone type `cpu-thermal`, else `thermal_zone0`) |
| Wi-Fi temperatures | hwmon named `phyN` / `mt7996_phyN`, ordered by `N` (three or fewer are shown) |
| Fan cooling device | `cooling_device*` of type `pwm-fan` |
| Low / medium / high thresholds | the three trip points of type `active`, coolest first |

If the three active trip points cannot be identified, thresholds are not written, a
warning is logged and the page shows it after Apply. If `pwmfan` is missing the page
shows a notice and the init script logs it (`logread -e fan-bpir4`); nothing else is touched.

Settings are validated both when written and when read back from UCI:
mode `auto|manual`, PWM 0..255, thresholds low 10..80 / medium 20..100 / high 30..120 with
low < medium < high. Invalid values in `/etc/config/fan-bpir4` fall back to the defaults
and are logged. Leading zeros (`08`) are normalised.

All changes from the page go through `/usr/libexec/fan-bpir4-set` (saves UCI, applies, returns
JSON). The page itself no longer writes to sysfs or runs `/bin/sh`, and the ACL grants only
that one helper:

```bash
/usr/libexec/fan-bpir4-set set auto 128 40 85 115      # mode pwm low med high
```

## Changes in 1.1

- Hardware discovery by name/type instead of hard-coded `hwmon0..4`, `thermal_zone0`, `trip_point_2..4`.
- Validation of all values (helper, init script) and checked sysfs writes with logging.
- One apply implementation (`/usr/lib/fan-bpir4/common.sh`) shared by init and the page.
- Zone is set to `user_space` before the trip points change, then primed and returned to `step_wise`.
- Missing pwmfan or Wi-Fi radios are handled (notice / row hidden) instead of showing zeros.
- ACL: read-only sysfs access plus exec of the helper only; dependency `luci` -> `luci-base`.
