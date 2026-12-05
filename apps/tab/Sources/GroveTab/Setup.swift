import AppKit
import ServiceManagement
import SwiftUI
import UserNotifications

/// Grove's entries in Claude Code's settings: the three hooks that let terminal sessions reach the tab.
enum HookSettings {
  static let events = ["PermissionRequest", "Stop", "UserPromptSubmit"]
  static let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")

  enum Failure: LocalizedError {
    case unreadable

    var errorDescription: String? { "~/.claude/settings.json is not valid JSON, so Grove left it alone. Fix it and try again." }
  }

  static func command(_ binary: String, _ event: String) -> String { "'\(binary)' --hook \(event)" }

  private static func ours(_ entry: Any) -> [String] {
    ((entry as? [String: Any])?["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String }.filter {
      $0.contains("Grove' --hook ")
    }
  }

  /// The Grove binary the hooks point at, if they are installed.
  static func installed(in file: URL = file) -> String? {
    guard let data = try? Data(contentsOf: file), let settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let hooks = settings["hooks"] as? [String: Any]
    else { return nil }
    let command = (hooks["PermissionRequest"] as? [Any] ?? []).flatMap(ours).first
    return command.flatMap { $0.split(separator: "'").first.map(String.init) }
  }

  /// Points the hooks at `binary`, or removes them when it is nil. Other hooks are kept, and the old file is backed up first.
  static func write(_ binary: String?, to file: URL = file) throws {
    var settings: [String: Any] = [:]
    if let data = try? Data(contentsOf: file) {
      guard let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.unreadable }
      settings = parsed
      let backup = file.appendingPathExtension("grove-backup")
      try? FileManager.default.removeItem(at: backup)
      try FileManager.default.copyItem(at: file, to: backup)
    }
    var hooks = settings["hooks"] as? [String: Any] ?? [:]
    for event in events {
      var kept = (hooks[event] as? [Any] ?? []).filter { ours($0).isEmpty }
      if let binary {
        var hook: [String: Any] = ["type": "command", "command": command(binary, event)]
        if event == "PermissionRequest" { hook["timeout"] = 3600 }
        kept.append(["hooks": [hook]])
      }
      hooks[event] = kept.isEmpty ? nil : kept
    }
    settings["hooks"] = hooks.isEmpty ? nil : hooks
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    try (data + Data("\n".utf8)).write(to: file, options: .atomic)
  }
}

enum Install {
  static var binary: String { Bundle.main.executablePath ?? "" }

  /// Run from a disk image or Downloads, macOS gives the app a temporary path that is gone after it quits.
  static var settled: Bool {
    let path = Bundle.main.bundlePath
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return !path.contains("/AppTranslocation/") && (path.hasPrefix("/Applications/") || path.hasPrefix(home + "/Applications/"))
  }

  static func moveToApplications() throws -> URL {
    let source = Bundle.main.bundleURL
    var lastError: Error?
    for folder in ["/Applications", FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path] {
      let destination = URL(fileURLWithPath: folder).appendingPathComponent("Grove.app")
      do {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.trashItem(at: destination, resultingItemURL: nil) }
        try FileManager.default.copyItem(at: source, to: destination)
        return destination
      } catch {
        lastError = error
      }
    }
    throw lastError ?? CocoaError(.fileWriteUnknown)
  }

  /// Opens the copy once this process has gone, so the two never hold the hook socket at once.
  static func relaunch(_ app: URL) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.1; done; open \"$0\"", app.path]
    try? process.run()
    NSApp.terminate(nil)
  }
}

@MainActor
final class SetupModel: ObservableObject {
  @Published var settled = Install.settled
  @Published var claude = Shell.claudePath
  @Published var hooks = HookSettings.installed()
  @Published var opensAtLogin = SetupModel.loginItemEnabled
  @Published var problem: String?
  @Published var checking = false
  @Published var notifications: UNAuthorizationStatus?

  init() {
    guard Bundle.main.bundleIdentifier != nil else { return }
    Task { notifications = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus }
  }

  func allowNotifications() {
    Task {
      if notifications == .denied {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
        return
      }
      _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
      notifications = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }
  }

  var connected: Bool { hooks == Install.binary }
  var stale: Bool { hooks != nil && !connected }

  func move() {
    do {
      Install.relaunch(try Install.moveToApplications())
    } catch {
      problem = "Could not copy Grove to Applications: \(error.localizedDescription) Drag it there from the disk image instead."
    }
  }

  func connect(_ on: Bool) {
    do {
      try HookSettings.write(on ? Install.binary : nil)
      hooks = HookSettings.installed()
      problem = nil
    } catch {
      problem = error.localizedDescription
    }
  }

  func findClaude() {
    checking = true
    Task.detached {
      let path = Shell.resolve("claude")
      await MainActor.run {
        self.claude = path
        self.checking = false
      }
    }
  }

