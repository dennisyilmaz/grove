import AppKit
import Foundation

enum Terminals {
  private static func quoted(_ text: String) -> String {
    "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
  }

  private static func run(_ tty: String, _ body: String) -> Bool {
    let source = """
      tell application "Ghostty"
        set target to first terminal whose tty is \(quoted("/dev/" + tty))
        \(body)
      end tell
      """
    var error: NSDictionary?
    NSAppleScript(source: source)?.executeAndReturnError(&error)
    return error == nil
  }

  @MainActor static func type(_ tty: String, _ text: String) -> Bool {
    run(tty, "input text \(quoted(text)) to target\n  send key \"enter\" to target")
  }

  @MainActor static func focus(_ tty: String) -> Bool {
    run(tty, "focus target")
  }
}

final class TitleCache: @unchecked Sendable {
  private var entries: [String: (size: Int, title: String?)] = [:]
  private let lock = NSLock()

  /// A title is only re-read while the head it comes from can still change.
  func get(_ path: String, size: Int) -> String?? {
    lock.withLock {
      guard let entry = entries[path], entry.size == size || entry.size >= 1 << 20 else { return nil }
      return .some(entry.title)
    }
  }

  func set(_ path: String, size: Int, title: String?) {
    lock.withLock { entries[path] = (size, title) }
  }
}

struct TranscriptItem: Identifiable, Equatable {
  enum Role { case user, assistant, tool }
  let id: Int
  let role: Role
  let text: String
  var detail = ""
  var result: String?
}

enum Transcript {
  static func path(session: String) -> String? {
    let projects = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
    let folders = (try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
    return folders.map { $0.appendingPathComponent("\(session).jsonl").path }.first { FileManager.default.fileExists(atPath: $0) }
  }

  static func tail(_ path: String) -> [Substring] {
    guard let handle = FileHandle(forReadingAtPath: path) else { return [] }
    defer { try? handle.close() }
    let size = (try? handle.seekToEnd()) ?? 0
    try? handle.seek(toOffset: size > 400_000 ? size - 400_000 : 0)
    let text = String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
    return Array(text.split(separator: "\n").dropFirst(size > 400_000 ? 1 : 0))
  }

  static func step(_ name: String, _ input: [String: Any]) -> String {
    if let description = input["description"] as? String, !description.isEmpty { return description }
    let summary = Stream.summary(of: input)
    return summary.isEmpty ? name : "\(name)  \(summary)"
  }

  /// What the session is doing now: its latest step, or the first line of what it last said.
  private static let titles = TitleCache()

  /// The title Claude Code gives a conversation, read from the head of its transcript.
  static func title(session: String) -> String? {
    guard let path = path(session: session) else { return nil }
    let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
    if let cached = titles.get(path, size: size) { return cached }
    guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? handle.close() }
    let head = String(decoding: (try? handle.read(upToCount: 1 << 20)) ?? Data(), as: UTF8.self)
    var title: String?
    for line in head.split(separator: "\n") where line.count < 4096 && line.contains(#""type":"ai-title""#) {
      if let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
        let value = object["aiTitle"] as? String, !value.isEmpty
      {
        title = value
      }
    }
    titles.set(path, size: size, title: title)
    return title
  }

  static func activity(session: String) -> String? {
    guard let path = path(session: session), let last = items(lines: tail(path).suffix(40)).last, last.role != .user else { return nil }
    return last.text.split(separator: "\n").first.map(String.init)
  }

  static func items(lines: [Substring], limit: Int = 80) -> [TranscriptItem] {
    var items: [TranscriptItem] = []
    var steps: [String: Int] = [:]
    for line in lines {
      guard let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
        message["isSidechain"] as? Bool != true, message["isMeta"] as? Bool != true,
        let type = message["type"] as? String, type == "user" || type == "assistant"
      else { continue }
      let content = (message["message"] as? [String: Any])?["content"]
      if type == "user" {
        let blocks = content as? [[String: Any]] ?? []
        for block in blocks where block["type"] as? String == "tool_result" {
          guard let id = block["tool_use_id"] as? String, let index = steps[id] else { continue }
          let parts = block["content"] as? [[String: Any]] ?? []
          let text = block["content"] as? String ?? parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
          items[index].result = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(6000))
        }
        let text = (content as? String ?? blocks.compactMap { $0["text"] as? String }.joined(separator: "\n"))
          .trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty, !text.hasPrefix("<") { items.append(TranscriptItem(id: items.count, role: .user, text: text)) }
        continue
      }
      for block in content as? [[String: Any]] ?? [] {
        if let text = block["text"] as? String, !text.isEmpty {
          items.append(TranscriptItem(id: items.count, role: .assistant, text: text))
        } else if block["type"] as? String == "tool_use", let name = block["name"] as? String {
          let input = block["input"] as? [String: Any] ?? [:]
          if let id = block["id"] as? String { steps[id] = items.count }
          items.append(TranscriptItem(id: items.count, role: .tool, text: step(name, input), detail: Card.body(tool: name, input: input)))
        }
      }
    }
    return items.suffix(limit).enumerated().map { offset, item in
      TranscriptItem(id: offset, role: item.role, text: item.text, detail: item.detail, result: item.result)
    }
  }

  static func lastAssistantText(_ path: String) -> String? {
    guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? handle.close() }
    let size = (try? handle.seekToEnd()) ?? 0
    try? handle.seek(toOffset: size > 400_000 ? size - 400_000 : 0)
    let tail = String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
    for line in tail.split(separator: "\n").reversed() {
      guard let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
        message["type"] as? String == "assistant", message["isSidechain"] as? Bool != true,
        let content = (message["message"] as? [String: Any])?["content"] as? [[String: Any]]
      else { continue }
      let text = content.compactMap { $0["text"] as? String }.joined(separator: "\n")
      if !text.isEmpty { return text }
    }
    return nil
  }
}

