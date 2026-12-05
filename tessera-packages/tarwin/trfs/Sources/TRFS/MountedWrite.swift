import TarwinFsWire
import TarwinIPC
import TarwinIoCompletion
import TarwinObject
import TarwinSyscall

public enum FileWriteStart: ~Copyable {
  case ready(MountedWrite)
  case unsupported, invalidHandle, wrongType, denied, invalid, unmounted, full
}

/// One positional write whose bytes have already been copied into a private,
/// server-readable staging share. The server never receives the client's
/// source memory; the mount retires that share before completing the port.
public struct MountedWrite: ~Copyable {
  private let file: MountedFile, offset: UInt64, share: FsShare?
  private var pinned: ObjectGrant?, credit: IoReservation?
  public private(set) var request: UInt64 = 0

  private init(
    _ file: MountedFile, _ offset: UInt64, _ share: FsShare?, _ grant: consuming ObjectGrant,
    _ credit: consuming IoReservation
  ) {
    self.file = file
    self.offset = offset
    self.share = share
    pinned = consume grant
    self.credit = consume credit
  }

  /// Copy and validate user iovecs into staging before begin. The VM supplies
  /// an exact, readable share and keeps it valid until release. UInt64.max is
  /// forwarded unchanged as A.5's server-atomic append position.
  // Invariant: file, port and staging storage stay pinned until terminal revocation; input copies are bounded.
  public static func begin<P: IoPorts & ~Copyable>(
    call: UInt64, name: UInt64, port: UInt64, key: UInt64, offset: UInt64, length: UInt32,
    stage: FsShare?,
    caller: borrowing ProcessExecution, ports: inout P,
    resolve: (UnsafePointer<ObjectHeader>) -> MountedFile?,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> FileWriteStart {
    guard call == TarwinCall.fileWrite else { return .unsupported }
    guard caller.exit == nil else { return .denied }
    let table = caller.handleReader
    guard (length == 0) == (stage == nil),
      length == 0 || offset == .max || UInt64(length - 1) <= UInt64.max - offset
    else { return .invalid }
    if let s = stage {
      guard s.id != 0, s.backing != 0, !s.writable, s.length == length,
        UInt64(length - 1) <= UInt64.max - s.offset
      else { return .invalid }
    }
    switch table.pinWithinEpoch(name, kind: TarwinKind.file, need: TarwinRights.write) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .denied
    case .found(let f):
      guard let payload = unsafe resolve(f.header), stage == nil || stage?.volume == payload.volume else {
        unsafe f.drop(retire: retire)
        return .unmounted
      }
      switch table.pinWithinEpoch(port, kind: TarwinKind.port, need: TarwinRights.write) {
      case .invalidHandle:
        unsafe f.drop(retire: retire)
        return .invalidHandle
      case .wrongType:
        unsafe f.drop(retire: retire)
        return .wrongType
      case .accessDenied:
        unsafe f.drop(retire: retire)
        return .denied
      case .found(let p):
        let reserved = unsafe IoReservation(
          port: p.header.pointee.koid, object: f.header.pointee.koid, key: key, kind: 3,
          owner: OperationHandle(process: caller.header.pointee.koid, name: name), ports: &ports)
        unsafe p.drop(retire: retire)
        guard let reserved else {
          unsafe f.drop(retire: retire)
          return .full
        }
        return .ready(MountedWrite(payload, offset, stage, consume f, consume reserved))
      }
    }
  }

  public mutating func publish(to session: inout FsRingSession) -> FsPublish {
    guard request == 0, credit != nil, session.volume == file.volume, session.epoch == file.epoch
    else { return .rejected }
    let s = share
    let result = session.submit(
      .write, node: VolumeNode(volume: file.volume, node: file.node),
      other: VolumeNode(volume: 0, node: 0), offset: offset,
      input: s?.id ?? 0, inputBytes: s?.length ?? 0, output: 0, outputBytes: 0,
      resolveShare: { $0 == s?.id ? s : nil })
    if case .ring(.transferred) = result { request = session.lastPublished }
    return result
  }

  public func matches(port: UInt64, operation: PortOperation) -> Bool {
    credit?.matches(port: port, operation: operation) == true
  }

  // Invariant: file, port and staging storage stay pinned until terminal revocation; input copies are bounded.
  @discardableResult public mutating func abandon<P: IoPorts & ~Copyable>(
    at now: UInt64, ports: inout P, drain: () -> Bool, release: () -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> Bool {
    guard request == 0, credit != nil, drain() else { return false }
    unsafe settle(status: nil, count: 0, now: now, ports: &ports, release: release, retire: retire)
    return true
  }

  /// The receipt must already represent terminal share revocation. On success
  /// result0 is exactly the server's consumed byte count, including a legal
  /// short write; an error reply cannot expose partial staging as success.
  // Invariant: file, port and staging storage stay pinned until terminal revocation; input copies are bounded.
  @discardableResult public mutating func finish<P: IoPorts & ~Copyable>(
    _ done: FsReceipt, at now: UInt64, ports: inout P,
    release: () -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> Bool {
    guard request != 0, credit != nil, done.volume == file.volume, done.epoch == file.epoch,
      done.request == request, done.count <= share?.length ?? 0
    else { return false }
    unsafe settle(status: done.status, count: done.count, now: now, ports: &ports, release: release,
      retire: retire)
    return true
  }

  // Invariant: file, port and staging storage stay pinned until terminal revocation; input copies are bounded.
  private mutating func settle<P: IoPorts & ~Copyable>(
    status: FsStatus?, count: UInt32, now: UInt64, ports: inout P,
    release: () -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) {
    credit.take()!.finish(at: now, ports: &ports) {
      var p = PortPacket()
      switch status {
      case .ok: p.result0 = UInt64(count)
      case nil: p.error = 70
      case .notFound: p.error = 20
      case .readOnly, .denied: p.error = 4
      case .invalid: p.error = 1
      case .noSpace: p.error = 31
      case .unsupported: p.error = 10
      case .busy: p.error = 22
      case .exists: p.error = 21
      case .notDirectory: p.error = 40
      case .notEmpty: p.error = 42
      case .io: p.error = 90
      }
      if p.error != 0 { p.subsystem = 1 }
      return p
    }
    release()
    unsafe pinned.take()!.drop(retire: retire)
  }
}
