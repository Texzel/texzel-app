// The iOS half of watch folders. NOT BUILT OR RUN: this repository has no `ios/`
// project (pubspec.yaml: the native iOS platform was removed and must be restored first), so
// this file waits here for it. It implements the same `com.texzel.app/watchFolders` channel
// as WatchFoldersChannel.kt, which is the contract `lib/integrations/texzel/watch/` speaks.
//
// To switch it on once `ios/` exists:
//   1. Add this file to the Runner target and call `WatchFoldersChannel.register(with:)`
//      from `application(_:didFinishLaunchingWithOptions:)`, and `registerRefreshTask()`
//      before that method returns (BGTaskScheduler requires it).
//   2. Info.plist: `BGTaskSchedulerPermittedIdentifiers` = [`com.texzel.app.watchfolders.refresh`]
//      and `UIBackgroundModes` includes `fetch`.
//
// iOS cannot watch a folder in the background. A scan therefore starts only when the app opens
// (Dart does that itself), from background refresh when iOS grants it (scheduled below, about
// every 30 minutes at best) and from Scan now. The screen says so in plain words.
//
// A folder is a security scoped bookmark: `ref` is its base64. Every call resolves it, opens
// the scope, does its work and closes the scope again.

import BackgroundTasks
import Flutter
import UIKit

final class WatchFoldersChannel: NSObject, UIDocumentPickerDelegate {
    static let name = "com.texzel.app/watchFolders"
    static let refreshId = "com.texzel.app.watchfolders.refresh"
    private static var shared: WatchFoldersChannel?

    private let channel: FlutterMethodChannel
    private var pendingPick: FlutterResult?

    static func register(with messenger: FlutterBinaryMessenger) {
        shared = WatchFoldersChannel(messenger: messenger)
    }

    private init(messenger: FlutterBinaryMessenger) {
        channel = FlutterMethodChannel(name: Self.name, binaryMessenger: messenger)
        super.init()
        channel.setMethodCallHandler { [weak self] call, result in self?.handle(call, result) }
    }

    /// Call before `didFinishLaunching` returns.
    static func registerRefreshTask() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshId, using: nil) { task in
            guard let refresh = task as? BGAppRefreshTask else { return }
            scheduleRefresh()
            refresh.expirationHandler = { refresh.setTaskCompleted(success: false) }
            DispatchQueue.main.async {
                shared?.channel.invokeMethod("scanDue", arguments: nil) { answer in
                    refresh.setTaskCompleted(success: (answer as? Bool) ?? false)
                }
            }
        }
    }

    static func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshId)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
        let args = call.arguments as? [String: Any] ?? [:]
        switch call.method {
        case "pickFolder": pickFolder(result)
        case "releaseFolder": result(nil) // a bookmark holds nothing to give back
        case "list": scoped(args, result) { dir in try self.list(dir) }
        case "stat":
            scoped(args, result) { dir in
                let file = URL(fileURLWithPath: args["id"] as! String)
                guard FileManager.default.fileExists(atPath: file.path) else { return NSNull() }
                return try self.describe(file)
            }
        case "readRange":
            scoped(args, result) { _ in
                let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: args["id"] as! String))
                defer { try? handle.close() }
                try handle.seek(toOffset: UInt64((args["offset"] as! NSNumber).int64Value))
                return FlutterStandardTypedData(bytes: try handle.read(upToCount: (args["length"] as! NSNumber).intValue) ?? Data())
            }
        case "moveToImported":
            scoped(args, result) { dir in
                try self.moveToImported(dir, URL(fileURLWithPath: args["id"] as! String), args["name"] as! String)
                return NSNull()
            }
        case "observe", "unobserve": result(nil) // no background watching on iOS
        case "isCharging":
            UIDevice.current.isBatteryMonitoringEnabled = true
            result(UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full)
        case "schedule":
            if (args["enabled"] as? Bool) == true { Self.scheduleRefresh() } else { BGTaskScheduler.shared.cancelAllTaskRequests() }
            result(nil)
        default: result(FlutterMethodNotImplemented)
        }
    }

    // MARK: picking

    private func pickFolder(_ result: @escaping FlutterResult) {
        guard pendingPick == nil, let top = UIApplication.shared.connectedScenes
            .compactMap({ ($0 as? UIWindowScene)?.keyWindow?.rootViewController }).first else {
            result(FlutterError(code: "NO_UI", message: "No screen to show the folder picker on", details: nil))
            return
        }
        pendingPick = result
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.delegate = self
        top.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        defer { pendingPick = nil }
        guard let url = urls.first, url.startAccessingSecurityScopedResource() else {
            pendingPick?(FlutterError(code: "NO_ACCESS", message: "Could not open that folder", details: nil))
            return
        }
        defer { url.stopAccessingSecurityScopedResource() }
        do {
            let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            pendingPick?(["ref": bookmark.base64EncodedString(), "label": url.lastPathComponent])
        } catch {
            pendingPick?(FlutterError(code: "NO_ACCESS", message: "\(error)", details: nil))
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        pendingPick?(nil)
        pendingPick = nil
    }

    // MARK: work inside a bookmark's scope

    private func scoped(_ args: [String: Any], _ result: @escaping FlutterResult, _ body: @escaping (URL) throws -> Any) {
        DispatchQueue.global(qos: .utility).async {
            guard let data = Data(base64Encoded: (args["ref"] as? String) ?? "") else {
                return DispatchQueue.main.async { result(FlutterError(code: "NO_ACCESS", message: "No access to this folder", details: nil)) }
            }
            var stale = false
            guard let dir = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale),
                  dir.startAccessingSecurityScopedResource() else {
                return DispatchQueue.main.async { result(FlutterError(code: "NO_ACCESS", message: "No access to this folder", details: nil)) }
            }
            defer { dir.stopAccessingSecurityScopedResource() }
            do {
                let value = try body(dir)
                DispatchQueue.main.async { result(value is NSNull ? nil : value) }
            } catch {
                DispatchQueue.main.async { result(FlutterError(code: "IO", message: "\(error)", details: nil)) }
            }
        }
    }

    private func describe(_ file: URL) throws -> [String: Any] {
        let values = try file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return [
            "size": values.fileSize ?? 0,
            "modified": Int64((values.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000),
        ]
    }

    /// The files directly inside the folder; subfolders (so `imported`) and iCloud placeholders are skipped.
    private func list(_ dir: URL) throws -> [[String: Any]] {
        let keys: [URLResourceKey] = [.isDirectoryKey]
        return try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [])
            .filter { (try? $0.resourceValues(forKeys: Set(keys)).isDirectory) != true }
            .filter { !($0.lastPathComponent.hasPrefix(".") && $0.lastPathComponent.hasSuffix(".icloud")) }
            .map { file in
                var entry = try describe(file)
                entry["id"] = file.path
                entry["name"] = file.lastPathComponent
                return entry
            }
    }

    private func moveToImported(_ dir: URL, _ file: URL, _ name: String) throws {
        let target = dir.appendingPathComponent("imported", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var destination = target.appendingPathComponent(name)
        var n = 1
        while FileManager.default.fileExists(atPath: destination.path) {
            destination = target.appendingPathComponent(ext.isEmpty ? "\(base)-\(n)" : "\(base)-\(n).\(ext)")
            n += 1
        }
        try FileManager.default.moveItem(at: file, to: destination)
    }
}
