import TarwinABI
import TarwinObject
import TarwinSyscall

/// Composition context for the synchronous memory call surface (LibTessera
/// §6.3, all synchronous). The kernel supplies handle-table access, caller
/// entitlements, fault-recoverable user-memory copies (§10.3 — never a
/// directly constructed pointer), object minting and the caller's address
/// space. Everything runs inside the memory composition's serialization;
/// nothing here locks.
public protocol MemoryCallContext: AnyObject {
  /// Hold the caller's handle read epoch and pin within it.
  func pinCaller(_ visit: (HandleReadView) -> PinResult) -> PinResult
  /// The caller's effective entitlement bits (TarwinEntitlement.effective).
  func callerEntitlements() -> UInt64
  /// Copy bytes in from user memory; nil on fault.
  func copyIn(address: UInt64, bytes: Int) -> [UInt8]?
  /// Copy bytes out to user memory; false on fault.
  func copyOut(address: UInt64, bytes: [UInt8]) -> Bool
  /// Mint a memory kernel object bound to the MM object identity and install
  /// a handle for the caller; nil when the object allocator or the caller's
  /// handle table is full (QuotaExceeded either way).
  func mintMemory(rights: UInt64) -> (koid: UInt64, handle: UInt64)?
  /// Retire a pinned object after use.
  func retire(_ object: UnsafePointer<ObjectHeader>)
  /// Run body with the caller's user address space. The space is owned by
  /// the caller's process composition; only the serialized memory worker
  /// may mutate it, which is exactly where these calls execute.
  func withCallerSpace<R>(_ body: (borrowing UserAddressSpace) -> R) -> R
  /// The serialized memory composition state.
  var memory: MemoryComposition { get }
}

/// The memory worker's composition state: the object space, the koid→object
/// binding table and per-object mapping counts. Bindings are fixed-capacity
/// caller-owned records, one per minted memory kernel object; the count of
/// active mappings gates resize-shrinking and cache-policy changes exactly
/// as LibTessera requires. A class because the serialized worker IS its
/// identity: there is never a meaningful copy of live composition state.
public final class MemoryComposition {
  public struct Binding {
    fileprivate var koid: UInt64 = 0
    fileprivate var object = MemoryObjectHandle(slot: -1, generation: 0)
    fileprivate var resizable = false
    fileprivate var noCommit = false
    fileprivate var mappedCount = 0
    public init() {}
  }

  public let objects: MemoryObjectSpace
  private let bindings: UnsafeMutableBufferPointer<Binding>

  public init(objects: consuming MemoryObjectSpace, bindings: UnsafeMutableBufferPointer<Binding>) {
    for i in bindings.indices { bindings[i] = Binding() }
    self.objects = objects
    self.bindings = bindings
  }

  /// Bind a fresh MM object to its kernel object identity. nil when the
  /// binding table is full — the caller must then destroy the MM object and
  /// report QuotaExceeded.
  public func bind(koid: UInt64, object: MemoryObjectHandle, resizable: Bool, noCommit: Bool = false) -> Bool {
    guard koid != 0, let slot = bindings.indices.first(where: { bindings[$0].koid == 0 })
    else { return false }
    bindings[slot].koid = koid
    bindings[slot].object = object
    bindings[slot].resizable = resizable
    bindings[slot].noCommit = noCommit
    bindings[slot].mappedCount = 0
    return true
  }

  /// Whether the object was created NoCommit: pre-committing its pages is
  /// forbidden exactly as LibTessera specifies.
  public func noCommit(_ koid: UInt64) -> Bool {
    guard let slot = binding(forKoid: koid) else { return false }
    return bindings[slot].noCommit
  }

  /// The koid binding one MM object, for commit-path option lookup.
  public func bindingKoid(forObject object: MemoryObjectHandle) -> UInt64? {
    koid(forObject: object)
  }

  public func object(forKoid koid: UInt64) -> MemoryObjectHandle? {
    for i in bindings.indices where bindings[i].koid == koid { return bindings[i].object }
    return nil
  }

  public func koid(forObject object: MemoryObjectHandle) -> UInt64? {
    for i in bindings.indices
    where bindings[i].koid != 0 && bindings[i].object == object { return bindings[i].koid }
    return nil
  }

  public func binding(forKoid koid: UInt64) -> Int? {
    bindings.indices.first(where: { bindings[$0].koid == koid })
  }

