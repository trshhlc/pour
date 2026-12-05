import CoreServices
import Foundation

// Observe the open task or task list so Workspace can refresh after edits.
@MainActor
final class TaskChangeObserver {
    private var stream: FSEventStreamRef?
    var isWatching: Bool { stream != nil }
    private var path: String?
    private var generation = UUID()
    private var pending: Task<Void, Never>?
    private var onChange: (@MainActor () -> Void)?

    @discardableResult
    func watch(_ directory: URL, onChange: @escaping @MainActor () -> Void) -> Bool {
        let path = directory.resolvingSymlinksInPath().standardizedFileURL.path
        if stream != nil, self.path == path {
            self.onChange = onChange
            return true
        }
        stop()
        let token = generation
        let signal = TaskFileSignal { [weak self] in
            Task { @MainActor [weak self] in self?.scheduleChange(token) }
        }
        guard let newStream = signal.start(at: path) else { return false }
        stream = newStream
        self.path = path
        self.onChange = onChange
        return true
    }

    func stop() {
        generation = UUID()
        pending?.cancel()
        pending = nil
        onChange = nil
        path = nil
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
    }

    isolated deinit { stop() }

    private func scheduleChange(_ token: UUID) {
        guard token == generation else { return }
        pending?.cancel()
        pending = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
            guard let self, token == self.generation else { return }
            self.pending = nil
            self.onChange?()
        }
    }
}

// FSEvents retains this context until all callbacks for its stream are finished.
private nonisolated final class TaskFileSignal: Sendable {
    private let notify: @Sendable () -> Void

    init(_ notify: @escaping @Sendable () -> Void) {
        self.notify = notify
    }

    func start(at path: String) -> FSEventStreamRef? {
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
            retain: { pointer in
                if let pointer { _ = Unmanaged<TaskFileSignal>.fromOpaque(pointer).retain() }
                return pointer
            },
            release: { pointer in
                if let pointer { Unmanaged<TaskFileSignal>.fromOpaque(pointer).release() }
            }, copyDescription: nil)
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot)
        guard let stream = FSEventStreamCreate(nil, { _, pointer, count, _, _, _ in
            guard let pointer, count > 0 else { return }
            Unmanaged<TaskFileSignal>.fromOpaque(pointer).takeUnretainedValue().notify()
        }, &context, [path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.12, flags)
        else { return nil }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue.global(qos: .utility))
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        return stream
    }
}
