// The modules a process has loaded, by name, and the eager binding of an
// image's imports against them (Tarwin.md section 7.2 step 3; TVISA.md
// section 18.4 rule 1; KLF-RIDL section 24.5).
//
// A kernel loads an image into a process in this order:
//
//   1. `ImageImportScan.next(in:)` walks the image's import records and
//      stops at the first module the process has not loaded. The kernel
//      reserves the name (`reserve`), finds and admits that framework, loads
//      it the same way (its own imports first: "the frameworks it loads in
//      turn"), and binds the reservation to the loaded instance (`bind`).
//      A module that is reserved and not yet bound is one whose load is in
//      progress above; reaching it again is a dependency cycle, which has no
//      order in which every import is bound before the code that needs it.
//   2. Once the scan is complete, `resolve` turns every import record into
//      the address the binding installers write into the image's slot:
//      the module by name, the RIDL link check for a RIDL module, the symbol
//      through the module's export index, and the kind and type tag the
//      importer was compiled against. One refusal refuses the image
//      (`TIR-RT-0200`) and leaves no address.
//
// The table is one per process, over records the kernel pins; calls run
// under the process's exclusion for its images.
//
// Binding is necessary but not sufficient evidence that a module is an
// image of the process: closure resolution binds a module before memory
// installation and process publication. `ProcessImageSet` therefore writes
// each live binding's inverse process-entry index when it publishes that
// entry, and a later batch may reuse the module only through that committed
// entry evidence, never through an unadopted binding of the batch still in
// flight.

/// One module of a process. Pinned storage; the table alone reads it.
public struct ImageModuleRecord {
  var hash: UInt64 = 0
  var name = UnsafeRawBufferPointer(start: nil, count: 0)
  var exports: ImageExportIndex? = nil
  var base: UInt64 = 0
  var serial: UInt64 = 0
  /// The ABI the module's metadata was last proved to support.
  var supported: (UInt64, UInt64) = (0, 0)
  /// The committed process-image entry owning this binding, or -1 while a
  /// reservation or not-yet-adopted batch binding has no process entry.
  var processEntry = -1

  public init() {}
}

/// Names one reservation, for `bind` and `withdraw`.
public struct ImageModuleHandle: Equatable, Sendable {
  let hash: UInt64
  let serial: UInt64
}

public enum ImageModuleReserve: Equatable {
  case reserved(ImageModuleHandle)
  /// Every record holds a module.
  case full
  /// The process has, or is loading, a module of this name: one module of a
  /// name per process (KLF-RIDL section 24.5).
  case present
  /// The name is empty or not a pinned extent.
  case invalid
}

public enum ImageModuleBind: Equatable {
  case bound
  /// No such reservation, or it is bound already.
  case unknown
  /// The image is a RIDL module and its metadata names another module.
  case misnamed
  /// The export index's immutable storage overlaps the module table's
  /// mutable records, so binding it cannot be exact memory ownership.
  case invalid
}

public enum ImageModuleState: Equatable {
  case absent
  /// Reserved; its load is in progress.
  case loading
  /// Bound at this base address.
  case loaded(base: UInt64)
}

/// Why an import could not be bound: the detail of `TIR-RT-0200`.
public enum ImageLinkFailureCause: Equatable, Sendable {
  /// The process has not loaded the module the import names.
  case moduleMissing
  /// The import is of a RIDL module and the provider is not one, or does
  /// not list the required ABI as current or supported.
  case abiUnsupported
  /// The module exports no such symbol.
  case symbolMissing
  /// A function was imported and the symbol is data, or the reverse.
  case kindMismatch
  /// The function's entry carries another type tag than the importer's.
  case tagMismatch
}

public struct ImageLinkFailure: Equatable, Sendable {
  /// The import, in record order.
  public let index: UInt32
  public let cause: ImageLinkFailureCause
  /// `TIR-RT-0200`, RIDL link check failed.
  public var runtimeReport: LoaderRuntimeReport { LoaderRuntimeReport(family: .tir, number: 200) }
}

