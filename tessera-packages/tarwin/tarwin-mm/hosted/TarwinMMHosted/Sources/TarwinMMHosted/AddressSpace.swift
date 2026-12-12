import Foundation

public struct HostedMapCommand {
  public let address: UInt64
  public let size: UInt64
  public let entryOffset: UInt64
  public let entry: HostedMemoryEntry
  public let protection: HostedProtection
  public let copy: Bool

  public init(
    address: UInt64, size: UInt64, entryOffset: UInt64 = 0,
    entry: HostedMemoryEntry, protection: HostedProtection, copy: Bool = false
  ) throws {
    guard address % hostedPageSize == 0, size > 0, size % hostedPageSize == 0,
      address <= UInt64.max - size, entryOffset % hostedPageSize == 0,
      entryOffset <= entry.size, size <= entry.size - entryOffset
    else { throw HostedMemoryError.invalidRange }
    guard protection.isValid, !protection.isEmpty, protection.isSubset(of: entry.protection) else {
      throw HostedMemoryError.invalidProtection
    }
    self.address = address
    self.size = size
    self.entryOffset = entryOffset
    self.entry = entry
    self.protection = protection
    self.copy = copy
  }
}

public protocol HostedTaskMappings {
  func map(_ command: HostedMapCommand) throws
  func protect(address: UInt64, size: UInt64, protection: HostedProtection) throws
  func unmap(address: UInt64, size: UInt64) throws
  func snapshot(address: UInt64, size: UInt64) throws -> HostedMemoryEntry
}

extension HostedTaskMappings {
  public func protect(address: UInt64, size: UInt64, protection: HostedProtection) throws {
    throw HostedMemoryError.protectUnavailable
  }

  public func snapshot(address: UInt64, size: UInt64) throws -> HostedMemoryEntry {
    throw HostedMemoryError.snapshotUnavailable
  }
}

protocol HostedLiveMemoryAccess {
  func readMemory(address: UInt64, size: Int) throws -> Data
  func writeMemory(address: UInt64, data: Data) throws
}

public enum HostedFaultResult: Equatable {
  case unmapped, protection, notPresentOnHost, mapped
}

public enum HostedFaultError: Error, Equatable {
  case incompleteRead
}

public final class HostedFileBacking {
  public typealias ReadPage = (_ offset: UInt64, _ buffer: UnsafeMutableRawBufferPointer) throws -> Int

  private final class CachedPage {
    weak var entry: HostedMemoryEntry?
    init(_ entry: HostedMemoryEntry) { self.entry = entry }
  }

  public let size: UInt64
  private let read: ReadPage
  private let lock = NSLock()
  private var pages: [UInt64: CachedPage] = [:]

  public init(size: UInt64, read: @escaping ReadPage) {
    self.size = size
    self.read = read
  }

  fileprivate func page(at offset: UInt64, writable: Bool) throws -> HostedMemoryEntry {
    try lock.withLock {
      if !writable, let page = pages[offset]?.entry { return page }
      if writable, let clean = pages[offset]?.entry {
        // A write after a read upgrades the already authenticated cache page.
        // Copying that page avoids a second pager read and, more importantly,
        // makes the private copy descend from exactly the bytes the reader
        // was shown rather than from a later backing-scan result.
        let copy = try HostedMemoryEntry.anonymous(size: hostedPageSize)
        let source = try clean.mapLocally(protection: .read)
        let destination = try copy.mapLocally(protection: [.read, .write])
        guard let sourceBase = UnsafeRawPointer(bitPattern: UInt(source.address)),
          let destinationBase = UnsafeMutableRawPointer(bitPattern: UInt(destination.address))
        else { throw HostedMemoryError.invalidRange }
        withExtendedLifetime((source, destination)) {
          destinationBase.copyMemory(from: sourceBase, byteCount: Int(hostedPageSize))
        }
        return copy
      }
      var bytes = [UInt8](repeating: 0, count: Int(hostedPageSize))
      let valid = Int(min(hostedPageSize, size - offset))
      let count = try bytes.withUnsafeMutableBytes { try read(offset, $0) }
      guard count == valid else { throw HostedFaultError.incompleteRead }

      let entry = try HostedMemoryEntry.anonymous(size: hostedPageSize)
      let mapping = try entry.mapLocally(protection: [.read, .write])
      try bytes.withUnsafeBytes {
        try mapping.write(UnsafeRawBufferPointer(rebasing: $0[..<valid]))
      }
      if writable { return entry }
      let readOnly = try entry.restricted(to: .read)
      if pages.count.isMultiple(of: 64) {
        pages = pages.filter { $0.value.entry != nil }
      }
      pages[offset] = CachedPage(readOnly)
      return readOnly
    }
  }
}

