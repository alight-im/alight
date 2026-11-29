#if !os(macOS)
import TarwinTaskProtocol
import TarwinTaskTransport
import Testing

@Test func linuxTransportSurfaceFailsClosedAsUnsupported() {
  if case .failure(.unsupported) = TaskCommandTransport.call(.terminate, on: 1) {
  } else {
    Issue.record("unsupported transport did not fail closed")
  }
  #expect(throws: TaskTransportError.unsupported) {
    _ = try TaskSpawner.spawn(executable: "/bin/definitely-not-a-tarwin-task")
  }
  if case .failure(.unsupported) = TaskCheckIn.send(bootstrap: 1) {
  } else {
    Issue.record("unsupported check-in did not fail closed")
  }
}
#endif
