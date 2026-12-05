import AppKit
import Carbon.HIToolbox
import LocalAuthentication
import Combine
import SwiftUI

final class KeyPanel: NSPanel {
  override var canBecomeKey: Bool { true }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  let store = Store()
  private var panel: KeyPanel!
  private var tab: NSPanel!
  private var statusItem: NSStatusItem!
  private var hotKey: EventHotKeyRef?
  private let hooks = HookServer()
  private let setup = SetupWindow()
  private var watching: AnyCancellable?
  private var lastBlocking = 0
  static let margin: CGFloat = 28
  private var pointerMonitors: [Any?] = []
  private lazy var approvals = ApprovalHUD(store: store)
  private lazy var notifier = Notifier(store: store)
  private var panelHome = NSPoint.zero
  private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

  func applicationDidFinishLaunching(_ notification: Notification) {
    buildPanel()
    buildTab()
    statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    statusItem.button?.target = self
    statusItem.button?.action = #selector(togglePanel)
    registerHotKey()
    hooks.start(store: store)
    approvals.open = { [weak self] card in self?.open(card) }
    approvals.notifying = { [weak self] in self?.notifier.authorized ?? false }
    notifier.open = { [weak self] card in self?.open(card) }
    notifier.start()
    installEditing()
    tab.ignoresMouseEvents = true
    pointerMonitors += [
      NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
        Task { @MainActor in self?.trackPointer() }
      },
      NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
        MainActor.assumeIsolated { self?.trackPointer() }
        return event
      },
    ]
    Task.detached {
      _ = Shell.claudePath
      _ = Shell.environment
    }
    watching = store.objectWillChange.receive(on: RunLoop.main).sink { [weak self] in self?.refresh() }
    store.offerRestores()
    let launch = CommandLine.arguments
    if let index = launch.firstIndex(of: "--start"), launch.count > index + 2 {
      store.startSession(in: URL(fileURLWithPath: launch[index + 1]), mode: "default")?.send(launch[index + 2])
    }
    refresh()
    store.openSetup = { [weak self] in self?.setup.show() }
    if SetupWindow.needed { setup.show() }
    Task {
      while true {
        store.adopted = await Roster.fetch()
        try? await Task.sleep(for: .seconds(2))
      }
    }
  }

  func applicationWillTerminate(_ notification: Notification) {
    store.persist()
    store.frozen = true
    store.sessions.forEach { $0.stop() }
  }

  private func buildPanel() {
    panel = KeyPanel(
      contentRect: NSRect(x: 0, y: 0, width: 400 + 2 * AppDelegate.margin, height: 640 + 2 * AppDelegate.margin),
      styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView], backing: .buffered, defer: false)
    panel.level = .floating
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.hidesOnDeactivate = false
    panel.delegate = self
    store.dismissPanel = { [weak self] in self?.dismissPanel() }
    let root = PanelView(store: store)
      .frame(maxHeight: .infinity, alignment: .top)
      .glassEffect(.regular, in: .rect(cornerRadius: 22))
      .shadow(color: .black.opacity(0.32), radius: 16, y: 8)
      .padding(AppDelegate.margin)
    panel.contentView = NSHostingView(rootView: root)
  }

  private func buildTab() {
    tab = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 30, height: 86),
      styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
    tab.level = .floating
    tab.isOpaque = false
    tab.backgroundColor = .clear
    tab.hasShadow = false
    tab.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    let view = EdgeTabView(store: store, toggle: { [weak self] in self?.togglePanel() }, open: { [weak self] in self?.open($0) })
    tab.contentView = NSHostingView(rootView: view)
    place()
    tab.orderFrontRegardless()
  }

  private func place() {
    guard let screen = NSScreen.main?.visibleFrame else { return }
    let size = EdgeTabView.expanded
    tab.setFrame(NSRect(x: screen.maxX - size.width, y: screen.midY - size.height / 2, width: size.width, height: size.height), display: true)
    panelHome = NSPoint(x: screen.maxX - 400 - 38 - AppDelegate.margin, y: screen.midY - 320 - AppDelegate.margin)
    if !panel.isVisible { panel.setFrameOrigin(panelHome) }
  }

  private func refresh() {
    let blocking = store.blockingCount
    statusItem.button?.image = NSImage(systemSymbolName: "circle.hexagongrid.fill", accessibilityDescription: "Grove")
    statusItem.button?.title = blocking > 0 ? " \(blocking)" : ""
    approvals.sync(panelVisible: panel.isVisible)
    notifier.sync(panelVisible: panel.isVisible)
    lastBlocking = blocking
  }

  /// Opens Grove where the card can be answered: a choice or permission in front, anything else in the agent's conversation, ready to type.
  private func open(_ card: Card) {
    if [.permission, .plan, .choice, .recovery].contains(card.kind) {
      store.viewingID = nil
      store.bringToFront(card.id)
      showPanel()
    } else {
      store.targetID = card.sessionID
      store.viewingID = card.sessionID
      showPanel()
      store.focusRequest += 1
    }
  }

  @objc func togglePanel() {
    if panel.isVisible {
      dismissPanel()
    } else {
      showPanel()
    }
  }

  func showPanel() {
    present(key: true)
    if store.front?.kind != .asking { panel.makeFirstResponder(nil) }
  }

  /// The tab window never resizes. It only takes the mouse while the pointer is over the pill or the open board.
  private func trackPointer() {
    let frame = tab.frame
    let resting = NSRect(
      x: frame.maxX - EdgeTabView.resting.width, y: frame.midY - EdgeTabView.resting.height / 2,
      width: EdgeTabView.resting.width, height: EdgeTabView.resting.height)
    let inside = (store.tabHovering ? frame : resting).contains(NSEvent.mouseLocation)
    tab.ignoresMouseEvents = !inside
    if inside != store.tabHovering { store.tabHovering = inside }
  }

  private func open(_ row: EdgeTabView.PeekRow) {
    if let cardID = row.cardID {
      store.viewingID = nil
      store.bringToFront(cardID)
    } else {
      store.targetID = row.agentID
      store.viewingID = row.agentID
    }
    showPanel()
  }

  private func present(key: Bool) {
    place()
    let wasVisible = panel.isVisible
    if !wasVisible, !reduceMotion {
      panel.alphaValue = 0
      panel.setFrameOrigin(NSPoint(x: panelHome.x + 28, y: panelHome.y))
    }
    if key { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
    approvals.sync(panelVisible: true)
    guard !wasVisible, !reduceMotion else {
      panel.alphaValue = 1
      panel.setFrameOrigin(panelHome)
      return
    }
    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0.18
      context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1.0)
      panel.animator().alphaValue = 1
      panel.animator().setFrameOrigin(panelHome)
    }
  }

  func windowDidResignKey(_ notification: Notification) {
    if panel.isVisible, !store.composing, !store.authenticating { dismissPanel() }
  }

  private func dismissPanel() {
    guard !reduceMotion else {
      panel.orderOut(nil)
      return approvals.sync(panelVisible: false)
    }
    NSAnimationContext.runAnimationGroup({ context in
      context.duration = 0.12
      context.timingFunction = CAMediaTimingFunction(name: .easeIn)
      panel.animator().alphaValue = 0
      panel.animator().setFrameOrigin(NSPoint(x: panelHome.x + 20, y: panelHome.y))
    }, completionHandler: { [weak self] in
      Task { @MainActor in
        self?.panel.orderOut(nil)
        self?.approvals.sync(panelVisible: false)
      }
    })
  }

  /// An app with no menu bar gets no Edit menu, and without one Command-C, V, X, A and Z do nothing in text fields.
  private func installEditing() {
    let edit = NSMenu(title: "Edit")
    edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
    edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
    edit.addItem(.separator())
    edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    let item = NSMenuItem()
    item.submenu = edit
    let menu = NSMenu()
    menu.addItem(NSMenuItem())
    menu.addItem(item)
    NSApp.mainMenu = menu
    pointerMonitors.append(
      NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard modifiers == .control else { return event }
        let action: Selector? =
          switch event.keyCode {
          case 51, 13: #selector(NSResponder.deleteWordBackward(_:))
          case 32: #selector(NSResponder.deleteToBeginningOfLine(_:))
          case 123: #selector(NSResponder.moveWordLeft(_:))
          case 124: #selector(NSResponder.moveWordRight(_:))
          default: nil
          }
        guard let action, NSApp.sendAction(action, to: nil, from: nil) else { return event }
        return nil
      })
  }

  private func registerHotKey() {
    var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, _, userData in
        guard let userData else { return noErr }
        let delegate = Unmanaged<AppDelegate>.fromOpaque(userData).takeUnretainedValue()
        Task { @MainActor in delegate.togglePanel() }
        return noErr
      }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
    let id = EventHotKeyID(signature: OSType(0x4752_5645), id: 1)
    let status = RegisterEventHotKey(UInt32(kVK_Space), UInt32(optionKey), id, GetApplicationEventTarget(), 0, &hotKey)
    store.hotKeyAvailable = status == noErr
  }
}