public final class HostedAddressSpace {
  private struct FileRegion {
    let range: Range<UInt64>
    let backing: HostedFileBacking
    let offset: UInt64
    let protection: HostedProtection
  }

  private struct FilePageBacking {
    let backing: HostedFileBacking
    let offset: UInt64
    let protection: HostedProtection
  }

  private final class Mapping {
    let command: HostedMapCommand
    let charged: Bool
    let cleanSince: UInt64?
    let privateFilePage: Bool
    let filePage: FilePageBacking?
    /// The maximum protection this mapping may carry. For most mappings it
    /// is the installed memory-entry command; for a file page it remains the
    /// reservation's authority even when copy-on-write installs the resident
    /// page read-only.
    let authority: HostedProtection
    var protections: [(range: Range<UInt64>, access: HostedProtection)]

    init(
      command: HostedMapCommand, charged: Bool, cleanSince: UInt64?, privateFilePage: Bool,
      filePage: FilePageBacking? = nil, logicalProtection: HostedProtection? = nil,
      authority: HostedProtection? = nil
    ) {
      self.command = command
      self.charged = charged
      self.cleanSince = cleanSince
      self.privateFilePage = privateFilePage
      self.filePage = filePage
      self.authority = authority ?? command.protection
      protections = [
        (command.address..<(command.address + command.size), logicalProtection ?? command.protection)
      ]
    }

    func protection(at address: UInt64) -> (range: Range<UInt64>, access: HostedProtection) {
      protections.first { $0.range.contains(address) }!
    }

    func protect(_ range: Range<UInt64>, access: HostedProtection) {
      var spans: [(range: Range<UInt64>, access: HostedProtection)] = []
      func append(_ range: Range<UInt64>, _ access: HostedProtection) {
        if let last = spans.last, last.access == access {
          spans[spans.count - 1].range = last.range.lowerBound..<range.upperBound
        } else {
          spans.append((range, access))
        }
      }
      for span in protections {
        let changed = span.range.clamped(to: range)
        if changed.isEmpty {
          append(span.range, span.access)
        } else {
          if span.range.lowerBound < changed.lowerBound {
            append(span.range.lowerBound..<changed.lowerBound, span.access)
          }
          append(changed, access)
          if changed.upperBound < span.range.upperBound {
            append(changed.upperBound..<span.range.upperBound, span.access)
          }
        }
      }
      protections = spans
    }
  }

  public let window: Range<UInt64>
  private let task: any HostedTaskMappings
  private let lock = NSLock()
  private var files: [UInt64: FileRegion] = [:]
  private var guards: [UInt64: Range<UInt64>] = [:]
  private var mappings: [UInt64: Mapping] = [:]
  private var pins: [UInt64: Int] = [:]
  private let fileIndex = HostedRangeIndex<FileRegion>()
  private let guardIndex = HostedRangeIndex<Range<UInt64>>()
  private let mappingIndex = HostedRangeIndex<Mapping>()

  public init(window: Range<UInt64>, task: any HostedTaskMappings) throws {
    guard !window.isEmpty, window.lowerBound % hostedPageSize == 0,
      window.upperBound % hostedPageSize == 0
    else { throw HostedMemoryError.invalidRange }
    self.window = window
    self.task = task
  }

