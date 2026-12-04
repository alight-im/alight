import TVMM

/// One translation as the harness keeps it: inclusive virtual range, the
/// guest-physical address it leads to and the MAP flags (Virtio 1.3
/// section 5.13.6.5: 1 read, 2 write, 4 MMIO).
struct IommuMapModel: Equatable {
  var start: UInt64
  var end: UInt64
  var physical: UInt64
  var flags: UInt64
}

/// One domain: the endpoints attached to it in ascending order and its
/// translations in ascending order.
struct IommuDomainModel: Equatable {
  var id: UInt32
  var endpoints: [UInt32]
  var maps: [IommuMapModel]
}

/// What a request is owed (Virtio 1.3 section 5.13.6, tvmm decision VM-022).
enum IommuOutcome: Equatable {
  /// Not a request of a known type and length: nothing may change.
  case unsound
  /// Refused: a status that is not success and nothing changes. `status`
  /// is the one the specification fixes with MUST, where it fixes one.
  case fail(status: UInt8?)
  /// Carried out: the translations are `next` afterwards.
  case succeed([IommuDomainModel])
  /// The specification leaves it to the device; when it reports success
  /// the translations are `next`, otherwise they are unchanged.
  case either([IommuDomainModel])
}

/// What the machine was composed of. Nothing here is the guest's to change.
struct IommuComposition {
  var inputStart: UInt64
  var inputEnd: UInt64
  var domainStart: UInt32
  var domainEnd: UInt32
  var pageSize: UInt64
  var mappingLimit: Int
  var ram: GuestAperture
  var probeSize: Int
  var endpoints: [UInt32]
  var reserved: [UInt32: [VirtioIommuReservedMemory]]
  var apertures: [UInt32: [VirtioIommuMemoryAperture]]

  func exists(_ endpoint: UInt32) -> Bool { endpoints.contains(endpoint) }

  /// The endpoint's reserved ranges in ascending order; nil when they
  /// overlap, name two MSI doorbells or do not fit one probe answer.
  func reservations(_ endpoint: UInt32) -> [VirtioIommuReservedMemory]? {
    let all = (reserved[endpoint] ?? []).sorted { ($0.start, $0.end) < ($1.start, $1.end) }
    guard all.count * 24 <= probeSize, all.filter({ $0.subtype == 1 }).count <= 1 else { return nil }
    for index in all.indices.dropFirst() where all[index].start <= all[index - 1].end { return nil }
    return all
  }

  /// The endpoint's device-memory windows in ascending order; nil when
  /// they overlap each other or guest memory or are not whole pages.
  func windows(_ endpoint: UInt32) -> [VirtioIommuMemoryAperture]? {
    let all = (apertures[endpoint] ?? []).sorted { ($0.start, $0.end) < ($1.start, $1.end) }
    for (index, window) in all.enumerated() {
      guard window.start % pageSize == 0, window.end % pageSize == pageSize - 1 else { return nil }
      if index > 0, window.start <= all[index - 1].end { return nil }
      for extent in ram.extents where extent.length != 0 {
        if window.start <= extent.base + (extent.length - 1), window.end >= extent.base { return nil }
      }
    }
    return all
  }

  /// `[address, address + size)` is guest memory, none of it in the gap.
  func inRam(_ address: UInt64, _ size: UInt64) -> Bool {
    for extent in ram.extents
    where address >= extent.base && address - extent.base <= extent.length
      && size <= extent.length - (address - extent.base)
    {
      return true
    }
    return false
  }

  func inWindow(_ endpoint: UInt32, _ address: UInt64, _ size: UInt64) -> Bool {
    for window in windows(endpoint) ?? []
    where address >= window.start && address <= window.end && size != 0
      && size - 1 <= window.end - address
    {
      return true
    }
    return false
  }
}

private func field(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<width { value |= UInt64(bytes[at + index]) << UInt64(8 * index) }
  return value
}

