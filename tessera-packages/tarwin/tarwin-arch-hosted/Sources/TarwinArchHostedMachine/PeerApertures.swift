import KCore

// Peer-to-peer DMA (section 19.4 item 4): one device reaching another's
// memory aperture. The kernel maps the aperture into the first device's
// domain, and the unit translates to it as it does to host memory. What
// the kernel cannot program away is the bus: two devices below a switch
// that does not redirect their requests to the unit reach each other's
// apertures directly, by bus address, whatever their domains map. That is
// the platform fact the kernel has to read before it lets a slot hold
// one of them without the other (section 19.2).

/// A device's memory aperture: device memory at bus addresses, which the
/// device model backs with whole host pages it owns for as long as the
/// aperture is added.
public final class HostedAperture: @unchecked Sendable {
  public let device: UInt64
  public let busAddress: UInt64
  public let pageCount: Int
  let host: UInt
  let byteCount: UInt64
  private let lock = HostMonitor()
  private var decoding = true
  /// Where the device's endpoint lists it; guarded by the unit's
  /// topology lock.
  var endpointIndex = -1

  init(device: UInt64, busAddress: UInt64, host: UInt, pageCount: Int, pageBytes: Int) {
    self.device = device
    self.busAddress = busAddress
    self.host = host
    self.pageCount = pageCount
    byteCount = UInt64(pageCount) * UInt64(pageBytes)
  }

  /// Runs `body` if the device still decodes the aperture.
  func whileDecoding(_ body: () -> Void) -> Bool {
    lock.withLock {
      guard decoding else { return false }
      body()
      return true
    }
  }

  /// Transfers in flight have ended when this returns.
  func stopDecoding() -> Bool {
    lock.withLock {
      guard decoding else { return false }
      decoding = false
      return true
    }
  }

  public var isDecoding: Bool { lock.withLock { decoding } }
}

/// Where a device sits on the bus. Guarded by the unit's topology lock;
/// `uplink` is also read under the device's shard lock.
final class DMAEndpoint {
  var uplink: DMASwitch?
  var apertures: [HostedAperture] = []
}

/// A switch with devices below it.
final class DMASwitch {
  /// Whether the switch redirects its devices' requests upstream to the
  /// unit instead of routing them to each other.
  let redirects: Bool
  private let lock = HostMonitor()
  /// The apertures of the devices below, by bus address, disjoint.
  private var apertures: [HostedAperture] = []
  private var delivered: UInt64 = 0

  init(redirects: Bool) { self.redirects = redirects }

  /// The index of the first aperture that ends beyond `address`.
  private func position(_ address: UInt64) -> Int {
    var low = 0
    var high = apertures.count
    while low < high {
      let middle = (low + high) / 2
      if apertures[middle].busAddress + apertures[middle].byteCount <= address {
        low = middle + 1
      } else {
        high = middle
      }
    }
    return low
  }

  func overlaps(busAddress: UInt64, byteCount: UInt64) -> Bool {
    lock.withLock {
      let index = position(busAddress)
      return index < apertures.count && apertures[index].busAddress < busAddress + byteCount
    }
  }

  var apertureCount: Int { lock.withLock { apertures.count } }

  func insert(_ aperture: HostedAperture) {
    lock.withLock { apertures.insert(aperture, at: position(aperture.busAddress)) }
  }

  func remove(_ aperture: HostedAperture) {
    lock.withLock {
      let index = position(aperture.busAddress)
      if index < apertures.count, apertures[index] === aperture { apertures.remove(at: index) }
    }
  }

  /// Routes a request from `device` to the peer whose aperture holds
  /// `busAddress`. Returns how many bytes the peer took: none when the
  /// address is no peer's, in which case the request goes upstream.
  func deliver(
    from device: UInt64, busAddress: UInt64, byteCount: Int,
    _ copy: (_ host: UnsafeMutableRawPointer, _ count: Int) -> Void
  ) -> Int {
    lock.withLock {
      let index = position(busAddress)
      guard index < apertures.count else { return 0 }
      let aperture = apertures[index]
      guard aperture.busAddress <= busAddress, aperture.device != device else { return 0 }
      let offset = busAddress - aperture.busAddress
      let count = Int(min(UInt64(byteCount), aperture.byteCount - offset))
      let host = UnsafeMutableRawPointer(bitPattern: aperture.host + UInt(offset))!
      guard aperture.whileDecoding({ copy(host, count) }) else { return 0 }
      delivered &+= 1
      return count
    }
  }

  var deliveredCount: UInt64 { lock.withLock { delivered } }
}

extension HostedIOMMU {
  /// How many devices one switch has below it, and how many apertures
  /// they have between them.
  public static let maximumSwitchDevices = 32
  public static let maximumSwitchApertures = 256

  private func endpoint(_ device: UInt64, create: Bool) -> DMAEndpoint? {
    let shard = shard(device)
    return shard.lock.withLock {
      if let endpoint = shard.endpoints[device] { return endpoint }
      guard create else { return nil }
      let endpoint = DMAEndpoint()
      shard.endpoints[device] = endpoint
      return endpoint
    }
  }

  /// The switch that routes `device`'s requests to its peers, if one
  /// does.
  func unredirectedSwitch(of device: UInt64) -> DMASwitch? {
    let shard = shard(device)
    return shard.lock.withLock {
      guard let uplink = shard.endpoints[device]?.uplink, !uplink.redirects else { return nil }
      return uplink
    }
  }