  public func reserveFile(
    address: UInt64, size: UInt64, backing: HostedFileBacking, offset: UInt64,
    protection: HostedProtection
  ) throws {
    try lock.withLock {
      let range = try checkFree(address: address, size: size)
      guard offset % hostedPageSize == 0, offset < backing.size,
        size - hostedPageSize < backing.size - offset
      else { throw HostedMemoryError.invalidRange }
      guard protection == .read || protection == [.read, .write] else {
        throw HostedMemoryError.invalidProtection
      }
      let region = FileRegion(range: range, backing: backing, offset: offset, protection: protection)
      guard fileIndex.insert(range, element: region) else { throw HostedMemoryError.invalidRange }
      files[address] = region
    }
  }

  public func map(_ command: HostedMapCommand, charged: Bool = true) throws {
    try lock.withLock {
      _ = try checkFree(address: command.address, size: command.size)
      try install(Mapping(command: command, charged: charged, cleanSince: nil, privateFilePage: false))
    }
  }

  public func mapBatch(_ batch: [(command: HostedMapCommand, charged: Bool)]) throws {
    try installBatch(batch.map {
      Mapping(command: $0.command, charged: $0.charged, cleanSince: nil, privateFilePage: false)
    })
  }

  public func reserveGuard(address: UInt64, size: UInt64) throws {
    try lock.withLock {
      let range = try checkFree(address: address, size: size)
      guard guardIndex.insert(range, element: range) else { throw HostedMemoryError.invalidRange }
      guards[address] = range
    }
  }

  public func protect(address: UInt64, size: UInt64, protection: HostedProtection) throws {
    guard protection.isValid else { throw HostedMemoryError.invalidProtection }
    try lock.withLock {
      let range = try checkedRange(address: address, size: size)
      var affected: [Mapping] = []
      var cursor = address
      while cursor < range.upperBound {
        guard var mapped = mapping(containing: cursor) else { throw HostedMemoryError.invalidRange }
        let command = mapped.command
        guard pins[command.address] == nil else { throw HostedMemoryError.pinned }
        // A clean writable file page is shared read-only storage even when
        // its logical mapping may become writable. Write authority therefore
        // first takes the same copy-on-write upgrade a write fault would;
        // otherwise vm_protect would let the host write reach the shared
        // cache page without a fault. The upgrade changes no bytes and no
        // logical protection, so having it precede a later host-protection
        // refusal is the same residency-side effect a write fault can have.
        if protection.contains(.write), mapped.filePage != nil, !mapped.privateFilePage {
          guard let upgraded = try upgradeFileWrite(mapped) else {
            throw HostedMemoryError.invalidProtection
          }
          mapped = upgraded
        }
        // Mapping authority is the memory-entry maximum for ordinary and
        // private-copy pages. For a still-clean file page it remains the
        // reservation's authority even though copy-on-write installed the
        // resident shared page read-only.
        guard protection.isSubset(of: mapped.authority) else {
          throw HostedMemoryError.invalidProtection
        }
        affected.append(mapped)
        cursor = command.address + command.size
      }
      try task.protect(address: address, size: size, protection: protection)
      for mapped in affected { mapped.protect(range, access: protection) }
    }
  }

