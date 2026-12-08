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
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }
}
