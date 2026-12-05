import AppKit
import LocalAuthentication
import SwiftUI

struct ApprovalView: View {
  @ObservedObject var store: Store
  let snapshot: Card
  let context: LAContext?
  let open: () -> Void

  private var card: Card { store.cards.first { $0.id == snapshot.id } ?? snapshot }
  private var decides: Bool { card.kind == .permission || card.kind == .plan }

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      HStack(spacing: 8) {
        Circle().fill(.orange).frame(width: 9, height: 9)
        Text(card.agentName).fontWeight(.semibold)
        Text(card.title).lineLimit(1)
        Spacer(minLength: 0)
        if store.blockingCount > 1 {
          Text("1 of \(store.blockingCount)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
      }
      if card.kind == .permission {
        RequestPreview(card: card, maxHeight: 440, scale: 1.12)
      } else if !card.text.isEmpty {
        Prose(text: decides ? card.text : card.text.components(separatedBy: "\n\n").last ?? card.text)
          .lineLimit(decides ? 14 : 5)
      }
      EstimateLine(estimate: card.estimate)
      if !decides {
        HStack {
          Spacer(minLength: 0)
          Button("Reply", action: open).buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
        }
      } else if context == nil {
        HStack(spacing: 8) {
          Button("Open", action: open).buttonBorderShape(.capsule)
          Spacer(minLength: 0)
          Button("Deny") { Task { await store.decide(card, .deny(nil)) } }
            .buttonBorderShape(.capsule)
          Button("Allow") { Task { await store.decide(card, .allow) } }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
        }
      }
    }
    .padding(16)
    .frame(width: 580)
    .contentShape(.rect(cornerRadius: 20))
    .onTapGesture(perform: open)
    .glassEffect(.regular, in: .rect(cornerRadius: 20))
    .shadow(color: .black.opacity(0.3), radius: 14, y: 6)
    .padding(24)
  }
}

/// A small approval that shows on its own when an agent is blocked and Grove's panel is closed.
/// Touching the sensor allows; nothing here takes keyboard focus, so typing elsewhere cannot answer it.
@MainActor
final class ApprovalHUD {
  private let store: Store
  private let window: NSPanel
  private var cardID: String?
  private var context: LAContext?
  var open: (Card) -> Void = { _ in }
  var notifying: () -> Bool = { false }

  init(store: Store) {
    self.store = store
    window = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
    window.level = .floating
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = false
    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
  }

  func sync(panelVisible: Bool) {
    let card = panelVisible ? nil : store.cards.first { card in
      card.blocking && card.kind != .recovery && !(notifying() && NotificationPlan.plan(for: card) != nil)
    }
    guard card?.id != cardID else { return }
    context?.invalidate()
    context = nil
    cardID = card?.id
    window.orderOut(nil)
    guard let card else { return }
    show(card)
  }

  private func show(_ card: Card) {
    if card.kind == .permission || card.kind == .plan {
      let candidate = LAContext()
      candidate.localizedCancelTitle = "Not Now"
      candidate.localizedFallbackTitle = ""
      if candidate.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) { context = candidate }
    }
    guard let context else { return render(card, beside: nil) }
    let before = ApprovalHUD.windows().map(\.id)
    context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "let \(card.agentName) continue") { [weak self] approved, _ in
      Task { @MainActor in
        guard let self, self.cardID == card.id else { return }
        if approved {
          Haptic.tap(.levelChange)
          await self.store.decide(card, .allow, authenticated: true)
        } else {
          self.context = nil
          self.render(card, beside: nil)
        }
      }
    }
    Task {
      var dialog: NSRect?
      for _ in 0..<12 where dialog == nil {
        try? await Task.sleep(for: .milliseconds(50))
        dialog = ApprovalHUD.windows().first { !before.contains($0.id) && (240...640).contains($0.frame.width) && (180...640).contains($0.frame.height) }?.frame
      }
      if cardID == card.id, self.context != nil { render(card, beside: dialog) }
    }
  }

  /// On-screen windows of other apps, in AppKit coordinates. Used to find where the system put its Touch ID dialog.
  static func windows() -> [(id: Int, frame: NSRect)] {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    let top = NSScreen.screens.first?.frame.maxY ?? 0
    let own = Int(ProcessInfo.processInfo.processIdentifier)
    return list.compactMap { entry in
      guard let id = entry[kCGWindowNumber as String] as? Int, entry[kCGWindowOwnerPID as String] as? Int != own,
        let bounds = entry[kCGWindowBounds as String] as? [String: CGFloat],
        let x = bounds["X"], let y = bounds["Y"], let width = bounds["Width"], let height = bounds["Height"]
      else { return nil }
      return (id, NSRect(x: x, y: top - y - height, width: width, height: height))
    }
  }

  static func position(size: NSSize, beside dialog: NSRect?, in screen: NSRect, margin: CGFloat = 24) -> NSPoint {
    guard let dialog else { return NSPoint(x: screen.maxX - size.width + 8, y: screen.maxY - size.height + 12) }
    let right = dialog.maxX + 10 - margin
    let x = right + size.width - margin <= screen.maxX ? right : dialog.minX - 10 - size.width + margin
    let y = min(max(dialog.maxY - size.height + margin, screen.minY - margin), screen.maxY - size.height + margin)
    return NSPoint(x: x, y: y)
  }

  private func render(_ card: Card, beside dialog: NSRect?) {
    let view = ApprovalView(store: store, snapshot: card, context: context) { [weak self] in self?.open(card) }
    let host = NSHostingView(rootView: view)
    let size = host.fittingSize
    window.contentView = host
    let screen = NSScreen.screens.first { dialog.map($0.frame.intersects) ?? false }?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
    let home = NSRect(origin: ApprovalHUD.position(size: size, beside: dialog, in: screen), size: size)
    if window.isVisible || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      window.setFrame(home, display: true)
      window.orderFrontRegardless()
      return
    }
    window.alphaValue = 0
    window.setFrame(home.offsetBy(dx: 0, dy: -10), display: true)
    window.orderFrontRegardless()
    NSAnimationContext.runAnimationGroup { animation in
      animation.duration = 0.16
      animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1.0)
      window.animator().alphaValue = 1
      window.animator().setFrame(home, display: true)
    }
  }
}
