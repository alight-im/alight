# Real-time clock drivers

Regular Swift user-space drivers for the `RealTimeClock` family (DeviceKit.md
section 14.3: wall-clock persistence for the time service).

| Driver | Hardware | Matched by |
| --- | --- | --- |
| `PL031Clock` | ARM PrimeCell PL031 | `dt.compatible` `arm,pl031` |
| `GoldfishClock` | Goldfish RTC (RISC-V and Android virtual boards) | `dt.compatible` `google,goldfish-rtc` |
| `MC146818Clock` | PC CMOS clock | `acpi.hid` `PNP0B00` |

`RealTimeClock` reads and sets the time in UTC and arms one wake alarm. An
alarm that is not strictly in the device's future is refused, never fired at
once; `serviceInterrupt()` acknowledges the device and reports whether the
alarm was the cause. `CivilTime` is the constant-time calendar arithmetic the
CMOS clock needs.

The CMOS driver follows the encoding firmware left in register B (BCD or
binary, 12- or 24-hour), never returns a snapshot torn by an update, treats a
clock that lost power as a hardware error rather than a time, and refuses
alarms a day or more ahead because the chip compares time of day only.

Tests: `swift test --filter RealTimeClockDriverTests`. `ClockDeviceTests` run
each driver against QEMU's device models under the qtest accelerator
(`qemu-system-aarch64`, `-riscv64`, `-x86_64` on `PATH`, or
`TARWIN_QEMU_AARCH64`, `TARWIN_QEMU_RV64`, `TARWIN_QEMU_X64`); they skip when
the emulator is missing or built without qtest. `FaultTests` script the
failures an emulator cannot produce.
