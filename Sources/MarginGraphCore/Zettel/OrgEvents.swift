#if os(macOS)
import Foundation
import CoreServices

// Stream lifecycle and callbacks are serialized on this queue. The retained
// context contains just the callback, so it cannot form a cycle with the stream.
public final class OrgEvents: @unchecked Sendable {
    final class Callback {
        let receive: @Sendable (Set<URL>?) -> Void
        init(_ receive: @escaping @Sendable (Set<URL>?) -> Void) { self.receive = receive }
    }

    private let callback: Callback
    private let queue = DispatchQueue(label: "MarginGraph.OrgEvents", qos: .utility)
    private var stream: FSEventStreamRef?

    public init(_ receive: @escaping @Sendable (Set<URL>?) -> Void) { callback = Callback(receive) }

    public func start(_ root: URL, ready: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in
            var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(callback).toOpaque(),
                retain: { UnsafeRawPointer(Unmanaged<Callback>.fromOpaque($0!).retain().toOpaque()) },
                release: { Unmanaged<Callback>.fromOpaque($0!).release() }, copyDescription: nil)
            let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagIgnoreSelf | kFSEventStreamCreateFlagWatchRoot
            let handler: FSEventStreamCallback = { _, info, count, raw, flags, _ in
                guard let info else { return }
                let callback = Unmanaged<Callback>.fromOpaque(info).takeUnretainedValue()
                let paths = raw.assumingMemoryBound(to: UnsafePointer<CChar>.self)
                var files = Set<URL>()
                for index in 0..<count {
                    let flag = Int(flags[index])
                    if flag & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged) != 0 {
                        return callback.receive(nil)
                    }
                    let file = URL(fileURLWithPath: String(cString: paths[index]))
                    let directory = flag & kFSEventStreamEventFlagItemIsDir != 0
                    guard directory || ZettelOrgSyncEngine.isNoteFile(file) else { continue }
                    if directory {
                        return callback.receive(nil)
                    }
                    // Atomic replaces also set rename/remove flags. syncChanges
                    // inventories missing paths and handles existing files by ID.
                    files.insert(file)
                }
                if !files.isEmpty { callback.receive(files) }
            }
            guard let stream = FSEventStreamCreate(nil, handler, &context, [root.path] as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.4, FSEventStreamCreateFlags(flags))
            else { return ready(false) }
            FSEventStreamSetDispatchQueue(stream, queue)
            self.stream = stream
            ready(FSEventStreamStart(stream))
        }
    }

    /// Call outside the event callback. Wait for delivery to quiesce before returning.
    public func stop() {
        queue.sync {
            guard let stream else { return }
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
    }
}

/// A dropped event or a directory change dominates any later single-file saves.
public struct OrgWatchBatch: Sendable {
    private var inventory = false
    private var files = Set<URL>()
    public init() {}

    public mutating func add(_ paths: Set<URL>?) {
        guard let paths else { inventory = true; files.removeAll(); return }
        if !inventory { files.formUnion(paths.filter(ZettelOrgSyncEngine.isNoteFile)) }
    }

    public mutating func drain(database: Database, root: URL) throws -> ZettelOrgSyncReport? {
        guard inventory || !files.isEmpty else { return nil }
        let result = try inventory
            ? ZettelOrgSyncEngine.syncAll(database: database, mirrorRoot: root)
            : ZettelOrgSyncEngine.syncChanges(files, database: database, mirrorRoot: root)
        self = OrgWatchBatch()
        return result
    }
}
#endif