  public func fork(into childTask: any HostedTaskMappings) throws -> HostedAddressSpace {
    try lock.withLock {
      let child = try HostedAddressSpace(window: window, task: childTask)
      let batch = try mappings.values.sorted { $0.command.address < $1.command.address }.map {
        mapping in
        let map = mapping.command
        guard map.copy || mapping.privateFilePage else {
          // Protection is task state, not memory-object state. A shared
          // backing entry is the same entry in parent and child, but the
          // mapping record that carries each task's protection spans is not:
          // sharing it would let one process's later Memory.protect rewrite
          // the other's metadata.
          return Mapping(command: map, charged: mapping.charged,
            cleanSince: mapping.cleanSince, privateFilePage: mapping.privateFilePage,
            filePage: mapping.filePage, authority: mapping.authority)
        }
        guard mapping.protections.allSatisfy({ $0.access.contains(.read) }) else {
          throw HostedMemoryError.unreadableForkRange
        }
        let entry = try task.snapshot(address: map.address, size: map.size)
        let copy = try HostedMapCommand(address: map.address, size: map.size, entry: entry,
          protection: mapping.authority, copy: true)
        return Mapping(command: copy, charged: mapping.charged,
          cleanSince: nil, privateFilePage: mapping.privateFilePage,
          authority: mapping.authority)
      }
      try child.installBatch(batch)
      do {
        for region in files.values {
          guard child.fileIndex.insert(region.range, element: region) else {
            throw HostedMemoryError.invalidRange
          }
        }
        for range in guards.values {
          guard child.guardIndex.insert(range, element: range) else {
            throw HostedMemoryError.invalidRange
          }
        }
        for original in mappings.values {
          let installed = child.mappings[original.command.address]!
          for span in original.protections where span.access != installed.command.protection {
            // A clean writable file page is still the shared read-only cache
            // page in the child. Carrying its logical write authority across
            // fork must not expose that authority on shared storage; the
            // child's first write fault takes its own private copy instead.
            // Narrower protection is safe to install immediately.
            let writeBeyondInstalled = original.filePage != nil && span.access.contains(.write)
              && !original.command.protection.contains(.write)
            if !writeBeyondInstalled {
              try child.task.protect(address: span.range.lowerBound,
                size: span.range.upperBound - span.range.lowerBound, protection: span.access)
            }
          }
          installed.protections = original.protections
        }
      } catch {
        var failed = false
        for installed in batch.reversed() {
          do { try child.task.unmap(address: installed.command.address, size: installed.command.size) }
          catch { failed = true }
        }
        if failed { throw HostedMemoryError.rollbackFailed }
        throw error
      }
      child.files = files
      child.guards = guards
      return child
    }
  }

  private func installBatch(_ batch: [Mapping]) throws {
    try lock.withLock {
      var installed: [HostedMapCommand] = []
      do {
        for mapping in batch {
          let command = mapping.command
          _ = try checkFree(address: command.address, size: command.size)
          try install(mapping)
          installed.append(command)
        }
      } catch {
        var failed = false
        for command in installed.reversed() {
          do {
            try task.unmap(address: command.address, size: command.size)
            mappings.removeValue(forKey: command.address)
            mappingIndex.remove(base: command.address)
          } catch { failed = true }
        }
        if failed { throw HostedMemoryError.rollbackFailed }
        throw error
      }
    }
  }

  public func fault(address: UInt64, access: HostedProtection) throws -> HostedFaultResult {
    try lock.withLock {
      guard access == .read || access == .write || access == .execute else { return .protection }
      if let mapped = mapping(containing: address) {
        let logical = mapped.protection(at: address).access
        // A writable file page is installed read-only while it is still the
        // shared clean cache page. Logical write authority therefore reaches
        // the copy-on-write upgrade before the host can be called present;
        // a range explicitly narrowed to read-only never takes that upgrade.
        if access == .write, logical.contains(.write), try upgradeFileWrite(mapped) != nil {
          return .mapped
        }
        if logical.contains(access) { return .notPresentOnHost }
        return .protection
      }
      if guardIndex.find(containing: address) != nil { return .protection }
      guard let file = fileIndex.find(containing: address) else { return .unmapped }
      guard file.protection.contains(access) else { return .protection }
      _ = try pageIn(address, from: file, access: access)
      return .mapped
    }
  }

  public func copyIn(at guestVA: UInt64, count: Int) throws -> Data {
    try withMemoryPin(at: guestVA, count: count, access: .read) { memory in
      try readPinnedData(memory, at: guestVA, count: count)
    }
  }

