/// The exact assignment of one device group to one driver process. Kept apart
/// from the registry so the non-allocating slot paths can name a lease
/// without the registry's storage.
public struct GroupLease: Equatable, Sendable {
  public let node: UInt64, group: UInt64, process: UInt64, epoch: UInt64

  public init(node: UInt64, group: UInt64, process: UInt64, epoch: UInt64) {
    self.node = node
    self.group = group
    self.process = process
    self.epoch = epoch
  }
}
