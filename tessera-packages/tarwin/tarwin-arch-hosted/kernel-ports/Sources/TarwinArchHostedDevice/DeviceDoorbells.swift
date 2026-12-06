import TarwinArchHostedMachine
import TarwinDevice
import TarwinDeviceKernel
import TarwinObject

// Section 22.3's doorbell boundary on the hosted machine. tarwin-device
// validates the driver's designation and owns the grant lifecycle; this
// port owns the machine facts: whether write-only user device mappings
// exist, which physical aperture backs the page, where the client process's
// doorbell window is, and the invalidating unmap that proves the client can
// no longer reach the device.

/// One page of a device's register region that trusted enumeration and
/// driver binding designated as a doorbell. `offset` and `bytes` are the
/// same values `MmioRange.grantDoorbell` validates.
public struct HostedDoorbellDesignation: Hashable, Sendable {
  public let node: UInt64
  public let aperture: Int
  public let offset: UInt64
  public let bytes: UInt64

  public init(node: UInt64, aperture: Int, offset: UInt64, bytes: UInt64) {
    self.node = node
    self.aperture = aperture
    self.offset = offset
    self.bytes = bytes
  }
}

/// The physical aperture behind doorbell pages of one device node.
///
/// `deviceOffset` is the offset in `registers` of `physicalBase`. Ranges
/// are fixed board facts; overlapping or malformed ranges are dropped when
/// the wiring is constructed rather than resolved ambiguously at grant
/// time.
public struct HostedDoorbellAperture: Sendable {
  public let node: UInt64
  public let physicalBase: UInt64
  public let physicalBytes: UInt64
  public let registers: any HostedDeviceRegisters
  public let deviceOffset: UInt64

  public init(
    node: UInt64, physicalBase: UInt64, physicalBytes: UInt64,
    registers: any HostedDeviceRegisters, deviceOffset: UInt64 = 0
  ) {
    self.node = node
    self.physicalBase = physicalBase
    self.physicalBytes = physicalBytes
    self.registers = registers
    self.deviceOffset = deviceOffset
  }
}

/// Fixed doorbell wiring of a hosted composition. Lookup during a grant is
/// a set lookup plus binary search of this immutable table; it never scans
/// the devices or clients currently live.
public struct HostedDoorbellWiring: Sendable {
  private let designations: Set<HostedDoorbellDesignation>
  private let apertures: [HostedDoorbellAperture]

  public init(
    designations: [HostedDoorbellDesignation], apertures: [HostedDoorbellAperture]
  ) {
    self.designations = Set(designations)
    var accepted: [HostedDoorbellAperture] = []
    accepted.reserveCapacity(apertures.count)
    for aperture in apertures.sorted(by: { $0.physicalBase < $1.physicalBase }) {
      guard aperture.physicalBytes != 0,
        aperture.physicalBase <= UInt64.max - aperture.physicalBytes,
        aperture.deviceOffset <= UInt64.max - aperture.physicalBytes
      else { continue }
      if let last = accepted.last,
        aperture.physicalBase < last.physicalBase + last.physicalBytes
      {
        continue
      }
      accepted.append(aperture)
    }
    self.apertures = accepted
  }

  func designates(node: UInt64, aperture: Int, offset: UInt64, bytes: UInt64) -> Bool {
    designations.contains(
      HostedDoorbellDesignation(node: node, aperture: aperture, offset: offset, bytes: bytes))
  }

  func aperture(node: UInt64, physical: UInt64, bytes: UInt64) -> HostedDoorbellAperture? {
    guard bytes != 0, physical <= UInt64.max - bytes else { return nil }
    var low = 0
    var high = apertures.count
    while low < high {
      let middle = (low + high) / 2
      if apertures[middle].physicalBase <= physical {
        low = middle + 1
      } else {
        high = middle
      }
    }
    guard low != 0 else { return nil }
    let candidate = apertures[low - 1]
    guard candidate.node == node, physical >= candidate.physicalBase,
      physical - candidate.physicalBase <= candidate.physicalBytes,
      bytes <= candidate.physicalBytes - (physical - candidate.physicalBase)
    else { return nil }
    return candidate
  }
}

private struct HostedDoorbellClient {
  let space: HostedAddressSpace
  let base: UInt
}

private struct HostedDoorbellGrant {
  let space: HostedAddressSpace
  let node: UInt64
  let group: UInt64
  let epoch: UInt64
  let client: UInt64
  let physical: UInt64
  let bytes: UInt64
  let address: UInt
}

/// `DeviceDoorbellHardware` over hosted user device mappings.
///
/// A composition registers each client process object by koid with the
/// `HostedAddressSpace` that object represents and with the base of a
/// reserved doorbell window in that space. Installation picks one fixed
/// window slot, maps the backing register page `.write` with device-memory
/// attributes and records the exact lease/epoch/client/physical tuple.
/// Unmap removes the hosted mapping; `HostedAddressSpace.unmap` performs the
/// machine-wide invalidation before returning, which is precisely the
/// synchronization the doorbell protocol requires.
///
/// The hosted machine must offer true write-only user device mappings. On
/// a machine that cannot enforce them the port refuses installation rather
/// than silently making doorbell pages readable. Grant slots and lookup
/// storage are reserved at initialization; operations under the device lock
/// do not grow them.
public struct HostedDeviceDoorbells: DeviceDoorbellHardware {
  public let machine: HostedMachine
  public let wiring: HostedDoorbellWiring
  public let grantCapacity: Int
  private var clients: [UInt64: HostedDoorbellClient]
  private var grants: [Int: HostedDoorbellGrant]
  private var physicalGrants: [UInt64: Int]
  private var freeSlots: [Int]