public enum ImageImportResolution: Equatable {
  /// Every address is written, in record order.
  case resolved
  /// The records or the buffers are not what the directory describes.
  case invalid
  case linkFailure(ImageLinkFailure)
}

public struct ImageModuleTable: ~Copyable {
  private let records: UnsafeMutableBufferPointer<ImageModuleRecord>
  /// Modules reserved or bound: `records[0..<count]`, ascending by
  /// (hash, length, name bytes).
  public private(set) var count = 0
  private var serials: UInt64 = 0

  /// The table over storage the caller pins for the process's lifetime and
  /// gives to nothing else; its size bounds the process's modules.
  public init(records: UnsafeMutableBufferPointer<ImageModuleRecord>) {
    self.records = records
  }

  /// Whether `storage` is the exact pinned backing this table reads and
  /// writes. Batch edges cannot inspect the private storage otherwise, yet
  /// their rollback is memory-safe only when the witness buffer they are
  /// handed is the same extent rather than merely another record array of
  /// the same length.
  public func usesBacking(_ storage: UnsafeMutableBufferPointer<ImageModuleRecord>) -> Bool {
    records.baseAddress == storage.baseAddress && records.count == storage.count
  }

  private static func order(
    _ record: ImageModuleRecord, hash: UInt64, name: UnsafeRawBufferPointer
  ) -> Int {
    if record.hash != hash { return record.hash < hash ? -1 : 1 }
    if record.name.count != name.count { return record.name.count < name.count ? -1 : 1 }
    for at in 0..<name.count where record.name[at] != name[at] {
      return record.name[at] < name[at] ? -1 : 1
    }
    return 0
  }

  /// The index of the module named `name`, or where it would be inserted.
  private func position(hash: UInt64, name: UnsafeRawBufferPointer) -> (index: Int, found: Bool) {
    var low = 0
    var high = count
    while low < high {
      let mid = low + (high - low) / 2
      let order = Self.order(records[mid], hash: hash, name: name)
      if order == 0 { return (mid, true) }
      if order < 0 { low = mid + 1 } else { high = mid }
    }
    return (low, false)
  }

  private func position(of handle: ImageModuleHandle) -> Int? {
    // Records of one hash are adjacent; the serial names one of them.
    var low = 0
    var high = count
    while low < high {
      let mid = low + (high - low) / 2
      if records[mid].hash < handle.hash { low = mid + 1 } else { high = mid }
    }
    while low < count, records[low].hash == handle.hash {
      if records[low].serial == handle.serial { return low }
      low += 1
    }
    return nil
  }

  /// Reserve `name` for a module about to be loaded. The bytes of `name`
  /// stay pinned and unchanged until the reservation is withdrawn. They must
  /// be outside the table's records: reservation moves those records before
  /// it writes the borrow, so overlapping bytes are not immutable evidence.
  public mutating func reserve(name: UnsafeRawBufferPointer) -> ImageModuleReserve {
    guard !name.isEmpty, let nameExtent = relocationExtent(name.baseAddress, name.count),
      let recordsExtent = pinnedBufferExtent(records), !nameExtent.overlaps(recordsExtent)
    else {
      return .invalid
    }
    let hash = loaderNameHash(name)
    let place = position(hash: hash, name: name)
    if place.found { return .present }
    guard count < records.count else { return .full }
    var at = count
    while at > place.index {
      records[at] = records[at - 1]
      at -= 1
    }
    serials += 1
    var record = ImageModuleRecord()
    record.hash = hash
    record.name = name
    record.serial = serials
    records[place.index] = record
    count += 1
    return .reserved(ImageModuleHandle(hash: hash, serial: serials))
  }

