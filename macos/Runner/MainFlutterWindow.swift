import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    var windowFrame = self.frame
    #if DEBUG
    // Documentation screenshots: "/tmp/vw-window.txt" holds "width height".
    if let text = try? String(contentsOfFile: "/tmp/vw-window.txt", encoding: .utf8) {
      let size = text.split(separator: " ").compactMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
      if size.count == 2, let screen = NSScreen.main {
        windowFrame = NSRect(
          x: screen.frame.midX - size[0] / 2, y: screen.frame.midY - size[1] / 2,
          width: size[0], height: size[1])
      }
    }
    #endif
    self.contentViewController = flutterViewController
    // Blend the title bar with the app instead of a separate grey bar.
    self.titlebarAppearsTransparent = true
    self.titleVisibility = .hidden
    self.backgroundColor = NSColor(red: 0.957, green: 0.973, blue: 0.980, alpha: 1)
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }
}
