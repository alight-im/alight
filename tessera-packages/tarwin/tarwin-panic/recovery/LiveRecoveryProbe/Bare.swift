import TarwinBoot
import TarwinPanic

// The probe started bare (see Probe.swift): the harness wrote where the
// memory map and the previous kernel's panic record are into the device
// block, as a boot loader would have said in the boot information.

@_cdecl("recovery_probe_main")
public func recoveryProbeMain() -> UInt32 {
  let block = deviceBlock
  guard word(block, 0) == Device.magic else { return 10 }
  var info = emptyBootInfo()
  info.mapAddress = word(block, Device.mapAddress)
  info.mapCount = word(block, Device.mapCount)
  info.panicRecord = word(block, Device.panicRecord)
  return serveRecovery(info: info, bootSlot: .recovery)
}
