import Foundation
import FoundationModels

enum Shell {
  static let claudePath: String? = resolve("claude")

  static let environment: [String: String] = {
    var environment = ProcessInfo.processInfo.environment
    if let path = loginShell("echo $PATH") { environment["PATH"] = path }
    for key in ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_PROFILE"] { environment.removeValue(forKey: key) }
    return environment
  }()

  static func resolve(_ tool: String) -> String? {
    loginShell("command -v \(tool)").flatMap { $0.hasPrefix("/") ? $0 : nil }
  }

  private static func loginShell(_ command: String) -> String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/zsh")
    process.arguments = ["-lic", command]
    let out = Pipe()
    process.standardOutput = out
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return nil }
    let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    process.waitUntilExit()
    return text.split(separator: "\n").last.map(String.init)
  }

  static func capture(_ command: String, directory: URL) -> (output: String, failed: Bool) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/zsh")
    process.arguments = ["-lc", command]
    process.currentDirectoryURL = directory
    process.environment = environment
    let out = Pipe()
    process.standardOutput = out
    process.standardError = out
    process.standardInput = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return ("Could not start the shell.", true) }
    let timeout = DispatchWorkItem { process.terminate() }
    DispatchQueue.global().asyncAfter(deadline: .now() + 120, execute: timeout)
    let data = out.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    timeout.cancel()
    let text = String(decoding: data.suffix(20_000), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    return (text.isEmpty ? "(no output)" : text, process.terminationStatus != 0)
  }

  /// Runs a command in a new Terminal window by opening a throwaway `.command` file.
  static func runInTerminal(_ command: String, directory: URL) {
    let script = FileManager.default.temporaryDirectory.appendingPathComponent("grove-\(UUID().uuidString.prefix(8)).command")
    let quoted = directory.path.replacingOccurrences(of: "'", with: "'\\''")
    let body = "#!/bin/zsh -l\ncd '\(quoted)'\n\(command)\n"
    guard (try? body.write(to: script, atomically: true, encoding: .utf8)) != nil else { return }
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = [script.path]
    try? open.run()
  }
}

@MainActor
final class OwnedSession: ObservableObject, Identifiable {
  let id = UUID().uuidString
  let directory: URL
  @Published var state: AgentState = .finished { didSet { store?.objectWillChange.send() } }
  @Published var line = "Ready for a first message" { didSet { store?.objectWillChange.send() } }
  @Published var claudeSessionID: String?
  @Published var items: [TranscriptItem] = []
  @Published var streaming = ""
  private var steps: [String: Int] = [:]
  var title = ""
  var unexpectedEnd = false

  private let process = Process()
  private let stdin = Pipe()
  private weak var store: Store?
  private var buffer = Data()
  private var lastText = ""
  private var stopping = false
  private var interrupting = false
  private var errorTail = ""

  var name: String { directory.lastPathComponent }
  var row: AgentRow { AgentRow(id: id, name: name, line: line, state: state, owned: true, claudeSession: claudeSessionID) }