  public func resizable(_ koid: UInt64) -> Bool {
    guard let slot = binding(forKoid: koid) else { return false }
    return bindings[slot].resizable
  }

  public func mappedCount(_ koid: UInt64) -> Int {
    guard let slot = binding(forKoid: koid) else { return 0 }
    return bindings[slot].mappedCount
  }

  public func noteMapped(_ koid: UInt64) {
    guard let slot = binding(forKoid: koid), bindings[slot].mappedCount < .max else { return }
    bindings[slot].mappedCount += 1
  }

  public func noteUnmapped(_ koid: UInt64) {
    guard let slot = binding(forKoid: koid), bindings[slot].mappedCount > 0 else { return }
    bindings[slot].mappedCount -= 1
  }
}

func memoryCallError(_ code: UInt32) -> CallResult {
  CallResult(status: syscallStatus(code, 1))
}

/// LibTessera §6.2/§6.3 constants the syscall layer validates against.
public enum MemoryCallConstants {
  public static let optionResizable: UInt64 = 1
  public static let optionContiguous: UInt64 = 2
  public static let optionDeviceShareable: UInt64 = 4
  public static let optionDiscardable: UInt64 = 8
  public static let optionNoCommit: UInt64 = 16
  public static let protectionRead: UInt64 = 1
  public static let protectionWrite: UInt64 = 2
  public static let protectionExecute: UInt64 = 4
  public static let mapFixed: UInt64 = 1
  public static let mapPrivate: UInt64 = 2
  public static let mapGuardBelow: UInt64 = 4
  public static let mapGuardAbove: UInt64 = 8
  public static let mapHugePages: UInt64 = 16
}

