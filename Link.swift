// SPDX-License-Identifier: GPL-3.0-only
import AVFoundation
import CoreImage
import CryptoKit
import Darwin
import Network
import SwiftUI
import VisionKit

struct Peer: Codable, Identifiable, Equatable {
  var name: String, ip: String, os: String, pin: Data, secret: String
  var id: Data { pin }
  static func tailIP(_ ip: String) -> Bool {
    guard let address = IPv4Address(ip) else { return false }
    let parts = Array(address.rawValue)
    return parts[0] == 100 && (64...127).contains(parts[1])
      && ip == parts.map { String($0) }.joined(separator: ".")
  }
  // Avoid even a TLS attempt over a carrier CGNAT route when the VPN is down.
  // The host independently verifies Tailscale state and the actual device.
  static func localTunnel() -> String? {
    var first: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&first) == 0, let head = first else { return nil }
    defer { freeifaddrs(head) }
    var match: String?
    var cursor = first
    while let node = cursor {
      let item = node.pointee
      cursor = item.ifa_next
      guard item.ifa_flags & UInt32(IFF_UP) != 0, let addr = item.ifa_addr,
        addr.pointee.sa_family == AF_INET else { continue }
      let name = String(cString: item.ifa_name)
      guard name.hasPrefix("utun") else { continue }
      var buffer = [CChar](repeating: 0, count: 64)
      guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &buffer, 64, nil, 0, NI_NUMERICHOST) == 0
      else { continue }
      let ip = String(cString: buffer)
      guard tailIP(ip) else { continue }
      guard match == nil else { return nil }
      match = name + "/" + ip
    }
    return match
  }
  init?(_ invitation: String) {
    let a = invitation.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: ":")
    func decode(_ s: String) -> Data? {
      Data(
        base64Encoded: s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(
          of: "_", with: "/") + String(repeating: "=", count: (4 - s.count % 4) % 4))
    }
    guard a.count == 6 else { return nil }
    var allowed = a[0] == "TN1" && Peer.tailIP(a[1]) && a[2] == "darwin"
    #if targetEnvironment(simulator)
      allowed = allowed || (a[0] == "R1" && a[1] == "127.0.0.1")
    #endif
    guard allowed,
      let label = decode(a[3]), let name = String(data: label, encoding: .utf8), !name.isEmpty,
      let p = decode(a[4]), p.count == 32, decode(a[5])?.count == 32, a[5].count == 43
    else { return nil }
    self.name = name
    ip = a[1]
    os = a[2]
    pin = p
    secret = a[5]
  }
}
enum Vault {
  static let query: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "local.pocketdive.tailnet.peers",
    kSecAttrAccount as String: "devices",
  ]
  static func read() throws -> [Peer] {
    var q = query
    q[kSecReturnData as String] = true
    var result: CFTypeRef?
    let s = SecItemCopyMatching(q as CFDictionary, &result)
    if s == errSecItemNotFound { return [] }
    guard s == errSecSuccess, let d = result as? Data else {
      throw CocoaError(.fileReadNoPermission)
    }
    return try JSONDecoder().decode([Peer].self, from: d)
  }
  static func save(_ list: [Peer]) throws {
    let values =
      [
        kSecValueData as String: try JSONEncoder().encode(list),
        kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
      ] as [String: Any]
    var s = SecItemUpdate(query as CFDictionary, values as CFDictionary)
    if s == errSecItemNotFound { s = SecItemAdd(query.merging(values) { $1 } as CFDictionary, nil) }
    guard s == errSecSuccess else { throw CocoaError(.fileWriteNoPermission) }
  }
}
final class Pin: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  let expected: Data
  init(_ data: Data) { expected = data }
  func urlSession(
    _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
      let trust = challenge.protectionSpace.serverTrust,
      let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first,
      Data(SHA256.hash(data: SecCertificateCopyData(leaf) as Data)) == expected
    else {
      completionHandler(.cancelAuthenticationChallenge, nil)
      return
    }
    completionHandler(.useCredential, URLCredential(trust: trust))
  }
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) { completionHandler(nil) }
}
final class Voice {
  let engine = AVAudioEngine()
  let limit = DispatchSemaphore(value: 4)
  func start(_ socket: URLSessionWebSocketTask) throws {
    let a = AVAudioSession.sharedInstance()
    // The iOS 18 SDK calls the same hands-free microphone option allowBluetooth.
    #if compiler(>=6.2)
      try a.setCategory(.record, mode: .default, options: [.allowBluetoothHFP])
    #else
      try a.setCategory(.record, mode: .default, options: [.allowBluetooth])
    #endif
    try a.setActive(true)
    let source = engine.inputNode
    let f = source.outputFormat(forBus: 0)
    guard f.sampleRate > 0, f.channelCount > 0,
      let dest = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 24000, channels: 1, interleaved: false),
      let converter = AVAudioConverter(from: f, to: dest)
    else { throw CocoaError(.featureUnsupported) }
    let gate = limit
    source.installTap(onBus: 0, bufferSize: 960, format: f) { buf, _ in
      guard let out = AVAudioPCMBuffer(pcmFormat: dest, frameCapacity: 4096) else { return }
      var supplied = false
      let status = converter.convert(to: out, error: nil) { _, state in
        if supplied {
          state.pointee = .noDataNow
          return nil
        }
        supplied = true
        state.pointee = .haveData
        return buf
      }
      guard status != .error, out.frameLength > 0, let p = out.int16ChannelData,
        gate.wait(timeout: .now()) == .success
      else { return }
      socket.send(.data(Data(bytes: p[0], count: Int(out.frameLength) * 2))) { _ in gate.signal() }
    }
    try engine.start()
  }
  func stop() {
    engine.stop()
    engine.inputNode.removeTap(onBus: 0)
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }
}
@MainActor final class Link: ObservableObject {
  @Published var list: [Peer] = []
  @Published var selected: Peer?
  @Published var image: UIImage?
  @Published var alert = ""
  @Published var speaking = false
  @Published var digits = ""
  @Published var cameraOn = false
  private var camera: CameraFeed?
  private var requestingCamera = false
  private var task: URLSessionWebSocketTask?
  private var session: URLSession?
  private var voice: Voice?
  private var timeout: Task<Void, Never>?
  private var last = Date()
  init() {
    do { list = try Vault.read() } catch { alert = "Unlock the phone to read paired computers." }
  }
  func save(_ peers: [Peer]) {
    do {
      try Vault.save(peers)
      list = peers
    } catch { alert = "Could not save to Keychain." }
  }
  func add(_ text: String) {
    guard let p = Peer(text) else {
      alert = "Invalid invitation. Scan the host QR or paste the entire TN1 code."
      return
    }
    save(list.filter { $0.id != p.id } + [p])
  }
  func connect(_ p: Peer) {
    close()
    #if targetEnvironment(simulator)
      guard Peer.tailIP(p.ip) || p.ip == "127.0.0.1" else { return }
    #else
      guard Peer.tailIP(p.ip) else { return }
    #endif
    let tunnel = Peer.localTunnel()
    guard p.ip == "127.0.0.1" || tunnel != nil else {
      alert = "Connect Tailscale before opening a session."
      return
    }
    selected = p
    last = Date()
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 8
    config.urlCredentialStorage = nil
    let s = URLSession(configuration: config, delegate: Pin(p.pin), delegateQueue: nil)
    session = s
    var req = URLRequest(url: URL(string: "wss://" + p.ip + ":49721/session")!)
    req.setValue("Bearer " + p.secret, forHTTPHeaderField: "Authorization")
    let t = s.webSocketTask(with: req)
    task = t
    t.resume()
    var approved = p.ip == "127.0.0.1"
    if approved { send(.frame) }
    timeout = Task {
      while task === t {
        try? await Task.sleep(for: .seconds(1))
        if task === t && tunnel != Peer.localTunnel() {
          close()
          alert = "VPN connection changed. Reconnect Tailscale and pair again."
          return
        }
        if task === t && Date().timeIntervalSince(last) > (digits.isEmpty ? 10 : 65) {
          close()
          alert = "Connection timed out. Check your network and host."
        }
      }
    }
    Task {
      do {
        while task === t {
          let packet = try await t.receive()
          guard task === t else { return }
          switch packet {
          case .data(let data):
            guard approved, let img = UIImage(data: data) else { throw URLError(.cannotDecodeContentData) }
            image = img
            last = Date()
            send(.frame)
          case .string(let message):
            if !approved {
              if digits.isEmpty,
                let prompt = try? JSONDecoder().decode([String:String].self, from: Data(message.utf8)),
                prompt["type"] == "verify", let code = prompt["code"],
                code.utf8.count == 6, code.utf8.allSatisfy({ (48...57).contains($0) }) {
                digits = code
              } else if !digits.isEmpty && message == "approved" {
                digits = ""
                approved = true
                send(.frame)
              } else { throw URLError(.badServerResponse) }
              last = Date()
              continue
            }
            if message.hasPrefix("Audio") { mute() }
            if message.hasPrefix("Screen") { close() }
            alert = message
          @unknown default: break
          }
        }
      } catch {
        if task === t {
          close()
          alert =
            "Connection failed. Check that the host is running, reachable and free. Pair again if its address or key changed."
        }
      }
    }
  }
  private enum Request:String {case frame, mic, mute}
  private func send(_ op: Request) {
    guard let t = task else { return }
    let obj = ["op":op.rawValue]
    guard let d = try? JSONSerialization.data(withJSONObject: obj) else { return }
    t.send(.string(String(decoding: d, as: UTF8.self))) { _ in }
  }
  func toggleCamera() async {
    if cameraOn { stopCamera(); return }
    guard !requestingCamera, image != nil, let t = task else { return }
    requestingCamera = true
    defer { requestingCamera = false }
    let allowed = await AVCaptureDevice.requestAccess(for: .video)
    guard task === t, UIApplication.shared.applicationState == .active else { return }
    guard allowed else { alert = "Allow camera access in Settings."; return }
    let feed = CameraFeed()
    camera = feed
    cameraOn = true
    feed.start { [weak self, weak feed] jpeg in
      guard let self, let feed, self.camera === feed, self.task === t else { return }
      guard let jpeg else {
        self.stopCamera()
        self.alert = "Camera unavailable."
        return
      }
      t.send(.string("camera:" + jpeg.base64EncodedString())) { _ in feed.sent() }
    }
  }
  func stopCamera() {
    guard let feed = camera else { return }
    camera = nil
    cameraOn = false
    feed.stop()
    task?.send(.string("camera:-")) { _ in }
  }
  func close() {
    digits = ""
    stopCamera()
    mute()
    timeout?.cancel()
    timeout = nil
    task?.cancel(with: .goingAway, reason: nil)
    task = nil
    session?.invalidateAndCancel()
    session = nil
    image = nil
    selected = nil
  }
  func toggle() async {
    if speaking {
      mute()
      return
    }
    guard let t = task else { return }
    let allowed = await AVAudioApplication.requestRecordPermission()
    guard t === task, !speaking else { return }
    guard allowed else {
      alert = "Allow microphone access in iPhone Settings."
      return
    }
    let v = Voice()
    voice = v
    send(.mic)
    do {
      try v.start(t)
      speaking = true
    } catch {
      mute()
      alert = "Microphone unavailable."
    }
  }
  func mute() {
    if let v = voice {
      v.stop()
      voice = nil
      send(.mute)
    }
    speaking = false
  }
}
struct Scan: UIViewControllerRepresentable {
  var found: (String) -> Void
  final class Handler: NSObject, DataScannerViewControllerDelegate {
    let done: (String) -> Void
    var consumed = false
    init(_ done: @escaping (String) -> Void) { self.done = done }
    func dataScanner(
      _ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
      allItems: [RecognizedItem]
    ) {
      for item in addedItems {
        if !consumed, case .barcode(let b) = item, let s = b.payloadStringValue, Peer(s) != nil
        {
          consumed = true
          dataScanner.stopScanning()
          done(s)
        }
      }
    }
  }
  func makeCoordinator() -> Handler { Handler(found) }
  func makeUIViewController(context: Context) -> DataScannerViewController {
    let v = DataScannerViewController(
      recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
    v.delegate = context.coordinator
    Task { try? v.startScanning() }
    return v
  }
  func updateUIViewController(_ v: DataScannerViewController, context: Context) {}
}

// Capture and encode on one serial queue. Only the main actor owns the socket.
private final class CameraFeed: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
  private let queue = DispatchQueue(label: "pocketdive.tailnet.camera")
  private let session = AVCaptureSession()
  private let context = CIContext()
  private var deliver: (@MainActor @Sendable (Data?) -> Void)?
  private var pending = false
  private var next = 0.0

