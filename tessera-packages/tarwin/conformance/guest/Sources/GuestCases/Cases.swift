import GuestSuite

/// Every on-target case this image can execute. The plan decides which run
/// and in what order; a plan key absent from here gets no frame.
public func guestCases() -> [GuestCase] {
  var cases: [GuestCase] = []
  cases.append(contentsOf: limitCases())
  cases.append(contentsOf: objectAndIPCCases())
  cases.append(contentsOf: schedulingCases())
  cases.append(contentsOf: allocatorCases())
  cases.append(contentsOf: gpuCases())
  return cases
}
