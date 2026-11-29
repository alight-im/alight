import TarwinABI
import TarwinIPC
import TarwinIPCObservers
import TarwinNet
import TarwinNetHosted
import TarwinObject
import TarwinSyscall

extension CallContext: EndpointCallContext {
  func pinCaller(_ visit: (HandleReadView) -> PinResult) -> PinResult {
    var retirement = Retirement(state: state, process: id)
    _ = retirement
    return visit(process.handleReader)
  }

  func callerEntitlements() -> UInt64 {
    var bits: UInt64 = 0
    if process.networkEntitlements.client { bits |= NetWorker.networkClient }
    if process.networkEntitlements.server { bits |= NetWorker.networkServer }
    if process.networkEntitlements.local { bits |= NetWorker.networkLocal }
    return bits
  }

  func copyIn(address: UInt64, bytes count: Int) -> [UInt8]? {
    guard count >= 0, let span = process.span(address, count: UInt64(count)) else { return nil }
    return Array(UnsafeRawBufferPointer(span))
  }

  func copyOut(address: UInt64, bytes: [UInt8]) -> Bool {
    guard let span = process.span(address, count: UInt64(bytes.count)) else { return false }
    bytes.withUnsafeBytes { source in
      if source.count != 0 { span.copyMemory(from: source) }
    }
    return true
  }

  var worker: NetWorker { state.networkWorker }

  func mintEndpoint(rights: UInt64) -> (koid: UInt64, handle: UInt64)? {
    guard let header = newHeader(kind: TarwinKind.endpoint, rights: TarwinRights.defaultCreated) else {
      return nil
    }
    switch process.withHandlesWriter({ table in table.install(UnsafePointer(header), rights: rights) }) {
    case .installed(let name):
      let koid = header.pointee.koid
      dropCreator(header)
      return (koid, name)
    default:
      dropCreator(header)
      return nil
    }
  }

  func retire(_ object: UnsafePointer<ObjectHeader>) {
    state.retired.append(object)
  }

  /// Completion posting is intentionally resolved again at completion time:
  /// a handle close, process exit or right reduction after submission must not
  /// revive authority the caller no longer has. Net completion kind is 7.
  func postCompletion(
    port: UInt64, key: UInt64, error: UInt64, result0: UInt64, result1: UInt64, aux: UInt64
  ) {
    switch process.handleReader.pinWithinEpoch(port, kind: TarwinKind.port, need: 8) {
    case .found(let grant):
      guard let object = state.portObjects[grant.header.pointee.koid] else {
        grant.drop { state.retired.append($0) }
        return
      }
      var packet = PortPacket()
      packet.key = key
      packet.error = UInt32(truncatingIfNeeded: error)
      packet.subsystem = error == 0 ? 0 : UInt16(truncatingIfNeeded: error >> 32)
      packet.kind = 7
      packet.result0 = result0
      packet.result1 = result1
      packet.aux = aux
      packet.timestamp = state.now().monotonic
      var notifications = KernelPortNotifications(state: state)
      let posted = object.pointee.withQueue(notify: { notifications.portEvent($0) }) { queue in
        queue.postKernel(packet)
      }
      if posted { notifications.wakeOne(port: grant.header.pointee.koid) }
      grant.drop { state.retired.append($0) }
    case .invalidHandle:
      return
    case .wrongType:
      return
    case .accessDenied:
      return
    }
  }
}