extension IommuComposition {
  /// Judges one request of types 1 to 4 against the translations so far.
  func judge(
    _ request: [UInt8], state: [IommuDomainModel], mapUnmap: Bool, mmio: Bool
  ) -> IommuOutcome {
    guard let type = request.first, let length = [1: 20, 2: 20, 3: 36, 4: 28][type],
      request.count == length
    else { return .unsound }
    let domain = UInt32(field(request, 4, 4))
    let inRange = domain >= domainStart && domain <= domainEnd
    switch type {
    case 1:
      let endpoint = UInt32(field(request, 8, 4))
      let known = exists(endpoint)
      let clean = field(request, 12, 8) == 0
      // Section 5.13.6.3.2: a reserved field that is not zero MUST be
      // INVAL, an endpoint that does not exist MUST be NOENT.
      guard known, clean, inRange else {
        let defects = [!known, !clean, !inRange].filter { $0 }.count
        return .fail(status: defects != 1 ? nil : !known ? 6 : !clean ? 4 : nil)
      }
      guard let properties = reservations(endpoint), let windows = windows(endpoint) else {
        return .fail(status: nil)
      }
      if state.contains(where: { $0.id == domain && $0.endpoints.contains(endpoint) }) {
        return .succeed(state)
      }
      var next = detached(endpoint, from: state)
      if let index = next.firstIndex(where: { $0.id == domain }) {
        // VM-022: one domain holds only endpoints of the same reserved
        // ranges and device-memory windows.
        let first = next[index].endpoints[0]
        guard reservations(first) == properties, self.windows(first) == windows else {
          return .fail(status: nil)
        }
        next[index].endpoints = (next[index].endpoints + [endpoint]).sorted()
      } else {
        next.append(IommuDomainModel(id: domain, endpoints: [endpoint], maps: []))
        next.sort { $0.id < $1.id }
      }
      return .succeed(next)
    case 2:
      let endpoint = UInt32(field(request, 8, 4))
      // Section 5.13.6.4.2: an endpoint that does not exist MUST be NOENT.
      guard exists(endpoint) else { return .fail(status: 6) }
      guard state.contains(where: { $0.id == domain && $0.endpoints.contains(endpoint) }) else {
        return .fail(status: nil)
      }
      let next = detached(endpoint, from: state)
      // The same section lets a device refuse a reserved field that is not zero.
      return field(request, 12, 8) == 0 ? .succeed(next) : .either(next)
    default:
      guard mapUnmap, inRange, let index = state.firstIndex(where: { $0.id == domain }) else {
        return .fail(status: nil)
      }
      let start = field(request, 8, 8)
      let end = field(request, 16, 8)
      guard start <= end else { return .fail(status: nil) }
      let inside = start >= inputStart && end <= inputEnd
      var next = state
      if type == 4 {
        // Section 5.13.6.6.2: a range that splits a mapping removes nothing.
        for map in state[index].maps where map.start <= end && start <= map.end {
          guard start <= map.start, map.end <= end else { return .fail(status: nil) }
        }
        next[index].maps.removeAll { start <= $0.start && $0.end <= end }
        return inside ? .succeed(next) : .either(next)
      }
      let physical = field(request, 24, 8)
      let flags = field(request, 32, 4)
      let known = flags & ~7 == 0
      let sound =
        inside && start % pageSize == 0 && end % pageSize == pageSize - 1
        && physical % pageSize == 0 && end - start != UInt64.max && flags & 7 != 0
        && (flags & 4 == 0 || mmio)
        && !state[index].maps.contains { $0.start <= end && start <= $0.end }
        && state[index].maps.count < mappingLimit
        && !(reservations(state[index].endpoints[0]) ?? []).contains {
          $0.start <= end && start <= $0.end
        }
        && (flags & 4 != 0
          ? inWindow(state[index].endpoints[0], physical, end - start + 1)
          : inRam(physical, end - start + 1))
      guard known else {
        // Section 5.13.6.5.2: a flag the device does not know MUST be INVAL.
        let alone = flags & 7 != 0 && judge(
          Array(request[..<32]) + [UInt8(flags & 7), 0, 0, 0], state: state, mapUnmap: mapUnmap,
          mmio: mmio) != .fail(status: nil)
        return .fail(status: alone ? 4 : nil)
      }
      guard sound else { return .fail(status: nil) }
      next[index].maps.append(IommuMapModel(start: start, end: end, physical: physical, flags: flags))
      next[index].maps.sort { $0.start < $1.start }
      return .succeed(next)
    }
  }

  private func detached(_ endpoint: UInt32, from state: [IommuDomainModel]) -> [IommuDomainModel] {
    var next = state
    for index in next.indices { next[index].endpoints.removeAll { $0 == endpoint } }
    // A domain is its endpoints: the last one leaving ends its translations.
    next.removeAll { $0.endpoints.isEmpty }
    return next
  }

  /// The property bytes a PROBE of `endpoint` is owed (section 5.13.6.7:
  /// RESV_MEM is type 1 of 20 value bytes; unused space is zero), or nil
  /// when the probe is to be refused.
  func probeAnswer(_ endpoint: UInt32) -> [UInt8]? {
    guard exists(endpoint), let regions = reservations(endpoint) else { return nil }
    var out: [UInt8] = []
    for region in regions {
      out += [1, 0, 20, 0, region.subtype, 0, 0, 0]
      for value in [region.start, region.end] {
        for index in 0..<8 { out.append(UInt8(truncatingIfNeeded: value >> UInt64(8 * index))) }
      }
    }
    return out + [UInt8](repeating: 0, count: probeSize - out.count)
  }
}
