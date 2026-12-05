// Prove Tarwin's aarch64 SBSA generic-watchdog driver on QEMU's emulated
// watchdog: exact identification and quiesced initial state, revision-one
// offset programming, enable readback, one refresh for one new dispatch,
// first-stage timeout evidence, refusal to service after that warning and
// the harness's direct refresh cleanup. A nonzero result is printed by
// Boot.S as two hexadecimal letters.
import KCore
import TarwinArchAarch64

@_extern(c, "tarwin_aarch64_mmio_load32") func mmioLoad32(_ address: UInt64) -> UInt32
@_extern(c, "tarwin_aarch64_mmio_store32") func mmioStore32(_ address: UInt64, _ value: UInt32)
@_extern(c, "tarwin_aarch64_mmio_sync") func mmioSync()

// QEMU virt's statically wired frames when `-device sbsa-gwdt` is present.
// Its device tree orders the control frame first and the refresh frame
// second; interrupt SPI 10 is the same first-stage signal whose WCS.WS0
// state this probe observes.
let refreshFrame: UInt64 = 0x0f00_0000
let controlFrame: UInt64 = 0x0f00_1000
let watchdogID: UInt32 = 0x1_043b
let timeoutTicks: UInt64 = 20_000_000

struct WatchdogMMIO: ArmWatchdogIO {
  func base(_ frame: ArmWatchdogFrame) -> UInt64 {
    switch frame {
    case .control: return controlFrame
    case .refresh: return refreshFrame
    }
  }

  mutating func read(_ frame: ArmWatchdogFrame, _ offset: UInt32) -> UInt32 {
    mmioLoad32(base(frame) + UInt64(offset))
  }

  mutating func write(_ frame: ArmWatchdogFrame, _ offset: UInt32, _ value: UInt32) {
    mmioStore32(base(frame) + UInt64(offset), value)
    mmioSync()
  }
}

func control(_ offset: UInt64) -> UInt32 { mmioLoad32(controlFrame + offset) }
func refresh() {
  mmioStore32(refreshFrame, 0)
  mmioSync()
}

@_cdecl("probe_main")
public func probeMain() -> UInt64 {
  guard control(0xfcc) == watchdogID,
    mmioLoad32(refreshFrame + 0xfcc) == watchdogID
  else { return 1 }
  guard control(0) == 0 else { return 2 }

  guard var watchdog = ArmGenericWatchdog(
    bus: WatchdogMMIO(), offset: timeoutTicks, dispatch: 10)
  else { return 3 }

  guard control(0x8) == UInt32(truncatingIfNeeded: timeoutTicks),
    control(0xc) == UInt32(truncatingIfNeeded: timeoutTicks >> 32),
    control(0) == 1
  else { return 4 }

  // One completed scheduling decision services the countdown. Repeating the
  // same decision is not new evidence and must not refresh it.
  guard watchdog.service(dispatch: 11) else { return 5 }
  guard !watchdog.service(dispatch: 11) else { return 6 }

  var spins: UInt64 = 0
  while control(0) & 2 == 0 {
    spins &+= 1
    if spins > 200_000_000 { return 7 }
    armSpinPause()
  }

  // WS0 is first-stage timeout evidence. Service must not hide it behind a
  // later dispatch: the machine is already inside the second and final stage.
  guard !watchdog.service(dispatch: 12) else { return 8 }

  // Harness cleanup only: the probe itself has proven the production refusal,
  // and now must not let the second stage reset QEMU before the pass report.
  refresh()
  guard control(0) == 1 else { return 9 }
  return 0
}
