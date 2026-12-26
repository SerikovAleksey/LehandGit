import Foundation

@main
struct Monitor {
  static func main() async {
    try? FileManager.default.createDirectory(
      at: Shared.directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    await FolderMonitor.service()
  }
}