  init?(directory: URL, mode: String, resume: String?, store: Store) {
    guard let claude = Shell.claudePath else { return nil }
    self.directory = directory
    self.store = store
    self.claudeSessionID = resume
    process.executableURL = URL(fileURLWithPath: claude)
    // "stdio" routes permission prompts to this pipe; it is not in --help, so re-test on each Claude Code version.
    var arguments = [
      "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
      "--permission-prompt-tool", "stdio", "--permission-mode", mode,
    ]
    if let resume { arguments += ["--resume", resume] }
    process.arguments = arguments
    process.currentDirectoryURL = directory
    process.environment = Shell.environment.merging(["GROVE_TAB_OWNED": "1"]) { _, new in new }
    let stdout = Pipe()
    process.standardInput = stdin
    process.standardOutput = stdout
    let stderr = Pipe()
    process.standardError = stderr
    stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
      let text = String(data: handle.availableData, encoding: .utf8) ?? ""
      guard !text.isEmpty else { return }
      Task { @MainActor in self?.keepError(text) }
    }
    stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
      let chunk = handle.availableData
      guard !chunk.isEmpty else { return }
      Task { @MainActor in self?.consume(chunk) }
    }
    process.terminationHandler = { [weak self] _ in
      Task { @MainActor in self?.ended() }
    }
    guard (try? process.run()) != nil else { return nil }
    if let resume {
      line = "Resumed. Send a message to continue"
      items = Transcript.path(session: resume).map { Transcript.items(lines: Transcript.tail($0)) } ?? []
    }
  }

  func send(_ text: String) {
    if title.isEmpty { title = text }
    store?.clearStops(for: id)
    write(Stream.userMessage(text))
    append(.user, text)
    state = .working
    line = text
  }

  func answer(_ card: Card, _ decision: Decision) {
    let body: [String: Any]
    switch decision {
    case .allow:
      body = ["behavior": "allow", "updatedInput": card.input]
    case .answers(let answers):
      var input = card.input
      input["answers"] = answers
      body = ["behavior": "allow", "updatedInput": input]
    case .deny(let message):
      body = ["behavior": "deny", "message": message ?? "Denied in Grove."]
    }
    write(Stream.response(to: card.id, body))
    state = .working
  }

  private func keepError(_ text: String) {
    errorTail = String((errorTail + text).suffix(600))
  }

  func interrupt() {
    interrupting = true
    write(Stream.interrupt)
  }

  func stop() {
    stopping = true
    try? stdin.fileHandleForWriting.close()
    if process.isRunning { process.terminate() }
  }

  private func write(_ object: [String: Any]) {
    guard process.isRunning, var data = try? JSONSerialization.data(withJSONObject: object) else { return }
    data.append(0x0A)
    try? stdin.fileHandleForWriting.write(contentsOf: data)
  }

  private func consume(_ chunk: Data) {
    buffer.append(chunk)
    while let newline = buffer.firstIndex(of: 0x0A) {
      let lineData = buffer.subdata(in: buffer.startIndex..<newline)
      buffer.removeSubrange(buffer.startIndex...newline)
      Stream.parse(lineData).forEach(handle)
    }
  }

  func handle(_ event: StreamEvent) {
    switch event {
    case .started(let sessionID, _):
      claudeSessionID = sessionID
      store?.persist()
    case .request(let requestID, let tool, let inputData):
      let input = (try? JSONSerialization.jsonObject(with: inputData) as? [String: Any]) ?? [:]
      state = .waiting
      store?.add(Card.request(id: requestID, sessionID: id, agentName: name, tool: tool, input: input))
    case .delta(let text):
      streaming += text
      state = .working
    case .text(let text):
      lastText = text
      streaming = ""
      append(.assistant, text)
      state = .working
      line = firstLine(text)
    case .tool(let toolID, let name, let summary, let detail):
      if ["AskUserQuestion", "ExitPlanMode"].contains(name) { return }
      steps[toolID] = items.count
      append(.tool, summary, detail: detail)
      state = .working
      line = firstLine(summary)
    case .toolResult(let toolID, let text):
      if let index = steps[toolID], items.indices.contains(index) { items[index].result = text }
    case .result(let text, let failed):
      streaming = ""
      state = .finished
      if failed, interrupting {
        interrupting = false
        line = "Stopped"
        return
      }
      if failed {
        line = "Stopped on an error"
        state = .waiting
        let detail = text.isEmpty ? "The turn ended with an error. Reply to try again." : text
        store?.add(Card(id: "stop-\(UUID().uuidString)", sessionID: id, agentName: name, kind: .asking, title: "stopped on an error", text: detail))
        return
      }
      let final = text.isEmpty ? lastText : text
      line = firstLine(final)
      Task { await self.raiseStop(final) }
    }
  }

  private func append(_ role: TranscriptItem.Role, _ text: String, detail: String = "") {
    items.append(TranscriptItem(id: (items.last?.id ?? -1) + 1, role: role, text: text, detail: detail))
  }

  private func raiseStop(_ text: String) async {
    guard let store else { return }
    let blocking = await store.raiseStop(sessionID: id, name: name, text: text) { self.state == .finished }
    if blocking { state = .waiting }
  }

  private func ended() {
    state = .ended
    store?.drop(sessionID: id)
    guard !stopping else {
      line = "Ended"
      store?.persist()
      return
    }
    unexpectedEnd = true
    line = "Stopped unexpectedly"
    if claudeSessionID == nil {
      let detail = errorTail.trimmingCharacters(in: .whitespacesAndNewlines)
      store?.add(
        Card(
          id: "restore-\(id)", sessionID: id, agentName: name, kind: .recovery, title: "could not start",
          text: detail.isEmpty ? "Claude Code exited before the session began." : detail))
    }
    if let claudeSessionID {
      store?.add(
        Card(
          id: "restore-\(id)", sessionID: id, agentName: name, kind: .recovery, title: "stopped unexpectedly",
          text: "Its conversation is saved.",
          input: ["directory": directory.path, "claudeSessionID": claudeSessionID, "title": title]))
    }
    store?.persist()
  }

  private func firstLine(_ text: String) -> String {
    text.split(separator: "\n").first.map(String.init) ?? text
  }
}

