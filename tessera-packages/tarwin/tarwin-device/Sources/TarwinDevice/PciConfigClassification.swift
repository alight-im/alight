// Which configuration registers of a PCI function a driver may write raw
// (Tarwin.md section 19.2, decision DV-106). The kernel classifies them
// itself, from the function's own configuration space and the PCI
// specifications: nothing a driver, a manifest or DeviceKit supplies can
// enlarge the set. A register no rule below names stays read-only.

public enum PciConfigClassificationRejection: Error, Equatable, Sendable {
  /// The function did not answer a read the classification needs.
  case malformedConfigurationRead
  /// The conventional capability list leaves the device-specific area,
  /// revisits a capability or does not end.
  case malformedCapabilityList
  /// The extended capability list is malformed (see
  /// `PciConfigWriteFilter.scanSecurityCapabilities`).
  case malformedExtendedCapabilityList
  /// The caller's register storage is too small. `registerCapacity` always
  /// suffices.
  case storageExhausted
  /// The classified registers and the protected extents contradict each
  /// other; nothing is writable.
  case inconsistent
}

/// What classification found: the filter, and the security capabilities it
/// protects (the evidence for "disable the IOMMU's control").
public struct PciConfigClassification: Equatable, Sendable {
  public let filter: PciConfigWriteFilter
  public let securityCapabilities: PciConfigSecurityCapabilityList
  /// How many registers of the caller's storage the filter uses.
  public let registerCount: Int
}

private let pciExpressRootPortType: UInt32 = 4
private let pciExpressRootComplexEventCollectorType: UInt32 = 0x0a

public enum PciConfigClassifier {
  /// Storage of this many registers holds any function's classification:
  /// the header's two, one register per byte of the device-specific area
  /// and one per dword of the extended space.
  public static let registerCapacity = 2 + 192 + 960

  /// Command register bits a driver owns: I/O and memory decode, bus
  /// mastering (the function is already confined to its IOMMU domain when a
  /// slot exists), memory write and invalidate, parity error response, SERR#
  /// enable and INTx disable.
  public static let commandWritable: UInt32 = 0x0557
  /// Device Control bits a driver owns: the error reporting enables, relaxed
  /// ordering, extended tags, no-snoop and the maximum read request size.
  /// Not the maximum payload size (it must agree along the whole path, so it
  /// is enumeration's), not phantom functions (they change the requester IDs
  /// the IOMMU keys on), not auxiliary power, and not bit 15, which starts a
  /// function-level reset (`DeviceSlot.reset`).
  public static let deviceControlWritable: UInt32 = 0x791f
  /// Device Control 2 bits a driver owns: the completion timeout value and
  /// disable, and LTR. Not ARI forwarding, which changes routing.
  public static let deviceControl2Writable: UInt32 = 0x041f

