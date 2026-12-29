import AppKit

@main
struct Monitor {
  @MainActor static func main() {
    // Launch Services needs AppKit to finish launching and process reopen events.
    let app = NSApplication.shared
    Task {
      await FolderMonitor.service()
      app.terminate(nil)
    }
    app.run()
  }
}
