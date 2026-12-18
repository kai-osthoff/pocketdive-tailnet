// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import NetworkExtension
import Security

private let work = DispatchQueue(label: "pocketdive.vpn.flows")
private let failure = NSError(domain: "Pocketdive.AppVPN", code: 1)
private var sequence: Int64 = 0
private var channels: [Int64: Channel] = [:]
private var sessions: [ObjectIdentifier: Session] = [:]

private func selected(_ flow: NEAppProxyFlow) -> Bool {
  // Check the actual running executable, including signed nested helpers.
  // Never infer identity from a host, display name or process name.
  guard let audit = flow.metaData.sourceAppAuditToken else { return false }
  var guest: SecCode?
  let attrs = [kSecGuestAttributeAudit as String: audit] as CFDictionary
  guard SecCodeCopyGuestWithAttributes(nil, attrs, [], &guest) == errSecSuccess,
    let code = guest else { return false }
  var req: SecRequirement?
  let rule = "anchor apple generic and certificate leaf[subject.OU] = \"2DC432GLL2\""
  guard SecRequirementCreateWithString(rule as CFString, [], &req) == errSecSuccess,
    let req, SecCodeCheckValidity(code, [], req) == errSecSuccess else { return false }
  var path: CFURL?
  var binary: SecStaticCode?
  guard SecCodeCopyStaticCode(code, [], &binary) == errSecSuccess, let binary,
    SecCodeCopyPath(binary, [], &path) == errSecSuccess, let path else { return false }
  var url = (path as URL).resolvingSymlinksInPath()
  while url.pathComponents.count > 1 {
    if url.pathExtension == "app", let bundle = Bundle(url: url),
      let id = bundle.bundleIdentifier, ["com.openai.chat", "com.openai.codex"].contains(id) {
      var app: SecStaticCode?
      var match: SecRequirement?
      let expression = rule + " and identifier \"" + id + "\""
      return SecStaticCodeCreateWithPath(url as CFURL, [], &app) == errSecSuccess
        && SecRequirementCreateWithString(expression as CFString, [], &match) == errSecSuccess
        && app.map { SecStaticCodeCheckValidity($0, [], match) == errSecSuccess } == true
    }
    url.deleteLastPathComponent()
  }
  return false
}

// A channel owns one connected tunnel socket. A UDP flow may have many peers.
private final class Channel {
  let id: Int64
  unowned let owner: Session
  let endpoint: NWHostEndpoint
  var pending: Data?
  init(_ session: Session, _ endpoint: NWHostEndpoint, _ first: Data?) {
    sequence += 1
    id = sequence
    self.endpoint = endpoint
    owner = session
    pending = first
  }
  func dial() {
    guard let port = Int32(endpoint.port), port > 0 else { owner.finish(); return }
    endpoint.hostname.withCString { pdDial(id, UnsafeMutablePointer(mutating: $0), port, owner.udp == nil ? 0 : 1) }
  }
  func send(_ bytes: Data) {
    bytes.withUnsafeBytes { pdWrite(id, UnsafeMutableRawPointer(mutating: $0.baseAddress), Int32($0.count)) }
  }
  func event(_ kind: Int32, _ data: Data) {
    switch kind {
    case 1:
      pdRead(id)
      if let first = pending { pending = nil; send(first) } else { owner.next() }
    case 2:
      let key = id
      let done: (Error?) -> Void = { error in
        work.async {
          guard let channel = channels[key] else { return }
          if error != nil { channel.owner.finish() } else { pdRead(key) }
        }
      }
      if let udp = owner.udp {
        udp.writeDatagrams([data], sentBy: [endpoint], completionHandler: done)
      } else {
        owner.tcp?.write(data, withCompletionHandler: done)
      }
    case 3: owner.next()
    default: owner.finish()
    }
  }
}