enum Estimator {
  static var available: Bool {
    if case .available = SystemLanguageModel.default.availability { return true }
    return false
  }

  static func estimate(_ command: String) async -> Estimate {
    guard available else { return .high("No on-device estimate available.") }
    let session = LanguageModelSession(
      instructions:
        "You label shell commands for a developer deciding whether to approve them. Reply with one line: a risk word (low, medium, high), a colon, then at most 12 words on what the command changes."
    )
    guard let reply = try? await session.respond(to: command).content else {
      return .high("The on-device estimate failed.")
    }
    return Estimate.from(model: reply)
  }

  static func stopKind(_ text: String) async -> StopKind {
    guard available else { return .done }
    let session = LanguageModelSession(
      instructions:
        "You read the last message a coding agent wrote before stopping. Reply with exactly one word. ACTION if the developer must do something on their computer before the agent can continue, such as signing in or setting a secret. ANSWER if it asked the developer a question. OFFER if it finished and proposes a next step. DONE if nothing is needed."
    )
    guard let reply = try? await session.respond(to: String(text.suffix(1200))).content else { return .done }
    return StopRule.kind(fromModel: reply)
  }
}

/// Every interactive Claude Code in a terminal, from Claude Code's own registry in ~/.claude/sessions.
enum Roster {
  struct Record: Decodable {
    let pid: Int32
    let sessionId: String?
    let cwd: String
    let kind: String?
    let status: String?
    let startedAt: Double?
    let updatedAt: Double?
    let statusUpdatedAt: Double?
  }

  static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/sessions")

  static func fetch() async -> [AgentRow] {
    await Task.detached { rows(records: records(in: folder), terminals: terminals(), now: Date()) }.value
  }

  static func records(in folder: URL) -> [Record] {
    let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    return files.filter { $0.pathExtension == "json" }.compactMap { try? JSONDecoder().decode(Record.self, from: Data(contentsOf: $0)) }
  }

  /// Claude processes that own a terminal, by pid. A record whose pid is not here has exited or was reused.
  static func terminals() -> [Int32: String] {
    let ps = Process()
    ps.executableURL = URL(fileURLWithPath: "/bin/ps")
    ps.arguments = ["-axo", "pid=,tty=,comm="]
    let out = Pipe()
    ps.standardOutput = out
    guard (try? ps.run()) != nil else { return [:] }
    let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    ps.waitUntilExit()
    var result: [Int32: String] = [:]
    for line in text.split(separator: "\n") {
      let parts = line.split(separator: " ", omittingEmptySubsequences: true)
      guard parts.count >= 3, let pid = Int32(parts[0]), parts[1] != "??",
        parts[2...].joined(separator: " ").hasSuffix("claude")
      else { continue }
      result[pid] = String(parts[1])
    }
    return result
  }

  static func rows(records: [Record], terminals: [Int32: String], now: Date) -> [AgentRow] {
    records
      .filter { ($0.kind ?? "interactive") == "interactive" && terminals[$0.pid] != nil }
      .sorted { ($0.startedAt ?? 0) < ($1.startedAt ?? 0) }
      .map { record in
        let busy = record.status == "busy"
        let changed = (record.statusUpdatedAt ?? record.updatedAt).map { max(0, Int(now.timeIntervalSince1970 - $0 / 1000)) }
        let session = record.sessionId
        return AgentRow(
          id: terminals[record.pid] ?? "", name: URL(fileURLWithPath: record.cwd).lastPathComponent,
          line: session.flatMap(Transcript.title) ?? "Untitled session", state: busy ? .working : .finished, owned: false,
          claudeSession: session, idleSeconds: changed, activity: busy ? session.flatMap(Transcript.activity) : nil,
          pid: record.pid)
      }
  }
}