/// Follows a terminal session's transcript file, so what the agent writes shows the moment it is written.
@MainActor
final class TranscriptWatcher: ObservableObject {
  @Published var items: [TranscriptItem] = []
  @Published var loaded = false
  private var source: DispatchSourceFileSystemObject?
  private var path: String?

  func watch(session: String?) {
    source?.cancel()
    source = nil
    path = session.flatMap(Transcript.path)
    guard let path else {
      loaded = true
      return
    }
    reload()
    let descriptor = open(path, O_EVTONLY)
    guard descriptor >= 0 else { return }
    let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .extend], queue: .main)
    source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.reload() } }
    source.setCancelHandler { close(descriptor) }
    source.resume()
    self.source = source
  }

  func stop() {
    source?.cancel()
    source = nil
  }

  private func reload() {
    guard let path else { return }
    Task {
      let fresh = await Task.detached { Transcript.items(lines: Transcript.tail(path)) }.value
      if fresh != items { items = fresh }
      loaded = true
    }
  }
}

enum HookReply {
  static func line(_ decision: Decision) -> String {
    var body: [String: Any]
    switch decision {
    case .allow, .answers: body = ["behavior": "allow"]
    case .deny(let message): body = ["behavior": "deny", "message": message ?? "Denied in Grove."]
    }
    let output: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": body]]
    let data = (try? JSONSerialization.data(withJSONObject: output)) ?? Data()
    return String(decoding: data, as: UTF8.self)
  }
}

enum HookSocket {
  static let path =
    ProcessInfo.processInfo.environment["GROVE_TAB_SOCKET"]
    ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".grove/tab.sock").path

  static func open() -> Int32 {
    socket(AF_UNIX, SOCK_STREAM, 0)
  }

  static func address() -> sockaddr_un {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
      _ = path.withCString { strncpy(buffer.baseAddress!.assumingMemoryBound(to: CChar.self), $0, capacity - 1) }
    }
    return address
  }

  static func readLine(_ descriptor: Int32) -> Data? {
    var data = Data()
    var chunk = [UInt8](repeating: 0, count: 65_536)
    while true {
      let count = read(descriptor, &chunk, chunk.count)
      if count <= 0 { return data.isEmpty ? nil : data }
      data.append(contentsOf: chunk[0..<count])
      if let newline = data.firstIndex(of: 0x0A) { return data.prefix(upTo: newline) }
    }
  }
}

/// Listens for Claude Code hooks from sessions in the user's own terminals. Requests only come in;
/// a decision is only ever written back on the connection that asked, after the user acts in Grove.
final class HookServer {
  func start(store: Store) {
    let listener = HookSocket.open()
    guard listener >= 0 else { return }
    try? FileManager.default.createDirectory(atPath: (HookSocket.path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    unlink(HookSocket.path)
    var address = HookSocket.address()
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard bound == 0, listen(listener, 32) == 0 else { return }
    chmod(HookSocket.path, 0o600)
    Thread.detachNewThread {
      while true {
        let client = accept(listener, nil, nil)
        if client < 0 { continue }
        Thread.detachNewThread { HookServer.serve(client, store: store) }
      }
    }
  }

  private static func serve(_ client: Int32, store: Store) {
    defer { close(client) }
    guard let line = HookSocket.readLine(client),
      let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
      let event = message["event"] as? String
    else { return }
    let payload = message["payload"] as? [String: Any] ?? [:]
    let tty = message["tty"] as? String ?? ""
    let respond: (String) -> Void = { reply in
      let bytes = Array((reply + "\n").utf8)
      _ = write(client, bytes, bytes.count)
      shutdown(client, SHUT_WR)
    }
    let cardID = DispatchQueue.main.sync {
      MainActor.assumeIsolated { store.hook(event: event, tty: tty, payload: payload, respond: respond) }
    }
    var scratch = [UInt8](repeating: 0, count: 256)
    while read(client, &scratch, scratch.count) > 0 {}
    guard let cardID else { return }
    DispatchQueue.main.async { MainActor.assumeIsolated { store.hookClosed(cardID) } }
  }
}

enum HookClient {
  /// Fails open: with Grove not running this prints nothing and exits 0, so the terminal asks as usual.
  static func run(event: String) -> Never {
    let input = FileHandle.standardInput.readDataToEndOfFile()
    guard ProcessInfo.processInfo.environment["GROVE_TAB_OWNED"] == nil,
      let payload = try? JSONSerialization.jsonObject(with: input)
    else { exit(0) }
    let descriptor = HookSocket.open()
    var address = HookSocket.address()
    let connected = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard connected == 0 else { exit(0) }
    let message: [String: Any] = ["event": event, "tty": terminal(), "payload": payload]
    guard var data = try? JSONSerialization.data(withJSONObject: message) else { exit(0) }
    data.append(0x0A)
    data.withUnsafeBytes { _ = write(descriptor, $0.baseAddress, data.count) }
    if let reply = HookSocket.readLine(descriptor), !reply.isEmpty {
      FileHandle.standardOutput.write(reply)
    }
    exit(0)
  }

  private static func terminal() -> String {
    var pid = getppid()
    for _ in 0..<6 {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/bin/ps")
      process.arguments = ["-o", "tty=,ppid=", "-p", "\(pid)"]
      let out = Pipe()
      process.standardOutput = out
      guard (try? process.run()) != nil else { return "" }
      let fields = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: " ")
      guard fields.count == 2, let parent = Int32(fields[1]) else { return "" }
      if fields[0].hasPrefix("ttys") { return String(fields[0]) }
      pid = parent
    }
    return ""
  }
}
