import Foundation
import TarwinABI
import TarwinIPC
import TarwinIPCChannels
import TarwinKernelCalls
import TarwinObject
import TarwinSyscall

/// Stable 64-bit hash of the admitted bundle identifier for StartupIdentity.
/// FNV-1a: the spec requires only stability, never a particular algorithm.
func launchAppHash(_ appID: String) -> UInt64 {
  var hash: UInt64 = 0xcbf2_9ce4_8422_2325
  for byte in appID.utf8 {
    hash ^= UInt64(byte)
    hash = hash &* 0x0000_0100_0000_01b3
  }
  return hash
}

extension KernelState {
  /// Create a child process in the target job. JobTree.attach enforces the
  /// target chain's process quota, kill state and launch denial; the object
  /// header is owned by that job exactly as attach requires.
  func createChildProcess(name: String, job: JobKey, appID: String, entitlements: Set<String>)
    -> TarwindProcessID
  {
    guard !stopped, processes.count < 64, nextProcess < UInt64.max else {
      return TarwindProcessID(value: 0)
    }
    nextProcess += 1
    let id = TarwindProcessID(value: nextProcess)
    guard let header = ObjectHeader(
      source: source, ownerJob: job.id, kind: TarwinKind.process,
      maximumRights: TarwinRights.defaultCreated)
    else { return TarwindProcessID(value: 0) }
    let stored = arena.store(consume header)
    guard let process = KernelProcess(
      name: name, arena: arena, salt: UInt8(truncatingIfNeeded: nextProcess),
      processHeader: stored, job: job, tree: jobTree.pointee)
    else {
      if stored.pointee.release() == .destroy { retired.append(UnsafePointer(stored)) }
      return TarwindProcessID(value: 0)
    }
    process.verifiedAppID = appID
    process.launchEntitlements = entitlements
    headers.append(stored)
    processes[id] = process
    processObjects[stored.pointee.koid] = id
    synchronizeFootprint(process)
    return id
  }

  /// Launch completions use spec kind Launch (5) and, like every kernel
  /// completion, re-resolve port authority at posting time so a close or
  /// right reduction after submission cannot revive it.
  func postLaunchCompletion(
    process record: KernelProcess, port: UInt64, key: UInt64, error: UInt64,
    result0: UInt64, result1: UInt64, aux: UInt64
  ) {
    switch record.handleReader.pinWithinEpoch(port, kind: TarwinKind.port, need: 8) {
    case .found(let grant):
      guard let object = portObjects[grant.header.pointee.koid] else {
        grant.drop { retired.append($0) }
        return
      }
      var packet = PortPacket()
      packet.key = key
      packet.error = UInt32(truncatingIfNeeded: error)
      packet.kind = 5
      packet.result0 = result0
      packet.result1 = result1
      packet.aux = aux
      packet.timestamp = now().monotonic
      var notifications = KernelPortNotifications(state: self)
      let posted = object.pointee.withQueue(notify: { notifications.portEvent($0) }) { queue in
        queue.postKernel(packet)
      }
      if posted { notifications.wakeOne(port: grant.header.pointee.koid) }
      grant.drop { retired.append($0) }
    case .invalidHandle: return
    case .wrongType: return
    case .accessDenied: return
    }
  }
}

/// Where a launch stops after validation succeeds. Every stage consumes the
/// parent's startup entries exactly once, as the spec requires of submission.
enum LaunchFailure {
  case bootstrapUnavailable
  case assemblyFailed
}