  /// The reserved module is loaded at `base` in this process, with the
  /// export index of its instance. A RIDL module must carry the reserved
  /// name in its metadata; an image without metadata (a package framework)
  /// is named by its reservation alone.
  public mutating func bind(
    _ handle: ImageModuleHandle, exports: ImageExportIndex, base: UInt64
  ) -> ImageModuleBind {
    guard let recordsExtent = pinnedBufferExtent(records),
      exports.memoryDisjoint(from: recordsExtent)
    else { return .invalid }
    guard let at = position(of: handle), records[at].exports == nil else { return .unknown }
    if exports.hasMetadata, !exports.isNamed(records[at].name) { return .misnamed }
    records[at].exports = exports
    records[at].base = base
    return .bound
  }

  /// End a reservation: the load was refused, or the module is unloaded.
  /// False when the handle names nothing.
  public mutating func withdraw(_ handle: ImageModuleHandle) -> Bool {
    guard let at = position(of: handle) else { return false }
    var next = at
    while next + 1 < count {
      records[next] = records[next + 1]
      next += 1
    }
    count -= 1
    records[count] = ImageModuleRecord()
    return true
  }

  public func state(of name: UnsafeRawBufferPointer) -> ImageModuleState {
    guard !name.isEmpty, relocationExtent(name.baseAddress, name.count) != nil else {
      return .absent
    }
    let place = position(hash: loaderNameHash(name), name: name)
    guard place.found else { return .absent }
    return records[place.index].exports == nil ? .loading : .loaded(base: records[place.index].base)
  }

  /// Attach the live binding `handle` to the committed process-image entry
  /// that owns it. False only when the handle is not a live binding, which
  /// the process-image edge has already proved before publishing the entry.
  mutating func attachProcessEntry(_ handle: ImageModuleHandle, at entry: Int) -> Bool {
    guard entry >= 0, let at = position(of: handle), records[at].exports != nil else {
      return false
    }
    records[at].processEntry = entry
    return true
  }

  /// Detach a binding whose entry publication is being rolled back. The
  /// entry itself remains caller evidence; this only removes the inverse
  /// proof reuse validation consults.
  mutating func detachProcessEntry(_ handle: ImageModuleHandle) {
    guard let at = position(of: handle) else { return }
    records[at].processEntry = -1
  }

  /// The committed process-image entry proved to own the binding of `name`,
  /// or nil while the module is absent, still loading, or bound only by an
  /// unadopted batch. This is an index lookup over the table's sorted names;
  /// it does not scan the process's entries.
  public func processEntry(of name: UnsafeRawBufferPointer) -> Int? {
    guard !name.isEmpty, relocationExtent(name.baseAddress, name.count) != nil else {
      return nil
    }
    let place = position(hash: loaderNameHash(name), name: name)
    guard place.found, records[place.index].exports != nil else { return nil }
    let entry = records[place.index].processEntry
    return entry >= 0 ? entry : nil
  }

  /// Whether `handle` is the live binding of `name` at `base`. Batch
  /// resolution returns handles before the images they name become process
  /// entries; this predicate lets the later registration edge consume that
  /// handoff without trusting a stale or foreign handle merely because the
  /// module name is still loaded. It reads one record chain and writes
  /// nothing.
  public func isBound(
    _ handle: ImageModuleHandle, name: UnsafeRawBufferPointer, base: UInt64
  ) -> Bool {
    guard relocationExtent(name.baseAddress, name.count) != nil,
      let at = position(of: handle), records[at].exports != nil,
      records[at].base == base, records[at].name.count == name.count
    else { return false }
    for byte in 0..<name.count where records[at].name[byte] != name[byte] { return false }
    return true
  }