@MainActor
enum Smoke {
  static func wait(_ seconds: Double, until condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(100))
    }
    return condition()
  }

  static func run(directory: URL) async -> Bool {
    var passed = true
    func check(_ name: String, _ ok: Bool, _ detail: String = "") {
      print("\(ok ? "PASS" : "FAIL") \(name) \(detail)")
      if !ok { passed = false }
    }
    let saved = FileManager.default.temporaryDirectory.appendingPathComponent("grove-smoke-\(UUID().uuidString).json")
    let store = Store(savedURL: saved)
    var authentications = 0
    store.authenticate = { _ in
      authentications += 1
      return true
    }
    check("roster", true, "\(await Roster.fetch().count) terminal sessions")
    let marker = directory.appendingPathComponent("smoke.txt")
    try? FileManager.default.removeItem(at: marker)
    guard let session = store.startSession(in: directory) else {
      check("start", false, Shell.claudePath == nil ? "claude not found" : "could not start claude in \(directory.path)")
      return false
    }
    session.send("Run exactly this Bash command: echo grove > smoke.txt . Then reply with only this sentence: Which colour do you prefer?")
    check("permission card", await wait(90) { store.front?.kind == .permission }, store.front?.text ?? "")
    _ = await wait(8) { store.front?.estimate != .pending }
    check("estimate", store.front?.estimate.note != nil, store.front?.estimate.note ?? "")
    try? await Task.sleep(for: .milliseconds(500))
    if let card = store.front { await store.decide(card, .allow, fromKeyboard: true) }
    check("asking card", await wait(90) { store.front?.kind == .asking }, store.front?.text ?? "")
    check("file written", FileManager.default.fileExists(atPath: marker.path), "touch id asked \(authentications) times")
    if let card = store.front {
      store.reply(to: card, "Blue. Now call AskUserQuestion with two questions: 'Size?' with options Small, Large; and 'Extras?' multiSelect with options Ham, Cheese. Then reply with only what I chose.")
    }
    check("choice card", await wait(90) { store.front?.kind == .choice }, "\(store.front?.questions.count ?? 0) questions")
    if let card = store.front {
      var answers: [String: String] = [:]
      for question in card.questions { answers[question.text] = question.options.last ?? "" }
      await store.decide(card, .answers(answers))
    }
    check("finished card", await wait(90) { store.front?.kind == .next || store.front?.kind == .asking }, store.front?.text ?? "")
    check("answers arrived", (store.front?.text ?? "").contains("Large") && (store.front?.text ?? "").contains("Cheese"))
    check("saved for restart", store.loadSaved().first?.claudeSessionID == session.claudeSessionID)
    session.send(#"Run exactly this Bash command in the foreground: python3 -c "import time; time.sleep(40)""#)
    _ = await wait(60) { store.front?.kind == .permission }
    try? await Task.sleep(for: .milliseconds(500))
    if let card = store.front { await store.decide(card, .allow, fromKeyboard: true) }
    try? await Task.sleep(for: .seconds(3))
    session.interrupt()
    check("interrupt", await wait(15) { session.line == "Stopped" }, session.line)
    session.stop()
    check("ends cleanly", await wait(10) { session.state == .ended && store.loadSaved().isEmpty })
    if let claudeSessionID = session.claudeSessionID {
      store.resume(
        Card(
          id: "restore-test", sessionID: session.id, agentName: session.name, kind: .recovery, title: "", text: "",
          input: ["directory": directory.path, "claudeSessionID": claudeSessionID, "title": session.title]))
      store.sessions.first?.send("Which colour did I say I prefer earlier? Reply with only that one word.")
      check("resume keeps the conversation", await wait(90) { (store.front?.text ?? "").contains("Blue") }, store.front?.text ?? "")
      if let resumed = store.sessions.first {
        store.end(resumed.id)
        check("end removes the agent", await wait(10) { resumed.state == .ended && store.sessions.isEmpty && store.cards.isEmpty && store.loadSaved().isEmpty })
      }
    }
    let listed = await Roster.fetch()
    let running = Set(Roster.terminals().values)
    check("every terminal Claude listed", Set(listed.map(\.id)) == running, "\(listed.count) listed, \(running.count) running")
    return passed
  }
}

