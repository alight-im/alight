import LibTesseraNative
import LibTesseraTarwin
import TarwinABI
import TarwinLaunchKernel
import TarwinObject
import TarwinSyscall
import Testing

// The Launch resource's two train-private calls (EX-181, EX-182) through
// the kernel's own `LaunchServiceCalls` decoder and launch space. The
// requests themselves are made with the same kernel provider's
// `Process.launch` half, so the records LibTessera decodes are the kernel's.

private final class LaunchCallerBox {
  var caller: LaunchCaller
  var entries = 0
  init(_ caller: LaunchCaller) { self.caller = caller }
}

private struct LaunchServiceGate: NativeGate {
  let isa: CallISA
  let box: LaunchCallerBox

  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    box.entries += 1
    var scratch = [UInt64](repeating: 0, count: 8)
    let outcome = scratch.withUnsafeMutableBufferPointer { scratch in
      dispatchCall(
        isa: isa, savedPC: 0x1010, libraryCode: 0x1000..<0x2000,
        userRange: 0x1000..<0x1_0000_0000, number: number, registers: registers,
        scratch: scratch, provider: &box.caller.service)
    }
    guard case .returned(let result) = outcome else { return CallResult(status: 90 | 1 << 32) }
    return result
  }
}

private func launchError(_ body: () throws -> Void) -> ErrorCode? {
  do {
    try body()
    return nil
  } catch let error as TesseraError { return error.code } catch { return nil }
}

private func withLaunchWorld(
  isa: CallISA,
  _ body: (
    LaunchHost, inout LaunchCaller, LaunchCallerBox, inout LibTessera<LaunchServiceGate>,
    Handle, (name: UInt64, koid: UInt64)
  ) throws -> Void
) throws {
  let host = LaunchHost()
  var parent = LaunchCaller(host, memory: 0)
  let launcher = LaunchCallerBox(LaunchCaller(host, handles: 600, memory: 8192))
  let resource = Handle(
    raw: launcher.caller.install(host.launchResource, rights: ResourceDirectory.maximumRights))
  let executable = parent.object(
    TarwinKind.node, rights: TarwinRights.read | TarwinRights.execute)
  var tessera = LibTessera(gate: LaunchServiceGate(isa: isa, box: launcher))
  try body(host, &parent, launcher, &tessera, resource, executable)
}

@Test("Launch requests and completions pass through the kernel decoder", .serialized)
func launchServiceCallsReachTheKernelDecoder() throws {
  for isa in [CallISA.aarch64, .x64, .rv64] {
  try withLaunchWorld(isa: isa) { host, parent, launcherBox, tessera, resource, executable in
    let input = parent.object(TarwinKind.channel)
    let extra = parent.object(TarwinKind.memory)
    let arguments = parent.object(TarwinKind.memory, rights: TarwinRights.read)
    let submitted = parent.launch(
      executable.name, name: "worker", arguments: arguments.name,
      entries: [
        (StartupTag.stdIn.rawValue, 0, input.name),
        (StartupTag.firstApplicationTag, UInt32(TarwinRights.read), extra.name),
      ], flags: LaunchFlags.suspended.rawValue, stackSize: 1 << 20)
    #expect(submitted.code == 0)
    #expect(host.requestsAnnounced == 1)

    let wire = UnsafeMutableRawBufferPointer(
      rebasing: host.user[8192..<(8192 + LaunchRequest.maximumByteCount)])
    let request = try #require(try tessera.launchNext(resource, into: wire))
    #expect(request.parentProcess == parent.process.pointee.koid)
    #expect(request.parentJob == parent.process.pointee.job)
    #expect(request.flags == .suspended)
    #expect(request.stackSize == 1 << 20)
    #expect(string(request.name) == "worker")

    var tags: [UInt32] = []
    var entryRights: [UInt32] = []
    var handles: [UInt64] = []
    request.forEachEntry { entry in
      tags.append(entry.tag.rawValue)
      entryRights.append(entry.rights)
      handles.append(entry.handle.raw)
    }
    #expect(tags == [StartupTag.executable.rawValue, StartupTag.launch.rawValue,
      StartupTag.stdIn.rawValue, StartupTag.firstApplicationTag])
    #expect(request.entryCount == 4)
    #expect(request.entry(3).rights == UInt32(TarwinRights.read))
    // The handles are in the Launcher's table now, to the same objects.
    #expect(launcherBox.caller.held(handles[0], TarwinKind.node)?.koid == executable.koid)
    #expect(launcherBox.caller.held(handles[1])?.koid == arguments.koid)
    #expect(launcherBox.caller.held(handles[2], TarwinKind.channel)?.koid == input.koid)
    #expect(launcherBox.caller.held(handles[3])?.koid == extra.koid)

    let empty = try tessera.launchNext(resource, into: wire)
    #expect(empty == nil)

    let childProcess = launcherBox.caller.object(
      TarwinKind.process,
      rights: TarwinRights.wait | TarwinRights.inspect | TarwinRights.manage
        | TarwinRights.duplicate | TarwinRights.transfer)
    let childChannel = launcherBox.caller.object(TarwinKind.channel)
    let delivered = try tessera.launchComplete(
      resource, id: request.id, process: Handle(raw: childProcess.name),
      channel: Handle(raw: childChannel.name))
    #expect(delivered == 1)
    #expect(launcherBox.caller.held(childProcess.name) == nil)
    #expect(launcherBox.caller.held(childChannel.name) == nil)

    let completion = try #require(host.take())
    #expect(completion.key == submitted.key)
    #expect(completion.error == 0)
    #expect(completion.aux == childProcess.koid)
    #expect(parent.held(completion.result0, TarwinKind.process)?.koid == childProcess.koid)
    #expect(parent.held(completion.result1, TarwinKind.channel) != nil)

    #expect(
      launchError {
        _ = try tessera.launchComplete(resource, id: request.id, status: .internal)
      } == .notFound)
  }
  }
}