  public func withPinned<R>(
    at guestVA: UInt64, count: Int, _ body: (UnsafeRawBufferPointer) throws -> R
  ) throws -> R {
    try withMemoryPin(at: guestVA, count: count, access: .read) { memory in
      let bytes = try readPinnedData(memory, at: guestVA, count: count)
      return try bytes.withUnsafeBytes(body)
    }
  }

  public func copyOut(_ data: Data, to guestVA: UInt64) throws {
    try withMemoryPin(at: guestVA, count: data.count, access: .write) {
      try $0?.writeMemory(address: guestVA, data: data)
    }
  }

  private func readPinnedData(
    _ memory: (any HostedLiveMemoryAccess)?, at address: UInt64, count: Int
  ) throws -> Data {
    let bytes = try memory?.readMemory(address: address, size: count) ?? Data()
    guard bytes.count == count else { throw HostedFaultError.incompleteRead }
    return bytes
  }

  private func withMemoryPin<R>(
    at address: UInt64, count: Int, access: HostedProtection,
    _ body: ((any HostedLiveMemoryAccess)?) throws -> R
  ) throws -> R {
    guard count >= 0, address >= window.lowerBound, address <= window.upperBound,
      UInt64(count) <= window.upperBound - address
    else { throw HostedMemoryError.invalidRange }
    guard count > 0 else { return try body(nil) }
    guard let memory = task as? any HostedLiveMemoryAccess else {
      throw HostedMemoryError.liveMemoryUnavailable
    }
    var addresses: [UInt64] = []
    var objects: [ObjectIdentifier: HostedPurgeableState] = [:]
    defer {
      lock.withLock {
        for object in objects.values { object.unpin() }
        for base in addresses {
          if pins[base] == 1 { pins.removeValue(forKey: base) }
          else { pins[base, default: 0] -= 1 }
        }
      }
    }
    try lock.withLock {
      let end = address + UInt64(count)
      var cursor = address
      while cursor < end {
        var mapped: Mapping
        if let resident = mapping(containing: cursor) {
          mapped = resident
        } else {
          guard let file = fileIndex.find(containing: cursor) else {
            throw HostedMemoryError.invalidRange
          }
          guard file.protection.contains(access) else { throw HostedMemoryError.invalidProtection }
          mapped = try pageIn(cursor, from: file, access: access)
        }
        if access == .write, mapped.protection(at: cursor).access.contains(.write),
          let upgraded = try upgradeFileWrite(mapped)
        {
          mapped = upgraded
        }
        let command = mapped.command
        let span = mapped.protection(at: cursor)
        guard span.access.contains(access) else { throw HostedMemoryError.invalidProtection }
        cursor = span.range.upperBound
        if addresses.last == command.address { continue }
        if !command.copy, let object = command.entry.purgeable, objects[command.entry.objectID] == nil {
          try object.pin(writing: access == .write)
          objects[command.entry.objectID] = object
        }
        pins[command.address, default: 0] += 1
        addresses.append(command.address)
      }
    }
    return try body(memory)
  }

  private func mapping(containing address: UInt64) -> Mapping? {
    mappingIndex.find(containing: address)
  }

  private func pageIn(_ address: UInt64, from file: FileRegion, access: HostedProtection) throws -> Mapping {
    let pageAddress = address & ~(hostedPageSize - 1)
    let offset = file.offset + (pageAddress - file.range.lowerBound)
    // Writable file reservations are private copies at the first write, not
    // at the first read: a read publishes the shared clean cache page, while
    // write access takes the copy-on-write upgrade in `upgradeFileWrite`.
    let privateCopy = access == .write && file.protection.contains(.write)
    let entry = try file.backing.page(at: offset, writable: privateCopy)
    let protection = privateCopy ? file.protection : HostedProtection.read
    let command = try HostedMapCommand(
      address: pageAddress, size: hostedPageSize, entry: entry, protection: protection)
    let filePage = FilePageBacking(backing: file.backing, offset: offset, protection: file.protection)
    let mapping = Mapping(command: command, charged: true,
      cleanSince: privateCopy ? nil : DispatchTime.now().uptimeNanoseconds,
      privateFilePage: privateCopy, filePage: privateCopy ? nil : filePage,
      logicalProtection: privateCopy ? nil : file.protection, authority: file.protection)
    try install(mapping)
    return mapping
  }