  /// Login items belong to an app bundle; a bare binary run from the build folder has none.
  static var loginItemEnabled: Bool { Bundle.main.bundleIdentifier != nil && SMAppService.mainApp.status == .enabled }

  func setOpensAtLogin(_ on: Bool) {
    do {
      if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
      problem = nil
    } catch {
      problem = "Could not change the login item: \(error.localizedDescription)"
    }
    opensAtLogin = SetupModel.loginItemEnabled
  }
}

struct SetupView: View {
  @ObservedObject var model: SetupModel
  let done: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack(spacing: 14) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
        VStack(alignment: .leading, spacing: 3) {
          Text("Set up Grove").font(.title2.weight(.semibold))
          Text("One tab for every Claude Code agent on this Mac.").foregroundStyle(.secondary)
        }
      }
      GroupBox {
        VStack(alignment: .leading, spacing: 12) {
          step(
            done: model.settled, title: model.settled ? "Grove is in Applications" : "Move Grove to Applications",
            detail: model.settled ? nil : "It is running from the download, which macOS removes when Grove quits."
          ) {
            Button("Move and Reopen", action: model.move).buttonStyle(.borderedProminent)
          }
          Divider()
          step(
            done: model.claude != nil, title: model.claude != nil ? "Claude Code is installed" : "Claude Code isn't installed",
            detail: model.claude ?? "Grove works with your own signed-in Claude Code."
          ) {
            VStack(alignment: .trailing, spacing: 4) {
              Link("Get Claude Code", destination: URL(string: "https://claude.com/claude-code")!)
              Button(model.checking ? "Checking…" : "Check Again", action: model.findClaude).disabled(model.checking)
            }
          }
          Divider()
          step(
            done: model.connected,
            title: model.connected ? "Terminal sessions are connected" : model.stale ? "Reconnect terminal sessions" : "Connect terminal sessions",
            detail: model.connected
              ? "Permission prompts and questions from Claude Code in your terminals come to Grove."
              : "Adds three hooks to ~/.claude/settings.json so Claude Code in your terminals can ask you through Grove. A backup is kept beside it. They do nothing while Grove is closed."
          ) {
            Button(model.stale ? "Reconnect" : "Connect") { model.connect(true) }
              .buttonStyle(.borderedProminent)
              .disabled(!model.settled)
              .help(model.settled ? "" : "Move Grove to Applications first")
          }
          if model.connected {
            Button("Disconnect Terminal Sessions") { model.connect(false) }.buttonStyle(.link).font(.caption).padding(.leading, 32)
          }
          Divider()
          step(
            done: model.notifications == .authorized,
            title: model.notifications == .authorized ? "Notifications are on" : "Turn on notifications",
            detail: model.notifications == .denied
              ? "They are off for Grove in System Settings. Questions from agents then wait in Grove's panel."
              : "When an agent asks you something, reply right from the notification."
          ) {
            Button(model.notifications == .denied ? "Open Settings" : "Allow", action: model.allowNotifications)
              .buttonStyle(.borderedProminent)
          }
        }
        .padding(6)
      }
      GroupBox {
        HStack {
          Text("Open Grove when you log in")
          Spacer()
          Toggle("Open Grove when you log in", isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) }))
            .toggleStyle(.switch)
            .labelsHidden()
        }
        .padding(6)
      }
      if let problem = model.problem {
        Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
      }
      HStack {
        Text("Grove sits at the right edge of your screen. Hover it, or press ⌥Space.")
          .font(.callout)
          .foregroundStyle(.secondary)
        Spacer()
        Button("Done", action: done).keyboardShortcut(.defaultAction)
      }
    }
    .padding(22)
    .frame(width: 520)
  }

  @ViewBuilder
  private func step<Action: View>(done: Bool, title: String, detail: String?, @ViewBuilder action: () -> Action) -> some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: done ? "checkmark.circle.fill" : "circle.dashed")
        .foregroundStyle(done ? .green : .secondary)
        .font(.title3)
      VStack(alignment: .leading, spacing: 3) {
        Text(title)
        if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
      }
      Spacer(minLength: 8)
      if !done { action() }
    }
    .padding(.vertical, 2)
  }
}

@MainActor
final class SetupWindow {
  private var window: NSWindow?

  /// First launch, a copy that is not in Applications yet, or hooks left pointing at an older copy.
  static var needed: Bool {
    let hooks = HookSettings.installed()
    return !UserDefaults.standard.bool(forKey: "setupDone") || !Install.settled || (hooks != nil && hooks != Install.binary)
  }

  func show() {
    let window = window ?? NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.title = "Grove"
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: SetupView(model: SetupModel()) { [weak self] in self?.finish() })
    window.setContentSize(window.contentView?.fittingSize ?? .zero)
    if self.window == nil { window.center() }
    self.window = window
    NSApp.activate()
    window.makeKeyAndOrderFront(nil)
  }

  private func finish() {
    UserDefaults.standard.set(true, forKey: "setupDone")
    window?.close()
  }
}