@Test(
  "Launch failure completion reaches the parent and fail-all counts taken requests",
  .serialized)
func launchFailureCompletionReachesTheParent() throws {
  for isa in [CallISA.aarch64, .x64, .rv64] {
  try withLaunchWorld(isa: isa) { host, parent, launcherBox, tessera, resource, executable in
    let first = parent.launch(executable.name, name: "first")
    let second = parent.launch(executable.name, name: "second")
    #expect(first.code == 0 && second.code == 0)
    let wire = UnsafeMutableRawBufferPointer(
      rebasing: host.user[8192..<(8192 + LaunchRequest.maximumByteCount)])
    let firstRequest = try #require(try tessera.launchNext(resource, into: wire))
    let secondWire = UnsafeMutableRawBufferPointer(
      rebasing: host.user[(8192 + LaunchRequest.maximumByteCount)..<(8192 + 2 * LaunchRequest.maximumByteCount)])
    let secondRequest = try #require(try tessera.launchNext(resource, into: secondWire))

    let failedOne = try tessera.launchComplete(
      resource, id: firstRequest.id, status: .grantRevoked)
    #expect(failedOne == 1)
    var completion = try #require(host.take())
    #expect(completion.key == first.key)
    #expect(completion.error == ErrorCode.grantRevoked.rawValue)

    let failedAll = try tessera.launchComplete(resource, id: 0, status: .internal)
    #expect(failedAll == 1)
    completion = try #require(host.take())
    #expect(completion.key == second.key)
    #expect(completion.error == ErrorCode.internal.rawValue)
    #expect(
      launchError {
        _ = try tessera.launchComplete(resource, id: secondRequest.id, status: .internal)
      } == .notFound)
  }
  }
}

@Test("Malformed Launch service requests never enter the kernel")
func malformedLaunchServiceRequestsNeverEnterTheKernel() throws {
  let host = LaunchHost()
  let launcher = LaunchCallerBox(LaunchCaller(host, memory: 8192))
  let resource = Handle(
    raw: launcher.caller.install(host.launchResource, rights: ResourceDirectory.maximumRights))
  var tessera = LibTessera(gate: LaunchServiceGate(isa: .aarch64, box: launcher))
  let before = launcher.entries

  var short = [UInt8](repeating: 0, count: LaunchRequest.maximumByteCount - 1)
  try short.withUnsafeMutableBytes { out in
    #expect(
      launchError { _ = try tessera.launchNext(resource, into: out) } == .invalidArgument)
  }
  #expect(
    launchError {
      _ = try tessera.launchComplete(resource, id: 0)
    } == .invalidArgument)
  #expect(
    launchError {
      _ = try tessera.launchComplete(
        resource, id: 9, process: .invalid, channel: Handle(raw: 44))
    } == .invalidArgument)
  #expect(
    launchError {
      _ = try tessera.launchComplete(
        resource, id: 9, status: .internal, process: Handle(raw: 42))
    } == .invalidArgument)
  #expect(launcher.entries == before)
}

@Test("Launch request wire views reject inconsistent bytes")
func launchRequestWireViewsRejectInconsistentBytes() throws {
  var bytes = [UInt8](repeating: 0, count: LaunchRequest.headerByteCount)
  try bytes.withUnsafeMutableBytes { wire in
    #expect(throws: TesseraError.self) {
      try LaunchRequest(wire: UnsafeRawBufferPointer(rebasing: wire[..<127]))
    }
    Wire.put(UInt64(1) << 32, wire, 24)
    #expect(throws: TesseraError.self) { try LaunchRequest(wire: UnsafeRawBufferPointer(wire)) }
    Wire.put(UInt64(0), wire, 24)
    Wire.put(UInt64(65), wire, 40)
    #expect(throws: TesseraError.self) { try LaunchRequest(wire: UnsafeRawBufferPointer(wire)) }
  }
}
