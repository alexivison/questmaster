import Darwin
import Foundation
import QuestmasterCore

/// Cancels the daemon lookup owned by one serve-client loop. The current child process or handshake socket stays
/// registered here so `stop()` can interrupt work before the loop adopts its streaming socket.
final class ServeConnectionCancellation: @unchecked Sendable {
    private let condition = NSCondition()
    private var cancelled = false
    private var process: Process?
    private var handshakeSocket: Int32 = -1

    var isCancelled: Bool {
        condition.lock()
        defer { condition.unlock() }
        return cancelled
    }

    func check() throws {
        if isCancelled {
            throw CancellationError()
        }
    }

    func launch(_ process: Process) throws {
        condition.lock()
        defer { condition.unlock() }
        guard !cancelled else {
            throw CancellationError()
        }
        self.process = process
        do {
            try process.run()
        } catch {
            self.process = nil
            throw error
        }
    }

    func release(_ process: Process) {
        condition.lock()
        if self.process === process {
            self.process = nil
        }
        condition.unlock()
    }

    func adoptHandshakeSocket(_ socket: Int32) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        guard !cancelled else {
            return false
        }
        handshakeSocket = socket
        return true
    }

    func releaseHandshakeSocket(_ socket: Int32) {
        condition.lock()
        if handshakeSocket == socket {
            handshakeSocket = -1
        }
        condition.unlock()
    }

    func waitForCancellationOrTimeout(_ seconds: TimeInterval) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        guard !cancelled else {
            return true
        }
        _ = condition.wait(until: Date(timeIntervalSinceNow: max(0, seconds)))
        return cancelled
    }

    func cancel() {
        condition.lock()
        guard !cancelled else {
            condition.unlock()
            return
        }
        cancelled = true
        if handshakeSocket >= 0 {
            shutdown(handshakeSocket, SHUT_RDWR)
        }
        if let process, process.isRunning {
            process.terminate()
        }
        condition.broadcast()
        condition.unlock()
    }
}

/// `@unchecked Sendable`: `stop()` may run on any thread. The fields it shares with the loop sit under `control`. The
/// loop's own state is touched only on `queue`, and `start` sets `onUpdate` before it queues the loop.
final class UnixSocketServeClient: @unchecked Sendable {
    private let connect: () throws -> Int32
    private let invalidate: () -> Void
    private let includeTmuxHooks: Bool
    // A self-test can synchronize on a partial socket read without sleeping.
    private let onRead: (() -> Void)?
    // A self-test can stop after the client has entered its condition wait.
    private let onRetryWait: (() -> Void)?
    private let cancellation: ServeConnectionCancellation
    /// Runs the connection loop. Internal so a self-test can tell when the loop has returned.
    let queue = DispatchQueue(label: "Questmaster.UnixSocketServeClient")
    private static let defaultRetryDelays: [TimeInterval] = [0.15, 0.3, 0.6, 1.0]
    private let retryDelays: [TimeInterval]
    /// About 490 bytes per session row, so a tracker line this size holds roughly 30,000 sessions.
    static let defaultMaxBufferedLineBytes = 16 * 1_048_576
    /// The wait before connecting again after a line outgrew the cap: the daemon builds a full snapshot per connect
    /// and its first line would be the same one, so a fast retry only repeats the failure.
    static let defaultOversizedRetryInterval: TimeInterval = 30
    private let maxBufferedLineBytes: Int
    private let oversizedRetryInterval: TimeInterval
    private static let pendingCompactionThreshold = 64 * 1024
    /// `stop()` runs on its caller's thread while the loop may be blocked in a read, a connect or a retry wait, so the
    /// stop flag and the open socket are shared under this condition, which also wakes the retry wait.
    private let control = NSCondition()
    private var stopped = false
    private var fd: Int32 = -1
    /// The loop's own, used only on `queue`.
    private var connection = ConnectionStateMachine()
    private var reportedState: ConnectionState?
    private var onUpdate: ((RuntimeUpdate) -> Void)?