  /// Classify one function. `read` is a synchronous mediated little-endian
  /// read of a naturally aligned dword, nil when the function did not
  /// answer. `extendedSpace` says the access mechanism reaches offsets from
  /// 0x100 (ECAM). The filter keeps reading `storage`: it must stay alive
  /// and unmodified for as long as any copy of the filter exists.
  ///
  /// Rules. In a type 0 header: the command register's enable bits and the
  /// cache line size. A bridge's header gives nothing: its command register
  /// gates what the functions below it, which are other groups, can do. In
  /// the capability list: the body of each vendor-specific capability
  /// (after its ID, next and length bytes), and the PCI Express device
  /// control registers of a type 0 function. In the extended list: the body
  /// of each vendor-specific extended capability. A capability whose stated
  /// extent runs into another capability or off the end of its area is left
  /// read-only rather than trusted. Power management, MSI and MSI-X belong
  /// to `setPowerState` and `allocateVectors`; ACS, ATS, PRI, PASID, SR-IOV,
  /// Resizable BAR, VF Resizable BAR, L1 PM Substates and Advanced Error
  /// Reporting are protected outright; designated vendor-specific capabilities are not
  /// opened because a designating vendor's registers (CXL's, for one) can
  /// decode address ranges as BARs do.
  public static func classify(
    read: (UInt32) -> UInt32?,
    extendedSpace: Bool,
    storage: UnsafeMutableBufferPointer<PciWritableConfigRegister>
  ) -> Result<PciConfigClassification, PciConfigClassificationRejection> {
    guard let identity = read(0x00), identity != 0xffff_ffff, let layout = read(0x0c),
      let commandStatus = read(0x04)
    else { return .failure(.malformedConfigurationRead) }
    let headerType = UInt8(truncatingIfNeeded: layout >> 16) & 0x7f
    let endpoint = headerType == 0
    var count = 0
    var full = false
    func add(_ offset: UInt32, _ width: UInt32, _ mask: UInt32) {
      guard let register = PciWritableConfigRegister(
        offset: offset, width: width, writableMask: mask)
      else { return }
      guard count < storage.count else {
        full = true
        return
      }
      storage[count] = register
      count += 1
    }
    /// Bytes `start..<end`: whole aligned dwords as dword registers, the
    /// bytes around them one by one.
    func addBody(_ start: UInt32, _ end: UInt32) {
      var at = start
      while at < end {
        if at & 3 == 0, at + 4 <= end {
          add(at, 4, 0xffff_ffff)
          at += 4
        } else {
          add(at, 1, 0xff)
          at += 1
        }
      }
    }

    if endpoint {
      add(0x04, 2, commandWritable)
      add(0x0c, 1, 0xff)
    }

    // The conventional list, walked twice: where every capability starts,
    // then what each holds. A capability ends, at the latest, where the next
    // one in offset order starts.
    var express = false
    var rootErrorReceiver = false
    if commandStatus >> 16 & 0x10 != 0 {
      guard let pointerWord = read(0x34) else { return .failure(.malformedConfigurationRead) }
      let first = pointerWord & 0xfc
      // One bit per dword of the first 256 bytes.
      var startsAt: UInt64 = 0
      var pointer = first
      while pointer != 0 {
        guard pointer >= 0x40, startsAt & (1 << UInt64(pointer >> 2)) == 0 else {
          return .failure(.malformedCapabilityList)
        }
        startsAt |= 1 << UInt64(pointer >> 2)
        guard let word = read(pointer), word != 0xffff_ffff else {
          return .failure(.malformedConfigurationRead)
        }
        pointer = (word >> 8) & 0xfc
      }
      /// The first capability start above `offset`, or the end of the area.
      func limit(after offset: UInt32) -> UInt32 {
        let above = startsAt & ~((UInt64(2) << UInt64(offset >> 2)) &- 1)
        return above == 0 ? 0x100 : UInt32(above.trailingZeroBitCount) << 2
      }
      pointer = first
      // Bounded on its own: the function may answer differently this time.
      var steps = 0
      while pointer >= 0x40, steps < 48 {
        steps += 1
        guard let word = read(pointer) else { return .failure(.malformedConfigurationRead) }
        let end = limit(after: pointer)
        switch word & 0xff {
        case 0x09:
          let length = (word >> 16) & 0xff
          if length > 3, pointer + length <= end { addBody(pointer + 3, pointer + length) }
        case 0x10:
          express = true
          let version = (word >> 16) & 0xf
          let portType = (word >> 20) & 0xf
          // PCIe device/port type 4 is a Root Port and type 10 a Root
          // Complex Event Collector. Both receive downstream error messages
          // into the AER root-error register block; endpoints and ordinary
          // switch ports do not implement that block.
          if portType == pciExpressRootPortType
            || portType == pciExpressRootComplexEventCollectorType
          {
            rootErrorReceiver = true
          }
          if endpoint, pointer + 0x0a <= end { add(pointer + 0x08, 2, deviceControlWritable) }
          if endpoint, version >= 2, pointer + 0x2a <= end {
            add(pointer + 0x28, 2, deviceControl2Writable)
          }
        default:
          break
        }
        pointer = (word >> 8) & 0xfc
      }
    }

    var security = PciConfigSecurityCapabilityList()
    if express, extendedSpace {
      guard let head = read(0x100) else { return .failure(.malformedConfigurationRead) }
      // All ones: the function implements no extended space.
      if head != 0xffff_ffff {
        switch PciConfigWriteFilter.scanSecurityCapabilities(
          read: { offset, _ in read(offset) }, rootErrorRegisters: rootErrorReceiver)
        {
        case .success(let found): security = found
        case .failure(.malformedConfigurationRead):
          return .failure(.malformedConfigurationRead)
        case .failure: return .failure(.malformedExtendedCapabilityList)
        }
        // The scan proved the chain well formed, acyclic and bounded.
        var startsAt = InlineArray<16, UInt64>(repeating: 0)
        // The walks below are bounded on their own all the same: the
        // function may answer differently this time.
        var offset: UInt32 = 0x100
        var header = head
        for _ in 0..<((0x1000 - 0x100) / 4) where header != 0 {
          startsAt[Int(offset >> 8)] |= 1 << UInt64(offset >> 2 & 63)
          offset = header >> 20 & 0xffc
          if offset < 0x100 { break }
          guard let next = read(offset) else { return .failure(.malformedConfigurationRead) }
          header = next
        }
        func anotherStarts(_ from: UInt32, _ to: UInt32) -> Bool {
          var at = from
          while at < to {
            if startsAt[Int(at >> 8)] & (1 << UInt64(at >> 2 & 63)) != 0 { return true }
            at += 4
          }
          return false
        }
        offset = 0x100
        header = head
        for _ in 0..<((0x1000 - 0x100) / 4) where header != 0 {
          if header & 0xffff == 0x000b, offset <= 0xff8 {
            guard let vendor = read(offset + 4) else {
              return .failure(.malformedConfigurationRead)
            }
            let length = vendor >> 20
            if length > 8, offset + length <= 0x1000, !anotherStarts(offset + 4, offset + length) {
              // Whole dwords only: extended space is dword registers.
              addBody(offset + 8, offset + (length & ~3))
            }
          }
          offset = header >> 20 & 0xffc
          if offset < 0x100 { break }
          guard let next = read(offset) else { return .failure(.malformedConfigurationRead) }
          header = next
        }
      }
    }

    guard !full else { return .failure(.storageExhausted) }
    guard
      let filter = PciConfigWriteFilter(
        headerType: headerType, securityCapabilities: security,
        writableRegisters: UnsafeMutableBufferPointer(rebasing: storage[0..<count]))
    else { return .failure(.inconsistent) }
    return .success(
      PciConfigClassification(
        filter: filter, securityCapabilities: security, registerCount: count))
  }
}

extension FilteredSlotConfigSpace {
  /// Wrap `backend` in the filter the kernel classifies from the function
  /// itself, read through `backend`. Nil when the function cannot be
  /// classified: such a function has no configuration access at all, which
  /// is what `DeviceCallMachine.configSpace(of:)` reports by returning nil.
  public init?(
    classifying backend: Backend, extendedSpace: Bool,
    storage: UnsafeMutableBufferPointer<PciWritableConfigRegister>
  ) {
    var backend = backend
    let outcome = PciConfigClassifier.classify(
      read: { offset in
        if case .value(let value) = backend.read(offset: offset, width: 4) { return value }
        return nil
      }, extendedSpace: extendedSpace, storage: storage)
    guard case .success(let classification) = outcome else { return nil }
    self.init(backend: backend, writeFilter: classification.filter)
  }
}