  /// Replace a clean shared file-cache page by its private writable copy. The
  /// host unmap and replacement map are one locked memory-owner operation;
  /// if installation fails the original clean mapping is restored before the
  /// error escapes, so no fault can observe a hole that metadata still calls
  /// present.
  private func upgradeFileWrite(_ mapping: Mapping) throws -> Mapping? {
    guard let filePage = mapping.filePage, !mapping.privateFilePage,
      filePage.protection.contains(.write)
    else { return nil }
    let address = mapping.command.address
    let logical = mapping.protection(at: address).access
    // A resident file page is one page, so its logical protection is uniform.
    // The private replacement is installed at that protection rather than at
    // the file reservation's maximum: upgrading for a later Memory.protect
    // must not temporarily turn an explicitly read-only or inaccessible page
    // into writable storage if the protection exchange itself fails. An empty
    // protection cannot be the protection of an initial memory-entry map, so
    // it is installed read-only and immediately narrowed by the same locked
    // replacement operation.
    let installedProtection = logical.isEmpty ? HostedProtection.read : logical
    let entry = try filePage.backing.page(at: filePage.offset, writable: true)
    let command = try HostedMapCommand(
      address: address, size: mapping.command.size, entry: entry,
      protection: installedProtection)
    let upgraded = Mapping(command: command, charged: mapping.charged, cleanSince: nil,
      privateFilePage: true, authority: filePage.protection)
    // Replacing the backing entry does not mutate protection state. In
    // particular, a range explicitly narrowed before the copy remains
    // narrowed afterwards; the private copy only carries the authority that
    // a later protection mutation or write access may use.
    upgraded.protections = mapping.protections
    guard pins[address] == nil else { throw HostedMemoryError.pinned }
    try task.unmap(address: address, size: mapping.command.size)
    var replacementInstalled = false
    do {
      try task.map(command)
      replacementInstalled = true
      if logical != installedProtection {
        try task.protect(address: address, size: command.size, protection: logical)
      }
    } catch {
      if replacementInstalled {
        do { try task.unmap(address: address, size: command.size) }
        catch { throw HostedMemoryError.rollbackFailed }
      }
      do {
        try task.map(mapping.command)
        // Logical write authority on a still-clean page was the implicit
        // copy-on-write state, whose host mapping is deliberately read-only.
        // Only an explicitly inaccessible range needs its narrowing restored;
        // read is already the clean page's installed protection.
        if logical.isEmpty {
          try task.protect(address: address, size: mapping.command.size, protection: logical)
        }
      } catch { throw HostedMemoryError.rollbackFailed }
      throw error
    }
    mappingIndex.remove(base: address)
    let range = address..<(address + command.size)
    guard mappingIndex.insert(range, element: upgraded) else { throw HostedMemoryError.rollbackFailed }
    mappings[address] = upgraded
    return upgraded
  }

  public func unmap(address: UInt64, size: UInt64) throws {
    try lock.withLock {
      if let range = guards[address], range.upperBound - range.lowerBound == size {
        guards.removeValue(forKey: address)
        guardIndex.remove(base: address)
      } else if let file = files[address], UInt64(file.range.count) == size {
        let resident = mappingIndex.elementsOverlapping(file.range)
        guard !resident.contains(where: { pins[$0.element.command.address] != nil }) else {
          throw HostedMemoryError.pinned
        }
        try task.unmap(address: address, size: size)
        for located in resident {
          let base = located.element.command.address
          mappings.removeValue(forKey: base)
          mappingIndex.remove(base: base)
        }
        files.removeValue(forKey: address)
        fileIndex.remove(base: address)
      } else if let map = mappings[address], map.command.size == size,
        fileIndex.find(containing: address) == nil
      {
        guard pins[address] == nil else { throw HostedMemoryError.pinned }
        try task.unmap(address: address, size: size)
        mappings.removeValue(forKey: address)
        mappingIndex.remove(base: address)
      } else {
        throw HostedMemoryError.invalidRange
      }
    }
  }