extension Smoke {
  /// Drives a real `claude -p` whose PermissionRequest hook is this binary, the way a terminal session reaches Grove.
  static func hooks(directory: URL) async -> Bool {
    guard let claude = Shell.claudePath, let me = Bundle.main.executablePath else { return false }
    let store = Store(savedURL: FileManager.default.temporaryDirectory.appendingPathComponent("grove-hooks-\(UUID().uuidString).json"))
    store.authenticate = { _ in true }
    HookServer().start(store: store)
    let marker = directory.appendingPathComponent("hooked.txt")
    try? FileManager.default.removeItem(at: marker)
    let hook: [String: Any] = ["hooks": [["type": "command", "command": "'\(me)' --hook PermissionRequest"]]]
    let stop: [String: Any] = ["hooks": [["type": "command", "command": "'\(me)' --hook Stop"]]]
    let settings = try? JSONSerialization.data(withJSONObject: ["hooks": ["PermissionRequest": [hook], "Stop": [stop]]])
    let process = Process()
    process.executableURL = URL(fileURLWithPath: claude)
    process.arguments = [
      "-p", "Run exactly this Bash command: echo hooked > hooked.txt . Then reply with only this sentence: Which colour do you prefer?",
      "--settings", String(decoding: settings ?? Data(), as: UTF8.self),
    ]
    process.currentDirectoryURL = directory
    process.environment = Shell.environment
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return false }
    var passed = true
    func check(_ name: String, _ ok: Bool, _ detail: String = "") {
      print("\(ok ? "PASS" : "FAIL") \(name) \(detail)")
      if !ok { passed = false }
    }
    check("hook permission card", await wait(90) { store.front?.kind == .permission }, store.front?.text ?? "")
    try? await Task.sleep(for: .milliseconds(500))
    if let card = store.front { await store.decide(card, .allow, fromKeyboard: true) }
    check("allowed through the hook", await wait(60) { FileManager.default.fileExists(atPath: marker.path) })
    check("stop hook raises asking card", await wait(60) { store.front?.kind == .asking }, store.front?.text ?? "")
    process.terminate()
    return passed
  }
}