extension CallContext: ProcessLaunchContext {
  /// §9.3.2 ordering: the executable (node, Read | Execute) and the completion
  /// port are validated before any user memory is copied.
  func preflight(executable: UInt64, job: UInt64, port: UInt64) -> ProcessLaunchOutcome? {
    switch process.handleReader.pinWithinEpoch(
      executable, kind: TarwinKind.node, need: TarwinRights.read | TarwinRights.execute) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .found(let grant): grant.drop { state.retired.append($0) }
    }
    switch process.handleReader.pinWithinEpoch(port, kind: TarwinKind.port, need: 8) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .found(let grant): grant.drop { state.retired.append($0) }
    }
    return nil
  }

  func launch(
    executable: UInt64, name: UnsafeRawBufferPointer, arguments: UInt64,
    initialHandles: UInt64, initialCount: UInt32, flags: UInt32, job: UInt64,
    stackSize: UInt64, port: UInt64, key: UInt64
  ) -> ProcessLaunchOutcome {
    // The caller's job must not deny launch. Job denial bit0 is DENY_LAUNCH;
    // policies only tighten downward, so the job's own policy is effective.
    let callerJob = process.execution.pointee.job
    if let limits = state.jobTree.pointee.policy(callerJob), limits.denials & 1 != 0 {
      return .accessDenied
    }
    // tessera.process.launch is required unless the caller is unrestricted
    // kernel authority. A nil set means the kernel created the process.
    if let entitlements = process.launchEntitlements,
      !entitlements.contains("tessera.process.launch") {
      return .notEntitled
    }
    // The arguments memory carries the parent-encoded LaunchInfo block. It
    // is read, never consumed, and decoded before submission: malformed
    // contents fail the launch synchronously with the parent's entries
    // untouched, exactly like any other pre-submission validation.
    var launchInfo: WireCodec.LaunchInfo? = nil
    if arguments != 0 {
      switch process.handleReader.pinWithinEpoch(arguments, kind: TarwinKind.memory, need: TarwinRights.read) {
      case .invalidHandle: return .invalidHandle
      case .wrongType: return .wrongType
      case .accessDenied: return .accessDenied
      case .found(let grant):
        let koid = grant.header.pointee.koid
        grant.drop { state.retired.append($0) }
        guard let bytes = state.readMemoryObjectBytes(koid: koid),
          bytes.withUnsafeBytes({ WireCodec.decodeLaunchInfo($0) }) != nil
        else { return .invalidArgument }
        launchInfo = bytes.withUnsafeBytes { WireCodec.decodeLaunchInfo($0) }
      }
    }
    // Copy and parse the StartupEntry list out of user memory. Tag authority
    // and duplication are wire properties: they validate before the expensive
    // admission, while type/rights validation still happens at consumption.
    var entries: [StartupEntryWire] = []
    if initialCount > 0 {
      guard let span = process.span(initialHandles, count: UInt64(initialCount) * 16),
        let parsed = StartupEntryWire.parse(UnsafeRawBufferPointer(span), count: initialCount)
      else { return .invalidArgument }
      entries = parsed
    }
    for i in entries.indices {
      let entry = entries[i]
      guard entry.handle != 0, (9...11).contains(entry.tag) || entry.tag >= 4096 else {
        return .invalidArgument
      }
      for j in 0..<i where entries[j].tag == entry.tag || entries[j].handle == entry.handle {
        return .invalidArgument
      }
    }
    // Resolve the target job: zero means the caller's own job. Any valid job
    // handle may receive the child; the tree enforces the target chain's
    // quota, kill state and launch denial at attach time.
    var targetJob = callerJob
    if job != 0 {
      switch process.handleReader.pinWithinEpoch(job, kind: TarwinKind.job, need: 0) {
      case .invalidHandle: return .invalidHandle
      case .wrongType: return .wrongType
      case .accessDenied: return .accessDenied
      case .found(let grant):
        let koid = grant.header.pointee.koid
        grant.drop { state.retired.append($0) }
        guard let key = state.jobTree.pointee.key(ofKoid: koid) else { return .invalidHandle }
        targetJob = key
      }
    }
    // Pin the executable for its identity; preflight already proved rights.
    let executableKoid: UInt64
    let executableHeader: UnsafePointer<ObjectHeader>
    switch process.handleReader.pinWithinEpoch(
      executable, kind: TarwinKind.node, need: TarwinRights.read | TarwinRights.execute) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .found(let grant):
      executableKoid = grant.header.pointee.koid
      executableHeader = grant.header
      grant.drop { state.retired.append($0) }
    }
    // Resolution, admission and child creation are synchronous validation:
    // they run before any startup entry is consumed, because consumption is
    // submission and a failed launch must leave the parent's handles intact.
    guard let ns = process.namespaces[executableKoid] else { return .notFound }
    let executableBytes: Data
    switch LaunchImage.resolve(state: state, grant: ns) {
    case .failure(let error):
      switch error {
      case .tooLarge: return .outOfMemory
      case .notFound, .notFile, .damaged, .unreadable, .malformed, .untrusted: return .notFound
      }
    case .success(let data): executableBytes = data
    }
    let admitted: AdmittedImage
    switch LaunchImage.admit(executableBytes) {
    case .failure: return .notFound
    case .success(let image): admitted = image
    }
    // The child's entitlements are the parent's intersected with the
    // executable's declared set; unrestricted kernel parentage still bounds
    // the child to what it declares.
    let childEntitlements = process.launchEntitlements.map {
      $0.intersection(admitted.entitlements)
    } ?? admitted.entitlements
    let childName = String(decoding: name, as: UTF8.self)
    let childID = state.createChildProcess(
      name: childName.isEmpty ? "launched" : childName,
      job: targetJob, appID: admitted.appID, entitlements: childEntitlements)
    guard childID.value != 0, let child = state.processes[childID] else {
      return .quotaExceeded
    }

    let stagingResult = process.withHandlesWriter { parentTable in
      withStartupEntryStaging(
        entries: entries, parent: &parentTable, salt: UInt8(truncatingIfNeeded: state.nextProcess &+ 1),
        invalidate: { state.invalidate($0, process: id) },
        retire: { state.retired.append($0) }
      ) { tags, names, staging -> AssembledLaunch in
        assembleLaunch(
          state: state, childID: childID, child: child,
          executableHeader: executableHeader, appID: admitted.appID,
          flags: flags, job: targetJob, stackSize: stackSize,
          entitlements: childEntitlements, launchInfo: launchInfo,
          executableVolume: ns.volume, executablePath: ns.path,
          parentTags: tags, parentNames: names, staging: &staging)
      }
    }
    let assembled: AssembledLaunch
    switch stagingResult {
    case .success(let inner): assembled = inner
    case .failure(let stagingError):
      // Entries were never consumed, so the launch was never submitted; the
      // freshly created child carries nothing and is reaped synchronously.
      _ = state.requestProcessExit(childID, cause: TaskExit(.killed, code: 0))
      switch stagingError {
      case .invalidArgument: return .invalidArgument
      case .invalidHandle: return .invalidHandle
      case .wrongType: return .wrongType
      case .accessDenied: return .accessDenied
      case .quotaExceeded: return .quotaExceeded
      }
    }
    let pieces: AssembledLaunch.Pieces
    switch assembled {
    case .failed:
      // Assembly failure after consumption: the launch was submitted, the
      // entries are gone, and the outcome belongs to the completion. The
      // child never gains a thread, so terminating it reaps cleanly.
      state.postLaunchCompletion(
        process: process, port: port, key: key, error: 30, result0: 0, result1: 0, aux: 0)
      _ = state.requestProcessExit(childID, cause: TaskExit(.killed, code: 0))
      return .submitted
    case .assembled(let found): pieces = found
    }
    // The process handle (Wait | Inspect | Manage | Duplicate) and the parent
    // end of the private channel complete the launch in the caller's table.
    let processRights = UInt64(TarwinRights.wait | TarwinRights.inspect | TarwinRights.manage | TarwinRights.duplicate)
    let installed = process.withHandlesWriter { table -> (UInt64, UInt64)? in
      guard case .installed(let processName) = table.install(pieces.processHeader, rights: processRights),
        case .installed(let channelName) = table.install(pieces.parentChannelEnd, rights: 0x7cf)
      else { return nil }
      return (processName, channelName)
    }
    guard let (processName, channelName) = installed else {
      _ = state.requestProcessExit(pieces.child, cause: TaskExit(.killed, code: 0))
      state.postLaunchCompletion(
        process: process, port: port, key: key, error: 32, result0: 0, result1: 0, aux: 0)
      return .quotaExceeded
    }

    // Platform task spawn, image load, trap enrollment and first-thread start
    // are the remaining seam: hosted task execution is macOS-only, and the
    // portable transport fails closed everywhere else. Until the spawn path
    // exists the launch fails through the completion — error completions
    // carry no half-minted results — the child is terminated and both
    // completion handles close.
    state.postLaunchCompletion(
      process: process, port: port, key: key, error: 30,
      result0: 0, result1: 0, aux: 0)
    _ = process.withHandlesWriter { table in
      _ = table.close(processName, retire: { state.retired.append($0) })
      _ = table.close(channelName, retire: { state.retired.append($0) })
    }
    _ = state.requestProcessExit(pieces.child, cause: TaskExit(.killed, code: 0))
    return .submitted
  }
}

