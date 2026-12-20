import Foundation
import KwiftLog
import MeshScaleCore
import MeshScaleManagement
import NIOPosix

// The stripped executable advertises its launch contract without reading
// credentials, opening the registry or starting a network listener.
private let bootProbe: StaticString = "--boot-contract"
if CommandLine.arguments.dropFirst().elementsEqual([bootProbe.description]) {
  let contract: StaticString = "acs:meshscale-management:scoped-service-identity:v1"
  print(contract)
  exit(0)
}

/// `meshscale-management` — the MeshScale control plane.
///
///   MESH_MGMT_HOST       bind address            (default ::)
///   MESH_MGMT_PORT       bind port               (default 8081)
///   MESH_TLS_CERT        PEM chain; with MESH_TLS_KEY serves over TLS
///   MESH_TLS_KEY         PEM private key
///   MESH_SIGNAL_URL      advertised signal       (default [::1]:8082)
///   MESH_RELAY_URL       advertised relay        (default none)
///   MESH_DNS_ZONE        magic dns zone          (default mesh)
///   MESH_DNS_UPSTREAM    comma-list of upstreams (default 2606:4700:4700::1111,2001:4860:4860::8888)
///   MESH_POOL            overlay cidr            (default fd6d:6573:6800::/48)
///   MESH_STATE_DIR       registry snapshot dir   (default $STATE_DIRECTORY,
///                                                  systemd's; unset: in memory)
///   MESH_NAME            federation name         (default hostname)
///   MESH_ID              stable mesh identity    (generated once per boot
///                                                  unless set — set it in
///                                                  production)
///   MESH_ENDPOINT        public base URL partners pull maps from
///                                                  (required to federate)
///   MESH_FED_SECRET      shared secret for federation offers on meshes
///                                                  not gated by TCS
///   TCS_ADDRESS          tcsd URL; set to accept TCS tokens at enroll
///   TCS_PROJECT          optional required tcsd project
///   TCS_TOKEN            this control plane's TCS service token — needed
///                        for iam/simulate federation and admin checks
///   MESH_ALIGHT_ACCOUNT_URL  the Alight Account service minting ACS
///                        sessions; published in v1/health so the console
///                        signs in with it (needs TCS_ADDRESS and TCS_TOKEN)
///   MESH_ACS_AUTHORITY   the ACS key authority URL this control plane
///                        mints devices through; with MESH_ACS_TOKEN
///                        every enrolling device is minted there and
///                        transport keys rotate hourly. Inside a fleet this
///                        is the local acsd — devices never see it.
///   MESH_ACS_TOKEN       scoped service credential for device creation
///   MESH_ACS_PUBLIC_URL  the authority URL enrolling devices are told:
///                        they are outside the fleet, so it must be the
///                        public name. Defaults to MESH_ACS_AUTHORITY,
///                        right only when devices share the machine.
///   KWIFTLOG_SPOOL       the spool root its events and crashes are written
///                        to for the machine's shipper (docs: Logging)
let env = ProcessInfo.processInfo.environment
do {
  let source = LogSource(service: "meshscale-management", machine: env["KWIFTLOG_MACHINE"] ?? ProcessInfo.processInfo.hostName)
  let spool = try LogSpool.open(source: source, environment: env)
  try LogCrashHandler.install(spool: spool)
  LogRuntime.configure { configuration in
    configuration.backends.append(spool.backend)
  }
} catch {
  #log(.error, "the log spool could not be opened; crashes will not be recorded", in: "meshscale.mgmt") { "error" => error }
}
#log(.notice, "the process started", in: "meshscale.mgmt") { "pid" => Int(ProcessInfo.processInfo.processIdentifier) }

guard (env["MESH_TLS_CERT"] == nil) == (env["MESH_TLS_KEY"] == nil) else {
  #log(.error, "TLS needs both MESH_TLS_CERT and MESH_TLS_KEY", in: "meshscale.mgmt")
  exit(2)
}

