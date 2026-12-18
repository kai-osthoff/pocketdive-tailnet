// SPDX-License-Identifier: GPL-3.0-only
#if APP_VPN
import AppKit
import NetworkExtension
import SwiftUI
import SystemExtensions

// Only explicit local UI actions may install, start or stop this provider.
final class AppVPN: NSObject, ObservableObject, OSSystemExtensionRequestDelegate {
  static let shared = AppVPN()
  private let identifier = Bundle.main.bundleIdentifier! + ".appvpn"
  @Published private(set) var busy = true
  @Published private(set) var enabled = false
  @Published private(set) var message = "Checking VPN…"
  private var manager: NETransparentProxyManager?
  private var pending: Data?
  private var request: OSSystemExtensionRequest?
  private var observer: NSObjectProtocol?
  private var startPending = false

  private override init() {
    super.init()
    load { self.update() }
  }
  private func fail(_ reason: String) {
    pending = nil
    busy = false
    startPending = false
    message = reason
  }
  private func load(_ done: @escaping () -> Void) {
    NETransparentProxyManager.loadAllFromPreferences { managers, error in
      DispatchQueue.main.async {
        guard error == nil else { self.fail("Cannot read VPN settings. Check the signed build."); return }
        self.manager = managers?.first {
          ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == self.identifier
        }
        if let old = self.observer { NotificationCenter.default.removeObserver(old) }
        if let connection = self.manager?.connection {
          self.observer = NotificationCenter.default.addObserver(forName: .NEVPNStatusDidChange,
            object: connection, queue: .main) { [weak self] _ in self?.update() }
        }
        done()
      }
    }
  }
  private func update() {
    let status = manager?.connection.status ?? .disconnected
    busy = [.connecting, .disconnecting, .reasserting].contains(status)
    enabled = status == .connected || status == .reasserting
    switch status {
    case .connected:
      startPending = false
      message = "Proxy running · Restart both apps. Verify the exit IP separately."
    case .connecting, .reasserting: message = "Connecting to WireGuard…"
    case .disconnecting: message = "Stopping…"
    default:
      message = startPending ? "Connection failed. Check profile, server and approvals." : "Off · Normal network settings"
      startPending = false
    }
  }
  func toggle(_ on: Bool) {
    guard !busy else { return }
    if !on {
      manager?.connection.stopVPNTunnel()
      message = "Stopping…"
      busy = true
      return
    }
    let panel = NSOpenPanel()
    panel.title = "Choose your NordVPN WireGuard .conf"
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    guard panel.runModal() == .OK, let url = panel.url else { return }
    guard url.pathExtension.lowercased() == "conf",
      let file = try? FileHandle(forReadingFrom: url) else { fail("Select a readable .conf file."); return }
    defer { try? file.close() }
    guard let config = try? file.read(upToCount: 32769), (1...32768).contains(config.count) else {
      fail("Invalid or oversized profile."); return
    }
    pending = config
    busy = true
    message = "Authorizing network extension…"
    let activation = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: identifier, queue: .main)
    activation.delegate = self
    request = activation
    OSSystemExtensionManager.shared.submitRequest(activation)
  }
  func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
    message = "Allow the network extension in System Settings."
  }
  func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
    withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
    .replace
  }
  func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
    self.request = nil
    fail("Extension unavailable. Check approval, signature and Applications folder.")
  }
  func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
    self.request = nil
    guard result == .completed else { fail("Restart your Mac to finish installation."); return }
    load {
      let m = self.manager ?? NETransparentProxyManager()
      let proto = NETunnelProviderProtocol()
      proto.providerBundleIdentifier = self.identifier
      proto.serverAddress = "Pocketdive App VPN"
      m.protocolConfiguration = proto
      m.localizedDescription = "Pocketdive · ChatGPT and Codex"
      m.isEnabled = true
      m.isOnDemandEnabled = false
      m.saveToPreferences { error in
        DispatchQueue.main.async {
          guard error == nil else { self.fail("Could not save proxy settings."); return }
          self.load {
            guard let m = self.manager, let config = self.pending else { self.fail("Proxy unavailable."); return }
            self.pending = nil
            self.startPending = true
            self.busy = true
            self.message = "Waiting for WireGuard handshake…"
            do { try m.connection.startVPNTunnel(options: ["profile": config as NSData]) }
            catch { self.fail("Could not start the proxy.") }
          }
        }
      }
    }
  }
}

struct AppVPNControl: View {
  @ObservedObject private var vpn = AppVPN.shared
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Toggle("NordVPN · ChatGPT & Codex", isOn: Binding(get: { vpn.enabled }, set: vpn.toggle))
        .disabled(vpn.busy)
      Text(vpn.message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
  }
}
#endif
