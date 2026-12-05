import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyscall

/// One grant, picker or interactive-authority call (LibTessera §14.3) as the
/// kernel hands it to the Presence service: everything only the kernel can
/// prove about it. The call's argument words go beside it; the handle names
/// among them mean nothing outside the caller, which is why the objects
/// they named are given here by koid.
public struct PresenceForward {
  /// The exact call number.
  public var number: UInt64
  /// The calling process and the application it runs for.
  public var process: UInt64
  public var appId: UInt64
  /// The caller's Presence object, the application session the request is
  /// made for; zero for `Grant.release` and `Grant.info`, which name none.
  public var presence: UInt64 = 0
  /// `Grant.request`: the Node to widen and the rights the caller's handle
  /// carries on it now.
  public var target: UInt64 = 0
  public var targetRights: UInt64 = 0
  /// The process the result goes to instead of the caller (`forProcess`),
  /// zero for the caller itself.
  public var child: UInt64 = 0
  /// `Picker.present`: the Node the picker starts at, zero for none.
  public var start: UInt64 = 0
  /// The completion port.
  public var port: UInt64 = 0
  /// The 32 bytes of the interaction token, as the caller's memory held
  /// them when the call was made; zero for the calls that take none.
  public var token = InlineArray<4, UInt64>(repeating: 0)
  /// `Picker.present`: the 96 bytes of the picker options, with the two
  /// handle fields cleared. Its three buffers lie in the caller's memory.
  public var options = InlineArray<12, UInt64>(repeating: 0)

  @_semantics("tarwin.context.any")
  public init(number: UInt64, process: UInt64, appId: UInt64) {
    self.number = number
    self.process = process
    self.appId = appId
  }
}

/// What the Presence calls ask of the rest of the kernel: the route to the
/// Presence service (LibTessera §14.4: the service is a Tessera process
/// reached over `tessera.presence`; decision EX-128).
public protocol PresenceCallMachine: CallMachine {
  /// Send `request` to the Presence service on the calling thread, which
  /// holds no lock. `words` are the call's argument words; the spans they
  /// and the picker options name were proved to lie in the caller's address
  /// range and are still the caller's memory, to be copied with the
  /// fault-recoverable accessors. Answers `.submitted` once the service
  /// owns the completion on `request.port`, `.notFound` when no Presence
  /// service is connected.
  func forwardPresence(_ request: PresenceForward, words: UnsafeBufferPointer<UInt64>)
    -> PresenceOutcome
}

/// What one handle of the caller proved.
private struct PresenceHeld {
  var koid: UInt64 = 0
  var rights: UInt64 = 0
  var refusal: PresenceOutcome? = nil
}

extension KernelTaskContext where M: PresenceCallMachine {
  /// Prove `name` in the caller's table. `inspect` runs while the object is
  /// held; nothing is held afterwards.
  // Invariant: `tasks` and `process` are the pinned storage the initializer
  // was promised; the lookup runs in the object space's read epoch and the
  // header is read while the grant holds its reference.
  @_semantics("tarwin.context.any")
  private func held(
    _ name: UInt64, kind: UInt32, need: UInt64,
    inspect: (UnsafePointer<ObjectHeader>) -> PresenceOutcome? = { _ in nil }
  ) -> PresenceHeld {
    let machine = self.machine
    let space = unsafe tasks.pointee.space
    let reader = unsafe process.pointee.reader
    let pinned = unsafe space.pointee.reclaimer.domain.withRead(slot: machine.cpuSlot) {
      reader.pinWithinEpoch(name, kind: kind, need: need)
    }
    switch consume pinned {
    case .invalidHandle: return PresenceHeld(refusal: .invalidHandle)
    case .wrongType: return PresenceHeld(refusal: .wrongType)
    case .accessDenied: return PresenceHeld(refusal: .accessDenied)
    case .found(let grant):
      let found = unsafe PresenceHeld(
        koid: grant.header.pointee.koid, rights: grant.rights, refusal: inspect(grant.header))
      unsafe grant.drop { unsafe destroyObject(space, machine, $0) }
      return found
    }
  }

  /// The caller's Presence with `need` (LibTessera §14.1: only an
  /// application's main process has one).
  @_semantics("tarwin.context.any")
  private func presence(_ name: UInt64, need: UInt64) -> PresenceHeld {
    guard unsafe process.pointee.identity.isMain else {
      return PresenceHeld(refusal: .notMainProcess)
    }
    return unsafe held(name, kind: TarwinKind.presence, need: need)
  }

  /// A process the caller manages inside its own job tree (LibTessera
  /// §14.3). The walk is from the process's job up to the caller's, one
  /// step for each level of nesting between them.
  // Invariant: The process's state is read while the grant holds its
  // object, and the job tree under its lock.
  @_semantics("tarwin.context.any")
  private func managed(_ name: UInt64) -> PresenceHeld {
    let tasks = unsafe self.tasks
    let own = unsafe process.pointee.job
    return unsafe held(name, kind: TarwinKind.process, need: TarwinRights.manage) { header in
      guard let state = unsafe tasks.pointee.process(of: header) else { return .wrongType }
      var job: JobKey? = unsafe state.pointee.jobKey
      unsafe tasks.pointee.treeLock.lock()
      defer { unsafe tasks.pointee.treeLock.unlock() }
      while let at = job {
        if at.id == own { return nil }
        job = unsafe tasks.pointee.tree.parent(of: at)
      }
      return .accessDenied
    }
  }