  // MARK: The bus

  /// Puts devices below one switch. With `redirects` the switch sends
  /// every request of theirs upstream to the unit; without, it routes a
  /// request for a peer's aperture to the peer. Refused, changing
  /// nothing, for fewer than two devices or more than a switch has, a
  /// device named twice or already below a switch, and apertures of
  /// theirs that overlap or are too many.
  @discardableResult
  public func connect(devices: [UInt64], redirects: Bool) -> Bool {
    guard devices.count >= 2, devices.count <= Self.maximumSwitchDevices,
      Set(devices).count == devices.count
    else { return false }
    return topologyLock.withLock {
      var endpoints: [DMAEndpoint] = []
      var apertures: [HostedAperture] = []
      for device in devices {
        let endpoint = endpoint(device, create: true)!
        guard endpoint.uplink == nil else { return false }
        endpoints.append(endpoint)
        apertures += endpoint.apertures
      }
      guard apertures.count <= Self.maximumSwitchApertures else { return false }
      let uplink = DMASwitch(redirects: redirects)
      for aperture in apertures {
        guard !uplink.overlaps(busAddress: aperture.busAddress, byteCount: aperture.byteCount)
        else { return false }
        uplink.insert(aperture)
      }
      for (device, endpoint) in zip(devices, endpoints) {
        let shard = shard(device)
        shard.lock.withLock { endpoint.uplink = uplink }
      }
      switches.append(uplink)
      return true
    }
  }

  /// Whether a request of `device` can reach `peer`'s apertures without
  /// passing the unit: the two are below one switch that does not
  /// redirect. The unit's domains do not confine such a pair from each
  /// other.
  public func reachesDirectly(_ device: UInt64, _ peer: UInt64) -> Bool {
    guard device != peer else { return false }
    return topologyLock.withLock {
      guard let uplink = endpoint(device, create: false)?.uplink, !uplink.redirects else {
        return false
      }
      return endpoint(peer, create: false)?.uplink === uplink
    }
  }

  /// How many requests switches have routed from one device to another
  /// without the unit seeing them.
  public var directPeerTransferCount: UInt64 {
    topologyLock.withLock {
      var count: UInt64 = 0
      for uplink in switches { count &+= uplink.deliveredCount }
      return count
    }
  }

  // MARK: Apertures

  /// Adds a memory aperture of a device: `pageCount` pages of device
  /// memory at `busAddress`, backed by the device model's host pages at
  /// `host`. Nil for a range that is unaligned, empty, beyond the unit's
  /// address width or, below a switch, overlapping another aperture
  /// there.
  public func addAperture(
    device: UInt64, busAddress: UInt64, host: UnsafeMutableRawPointer, pageCount: Int
  ) -> HostedAperture? {
    let hostBase = UInt(bitPattern: host)
    let limit = UInt64(1) << UInt64(addressBits)
    guard
      pageCount > 0, busAddress & UInt64(pageBytes - 1) == 0, busAddress < limit,
      UInt64(pageCount) <= (limit - busAddress) >> pageShift,
      hostBase & UInt(pageBytes - 1) == 0,
      UInt(pageCount) <= (UInt.max - hostBase) / UInt(pageBytes)
    else { return nil }
    let aperture = HostedAperture(
      device: device, busAddress: busAddress, host: hostBase, pageCount: pageCount,
      pageBytes: pageBytes)
    return topologyLock.withLock {
      let endpoint = endpoint(device, create: true)!
      if let uplink = endpoint.uplink {
        guard uplink.apertureCount < Self.maximumSwitchApertures,
          !uplink.overlaps(busAddress: busAddress, byteCount: aperture.byteCount)
        else { return nil }
        uplink.insert(aperture)
      }
      aperture.endpointIndex = endpoint.apertures.count
      endpoint.apertures.append(aperture)
      return aperture
    }
  }

  /// The device stops decoding an aperture, as when it is removed, reset
  /// or powered down. Transfers to it in flight have ended when this
  /// returns; later ones are refused, through whatever still maps it.
  @discardableResult
  public func removeAperture(_ aperture: HostedAperture) -> Bool {
    topologyLock.withLock {
      let index = aperture.endpointIndex
      guard let endpoint = endpoint(aperture.device, create: false), index >= 0,
        index < endpoint.apertures.count, endpoint.apertures[index] === aperture
      else { return false }
      let moved = endpoint.apertures.removeLast()
      if moved !== aperture {
        endpoint.apertures[index] = moved
        moved.endpointIndex = index
      }
      aperture.endpointIndex = -1
      endpoint.uplink?.remove(aperture)
      return aperture.stopDecoding()
    }
  }

  /// Maps `pageCount` pages of an aperture, from its page `firstPage`,
  /// into a domain at `address`, as `map` maps host memory. Refused for
  /// pages the aperture does not have or an aperture that is gone.
  @discardableResult
  public func mapAperture(
    _ domain: HostedDMADomain, address: UInt64, aperture: HostedAperture, firstPage: Int = 0,
    pageCount: Int, access: HostedDMAAccess
  ) -> Bool {
    guard
      firstPage >= 0, pageCount > 0, firstPage <= aperture.pageCount,
      pageCount <= aperture.pageCount - firstPage, aperture.isDecoding
    else { return false }
    return mapPages(
      domain, address: address, hostBase: aperture.host + UInt(firstPage) * UInt(pageBytes),
      pageCount: pageCount, access: access, aperture: aperture)
  }
}