/// Synchronous memory calls: create/resize/slice/read/write/map/unmap/
/// protect/commit/decommit/reserve/query/lock/unlock/setCachePolicy.
/// Register layouts follow the spec parameter order with buffers as
/// (address, length) pairs:
///   create:        size, options                      first = handle
///   resize:        memory, size
///   slice:         parent, offset, length, options    first = handle
///   read:          memory, offset, address, length
///   write:         memory, offset, address, length
///   map:           source, offset, length, protection, options, hint
///                                                     first = address
///   unmap:         base, length
///   protect:       base, length, protection
///   commit:        base, length
///   decommit:      base, length
///   reserve:       length, alignment, hint            first = address
///   query:         address, out, outLength
///   lock:          memory                             first = survived
///   unlock:        memory
///   setCachePolicy: memory, policy
/// Subsystem 1 (Kernel) in every error status.
public struct MemorySyncCalls<C: MemoryCallContext>: CallProvider {
  public var context: C
  public init(_ context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.memoryCreate: return 2
    case TarwinCall.memoryResize, TarwinCall.memoryUnmap, TarwinCall.memoryCommit,
      TarwinCall.memoryDecommit:
      return 2
    case TarwinCall.memorySlice, TarwinCall.memoryRead, TarwinCall.memoryWrite: return 4
    case TarwinCall.memoryMap: return 6
    case TarwinCall.memoryProtect: return 3
    case TarwinCall.memoryReserve: return 3
    case TarwinCall.memoryQuery: return 3
    case TarwinCall.memoryLock, TarwinCall.memoryUnlock: return 1
    case TarwinCall.memorySetCachePolicy: return 2
    default: return nil
    }
  }

  public mutating func copyUserWords(
    from address: UInt64, into words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    guard let bytes = context.copyIn(address: address, bytes: words.count * 8) else { return false }
    for i in 0..<words.count {
      var value: UInt64 = 0
      for j in 0..<8 { value |= UInt64(bytes[i * 8 + j]) << UInt64(j * 8) }
      words[i] = value
    }
    return true
  }

  /// Pin the memory object of words[0] with the needed rights, run the body
  /// against its MM object identity and koid, drop the pin.
  private func withMemory(
    _ name: UInt64, need: UInt64,
    _ body: (UInt64, MemoryObjectHandle) -> CallResult
  ) -> CallResult {
    switch context.pinCaller({ $0.pinWithinEpoch(name, kind: TarwinKind.memory, need: need) }) {
    case .invalidHandle: return memoryCallError(2)
    case .wrongType: return memoryCallError(3)
    case .accessDenied: return memoryCallError(4)
    case .found(let grant):
      let koid = grant.header.pointee.koid
      guard let object = context.memory.object(forKoid: koid) else {
        grant.drop { context.retire($0) }
        return memoryCallError(90)
      }
      let result = body(koid, object)
      grant.drop { context.retire($0) }
      return result
    }
  }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let n = argumentCount(for: number), words.count == Int(n) else {
      return memoryCallError(1)
    }
    switch number {
    case TarwinCall.memoryCreate: return create(words)
    case TarwinCall.memoryResize: return resize(words)
    case TarwinCall.memorySlice: return slice(words)
    case TarwinCall.memoryRead: return readObject(words)
    case TarwinCall.memoryWrite: return writeObject(words)
    case TarwinCall.memoryMap: return map(words)
    case TarwinCall.memoryUnmap: return unmap(words)
    case TarwinCall.memoryProtect: return protect(words)
    case TarwinCall.memoryCommit: return commit(words, commit: true)
    case TarwinCall.memoryDecommit: return commit(words, commit: false)
    case TarwinCall.memoryReserve: return reserve(words)
    case TarwinCall.memoryQuery: return query(words)
    case TarwinCall.memoryLock: return lock(words)
    case TarwinCall.memoryUnlock: return unlock(words)
    case TarwinCall.memorySetCachePolicy: return setCachePolicy(words)
    default: return memoryCallError(1)
    }
  }

  private func protection(_ bits: UInt64) -> MemoryProtection? {
    switch bits {
    case MemoryCallConstants.protectionRead: return .read
    case MemoryCallConstants.protectionRead | MemoryCallConstants.protectionWrite:
      return .readWrite
    case MemoryCallConstants.protectionRead | MemoryCallConstants.protectionExecute:
      return .readExecute
    default: return nil
    }
  }

  private func create(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let size = words[0], options = words[1]
    let pageSize = UInt64(context.memory.objects.pageSize)
    guard size != 0, size % pageSize == 0,
      options & ~(MemoryCallConstants.optionResizable | MemoryCallConstants.optionContiguous
        | MemoryCallConstants.optionDeviceShareable | MemoryCallConstants.optionDiscardable
        | MemoryCallConstants.optionNoCommit) == 0
    else { return memoryCallError(1) }
    let contiguous = options & MemoryCallConstants.optionContiguous != 0
    if contiguous && context.callerEntitlements() == 0 { return memoryCallError(5) }
    // Contiguous creation requires a caller-supplied physical base the
    // composition sources from the contiguous reserve; until the device-memory
    // composition wires that supply, the honest answer is Unsupported rather
    // than a silently non-contiguous object.
    if contiguous { return memoryCallError(10) }
    let pages = size / pageSize
    guard pages <= UInt64(Int.max) else { return memoryCallError(1) }
    guard let object = context.memory.objects.create(kind: .anonymous, pages: Int(pages))
    else { return memoryCallError(30) }
    if options & MemoryCallConstants.optionDiscardable != 0 {
      guard context.memory.objects.markPurgeable(object, volatile: true) != nil else {
        _ = context.memory.objects.destroy(object)
        return memoryCallError(90)
      }
    }
    guard let minted = context.mintMemory(rights: TarwinRights.defaultCreated | TarwinRights.map),
      context.memory.bind(koid: minted.koid, object: object, resizable:
        options & MemoryCallConstants.optionResizable != 0,
        noCommit: options & MemoryCallConstants.optionNoCommit != 0)
    else {
      _ = context.memory.objects.destroy(object)
      return memoryCallError(32)
    }
    return CallResult(status: 0, first: minted.handle)
  }

  private func resize(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let size = words[1]
    return withMemory(words[0], need: TarwinRights.manage) { koid, object in
      let pageSize = UInt64(self.context.memory.objects.pageSize)
      guard size % pageSize == 0, self.context.memory.resizable(koid) else {
        return memoryCallError(1)
      }
      guard self.context.memory.mappedCount(koid) == 0 else { return memoryCallError(22) }
      let pages = size / pageSize
      guard pages <= UInt64(Int.max) else { return memoryCallError(1) }
      return self.context.memory.objects.resize(object, pages: Int(pages))
        ? CallResult(status: 0) : memoryCallError(30)
    }
  }

  private func slice(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let offset = words[1], length = words[2], options = words[3]
    guard options == 0 || options == 1 else { return memoryCallError(1) }
    return withMemory(words[0], need: TarwinRights.duplicate) { parentKoid, parent in
      let pageSize = UInt64(self.context.memory.objects.pageSize)
      guard length != 0, offset % pageSize == 0, length % pageSize == 0,
        offset <= UInt64(Int.max), length <= UInt64(Int.max)
      else { return memoryCallError(1) }
      guard let info = self.context.memory.objects.info(parent),
        offset <= UInt64(info.pages) * pageSize,
        length <= UInt64(info.pages) * pageSize - offset
      else { return memoryCallError(6) }
      let child = options == 0
        ? self.context.memory.objects.sliceShared(
          parent, offset: Int(offset / pageSize), count: Int(length / pageSize))
        : self.context.memory.objects.sliceCopyOnWrite(
          parent, offset: Int(offset / pageSize), count: Int(length / pageSize))
      guard let child else { return memoryCallError(30) }
      guard let minted = self.context.mintMemory(rights: TarwinRights.defaultCreated | TarwinRights.map),
        self.context.memory.bind(
          koid: minted.koid, object: child, resizable: false,
          noCommit: self.context.memory.noCommit(parentKoid))
      else {
        _ = self.context.memory.objects.destroy(child)
        return memoryCallError(32)
      }
      return CallResult(status: 0, first: minted.handle)
    }
  }

  private func readObject(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    readWrite(words, need: TarwinRights.read, isWrite: false)
  }

  private func writeObject(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    readWrite(words, need: TarwinRights.write, isWrite: true)
  }

  private func readWrite(
    _ words: UnsafeBufferPointer<UInt64>, need: UInt64, isWrite: Bool
  ) -> CallResult {
    let offset = words[1], address = words[2], length = words[3]
    guard length != 0, length <= 1 << 20, offset <= UInt64(Int.max), length <= UInt64(Int.max)
    else { return memoryCallError(length == 0 ? 1 : 6) }
    return withMemory(words[0], need: need) { _, object in
      if isWrite {
        guard let bytes = self.context.copyIn(address: address, bytes: Int(length)) else {
          return memoryCallError(1)
        }
        let written = bytes.withUnsafeBytes {
          self.context.memory.objects.write(object, offset: Int(offset), from: $0)
        }
        return written ? CallResult(status: 0) : memoryCallError(6)
      }
      var bytes = [UInt8](repeating: 0, count: Int(length))
      let read = bytes.withUnsafeMutableBytes {
        self.context.memory.objects.read(object, offset: Int(offset), into: $0)
      }
      guard read else { return memoryCallError(6) }
      guard self.context.copyOut(address: address, bytes: bytes) else { return memoryCallError(1) }
      return CallResult(status: 0)
    }
  }

  private func map(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let offset = words[1], length = words[2], protectionBits = words[3],
      options = words[4], hint = words[5]
    // Write|Execute requires the JIT entitlement; the entitlement does not
    // exist in the kernel table and the mechanism layer never expresses a
    // writable-executable leaf, so the combination is never satisfiable.
    if protectionBits & MemoryCallConstants.protectionWrite != 0
      && protectionBits & MemoryCallConstants.protectionExecute != 0
    {
      return memoryCallError(5)
    }
    guard let protection = protection(protectionBits) else { return memoryCallError(1) }
    guard options & ~(MemoryCallConstants.mapFixed | MemoryCallConstants.mapPrivate
      | MemoryCallConstants.mapGuardBelow | MemoryCallConstants.mapGuardAbove
      | MemoryCallConstants.mapHugePages) == 0
    else { return memoryCallError(1) }
    var need: UInt64 = TarwinRights.map
    if protectionBits & MemoryCallConstants.protectionRead != 0 { need |= TarwinRights.read }
    if protectionBits & MemoryCallConstants.protectionWrite != 0
      && options & MemoryCallConstants.mapPrivate == 0
    {
      need |= TarwinRights.write
    }
    if protectionBits & MemoryCallConstants.protectionExecute != 0 { need |= TarwinRights.execute }
    return withMemory(words[0], need: need) { koid, object in
      let pageSize = UInt64(self.context.memory.objects.pageSize)
      guard length != 0, length % pageSize == 0, offset % pageSize == 0 else {
        return memoryCallError(1)
      }
      let guardBelow = options & MemoryCallConstants.mapGuardBelow != 0 ? pageSize : 0
      let guardAbove = options & MemoryCallConstants.mapGuardAbove != 0 ? pageSize : 0
      let executeRight = protectionBits & MemoryCallConstants.protectionExecute != 0
      let fixed = options & MemoryCallConstants.mapFixed != 0 ? hint : nil
      let dynamicBase: UInt64
      if fixed == nil {
        guard let fit = self.context.withCallerSpace({
          $0.firstFit(size: length, floor: hint)
        }) else { return memoryCallError(30) }
        dynamicBase = fit
      } else {
        dynamicBase = 0
      }
      let base = self.context.withCallerSpace {
        $0.map(
          space: self.context.memory.objects, object: object, objectOffset: offset,
          size: length, fixedBase: fixed, dynamicBase: dynamicBase, protection: protection,
          executeRight: executeRight, guardBefore: guardBelow, guardAfter: guardAbove)
      }
      guard let base else { return memoryCallError(fixed != nil ? 21 : 30) }
      self.context.memory.noteMapped(koid)
      return CallResult(status: 0, first: base)
    }
  }

  private func unmap(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let base = words[0], length = words[1]
    let pageSize = UInt64(context.memory.objects.pageSize)
    guard length != 0, base % pageSize == 0, length % pageSize == 0 else {
      return memoryCallError(1)
    }
    // Mapping-count bookkeeping follows the records actually removed: the
    // composition collects the object identities of covered mappings before
    // unmapping because the records are gone afterwards. A reserved range in
    // the span is released as the spec requires.
    let end = base + length
    var covered: [MemoryObjectHandle] = []
    var reservationBase: UInt64? = nil
    context.withCallerSpace { space in
      var cursor = base
      while cursor < end {
        if let info = space.queryMapping(cursor) {
          if !covered.contains(info.object) { covered.append(info.object) }
          cursor = info.base + info.size
        } else if let reservation = space.queryReservation(cursor) {
          reservationBase = reservation.base
          cursor = reservation.base + reservation.size
        } else {
          cursor += pageSize
        }
      }
    }
    let unmapped = context.withCallerSpace { $0.unmapRange(base: base, size: length) }
    guard unmapped else { return memoryCallError(1) }
    if let reservationBase {
      _ = context.withCallerSpace { $0.unreserve(base: reservationBase) }
    }
    for object in covered {
      if let koid = context.memory.koid(forObject: object) {
        context.memory.noteUnmapped(koid)
      }
    }
    return CallResult(status: 0)
  }

  private func protect(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let base = words[0], length = words[1], protectionBits = words[2]
    guard let protection = protection(protectionBits) else { return memoryCallError(1) }
    let pageSize = UInt64(context.memory.objects.pageSize)
    guard length != 0, base % pageSize == 0, length % pageSize == 0 else {
      return memoryCallError(1)
    }
    // The right check of map applies per underlying object: composition
    // validates execute rights through the same executeRight gate.
    let executeRight = protectionBits & MemoryCallConstants.protectionExecute != 0
    let changed = context.withCallerSpace {
      $0.protectRange(
        base: base, size: length, protection: protection,
        space: self.context.memory.objects, executeRight: executeRight)
    }
    return changed ? CallResult(status: 0) : memoryCallError(20)
  }

  private func commit(_ words: UnsafeBufferPointer<UInt64>, commit: Bool) -> CallResult {
    let base = words[0], length = words[1]
    let pageSize = UInt64(context.memory.objects.pageSize)
    guard length != 0, base % pageSize == 0, length % pageSize == 0 else {
      return memoryCallError(1)
    }
    // Address-range commit walks the covered mappings and commits each
    // object's overlapping page range. A hole in coverage is NotFound; a
    // backing failure is OutOfMemory, with earlier objects already committed
    // exactly as the spec's best-effort ordering implies.
    var failure: UInt32 = 0
    let end = base + length
    context.withCallerSpace { space in
      var cursor = base
      while cursor < end && failure == 0 {
        guard let info = space.queryMapping(cursor) else {
          failure = 20
          return
        }
        let overlapEnd = min(end, info.base + info.size)
        let firstPage = Int((cursor - info.base + info.objectOffset) / pageSize)
        let lastPage = Int((overlapEnd - info.base + info.objectOffset) / pageSize)
        let object = info.object
        // NoCommit forbids pre-commit exactly; decommit stays valid because
        // releasing backing never violates a reserve-only contract.
        if commit, let koid = self.context.memory.bindingKoid(forObject: object),
          self.context.memory.noCommit(koid)
        {
          failure = 23
          return
        }
        let ok: Bool
        if commit {
          ok = self.context.memory.objects.commit(object, pageRange: firstPage..<lastPage)
        } else {
          ok = self.context.memory.objects.decommit(object, pageRange: firstPage..<lastPage)
        }
        if !ok { failure = commit ? 30 : 1 }
        cursor = info.base + info.size
      }
    }
    return failure == 0 ? CallResult(status: 0) : memoryCallError(failure)
  }

  private func reserve(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let length = words[0], alignment = words[1], hint = words[2]
    let pageSize = UInt64(context.memory.objects.pageSize)
    guard length != 0, length % pageSize == 0, alignment != 0,
      alignment % pageSize == 0, alignment & (alignment - 1) == 0
    else { return memoryCallError(1) }
    // Scanning for length + alignment - pageSize guarantees an aligned
    // length-window inside the gap; the reservation records exactly the
    // window, leaving the rest of the gap free.
    guard length <= UInt64.max - alignment else { return memoryCallError(1) }
    let scan = length + alignment - pageSize
    let floor = hint % alignment == 0 ? hint : hint + alignment - hint % alignment
    guard let fit = context.withCallerSpace({ $0.firstFit(size: scan, floor: floor) })
    else { return memoryCallError(30) }
    let aligned = fit % alignment == 0 ? fit : fit + alignment - fit % alignment
    let reserved = context.withCallerSpace { $0.reserve(base: aligned, size: length) }
    guard reserved else { return memoryCallError(30) }
    return CallResult(status: 0, first: aligned)
  }

  private func query(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let address = words[0], out = words[1], outLength = words[2]
    guard outLength == 56 else { return memoryCallError(7) }
    let result = context.withCallerSpace { space -> (found: Bool, bytes: [UInt8]) in
      if let info = space.queryMapping(address) {
        var bytes = [UInt8](repeating: 0, count: 56)
        func put64(_ value: UInt64, _ at: Int) {
          for i in 0..<8 { bytes[at + i] = UInt8((value >> UInt64(8 * i)) & 0xff) }
        }
        func put32(_ value: UInt32, _ at: Int) {
          for i in 0..<4 { bytes[at + i] = UInt8((value >> UInt32(8 * i)) & 0xff) }
        }
        put64(info.base, 0)
        put64(info.size, 8)
        let protectionBits: UInt32
        switch info.protection {
        case .read: protectionBits = 1
        case .readWrite: protectionBits = 3
        case .readExecute: protectionBits = 5
        }
        put32(protectionBits, 16)
        put32(0, 20)
        put64(self.context.memory.koid(forObject: info.object) ?? 0, 24)
        put64(info.objectOffset, 32)
        return (true, bytes)
      }
      if let reservation = space.queryReservation(address) {
        var bytes = [UInt8](repeating: 0, count: 56)
        for i in 0..<8 {
          bytes[i] = UInt8((reservation.base >> UInt64(8 * i)) & 0xff)
          bytes[8 + i] = UInt8((reservation.size >> UInt64(8 * i)) & 0xff)
        }
        return (true, bytes)
      }
      return (false, [])
    }
    guard result.found else { return memoryCallError(20) }
    guard context.copyOut(address: out, bytes: result.bytes) else { return memoryCallError(1) }
    return CallResult(status: 0)
  }

  private func lock(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    withMemory(words[0], need: TarwinRights.manage) { _, object in
      guard let survived = self.context.memory.objects.markPurgeable(object, volatile: false)
      else { return memoryCallError(23) }
      return CallResult(status: 0, first: survived ? 1 : 0)
    }
  }

  private func unlock(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    withMemory(words[0], need: TarwinRights.manage) { _, object in
      guard let marked = self.context.memory.objects.markPurgeable(object, volatile: true)
      else { return memoryCallError(23) }
      return marked ? CallResult(status: 0) : memoryCallError(90)
    }
  }

  private func setCachePolicy(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let policy = words[1]
    guard policy <= 2 else { return memoryCallError(1) }
    if context.callerEntitlements() == 0 { return memoryCallError(5) }
    return withMemory(words[0], need: TarwinRights.manage) { koid, object in
      // Only before the first mapping: afterwards already-published
      // translations would diverge from the new policy without a device-level
      // remap the spec does not define.
      guard self.context.memory.mappedCount(koid) == 0 else { return memoryCallError(22) }
      let cachePolicy: MemoryCachePolicy
      switch policy {
      case 0: cachePolicy = .writeBack
      case 1: cachePolicy = .writeCombining
      default: cachePolicy = .uncached
      }
      return self.context.memory.objects.setCachePolicy(object, policy: cachePolicy)
        ? CallResult(status: 0) : memoryCallError(23)
    }
  }
}