  /// Make the port with storage for `grantCapacity` simultaneous grants.
  /// Client registration storage is likewise bounded to `clientCapacity`.
  public init(
    machine: HostedMachine, wiring: HostedDoorbellWiring, grantCapacity: Int = 256,
    clientCapacity: Int = 256
  ) {
    self.machine = machine
    self.wiring = wiring
    self.grantCapacity = max(0, grantCapacity)
    clients = [:]
    clients.reserveCapacity(max(0, clientCapacity))
    grants = [:]
    grants.reserveCapacity(self.grantCapacity)
    physicalGrants = [:]
    physicalGrants.reserveCapacity(self.grantCapacity)
    freeSlots = Array((0..<self.grantCapacity).reversed())
    freeSlots.reserveCapacity(self.grantCapacity)
  }

  /// Register the address space behind a client process object. The base
  /// must be page-aligned, belong to this port's machine and have room for
  /// `grantCapacity` pages below the user boundary. Registration happens outside the device lock, when
  /// the composition binds or creates the client; false refuses an
  /// overlapping identity or a malformed window.
  @discardableResult
  public mutating func registerClient(
    _ koid: UInt64, space: HostedAddressSpace, doorbellBase base: UInt
  ) -> Bool {
    guard clients[koid] == nil, grantCapacity != 0, space.machine === machine,
      base & UInt(space.pageBytes - 1) == 0, base < HostedAddressSpace.userLimit
    else { return false }
    let window = UInt(grantCapacity) * UInt(space.pageBytes)
    guard window <= HostedAddressSpace.userLimit - base else { return false }
    clients[koid] = HostedDoorbellClient(space: space, base: base)
    return true
  }

  /// Remove a client registration because the process is gone. Grants keep
  /// the exact address-space object they must unmap, so teardown still
  /// removes any mapping that outlived registration; when the space itself
  /// is already gone the hosted mapping is gone with it.
  @discardableResult
  public mutating func unregisterClient(_ koid: UInt64) -> Bool {
    clients.removeValue(forKey: koid) != nil
  }

  /// Whether trusted binding designated exactly this page as a doorbell.
  public func designates(node: RegistryNode, aperture: Int, offset: UInt64, bytes: UInt64) -> Bool {
    wiring.designates(node: node.id, aperture: aperture, offset: offset, bytes: bytes)
  }

  /// Install one write-only device page in the client. False leaves no
  /// hosted mapping or grant metadata behind.
  public mutating func install(
    lease: GroupLease, client: UnsafePointer<ObjectHeader>, physical: UInt64, bytes: UInt64
  ) -> Bool {
    guard machine.offersWriteOnlyUserMappings else { return false }
    let clientKoid = unsafe client.pointee.koid
    guard let clientState = clients[clientKoid], physicalGrants[physical] == nil,
      let aperture = wiring.aperture(node: lease.node, physical: physical, bytes: bytes),
      bytes == UInt64(clientState.space.pageBytes),
      physical & UInt64(clientState.space.pageBytes - 1) == 0,
      let slot = freeSlots.popLast()
    else { return false }

    let address = clientState.base + UInt(slot) * UInt(clientState.space.pageBytes)
    let deviceOffset = aperture.deviceOffset + (physical - aperture.physicalBase)
    guard clientState.space.mapDevice(
      address, registers: aperture.registers, deviceOffset: deviceOffset, pageCount: 1,
      access: .write, attribute: .device)
    else {
      freeSlots.append(slot)
      return false
    }
    grants[slot] = HostedDoorbellGrant(
      space: clientState.space, node: lease.node, group: lease.group, epoch: lease.epoch,
      client: clientKoid, physical: physical, bytes: bytes, address: address)
    physicalGrants[physical] = slot
    return true
  }

  /// Remove a grant and return only after the hosted invalidation has
  /// completed. A grant already absent, or a client whose registration has
  /// gone with the process, is complete by the protocol's own standard.
  /// Exact tuple mismatches are not destructive: they remove nothing and
  /// answer true because the named client cannot reach the page through
  /// this port.
  public mutating func unmap(
    lease: GroupLease, client: UnsafePointer<ObjectHeader>, physical: UInt64, bytes: UInt64
  ) -> Bool {
    let clientKoid = unsafe client.pointee.koid
    guard let slot = physicalGrants[physical], let grant = grants[slot],
      grant.node == lease.node, grant.group == lease.group, grant.epoch == lease.epoch,
      grant.client == clientKoid, grant.bytes == bytes
    else { return true }

    if grant.space.unmap(grant.address, pageCount: 1) == nil { return false }
    grants[slot] = nil
    physicalGrants[physical] = nil
    freeSlots.append(slot)
    return true
  }

  /// The user address a grant occupies in its client, for validation tests
  /// and hosted interrupt/device composition diagnostics; nil when the
  /// exact tuple is not live.
  public func mappedAddress(
    lease: GroupLease, clientKoid: UInt64, physical: UInt64, bytes: UInt64
  ) -> UInt? {
    guard let slot = physicalGrants[physical], let grant = grants[slot],
      grant.node == lease.node, grant.group == lease.group, grant.epoch == lease.epoch,
      grant.client == clientKoid, grant.bytes == bytes
    else { return nil }
    return grant.address
  }
}