/// The launcher's assembly products: everything the post-staging phase needs
/// to complete or unwind the launch in the caller's table.
enum AssembledLaunch {
  struct Pieces {
    let child: TarwindProcessID
    let childProcessID: UInt64
    let processHeader: UnsafePointer<ObjectHeader>
    let parentChannelEnd: UnsafePointer<ObjectHeader>
  }
  case failed(LaunchFailure)
  case assembled(Pieces)
}

/// The Launcher half of the hosted direct path. Runs inside the startup
/// staging: entries already validated and consumed, caller table and kernel
/// state both serialized. Resolution, admission, child creation, bootstrap
/// assembly and the completion hand-off happen here; only the platform task
/// spawn remains a seam.
func assembleLaunch(
  state: KernelState, childID: TarwindProcessID, child: KernelProcess,
  executableHeader: UnsafePointer<ObjectHeader>, appID: String,
  flags: UInt32, job: JobKey, stackSize: UInt64,
  entitlements: Set<String>, launchInfo: WireCodec.LaunchInfo?,
  executableVolume: TarwindVolume, executablePath: String,
  parentTags: UnsafeBufferPointer<UInt32>, parentNames: UnsafeBufferPointer<UInt64>,
  staging: inout HandleTable
) -> AssembledLaunch {
  func fail(_ failure: LaunchFailure) -> AssembledLaunch { .failed(failure) }

  // Bootstrap pair (kernel writes Startup, child reads) and the private
  // parent channel pair. End a of the private pair is the parent's, end b is
  // minted into the child through the startup message.
  func channelPair() -> (UnsafeMutablePointer<ChannelPair>, UnsafeMutablePointer<ObjectHeader>, UnsafeMutablePointer<ObjectHeader>)? {
    func header() -> UnsafeMutablePointer<ObjectHeader>? {
      guard state.headers.count < 1024,
        let created = ObjectHeader(
          source: state.source, ownerJob: job.id, kind: TarwinKind.channel, maximumRights: 0x7cf)
      else { return nil }
      let stored = state.arena.store(consume created)
      state.headers.append(stored)
      return stored
    }
    guard let a = header(), let b = header() else { return nil }
    func queue() -> ChannelQueue? {
      ChannelQueue(
        lengths: state.arena.initialized(ChannelSize(), count: 8),
        bytes: state.arena.raw(count: 65536),
        grants: state.arena.uninitialized(ObjectGrant.self, count: 8 * 64))
    }
    guard let toA = queue(), let toB = queue(),
      let pair = ChannelPair(a: UnsafePointer(a), b: UnsafePointer(b), toA: toA, toB: toB)
    else { return nil }
    let stored = state.arena.store(consume pair)
    state.channelObjects[a.pointee.koid] = stored
    state.channelObjects[b.pointee.koid] = stored
    return (stored, a, b)
  }
  guard let bootstrap = channelPair(), let privatePair = channelPair() else {
    return fail(.bootstrapUnavailable)
  }

  // Launcher-minted entries: the private channel's child end, the child's own
  // job (Inspect only) and the executable narrowed to Read. System, Presence,
  // containers, bundle, entitlements and Launch memory belong to the routed
  // Launcher service and are not minted by the hosted direct path.
  var tags: [UInt32] = []
  var names: [UInt64] = []
  for i in 0..<parentTags.count {
    tags.append(parentTags[i])
    names.append(parentNames[i])
  }
  func mint(_ tag: UInt32, _ header: UnsafePointer<ObjectHeader>, _ rights: UInt64) -> Bool {
    if case .installed(let name) = staging.install(header, rights: rights) {
      tags.append(tag)
      names.append(name)
      return true
    }
    return false
  }
  guard mint(12, UnsafePointer(privatePair.2), 0x7cf) else { return fail(.assemblyFailed) }
  if let jobHeader = state.headers.first(where: {
    $0.pointee.koid == job.id && $0.pointee.kind == TarwinKind.job
  }) {
    guard mint(13, UnsafePointer(jobHeader), UInt64(TarwinRights.inspect)) else { return fail(.assemblyFailed) }
  }
  guard mint(14, executableHeader, UInt64(TarwinRights.read)) else { return fail(.assemblyFailed) }

  // Launcher-owned memory entries the direct path now mints: the read-only
  // Entitlements page (always — even an empty set encodes) and the Launch
  // memory when the parent supplied arguments. The direct path passes the
  // parent-encoded LaunchInfo fields through unchanged: reason and locale
  // authority belong to the full Launcher service, whose callers here are
  // exactly the launch-entitled parents that hold that authority already.
  func mintMemory(_ tag: UInt32, _ bytes: [UInt8]) -> Bool {
    guard let object = state.createMemoryObject(
      bytes: bytes, ownerJob: child.execution.pointee.job.id)
    else { return false }
    return mint(tag, object, UInt64(TarwinRights.read))
  }
  guard mintMemory(7, WireCodec.encodeEntitlementSet(entitlements)) else {
    return fail(.assemblyFailed)
  }
  if let launchInfo {
    guard mintMemory(8, WireCodec.encodeLaunchInfo(launchInfo)) else {
      return fail(.assemblyFailed)
    }
  }
  // Container and bundle nodes: the spec fixes the entries, the launcher
  // owns the layout. Volume failure after consumption is an assembly
  // failure, exactly like the other minting steps.
  guard LaunchContainers.mintEntries(
    state: state, child: child, childID: childID,
    appID: appID, executableVolume: executableVolume, executablePath: executablePath,
    ownerJob: child.execution.pointee.job.id,
    staging: &staging)
  else { return fail(.assemblyFailed) }

  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
  defer { scratch.deallocate() }
  let token = tags.withUnsafeBufferPointer { tagBuffer in
    names.withUnsafeBufferPointer { nameBuffer in
      bootstrap.0.pointee.preloadStartup(
        child: &child.execution.pointee, tree: state.jobTree.pointee,
        app: launchAppHash(appID), flags: 0,
        tags: tagBuffer, names: nameBuffer, staging: &staging, scratch: scratch,
        invalidate: { state.invalidate($0, process: childID) },
        retire: { state.retired.append($0) })
    }
  }
  guard token != nil else { return fail(.assemblyFailed) }

  return .assembled(AssembledLaunch.Pieces(
    child: childID, childProcessID: child.execution.pointee.member.id,
    processHeader: UnsafePointer(child.processHeader),
    parentChannelEnd: UnsafePointer(privatePair.1)))
}