  func start(_ output: @escaping @MainActor @Sendable (Data?) -> Void) {
    queue.async { [self] in
      let video = AVCaptureVideoDataOutput()
      video.alwaysDiscardsLateVideoFrames = true
      session.sessionPreset = .vga640x480
      guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
        let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input)
      else { Task { @MainActor in output(nil) }; return }
      session.addInput(input)
      guard session.canAddOutput(video) else { Task { @MainActor in output(nil) }; return }
      session.addOutput(video)
      session.automaticallyConfiguresApplicationAudioSession = false
      video.setSampleBufferDelegate(self, queue: queue)
      deliver = output
      session.startRunning()
      if !session.isRunning { Task { @MainActor in output(nil) } }
    }
  }
  func sent() { queue.async { self.pending = false } }
  func stop() {
    queue.async {
      self.deliver = nil
      self.session.stopRunning()
    }
  }
  func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer,
    from connection: AVCaptureConnection) {
    let now = ProcessInfo.processInfo.systemUptime
    guard let deliver, !pending, now >= next,
      let pixel = CMSampleBufferGetImageBuffer(sample) else { return }
    next = now + 0.2
    let image = CIImage(cvPixelBuffer: pixel).oriented(.right)
    guard let cg = context.createCGImage(image, from: image.extent),
      let data = UIImage(cgImage: cg).jpegData(compressionQuality: 0.6),
      data.count <= 360 * 1024 else { return }
    pending = true
    Task { @MainActor in deliver(data) }
  }
}