    convenience init(connection: DaemonConnection, includeTmuxHooks: Bool = false) {
        let cancellation = ServeConnectionCancellation()
        self.init(
            connect: { try connection.connect(cancellation: cancellation) },
            invalidate: { connection.invalidate() },
            includeTmuxHooks: includeTmuxHooks,
            cancellation: cancellation
        )
    }

    /// `connect` hands over a connected socket; a self-test passes one end of a socket pair.
    init(
        connect: @escaping () throws -> Int32,
        invalidate: @escaping () -> Void,
        includeTmuxHooks: Bool = false,
        onRead: (() -> Void)? = nil,
        onRetryWait: (() -> Void)? = nil,
        retryDelays: [TimeInterval]? = nil,
        maxBufferedLineBytes: Int = UnixSocketServeClient.defaultMaxBufferedLineBytes,
        oversizedRetryInterval: TimeInterval = UnixSocketServeClient.defaultOversizedRetryInterval,
        cancellation: ServeConnectionCancellation = ServeConnectionCancellation()
    ) {
        self.connect = connect
        self.invalidate = invalidate
        self.includeTmuxHooks = includeTmuxHooks
        self.onRead = onRead
        self.onRetryWait = onRetryWait
        self.retryDelays = retryDelays ?? Self.defaultRetryDelays
        self.maxBufferedLineBytes = maxBufferedLineBytes
        self.oversizedRetryInterval = oversizedRetryInterval
        self.cancellation = cancellation
    }

    /// Streams tracker and opted-in tmux hook updates, and reports other connection states as standalone updates.
    func start(onUpdate: @escaping (RuntimeUpdate) -> Void) {
        self.onUpdate = onUpdate

        queue.async { [weak self] in
            guard let self else {
                return
            }
            self.connectionLoop()
        }
    }

    /// Ends the connection at once from any thread: a read blocked on the socket returns, a retry wait wakes, and a
    /// socket that a connect still under way returns is closed unread. The loop closes the socket itself.
    func stop() {
        control.lock()
        stopped = true
        if fd >= 0 {
            shutdown(fd, SHUT_RDWR)
        }
        control.broadcast()
        control.unlock()
        cancellation.cancel()
    }

    private var isStopped: Bool {
        control.lock()
        defer { control.unlock() }
        return stopped
    }

    private func connectionLoop() {
        let startedAt = Date()
        var attempt = 0
        reportConnectionState()

        while !isStopped {
            var lineTooLarge = false
            do {
                let socket = try connect()
                guard adopt(socket) else {
                    return
                }
                try sendInitialRequests(on: socket)

                let exit = readLoop(on: socket)
                if !connection.isIncompatible {
                    attempt = 0
                }
                switch exit {
                case .stopped:
                    closeCurrentSocket()
                    return
                case .dropped:
                    invalidate()
                    connection.lost(after: Date().timeIntervalSince(startedAt))
                    reportConnectionState()
                case .lineTooLarge(let bytes):
                    lineTooLarge = true
                    invalidate()
                    connection.lineTooLarge(after: Date().timeIntervalSince(startedAt))
                    reportConnectionState()
                    NSLog(
                        "Questmaster: a serve line outgrew the %d-byte cap (%d bytes buffered, no newline); retrying in %g s",
                        maxBufferedLineBytes, bytes, oversizedRetryInterval
                    )
                case .incompatible:
                    break
                }
            } catch {
                if !isStopped {
                    if case ServeClientError.protocolMismatch(let message) = error {
                        connection.incompatible(message)
                    } else {
                        connection.lost(after: Date().timeIntervalSince(startedAt))
                    }
                    reportConnectionState()
                }
            }

            closeCurrentSocket()
            let delay: TimeInterval
            if lineTooLarge {
                delay = oversizedRetryInterval
            } else {
                delay = retryDelays[min(attempt, retryDelays.count - 1)]
                attempt += 1
            }
            waitBeforeRetry(seconds: delay)
        }
        closeCurrentSocket()
    }

    /// Sends the connection state when it has changed since the last one sent.
    private func reportConnectionState() {
        let state = connection.state
        guard state != reportedState else {
            return
        }
        reportedState = state
        onUpdate?(RuntimeUpdate(connection: state))
    }

