// Normative object surface used by the acceptance definitions. The lists are
// pinned to TarwinObject's constants by tests; type codes 17 and 18 are the
// reserved LibTessera codes and must be rejection cases, not silently omitted.
struct ObjectTypeDefinition: Equatable {
  let code: UInt32
  let name: String
  let disposition: String
}

let objectTypeDefinitions = [
  ObjectTypeDefinition(code: 0, name: "None", disposition: "defined"),
  ObjectTypeDefinition(code: 1, name: "Port", disposition: "defined"),
  ObjectTypeDefinition(code: 2, name: "Event", disposition: "defined"),
  ObjectTypeDefinition(code: 3, name: "EventPair", disposition: "defined"),
  ObjectTypeDefinition(code: 4, name: "Timer", disposition: "defined"),
  ObjectTypeDefinition(code: 5, name: "Channel", disposition: "defined"),
  ObjectTypeDefinition(code: 6, name: "Memory", disposition: "defined"),
  ObjectTypeDefinition(code: 7, name: "Thread", disposition: "defined"),
  ObjectTypeDefinition(code: 8, name: "Process", disposition: "defined"),
  ObjectTypeDefinition(code: 9, name: "Job", disposition: "defined"),
  ObjectTypeDefinition(code: 10, name: "Node", disposition: "defined"),
  ObjectTypeDefinition(code: 11, name: "File", disposition: "defined"),
  ObjectTypeDefinition(code: 12, name: "Watch", disposition: "defined"),
  ObjectTypeDefinition(code: 13, name: "Endpoint", disposition: "defined"),
  ObjectTypeDefinition(code: 14, name: "Stream", disposition: "defined"),
  ObjectTypeDefinition(code: 15, name: "WakeLock", disposition: "defined"),
  ObjectTypeDefinition(code: 16, name: "Presence", disposition: "defined"),
  ObjectTypeDefinition(code: 17, name: "Reserved17", disposition: "reserved-rejection"),
  ObjectTypeDefinition(code: 18, name: "Reserved18", disposition: "reserved-rejection"),
  ObjectTypeDefinition(code: 19, name: "Interrupt", disposition: "defined"),
  ObjectTypeDefinition(code: 20, name: "MmioRange", disposition: "defined"),
  ObjectTypeDefinition(code: 21, name: "DmaBuffer", disposition: "defined"),
  ObjectTypeDefinition(code: 22, name: "IommuDomain", disposition: "defined"),
  ObjectTypeDefinition(code: 23, name: "DeviceSlot", disposition: "defined"),
  ObjectTypeDefinition(code: 24, name: "VirtualMachine", disposition: "defined"),
  ObjectTypeDefinition(code: 25, name: "VirtualCpu", disposition: "defined"),
  ObjectTypeDefinition(code: 26, name: "Probe", disposition: "defined"),
  ObjectTypeDefinition(code: 27, name: "Resource", disposition: "defined"),
  ObjectTypeDefinition(code: 28, name: "Service", disposition: "defined"),
  ObjectTypeDefinition(code: 29, name: "Ring", disposition: "defined"),
  ObjectTypeDefinition(code: 30, name: "WorkInterval", disposition: "defined"),
  ObjectTypeDefinition(code: 31, name: "PerformanceSession", disposition: "defined"),
  ObjectTypeDefinition(code: 32, name: "Fence", disposition: "defined"),
]

struct ObjectRightDefinition: Equatable {
  let bit: UInt32
  let name: String
}

let objectRightDefinitions = [
  ObjectRightDefinition(bit: 0, name: "Duplicate"),
  ObjectRightDefinition(bit: 1, name: "Transfer"),
  ObjectRightDefinition(bit: 2, name: "Read"),
  ObjectRightDefinition(bit: 3, name: "Write"),
  ObjectRightDefinition(bit: 4, name: "Map"),
  ObjectRightDefinition(bit: 5, name: "Execute"),
  ObjectRightDefinition(bit: 6, name: "Signal"),
  ObjectRightDefinition(bit: 7, name: "Wait"),
  ObjectRightDefinition(bit: 8, name: "Inspect"),
  ObjectRightDefinition(bit: 9, name: "Manage"),
  ObjectRightDefinition(bit: 10, name: "SetProperty"),
  ObjectRightDefinition(bit: 11, name: "Enumerate"),
  ObjectRightDefinition(bit: 12, name: "Create"),
  ObjectRightDefinition(bit: 13, name: "Delete"),
  ObjectRightDefinition(bit: 14, name: "Traverse"),
  ObjectRightDefinition(bit: 15, name: "Grant"),
]

struct ObjectSignalDefinition: Equatable {
  let bit: UInt32
  let name: String
}

let objectSignalDefinitions = [
  ObjectSignalDefinition(bit: 0, name: "READABLE"),
  ObjectSignalDefinition(bit: 1, name: "WRITABLE"),
  ObjectSignalDefinition(bit: 2, name: "PEER_CLOSED"),
  ObjectSignalDefinition(bit: 3, name: "SIGNALED"),
  ObjectSignalDefinition(bit: 4, name: "TERMINATED"),
  ObjectSignalDefinition(bit: 5, name: "ERROR"),
  ObjectSignalDefinition(bit: 6, name: "OVERRUN"),
  ObjectSignalDefinition(bit: 24, name: "USER_0"),
  ObjectSignalDefinition(bit: 25, name: "USER_1"),
  ObjectSignalDefinition(bit: 26, name: "USER_2"),
  ObjectSignalDefinition(bit: 27, name: "USER_3"),
  ObjectSignalDefinition(bit: 28, name: "USER_4"),
  ObjectSignalDefinition(bit: 29, name: "USER_5"),
  ObjectSignalDefinition(bit: 30, name: "USER_6"),
  ObjectSignalDefinition(bit: 31, name: "USER_7"),
]