  /// Bind every import of an image against the process's modules.
  /// `section` is the immutable `.tirload` that produced `directory`;
  /// `addresses` has one element per import record and is disjoint from the
  /// section. On `.resolved` it holds, in record order, the address of each
  /// imported function or data object in this process, unsigned: on aarch64
  /// the binding installer signs function pointers with the process's keys.
  /// On any other result every element is zero.
  ///
  /// Each import costs a hash of its two names and two binary searches; the
  /// link check of a RIDL module reads its metadata once per ABI asked of
  /// it, not once per import.
  public mutating func resolve(
    _ directory: LoaderDirectory, section: UnsafeRawBufferPointer,
    addresses: UnsafeMutableBufferPointer<UInt64>
  ) -> ImageImportResolution {
    func refused(_ result: ImageImportResolution) -> ImageImportResolution {
      for at in 0..<addresses.count { addresses[at] = 0 }
      return result
    }
    guard addresses.count == Int(directory[.imports].count),
      let sectionExtent = relocationExtent(section.baseAddress, section.count),
      let addressExtent = relocationExtent(
        UnsafeRawPointer(addresses.baseAddress), addresses.count * MemoryLayout<UInt64>.stride),
      !sectionExtent.overlaps(addressExtent),
      var cursor = LoaderImportCursor(directory, section: section)
    else { return refused(.invalid) }
    let reader = ELFReader(bytes: section)
    var index = 0
    while let record = cursor.next() {
      guard index < addresses.count else { return refused(.invalid) }
      func failure(_ cause: ImageLinkFailureCause) -> ImageImportResolution {
        refused(.linkFailure(ImageLinkFailure(index: UInt32(index), cause: cause)))
      }
      let module = UnsafeRawBufferPointer(rebasing: section[record.module])
      let place = position(hash: loaderNameHash(module), name: module)
      guard place.found, let exports = records[place.index].exports else {
        return failure(.moduleMissing)
      }
      if record.moduleKind == .ridl {
        let low = reader.u64(record.abiUUID.lowerBound)
        let high = reader.u64(record.abiUUID.lowerBound + 8)
        let known = records[place.index].supported
        if (low | high) == 0 || known.0 != low || known.1 != high {
          guard
            exports.supports(module: module, uuid: .init(rebasing: section[record.abiUUID]))
          else { return failure(.abiUnsupported) }
          records[place.index].supported = (low, high)
        }
      }
      guard let export = exports.find(.init(rebasing: section[record.symbol])) else {
        return failure(.symbolMissing)
      }
      guard export.kind == record.kind else { return failure(.kindMismatch) }
      if record.kind == .function, export.typeTag != record.typeTag {
        return failure(.tagMismatch)
      }
      let (address, overflow) = records[place.index].base.addingReportingOverflow(export.address)
      guard !overflow else { return refused(.invalid) }
      addresses[index] = address
      index += 1
    }
    guard index == addresses.count else { return refused(.invalid) }
    return .resolved
  }
}

/// What the scan of an image's imports found next.
public enum ImageImportNeed {
  /// The process has not loaded the module this import names: reserve it,
  /// load it, bind it and call `next` again.
  case module(LoaderImportRecord)
  /// The import names a module whose load is in progress: a cycle.
  case cyclic(LoaderImportRecord)
  /// Every import names a loaded module; `resolve` can run.
  case complete
}

/// A walk over an image's import records that stops at each module the
/// process still has to load. It resumes where it stopped, so loading an
/// image's k frameworks costs one pass over its imports, not k.
public struct ImageImportScan {
  private var cursor: LoaderImportCursor
  private var pending: LoaderImportRecord?
  private let section: UnsafeRawBufferPointer

  /// `section` is the immutable `.tirload` that produced `directory`. Nil
  /// for a malformed import table.
  public init?(_ directory: LoaderDirectory, section: UnsafeRawBufferPointer) {
    guard let cursor = LoaderImportCursor(directory, section: section) else { return nil }
    self.cursor = cursor
    self.section = section
  }

  public mutating func next(in table: borrowing ImageModuleTable) -> ImageImportNeed {
    while true {
      guard let record = pending ?? cursor.next() else { return .complete }
      pending = record
      switch table.state(of: .init(rebasing: section[record.module])) {
      case .absent: return .module(record)
      case .loading: return .cyclic(record)
      case .loaded: pending = nil
      }
    }
  }
}
