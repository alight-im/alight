import Dispatch
import XPC

public protocol HostedDeviceChannel: AnyObject {
  var onReceive: ((UnsafeRawBufferPointer) -> Void)? { get set }
  func send(frame bytes: UnsafeRawBufferPointer)
  func close()
}

public final class LoopbackChannel: HostedDeviceChannel {
  public var onReceive: ((UnsafeRawBufferPointer) -> Void)?
  public weak var peer: LoopbackChannel?
  private var closed = false
  public init() {}
  public static func pair() -> (LoopbackChannel, LoopbackChannel) {
    let a = LoopbackChannel(), b = LoopbackChannel(); a.peer = b; b.peer = a
    return (a, b)
  }
  public func send(frame bytes: UnsafeRawBufferPointer) {
    if !closed, let peer, !peer.closed { peer.onReceive?(bytes) }
  }
  public func close() { closed = true; onReceive = nil }
}

/// Connection-level XPC terminal or transient events that a host uses for
/// restart policy. Frames are intentionally separate from these events: a
/// malformed dictionary is dropped, while connection errors can mean the
/// authenticated peer or its code-signing state is gone.
public enum HostedXPCConnectionEvent: String, Sendable {
  case connectionInterrupted
  case connectionInvalid
  case terminationImminent
  case peerCodeSigningRequirement
  case unknownError
}

