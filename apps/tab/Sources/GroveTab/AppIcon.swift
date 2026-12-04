import AppKit
import SwiftUI

/// Grove's icon: the edge tab on a deep green field, its top agent waiting on you.
struct AppIcon: View {
  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 186, style: .continuous)
        .fill(
          LinearGradient(
            colors: [Color(red: 0.20, green: 0.55, blue: 0.40), Color(red: 0.05, green: 0.22, blue: 0.17)],
            startPoint: .topLeading, endPoint: .bottomTrailing))
      RoundedRectangle(cornerRadius: 186, style: .continuous)
        .strokeBorder(.white.opacity(0.14), lineWidth: 6)
      RoundedRectangle(cornerRadius: 96, style: .continuous)
        .fill(.white)
        .frame(width: 330, height: 500)
        .shadow(color: .black.opacity(0.28), radius: 30, x: -8, y: 14)
        .overlay {
          VStack(alignment: .leading, spacing: 58) {
            row(Color(red: 1.0, green: 0.58, blue: 0.0), bar: 150)
            row(Color(red: 0.20, green: 0.66, blue: 0.43), bar: 120)
            row(Color(red: 0.20, green: 0.66, blue: 0.43).opacity(0.5), bar: 136)
          }
        }
        .offset(x: 150)
    }
    .frame(width: 824, height: 824)
    .shadow(color: .black.opacity(0.3), radius: 18, y: 10)
    .frame(width: 1024, height: 1024)
  }

  private func row(_ color: Color, bar: CGFloat) -> some View {
    HStack(spacing: 22) {
      Circle().fill(color).frame(width: 58, height: 58)
      Capsule().fill(Color(white: 0.82)).frame(width: bar, height: 24)
    }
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