  // Invariant: `destination` is this call's kernel scratch; the user
  // address goes only to the machine's fault-recoverable accessors.
  @_semantics("tarwin.context.any")
  private func read(_ address: UInt64, into destination: UnsafeMutableRawBufferPointer) -> Bool {
    unsafe copyBytesFromUser(
      from: address, into: destination, range: machine.userRange, primitive: machine.copy)
  }

  @_semantics("tarwin.context.any")
  private func inRange(_ address: UInt64, _ count: UInt64) -> Bool {
    userBufferInRange(address, count, machine.userRange.lowerBound, machine.userRange.upperBound)
  }
}

extension KernelTaskContext: PresenceContext where M: PresenceCallMachine {
  public mutating func preflight(handle: UInt64, kind: UInt32, need: UInt64, port: UInt64)
    -> PresenceOutcome?
  {
    if handle != 0 || kind != 0 {
      let proof =
        kind == TarwinKind.presence
        ? presence(handle, need: need) : unsafe held(handle, kind: kind, need: need)
      if let refusal = proof.refusal { return refusal }
    }
    return unsafe held(port, kind: TarwinKind.port, need: TarwinRights.write).refusal
  }

  public mutating func brokered(process: UInt64) -> PresenceOutcome? {
    managed(process).refusal
  }

  public mutating func spanInRange(_ address: UInt64, _ count: UInt64) -> Bool {
    inRange(address, count)
  }

  /// Each handle is proved again here, where its object's identity is
  /// taken: a name the provider proved may have been closed or replaced by
  /// another thread since. The token and the picker options are copied
  /// once, so what is validated is what the service receives.
  // Invariant: `words` holds the argument count the provider checked for
  // `number`, so every index is inside it. The copies go into this call's
  // own storage.
  public mutating func forward(number: UInt64, words: UnsafeBufferPointer<UInt64>)
    -> PresenceOutcome
  {
    var request = unsafe PresenceForward(
      number: number, process: process.pointee.koid, appId: process.pointee.identity.appId)
    let port = unsafe held(
      words[words.count - 2], kind: TarwinKind.port, need: TarwinRights.write)
    if let refusal = port.refusal { return refusal }
    request.port = port.koid

    // The Presence, for every call that names one.
    var tokenAddress: UInt64 = 0
    var forProcess: UInt64 = 0
    if number != TarwinCall.grantRelease && number != TarwinCall.grantInfo {
      let need = number == TarwinCall.grantList ? TarwinRights.inspect : TarwinRights.grant
      let session = unsafe presence(words[0], need: need)
      if let refusal = session.refusal { return refusal }
      request.presence = session.koid
    }

    switch number {
    case TarwinCall.grantRequest:
      let target = unsafe held(words[1], kind: TarwinKind.node, need: 0)
      if let refusal = target.refusal { return refusal }
      // A request widens: it asks for at least what the handle carries.
      guard unsafe words[2] & target.rights == target.rights else { return .invalidArgument }
      request.target = target.koid
      request.targetRights = target.rights
      unsafe forProcess = words[4]
      unsafe tokenAddress = words[5]
    case TarwinCall.pickerPresent:
      let copied = withUnsafeMutableBytes(of: &request.options) { raw in
        unsafe read(words[2], into: raw)
      }
      guard copied else { return .invalidArgument }
      for index in request.options.indices {
        request.options[index] = UInt64(littleEndian: request.options[index])
      }
      let rights = request.options[0]
      let lifetime = request.options[1] & 0xffff_ffff
      let flags = request.options[1] >> 32
      guard rights != 0, rights & ~TarwinRights.validMask == 0, lifetime <= 2, flags & ~3 == 0,
        request.options[10] == 0, request.options[11] == 0
      else { return .invalidArgument }
      // suggestedName, allowedKinds and title. The address/count pairs sit
      // at 4/5, 6/7 and 8/9; counting them avoids iterating an InlineArray,
      // whose sequence conformance is newer than the package's macOS floor.
      for pair in 0..<3 {
        let buffer = 4 + pair * 2
        let (address, count) = (request.options[buffer], request.options[buffer + 1])
        guard count <= PresenceCalls<Self>.maximumNameBytes,
          count == 0 || inRange(address, count)
        else { return .invalidArgument }
      }
      forProcess = request.options[2]
      if request.options[3] != 0 {
        let start = unsafe held(request.options[3], kind: TarwinKind.node, need: 0)
        if let refusal = start.refusal { return refusal }
        request.start = start.koid
      }
      request.options[2] = 0
      request.options[3] = 0
      unsafe tokenAddress = words[3]
    case TarwinCall.authorizationRequest:
      unsafe forProcess = words[5]
      unsafe tokenAddress = words[6]
    case TarwinCall.settingsRedirect:
      unsafe tokenAddress = words[3]
    default: break
    }

    if forProcess != 0 {
      let child = managed(forProcess)
      if let refusal = child.refusal { return refusal }
      request.child = child.koid
    }
    if tokenAddress != 0 {
      let copied = withUnsafeMutableBytes(of: &request.token) { raw in
        unsafe read(tokenAddress, into: raw)
      }
      guard copied else { return .invalidArgument }
    }
    return unsafe machine.forwardPresence(request, words: words)
  }
}