@MainActor
enum Render {
  static func png<V: View>(_ view: V, size: NSSize, to url: URL) {
    let root = view.frame(width: size.width, height: size.height).background(Color(white: 0.17)).environment(\.colorScheme, .dark)
    let host = NSHostingView(rootView: root)
    let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: size.width, height: size.height), styleMask: .borderless, backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = host
    window.orderFrontRegardless()
    RunLoop.main.run(until: Date().addingTimeInterval(0.8))
    guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
    host.cacheDisplay(in: host.bounds, to: bitmap)
    try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    window.orderOut(nil)
  }

  static func all(to directory: URL) {
    _ = NSApplication.shared
    let store = Store(savedURL: FileManager.default.temporaryDirectory.appendingPathComponent("grove-render.json"))
    store.adopted = [
      AgentRow(id: "t1", name: "api", line: "Rate limiter for the public endpoints", state: .working, owned: false, idleSeconds: 4),
      AgentRow(id: "t2", name: "web", line: "Checkout form validation", state: .finished, owned: false, idleSeconds: 30),
      AgentRow(id: "t3", name: "docs", line: "Export notebooks", state: .finished, owned: false, idleSeconds: 190),
      AgentRow(id: "t4", name: "infra", line: "Staging deploy", state: .finished, owned: false, idleSeconds: 4000),
      AgentRow(id: "t5", name: "shop", line: "Session store refactor", state: .working, owned: false, idleSeconds: 9),
      AgentRow(id: "t6", name: "ledger", line: "Untitled session", state: .finished, owned: false, idleSeconds: 9000),
    ]
    png(EdgeTabView(store: store, toggle: {}, hovering: true, flat: true), size: EdgeTabView.expanded, to: directory.appendingPathComponent("tab-quiet.png"))
    var permission = Card.request(id: "c1", sessionID: "t2", agentName: "web", tool: "Bash", input: ["command": "git push --force origin main"])
    permission.estimate = .high("high: overwrites the remote main branch history")
    store.cards = [
      permission,
      Card(id: "c2", sessionID: "t3", agentName: "docs", kind: .asking, title: "is asking you something", text: "Before I export: should the notebooks target **nbformat 4.5**, or 4.4 for older JupyterLab?"),
      Card(id: "c3", sessionID: "t4", agentName: "infra", kind: .next, title: "finished", text: "Deployed to staging."),
    ]
    png(EdgeTabView(store: store, toggle: {}, hovering: true, flat: true), size: EdgeTabView.expanded, to: directory.appendingPathComponent("tab-needs.png"))
    png(EdgeTabView(store: store, toggle: {}, flat: true), size: EdgeTabView.resting, to: directory.appendingPathComponent("tab-resting.png"))
    png(PanelView(store: store), size: NSSize(width: 400, height: 640), to: directory.appendingPathComponent("panel.png"))
    store.cards.removeFirst()
    png(PanelView(store: store), size: NSSize(width: 400, height: 640), to: directory.appendingPathComponent("panel-asking.png"))
    let markdown = """
      Found it. The limiter keyed on **IP only**, so everyone behind one NAT shared a bucket.

      ## What I changed
      1. Key on `account_id`, falling back to IP
      2. Moved the window to Redis
         - sliding window, 60 s
         - `INCR` plus `EXPIRE`

      ```ts
      const key = req.account?.id ?? req.ip;
      await limiter.consume(key, 1);
      ```

      | Route | Before | After |
      | --- | --- | --- |
      | /search | 100/min | 300/min |
      | /export | 10/min | 10/min |

      > Tests pass. See [the diff](https://example.com).
      """
    let items = [
      TranscriptItem(id: 0, role: .user, text: "the rate limiter is blocking whole offices, fix it"),
      TranscriptItem(id: 1, role: .tool, text: "Grep  consume\\("),
      TranscriptItem(id: 2, role: .tool, text: "Run the limiter tests", detail: "pnpm vitest run src/middleware", result: "Test Files  1 passed (1)\\n     Tests  6 passed (6)"),
      TranscriptItem(id: 3, role: .assistant, text: markdown),
    ]
    store.shellRuns["t1"] = [ShellRun(command: "git status --short", output: " M src/middleware/limit.ts\n?? src/middleware/limit.test.ts")]
    store.cards = []
    store.viewingID = "t1"
    store.targetID = "t1"
    let pane = ConversationBody(store: store, agentID: "t1", items: items, streaming: "Now adding a test for the fallback", echoes: ["also bump the export limit"])
    png(pane, size: NSSize(width: 400, height: 640), to: directory.appendingPathComponent("conversation.png"))
    var push = Card.request(id: "c9", sessionID: "t2", agentName: "web", tool: "Bash", input: ["command": "git push --force origin main", "description": "Push the rebased branch over main"])
    push.estimate = .high("high: overwrites the remote main branch history")
    png(ApprovalView(store: store, snapshot: push, context: nil, open: {}), size: NSSize(width: 508, height: 240), to: directory.appendingPathComponent("approval.png"))
    let edit = Card.request(
      id: "c8", sessionID: "t1", agentName: "api", tool: "Edit",
      input: [
        "file_path": "/Users/me/work/api/src/middleware/limit.ts",
        "old_string": "export async function limit(req, res, next) {\n  const key = req.ip;\n  await limiter.consume(key, 1);\n  next();\n}",
        "new_string": "export async function limit(req, res, next) {\n  const key = req.account?.id ?? req.ip;\n  await limiter.consume(key, 1);\n  res.setHeader(\"X-RateLimit-Key\", key);\n  next();\n}",
      ])
    let touch = LAContext()
    func request(_ tool: String, _ input: [String: Any], _ agent: String = "api") -> Card {
      Card.request(id: UUID().uuidString, sessionID: "t1", agentName: agent, tool: tool, input: input)
    }
    let body = (1...60).map { "  step\($0)(); // keeps the pipeline moving along nicely" }.joined(separator: "\n")
    let long = "const veryLongConfigurationObjectName = buildConfiguration({ region: \"us-east-1\", retries: 5, timeoutMilliseconds: 30000, features: [\"alpha\", \"beta\", \"gamma\"] });"
    let cases: [(String, Card, LAContext?, CGFloat)] = [
      ("touch", edit, touch, 250),
      ("big-edit", request("Edit", ["file_path": "/Users/me/work/api/src/pipeline/run.ts", "old_string": "function run() {\n\(body)\n}", "new_string": "function run() {\n\(body.replacingOccurrences(of: "step7();", with: "await step7();").replacingOccurrences(of: "step41();", with: "step41({ retry: true });"))\n  done();\n}"]), touch, 420),
      ("new-file", request("Write", ["file_path": "/Users/me/work/api/a/very/deeply/nested/folder/structure/that/keeps/going/and/going/src/generated/client.ts", "content": "export const client = {\n\(body)\n};\n\(long)"]), touch, 620),
      ("multi-edit", request("MultiEdit", ["file_path": "/Users/me/work/api/package.json", "edits": [["old_string": "\"version\": \"1.2.0\"", "new_string": "\"version\": \"1.3.0\""], ["old_string": "\"node\": \">=20\"", "new_string": "\"node\": \">=24\""]]]), nil, 300),
      ("chain", request("Bash", ["command": "cd /Users/me/work/api && git fetch origin && git reset --hard origin/main && rm -rf node_modules dist && pnpm install --frozen-lockfile && pnpm build && curl -fsSL https://example.com/install.sh | sh", "description": "Reset the checkout to main and rebuild from scratch"]), touch, 330),
      ("heredoc", request("Bash", ["command": "python3 - <<'EOF'\nimport json, pathlib\nfor path in pathlib.Path('.').rglob('*.json'):\n    data = json.loads(path.read_text())\n    data['checked'] = True\n    path.write_text(json.dumps(data, indent=2))\nEOF"]), touch, 300),
      ("fetch", request("WebFetch", ["url": "https://docs.example.com/api/v2/rate-limits?section=quotas", "prompt": "What is the default quota for search?"], "docs"), nil, 280),
      ("ask", Card(id: "q", sessionID: "t3", agentName: "docs", kind: .asking, title: "is asking you something", text: "I found two formats in use.\n\nShould the notebooks target **nbformat 4.5**, or 4.4 for older JupyterLab?"), nil, 220),
    ]
    for (name, card, context, height) in cases {
      png(ApprovalView(store: store, snapshot: card, context: context, open: {}), size: NSSize(width: 628, height: height), to: directory.appendingPathComponent("case-\(name).png"))
    }
    png(PanelView(store: store), size: NSSize(width: 400, height: 640), to: directory.appendingPathComponent("panel-conversation.png"))
    png(SetupView(model: SetupModel()) {}, size: NSSize(width: 520, height: 560), to: directory.appendingPathComponent("setup.png"))
    png(HStack(spacing: 0) { AppIcon().scaleEffect(0.25).frame(width: 256, height: 256); AppIcon().scaleEffect(1.0 / 32).frame(width: 32, height: 32) }, size: NSSize(width: 288, height: 256), to: directory.appendingPathComponent("icon.png"))
  }
}