    /// Makes `socket` the one `stop()` shuts down, or closes it when a stop came first.
    private func adopt(_ socket: Int32) -> Bool {
        control.lock()
        defer { control.unlock() }
        guard !stopped else {
            close(socket)
            return false
        }
        fd = socket
        return true
    }

    private func closeCurrentSocket() {
        control.lock()
        let socket = fd
        fd = -1
        control.unlock()
        guard socket >= 0 else {
            return
        }
        shutdown(socket, SHUT_RDWR)
        close(socket)
    }

    private func waitBeforeRetry(seconds: TimeInterval) {
        let deadline = Date(timeIntervalSinceNow: seconds)
        control.lock()
        defer { control.unlock() }
        // Stop waits for this lock, so the test notification cannot race ahead of the condition wait.
        onRetryWait?()
        while !stopped, control.wait(until: deadline) {}
    }

    private func sendInitialRequests(on socket: Int32) throws {
        try send(["id": "1", "method": "tracker"], on: socket)
        let topics = includeTmuxHooks ? ["tracker", "tmux_hooks"] : ["tracker"]
        try send(["id": "2", "method": "subscribe", "topics": topics], on: socket)
    }

    private func send(_ object: [String: Any], on socket: Int32) throws {
        var data = try JSONSerialization.data(withJSONObject: object, options: [])
        data.append(0x0a)
        try UnixSocketIO.write(data, to: socket)
    }

    private enum ReadLoopExit {
        case stopped
        /// The connection closed or failed.
        case dropped
        /// A line outgrew the pending-line cap; the bytes buffered so far are freed on return.
        case lineTooLarge(bytes: Int)
        case incompatible
    }

    private enum LineHandleResult {
        case handled
        case incompatible
    }

    private func readLoop(on socket: Int32) -> ReadLoopExit {
        var pending = Data()
        var parseOffset = pending.startIndex
        var buffer = [UInt8](repeating: 0, count: 8192)

        while !isStopped {
            let count = Darwin.read(socket, &buffer, buffer.count)
            // A stop shuts the socket down, which ends a blocked read with end-of-file.
            if count <= 0 {
                return isStopped ? .stopped : .dropped
            }

            // The bytes already buffered past `parseOffset` hold no newline, so only the new ones are searched.
            var scanFrom = pending.endIndex
            pending.append(buffer, count: count)
            while let newline = pending[scanFrom...].firstIndex(of: 0x0a) {
                let line = pending.subdata(in: parseOffset..<newline)
                parseOffset = pending.index(after: newline)
                scanFrom = parseOffset
                switch handle(line) {
                case .handled:
                    break
                case .incompatible:
                    return .incompatible
                }
            }
            compactPendingBuffer(&pending, parseOffset: &parseOffset)
            let buffered = pending.distance(from: parseOffset, to: pending.endIndex)
            if buffered > maxBufferedLineBytes {
                return .lineTooLarge(bytes: buffered)
            }
            onRead?()
        }
        return .stopped
    }

    private func compactPendingBuffer(_ pending: inout Data, parseOffset: inout Data.Index) {
        guard parseOffset > pending.startIndex else {
            return
        }
        if parseOffset == pending.endIndex {
            pending.removeAll(keepingCapacity: true)
            parseOffset = pending.startIndex
            return
        }
        guard pending.distance(from: pending.startIndex, to: parseOffset) >= Self.pendingCompactionThreshold else {
            return
        }
        pending.removeSubrange(pending.startIndex..<parseOffset)
        parseOffset = pending.startIndex
    }

    private func handle(_ line: Data) -> LineHandleResult {
        do {
            guard var update = try ServeContract.update(fromLine: line) else {
                return .handled
            }
            if update.tracker != nil {
                connection.receivedTracker()
                reportedState = connection.state
                update.connection = connection.state
            }
            onUpdate?(update)
        } catch ServeClientError.protocolMismatch(let message) {
            connection.incompatible(message)
            reportConnectionState()
            return .incompatible
        } catch {
            // A line that doesn't decode is skipped; the stream goes on.
        }
        return .handled
    }
}