public final class XPCDeviceChannel: HostedDeviceChannel, @unchecked Sendable {
  public var onReceive: ((UnsafeRawBufferPointer) -> Void)?
  public var onSharedMemory: ((xpc_object_t) -> Void)?
  /// Whole dictionaries carried in the channel's typed-object wrapper. Unlike
  /// `onSharedMemory`, this preserves every scalar and nested shmem object in
  /// family-specific publication envelopes such as audio link descriptions.
  public var onObject: ((xpc_object_t) -> Void)?
  /// Exact XPC connection errors, including peer code-signing requirement
  /// failure. The host owns restart and reauthentication policy.
  public var onConnectionEvent: ((HostedXPCConnectionEvent) -> Void)?
  private let connection: xpc_connection_t
  private let queue = DispatchQueue(label: "tarwin.devices.receive", qos: .userInteractive)
  public convenience init(serviceName: String = "dev.tessera.tarwind.devices") {
    self.init(connection: xpc_connection_create_mach_service(serviceName, nil, 0))
  }
  public convenience init(endpoint: xpc_endpoint_t) {
    self.init(connection: xpc_connection_create_from_endpoint(endpoint))
  }
  /// Construct an authenticated client channel for a named service. The
  /// connection is created inactive, the requirement is installed before any
  /// message can arrive, and failure destroys the unauthenticated connection.
  public convenience init?(serviceName: String, requiring requirement: HostedXPCPeerRequirement) {
    let connection = xpc_connection_create_mach_service(serviceName, nil, 0)
    guard requirement.apply(to: connection) else {
      xpc_connection_cancel(connection)
      return nil
    }
    self.init(connection: connection)
  }
  /// Construct an authenticated channel from a received endpoint. As with the
  /// named-service form, the endpoint connection is discarded when XPC refuses
  /// the requirement rather than leaving an unauthenticated channel behind.
  public convenience init?(endpoint: xpc_endpoint_t, requiring requirement: HostedXPCPeerRequirement) {
    let connection = xpc_connection_create_from_endpoint(endpoint)
    guard requirement.apply(to: connection) else {
      xpc_connection_cancel(connection)
      return nil
    }
    self.init(connection: connection)
  }
  /// Construct an authenticated channel around an already created, inactive
  /// connection. Requirement installation is fail-closed: if XPC refuses it,
  /// no channel exists and the caller must discard or reauthenticate the
  /// connection rather than treating it as trusted.
  public convenience init?(connection: xpc_connection_t, requiring requirement: HostedXPCPeerRequirement) {
    guard requirement.apply(to: connection) else { return nil }
    self.init(connection: connection)
  }
  public init(connection: xpc_connection_t) {
    self.connection = connection
    xpc_connection_set_target_queue(connection, queue)
    xpc_connection_set_event_handler(connection) { [weak self] message in
      guard let self else { return }
      if xpc_get_type(message) == XPC_TYPE_ERROR {
        self.onConnectionEvent?(Self.connectionEvent(for: message))
        return
      }
      guard xpc_get_type(message) == XPC_TYPE_DICTIONARY else { return }
      var count = 0
      if let data = xpc_dictionary_get_data(message, "tw.frame", &count), count <= 32 + Wire.maximumPayload {
        let bytes = UnsafeRawBufferPointer(start: data, count: count)
        if let frame = FrameView(bytes), frame.kind == Wire.ping, frame.payload.isEmpty {
          withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 32) { storage in
            let out = UnsafeMutableRawBufferPointer(storage)
            _ = FrameView.encode(family: frame.family, kind: Wire.pong, sequence: frame.sequence,
              timestampNs: frame.timestampNs, payload: .init(start: nil, count: 0), into: out)
            self.send(frame: UnsafeRawBufferPointer(out))
          }
        } else { self.onReceive?(bytes) }
      }
      if let memory = xpc_dictionary_get_value(message, "tw.shmem"), xpc_get_type(memory) == XPC_TYPE_SHMEM {
        self.onSharedMemory?(memory)
      }
      if let object = xpc_dictionary_get_value(message, "tw.object"), xpc_get_type(object) == XPC_TYPE_DICTIONARY {
        self.onObject?(object)
      }
    }
    xpc_connection_resume(connection)
  }
  public func send(frame bytes: UnsafeRawBufferPointer) {
    guard FrameView(bytes) != nil else { return }
    let message = xpc_dictionary_create(nil, nil, 0)
    xpc_dictionary_set_data(message, "tw.frame", bytes.baseAddress, bytes.count)
    xpc_connection_send_message(connection, message)
  }
  public func sendSharedMemory(_ region: UnsafeMutableRawPointer, count: Int) {
    guard count > 0 else { return }
    let memory = xpc_shmem_create(region, count)
    let message = xpc_dictionary_create(nil, nil, 0)
    xpc_dictionary_set_value(message, "tw.shmem", memory)
    xpc_connection_send_message(connection, message)
  }
  /// Send one whole XPC dictionary as a typed object. The dictionary is nested
  /// rather than flattened, so family envelopes keep their exact keys and any
  /// shared-memory object they carry. Messages on one connection remain ordered
  /// after the object, letting a peer attach before it handles later frames.
  @discardableResult
  public func send(object: xpc_object_t) -> Bool {
    guard xpc_get_type(object) == XPC_TYPE_DICTIONARY else { return false }
    let message = xpc_dictionary_create(nil, nil, 0)
    xpc_dictionary_set_value(message, "tw.object", object)
    xpc_connection_send_message(connection, message)
    return true
  }
  /// Classify one XPC error object. Equality is against XPC's exported error
  /// objects rather than a description string, so localization or diagnostic
  /// text cannot change behavior.
  public static func connectionEvent(for error: xpc_object_t) -> HostedXPCConnectionEvent {
    if xpc_equal(error, XPC_ERROR_CONNECTION_INTERRUPTED) { return .connectionInterrupted }
    if xpc_equal(error, XPC_ERROR_CONNECTION_INVALID) { return .connectionInvalid }
    if xpc_equal(error, XPC_ERROR_TERMINATION_IMMINENT) { return .terminationImminent }
    if xpc_equal(error, XPC_ERROR_PEER_CODE_SIGNING_REQUIREMENT) {
      return .peerCodeSigningRequirement
    }
    return .unknownError
  }

  public func close() { xpc_connection_cancel(connection) }
}
