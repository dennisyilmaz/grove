import AppKit
import SwiftUI

/// Grove's mark, the honeycomb of agents from the tab and menu bar, with one cell waiting on you.
struct AppIcon: View {
  private static let orange = Color(red: 1.0, green: 0.60, blue: 0.10)

  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 186, style: .continuous)
        .fill(
          LinearGradient(
            colors: [Color(red: 0.22, green: 0.58, blue: 0.42), Color(red: 0.05, green: 0.24, blue: 0.18)],
            startPoint: .top, endPoint: .bottom))
      RoundedRectangle(cornerRadius: 186, style: .continuous)
        .strokeBorder(
          LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom), lineWidth: 5)
      ForEach(0..<7, id: \.self) { index in
        cell(waiting: index == 1).offset(AppIcon.offset(index, spacing: 188))
      }
    }
    .frame(width: 824, height: 824)
    .shadow(color: .black.opacity(0.3), radius: 18, y: 10)
    .frame(width: 1024, height: 1024)
  }

  /// The centre cell and the six around it, in rows of two, three and two.
  static func offset(_ index: Int, spacing: CGFloat) -> CGSize {
    guard index > 0 else { return .zero }
    let angle = Double(index - 1) * .pi / 3 + .pi / 3
    return CGSize(width: cos(angle) * spacing, height: -sin(angle) * spacing)
  }

  private func cell(waiting: Bool) -> some View {
    Circle()
      .fill(
        waiting
          ? AnyShapeStyle(LinearGradient(colors: [Color(red: 1.0, green: 0.72, blue: 0.30), AppIcon.orange], startPoint: .top, endPoint: .bottom))
          : AnyShapeStyle(LinearGradient(colors: [.white, Color(white: 0.86)], startPoint: .top, endPoint: .bottom)))
      .frame(width: 152, height: 152)
      .shadow(color: waiting ? AppIcon.orange.opacity(0.65) : .black.opacity(0.22), radius: waiting ? 34 : 10, y: waiting ? 0 : 6)
  }

  @MainActor static func iconset(at folder: URL) -> Bool {
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for points in [16, 32, 128, 256, 512] {
      for scale in [1, 2] {
        let renderer = ImageRenderer(content: AppIcon())
        renderer.scale = CGFloat(points * scale) / 1024
        let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
        guard let image = renderer.cgImage,
          let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]),
          (try? data.write(to: folder.appendingPathComponent(name))) != nil
        else { return false }
      }
    }
    return true
  }
}
