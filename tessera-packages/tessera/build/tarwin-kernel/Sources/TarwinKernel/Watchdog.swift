import KCore
import TarwinPanic
import TarwinWatchdogEntry

// The kernel's watchdog and lockup machinery (Tarwin §30.2).
//
// `tarwin-panic` owns the mechanisms; the linked entries of
// `TarwinWatchdogEntry` hold their one instance in memory the memory stage
// carves, installed here at boot before any other processor starts. The
// composition forwards its scheduling decisions, idle transitions, timer
// interrupts and processor bring-up to the `tarwin_watchdog_*` entries, and
// supplies the machine through the `tarwin_watchdog_platform_*` symbols
// this file defines:
//
//   - no hardware watchdog is driven by this composition yet, so the
//     maximum timeout is zero and the hardware is absent (PN-065): the
//     Arm generic watchdog of an SBSA machine, the q35 chipset's TCO and
//     the rv64 machine's i6300ESB are composition work of their own, and
//     reporting one without the driver would feed nothing. Lockup
//     detection, section 30.2 item 2, stands on its own.
//   - a lockup report (debug images only; this composition is a release
//     image, whose lockups panic instead) is a kernel log line.
//
// Every symbol is called with interrupts masked, allocates nothing and
// takes no lock.

/// Storage the watchdog entries need for `processors`, for the metadata carve.
func watchdogEntryStorageBytes(processors: Int) -> Int? {
  guard let bytes = watchdogEntryBytesRequired(cpuCount: UInt32(processors)) else { return nil }
  return bytes + 64
}

/// Give the watchdog entries their state. False refuses the boot.
func establishWatchdogPath(entryStorage: UInt64, entryBytes: Int, processors: Int) -> Bool {
  let aligned = (entryStorage + 63) & ~63
  guard let base = UnsafeMutableRawPointer(bitPattern: UInt(aligned)),
    entryBytes >= Int(aligned - entryStorage)
  else { return false }
  return installWatchdogEntry(
    storage: UnsafeMutableRawBufferPointer(
      start: base, count: entryBytes - Int(aligned - entryStorage)),
    cpuCount: UInt32(processors), image: .release)
}

// MARK: Platform symbols

/// Zero: this composition drives no hardware watchdog, so the kernel has
/// none to service (see the header above).
@_cdecl("tarwin_watchdog_platform_maximum_timeout")
public func watchdogPlatformMaximumTimeout() -> UInt64 { 0 }

/// Never called: the maximum timeout says there is no hardware.
@_cdecl("tarwin_watchdog_platform_start")
public func watchdogPlatformStart(_ timeout: UInt64) -> Bool { false }

/// Never called: the maximum timeout says there is no hardware.
@_cdecl("tarwin_watchdog_platform_service")
public func watchdogPlatformService() -> Bool { false }

/// Never called: the maximum timeout says there is no hardware.
@_cdecl("tarwin_watchdog_platform_stop")
public func watchdogPlatformStop() -> Bool { false }

/// A lockup a debug image would report. This composition is a release
// image, whose lockups panic through the entry instead; the symbol exists
/// for the link.
@_cdecl("tarwin_watchdog_platform_lockup_report")
public func watchdogPlatformLockupReport(
  _ kind: UInt8, _ cpu: UInt32, _ observer: UInt32, _ stalledNanoseconds: UInt64
) {
  kernelLog(.sched, .error, "lockup reported on a debug image")
}
