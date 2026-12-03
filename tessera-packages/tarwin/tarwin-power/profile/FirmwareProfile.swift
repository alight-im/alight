// Instantiates the devicetree decoders over a concrete blob so that
// `check-firmware-profile.sh` holds their specialized code, not only their
// generic declarations, to the non-allocating Embedded profile.
import KCore
import TarwinPower
import TarwinPowerFirmware

struct PinnedTree: ByteSource {
  let bytes: UnsafeRawBufferPointer
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

public func firmwareProfile(
  _ blob: UnsafeRawPointer, _ length: Int, _ hardwareIDs: UnsafePointer<UInt64>, _ cpus: Int,
  _ nodes: UnsafeMutablePointer<DeviceTreeIdleNode>, _ nodeCount: Int,
  _ states: UnsafeMutablePointer<CPUIdleState>, _ stateCount: Int,
  _ ranges: UnsafeMutablePointer<CPUIdleRange>, _ trips: UnsafeMutablePointer<ThermalTrip>,
  _ tripCount: Int
) -> Int {
  let tree = PinnedTree(bytes: UnsafeRawBufferPointer(start: blob, count: length))
  var total = 0
  for firmware in [DeviceTreeIdleFirmware.psci(extendedStateID: true), .sbi] as InlineArray<2, _> {
    if case .success(let tables) = deviceTreeIdleStates(
      tree, firmware: firmware, hardwareIDs: UnsafeBufferPointer(start: hardwareIDs, count: cpus),
      nodes: UnsafeMutableBufferPointer(start: nodes, count: nodeCount),
      states: UnsafeMutableBufferPointer(start: states, count: stateCount),
      ranges: UnsafeMutableBufferPointer(start: ranges, count: cpus))
    {
      total += tables.stateCount
    }
  }
  let zones = deviceTreeThermalZones(
    tree, trips: UnsafeMutableBufferPointer(start: trips, count: tripCount)
  ) { zone, trips in
    total += zone.tripCount + trips.count
  }
  if case .success(let count) = zones { total += count }
  return total
}