  public var footprint: UInt64 {
    lock.withLock {
      var seen: [ObjectIdentifier: [Range<UInt64>]] = [:]
      var emptied: [ObjectIdentifier: Bool] = [:]
      var bytes: UInt64 = 0
      func charge(_ n: UInt64) {
        let remaining = UInt64.max - bytes
        bytes += min(n, remaining)
      }
      for mapping in mappings.values where mapping.charged {
        let map = mapping.command
        if map.copy {
          charge(map.size)
        } else {
          let object = map.entry.objectID
          if let purgeable = map.entry.purgeable {
            let empty = emptied[object] ?? ((try? purgeable.state()) == .empty)
            emptied[object] = empty
            if empty { continue }
          }
          let offset = map.entry.objectOffset + map.entryOffset
          let span = offset..<(offset + map.size)
          seen[object, default: []].append(span)
        }
      }
      for spans in seen.values {
        var end: UInt64 = 0
        for span in spans.sorted(by: { $0.lowerBound < $1.lowerBound }) where end < span.upperBound {
          charge(span.upperBound - max(end, span.lowerBound))
          end = span.upperBound
        }
      }
      return bytes
    }
  }

  func reclaimCandidates() throws -> [HostedReclaimCandidate] {
    try lock.withLock {
      var candidates: [HostedReclaimCandidate] = []
      var purgeableObjects: Set<ObjectIdentifier> = []
      for (address, mapping) in mappings.sorted(by: { $0.key < $1.key }) {
        guard pins[address] == nil else { continue }
        if let since = mapping.cleanSince {
          candidates.append(HostedReclaimCandidate(since: since) { [weak self, weak mapping] in
            guard let self, let mapping else { return false }
            return try self.lock.withLock {
              guard self.mappings[address] === mapping, self.pins[address] == nil else { return false }
              try self.task.unmap(address: address, size: mapping.command.size)
              self.mappings.removeValue(forKey: address)
              self.mappingIndex.remove(base: address)
              return true
            }
          })
        } else if !mapping.command.copy, let purgeable = mapping.command.entry.purgeable,
          purgeableObjects.insert(mapping.command.entry.objectID).inserted,
          let candidate = try purgeable.candidate()
        {
          candidates.append(candidate)
        }
      }
      return candidates
    }
  }

  public var occupiedRanges: [Range<UInt64>] {
    lock.withLock {
      Array(guards.values) + files.values.map(\.range) + mappings.values.map {
        $0.command.address..<($0.command.address + $0.command.size)
      }
    }
  }

  private func install(_ mapping: Mapping) throws {
    try task.map(mapping.command)
    let range = mapping.command.address..<(mapping.command.address + mapping.command.size)
    guard mappingIndex.insert(range, element: mapping) else {
      do {
        try task.unmap(address: mapping.command.address, size: mapping.command.size)
      } catch {
        throw HostedMemoryError.rollbackFailed
      }
      throw HostedMemoryError.invalidRange
    }
    mappings[mapping.command.address] = mapping
  }

  private func checkFree(address: UInt64, size: UInt64) throws -> Range<UInt64> {
    let range = try checkedRange(address: address, size: size)
    guard !guardIndex.overlaps(range), !fileIndex.overlaps(range), !mappingIndex.overlaps(range)
    else { throw HostedMemoryError.invalidRange }
    return range
  }

  private func checkedRange(address: UInt64, size: UInt64) throws -> Range<UInt64> {
    guard address >= window.lowerBound, address < window.upperBound,
      address % hostedPageSize == 0, size > 0, size % hostedPageSize == 0,
      size <= window.upperBound - address
    else { throw HostedMemoryError.invalidRange }
    return address..<(address + size)
  }
}