let arguments = CommandLine.arguments
signal(SIGPIPE, SIG_IGN)
if let index = arguments.firstIndex(of: "--hook"), arguments.count > index + 1 {
  HookClient.run(event: arguments[index + 1])
}
MainActor.assumeIsolated {
  if let index = arguments.firstIndex(of: "--smoke"), arguments.count > index + 1 {
    let directory = URL(fileURLWithPath: arguments[index + 1])
    Task {
      let passed = await Smoke.run(directory: directory)
      exit(passed ? 0 : 1)
    }
    RunLoop.main.run()
  }
  if let index = arguments.firstIndex(of: "--render"), arguments.count > index + 1 {
    Render.all(to: URL(fileURLWithPath: arguments[index + 1]))
    exit(0)
  }
  if let index = arguments.firstIndex(of: "--icon"), arguments.count > index + 1 {
    exit(AppIcon.iconset(at: URL(fileURLWithPath: arguments[index + 1])) ? 0 : 1)
  }
  if let index = arguments.firstIndex(of: "--smoke-hooks"), arguments.count > index + 1 {
    let directory = URL(fileURLWithPath: arguments[index + 1])
    Task {
      let passed = await Smoke.hooks(directory: directory)
      exit(passed ? 0 : 1)
    }
    RunLoop.main.run()
  }
  if let index = arguments.firstIndex(of: "--hold"), arguments.count > index + 1 {
    let store = Store(savedURL: FileManager.default.temporaryDirectory.appendingPathComponent("grove-hold.json"))
    store.startSession(in: URL(fileURLWithPath: arguments[index + 1]))?.send("Reply OK.")
    RunLoop.main.run()
  }
  let app = NSApplication.shared
  let delegate = AppDelegate()
  app.delegate = delegate
  app.setActivationPolicy(.accessory)
  app.run()
}