let pool = env["MESH_POOL"].flatMap(IPPrefix.init(cidr:)) ?? AddressAllocator.defaultPool
let dns = DNSConfig(
  zone: env["MESH_DNS_ZONE"] ?? "mesh",
  upstreams: (env["MESH_DNS_UPSTREAM"] ?? "2606:4700:4700::1111,2001:4860:4860::8888")
    .split(separator: ",").map { String($0) })

var tcsBridge: TCSBridge?
if let tcsAddress = env["TCS_ADDRESS"], let url = URL(string: tcsAddress) {
  tcsBridge = TCSBridge(
    address: url, requiredProject: env["TCS_PROJECT"],
    serviceToken: env["TCS_TOKEN"])
  #log(.info, "tcs bridge enabled", in: "meshscale.mgmt") {
    "tcs" => tcsAddress
  }
}

/// A federatable mesh needs a stable identity and a reachable endpoint.
/// Without `MESH_ENDPOINT` the control plane runs standalone.
var identity: MeshDescriptor?
if let endpoint = env["MESH_ENDPOINT"] {
  let descriptor = MeshDescriptor(
    id: env["MESH_ID"].map(MeshID.init(rawValue:)) ?? MeshID(),
    name: env["MESH_NAME"] ?? ProcessInfo.processInfo.hostName,
    endpoint: endpoint, pool: pool, dnsZone: dns.zone)
  identity = descriptor
  #log(.info, "federation enabled", in: "meshscale.mgmt") {
    "mesh" => descriptor.name
    "endpoint" => endpoint
  }
}

/// The key authority: with both halves configured, enrollment mints every
/// device in ACS and the mesh's transport keys rotate hourly. One half
/// without the other is a misconfiguration worth failing on — a mesh that
/// silently runs classical when its operator asked for rotation is a lie.
var acsBridge: ACSHTTPBridge?
if let authority = env["MESH_ACS_AUTHORITY"], let token = env["MESH_ACS_TOKEN"],
   let url = URL(string: authority) {
  acsBridge = ACSHTTPBridge(baseURL: url, serviceToken: token)
  #log(.info, "key authority enabled; transport keys rotate hourly", in: "meshscale.mgmt") {
    "authority" => authority
  }
} else if env["MESH_ACS_AUTHORITY"] != nil || env["MESH_ACS_TOKEN"] != nil {
  #log(.error, "key authority needs both MESH_ACS_AUTHORITY and MESH_ACS_TOKEN", in: "meshscale.mgmt")
  exit(2)
}

let stateDirectory = env["MESH_STATE_DIR"] ?? env["STATE_DIRECTORY"]
let registry = try PeerRegistry(
  dns: dns, pool: pool,
  store: stateDirectory.map { try RegistryStore(directory: URL(filePath: $0)) })
if let stateDirectory {
  #log(.info, "registry persisted", in: "meshscale.mgmt") { "directory" => stateDirectory }
} else {
  #log(.warning, "no MESH_STATE_DIR: the registry lives in memory", in: "meshscale.mgmt")
}
let service = ManagementService(
  registry: registry,
  configuration: .init(
    host: env["MESH_MGMT_HOST"] ?? "::",
    port: Int(env["MESH_MGMT_PORT"] ?? "8081") ?? 8081,
    mesh: .init(
      signalURL: env["MESH_SIGNAL_URL"] ?? "[::1]:8082",
      relayURL: env["MESH_RELAY_URL"],
      dns: dns, pool: pool),
    tcsBridge: tcsBridge,
    identity: identity,
    federationSecret: env["MESH_FED_SECRET"],
    tlsCertificate: env["MESH_TLS_CERT"], tlsPrivateKey: env["MESH_TLS_KEY"],
    alightAccountURL: tcsBridge == nil ? nil : env["MESH_ALIGHT_ACCOUNT_URL"],
    acsBridge: acsBridge, acsAuthorityURL: env["MESH_ACS_PUBLIC_URL"] ?? env["MESH_ACS_AUTHORITY"]))

try await service.run()