private final class Session {
  let flow: NEAppProxyFlow
  var tcp: NEAppProxyTCPFlow? { flow as? NEAppProxyTCPFlow }
  var udp: NEAppProxyUDPFlow? { flow as? NEAppProxyUDPFlow }
  var sockets: [String: Channel] = [:]
  var batch: [(Data, NWEndpoint)] = []
  var closed = false
  init(_ flow: NEAppProxyFlow) { self.flow = flow }
  func finish() {
    guard !closed else { return }
    closed = true
    for ch in sockets.values { channels[ch.id] = nil; pdClose(ch.id) }
    sessions[ObjectIdentifier(self)] = nil
    flow.closeReadWithError(nil)
    flow.closeWriteWithError(nil)
  }
  func connect(_ address: NWEndpoint, _ packet: Data? = nil) {
    guard let ep = address as? NWHostEndpoint else { finish(); return }
    let key = ep.hostname + "/" + ep.port
    if let socket = sockets[key], let packet { socket.send(packet); return }
    guard sockets.count < 32 else { finish(); return }
    let socket = Channel(self, ep, packet)
    sockets[key] = socket
    channels[socket.id] = socket
    socket.dial()
  }
  func begin() {
    guard sessions.count < 512 else { finish(); return }
    sessions[ObjectIdentifier(self)] = self
    flow.open(withLocalEndpoint: nil) { error in
      work.async {
        guard !self.closed else { return }
        if error != nil { self.finish(); return }
        if let tcp = self.tcp { self.connect(tcp.remoteEndpoint) }
        else if self.udp != nil { self.next() }
        else { self.finish() }
      }
    }
  }
  func next() {
    if let tcp {
      tcp.readData { data, error in
        work.async {
          guard !self.closed else { return }
          guard error == nil, let data, !data.isEmpty, let ch = self.sockets.values.first
          else { self.finish(); return }
          ch.send(data)
        }
      }
    } else if let packet = batch.popLast() {
      connect(packet.1, packet.0)
    } else {
      udp?.readDatagrams { data, endpoints, error in
        work.async {
          guard !self.closed else { return }
          guard error == nil, let data, let endpoints, !data.isEmpty, data.count == endpoints.count
          else { self.finish(); return }
          self.batch = Array(zip(data, endpoints).reversed())
          self.next()
        }
      }
    }
  }
}

// WireGuard workers only lend their buffers for the duration of this call.
@_cdecl("pdEvent")
public func engineEvent(_ id: Int64, _ kind: Int32, _ bytes: UnsafeMutableRawPointer?, _ count: Int32) {
  let data = bytes.map { Data(bytes: $0, count: Int(count)) } ?? Data()
  work.async { channels[id]?.event(kind, data) }
}

@objc(PocketdiveProvider)
final class PocketdiveProvider: NETransparentProxyProvider {
  override func startProxy(options: [String: Any]?, completionHandler done: @escaping (Error?) -> Void) {
    guard let conf = options?["profile"] as? Data, (1...32768).contains(conf.count)
    else { done(failure); return }
    work.async {
      let result = conf.withUnsafeBytes { pdStart(UnsafeMutableRawPointer(mutating: $0.baseAddress), Int32($0.count)) }
      guard result == 0 else { done(NSError(domain: "Pocketdive.AppVPN", code: Int(result))); return }
      let settings = NETransparentProxyNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
      settings.includedNetworkRules = [NENetworkRule(remoteNetwork: nil, remotePrefix: 0,
        localNetwork: nil, localPrefix: 0, protocol: .any, direction: .outbound)]
      // Preserve local IPC, LAN and Tailnet paths even for selected apps.
      let local: [(String, Int)] = [
        ("127.0.0.0",8), ("10.0.0.0",8), ("172.16.0.0",12), ("192.168.0.0",16),
        ("100.64.0.0",10), ("169.254.0.0",16), ("::1",128), ("fc00::",7), ("fe80::",10)
      ]
      settings.excludedNetworkRules = local.map { address, prefix in
        NENetworkRule(remoteNetwork: NWHostEndpoint(hostname: address, port: "0"), remotePrefix: prefix,
          localNetwork: nil, localPrefix: 0, protocol: .any, direction: .outbound)
      }
      self.setTunnelNetworkSettings(settings) { error in
        work.async {
          if error != nil { pdStop() }
          done(error)
        }
      }
    }
  }
  override func handleNewFlow(_ flow: NEAppProxyFlow) -> Bool {
    guard selected(flow) else { return false }
    work.async { Session(flow).begin() }
    return true
  }
  override func handleNewUDPFlow(_ flow: NEAppProxyUDPFlow, initialRemoteEndpoint: NWEndpoint) -> Bool {
    handleNewFlow(flow)
  }
  override func stopProxy(with reason: NEProviderStopReason, completionHandler done: @escaping () -> Void) {
    work.async {
      for session in Array(sessions.values) { session.finish() }
      pdStop()
      done()
    }
  }
}

NEProvider.startSystemExtensionMode()
dispatchMain()
