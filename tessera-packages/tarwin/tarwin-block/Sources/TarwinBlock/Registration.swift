import TarwinBlockWire

extension BlockDeviceRegistration {
  /// Construct a scheduler with exactly the geometry and fanout a driver
  /// registered. The caller still chooses its fixed pending slab and pending
  /// operation ceiling; construction refuses a slab too narrow for the
  /// registered queue count rather than silently degrading the device shape.
  public func makeQueue(
    pendingLimit: Int, slots: UnsafeMutableBufferPointer<BlockSlot>
  ) -> BlockQueue? {
    BlockQueue(
      limits: limits, queueCount: queueCount, pendingLimit: pendingLimit,
      depth: queueDepth, slots: slots)
  }

  /// Construct a port-backed scheduler with exactly the registered geometry
  /// and fanout, under the same caller-owned fixed-capacity storage rule.
  public func makePortQueue(slots: UnsafeMutableBufferPointer<BlockSlot>) -> PortBlockQueue? {
    PortBlockQueue(limits: limits, queueCount: queueCount, depth: queueDepth, slots: slots)
  }
}
