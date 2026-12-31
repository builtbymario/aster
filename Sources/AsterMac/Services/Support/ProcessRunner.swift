import AsterKit
import Darwin
import Foundation

/// A program to run once, with everything it is allowed to know spelled out.
struct ProcessRequest: Sendable {
    var executable: String
    var arguments: [String] = []
    var directory: String?
    /// The whole environment. Aster's own is never inherited: it may hold tokens.
    var environment: [String: String] = ProcessRequest.minimalEnvironment
    var input = Data()
    var timeout: Duration = .seconds(60)
    /// Bytes kept of each stream: the beginning and the end. The rest is read and dropped.
    var outputLimit = 64_000

    static var minimalEnvironment: [String: String] {
        ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(), "USER": NSUserName(), "LOGNAME": NSUserName(),
         "TMPDIR": NSTemporaryDirectory(), "LANG": "en_US.UTF-8", "SHELL": "/bin/zsh", "TERM": "dumb"]
    }
}

struct ProcessResult: Sendable, Hashable {
    /// The exit code, or 128 + the signal that ended it.
    var status: Int32
    var text: String
    var errorText: String
    /// Bytes left out of the middle of either stream.
    var omitted: Int
    var timedOut: Bool
    var seconds: Double
}

/// Runs a program in its own process group and never leaves anything of it behind: on timeout, on
/// cancellation and when the program itself ends, the whole group is killed.
enum ProcessRunner {
    static func run(_ request: ProcessRequest) async throws -> ProcessResult {
        try Task.checkCancellation()
        let wake = try WakePipe()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Waiting for a program blocks, so it has its own thread for as long as it runs.
                Thread.detachNewThread {
                    continuation.resume(with: Result {
                        var process = try RunningProcess(request, wake: wake)
                        return process.finish()
                    })
                }
            }
        } onCancel: { wake.send(.cancel) }
    }
}

/// How other threads interrupt the one that waits for the program.
private final class WakePipe: Sendable {
    enum Signal: UInt8 { case exited = 1, cancel = 2 }
    let reader: Int32
    private let writer: Int32
    init() throws {
        var ends: [Int32] = [0, 0]
        guard pipe(&ends) == 0 else { throw AsterError(.internalError, L("No quedan recursos para ejecutar el comando. Cierra otros trabajos y vuelve a intentarlo.")) }
        reader = ends[0]; writer = ends[1]
        for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC); _ = fcntl(end, F_SETFL, O_NONBLOCK) }
    }
    deinit { close(reader); close(writer) }
    func send(_ signal: Signal) { var byte = signal.rawValue; _ = write(writer, &byte, 1) }
    func received() -> [Signal] {
        var bytes = [UInt8](repeating: 0, count: 8)
        let count = read(reader, &bytes, bytes.count)
        return count > 0 ? bytes.prefix(count).compactMap(Signal.init) : []
    }
}

/// One run, used from a single thread from beginning to end.
private struct RunningProcess {
    private let request: ProcessRequest
    private let wake: WakePipe
    private let pid: pid_t
    private var input: Int32, output: Int32, errors: Int32
    private var pending: Data
    private var kept: CappedOutput, keptErrors: CappedOutput

    init(_ request: ProcessRequest, wake: WakePipe) throws {
        self.request = request; self.wake = wake; pending = request.input
        kept = CappedOutput(limit: request.outputLimit); keptErrors = CappedOutput(limit: request.outputLimit)
        var pipes: [Int32] = []
        func fail() -> AsterError {
            pipes.forEach { close($0) }
            return AsterError(.internalError, LF("No se ha podido ejecutar «%@».", (request.executable as NSString).lastPathComponent))
        }
        for _ in 0..<3 {
            var ends: [Int32] = [0, 0]
            guard pipe(&ends) == 0 else { throw fail() }
            pipes += ends
        }
        for end in pipes { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }

        var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions); posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }
        posix_spawn_file_actions_adddup2(&actions, pipes[0], 0)
        posix_spawn_file_actions_adddup2(&actions, pipes[3], 1)
        posix_spawn_file_actions_adddup2(&actions, pipes[5], 2)
        if let directory = request.directory { posix_spawn_file_actions_addchdir_np(&actions, directory) }
        // Its own group, to end it whole; default signals; and no file of Aster's stays open in it.
        var everySignal = sigset_t(), noSignal = sigset_t()
        sigfillset(&everySignal); sigemptyset(&noSignal)
        posix_spawnattr_setsigdefault(&attributes, &everySignal); posix_spawnattr_setsigmask(&attributes, &noSignal)
        posix_spawnattr_setpgroup(&attributes, 0)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))

        let arguments = ([request.executable] + request.arguments).map { strdup($0) } + [nil]
        let environment = request.environment.map { strdup($0.key + "=" + $0.value) } + [nil]
        defer { (arguments + environment).forEach { free($0) } }
        var child: pid_t = 0
        guard posix_spawn(&child, request.executable, &actions, &attributes, arguments, environment) == 0 else { throw fail() }
        pid = child; input = pipes[1]; output = pipes[2]; errors = pipes[4]
        for end in [pipes[0], pipes[3], pipes[5]] { close(end) }
        for end in [input, output, errors] { _ = fcntl(end, F_SETFL, O_NONBLOCK) }
        _ = fcntl(input, F_SETNOSIGPIPE, 1)
        if pending.isEmpty { close(input); input = -1 }
    }

    mutating func finish() -> ProcessResult {
        let started = ContinuousClock.now, wake = wake, pid = pid
        // Waits without collecting the exit code, so the pid stays reserved until the group is killed.
        Thread.detachNewThread {
            var info = siginfo_t()
            while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) != 0, errno == EINTR {}
            wake.send(.exited)
        }
        var deadline = started + request.timeout, timedOut = false, asked = false, exited = false
        loop: while true {
            let left = max(.zero, deadline - ContinuousClock.now)
            for signal in wait(left) {
                switch signal {
                case .cancel: kill(-pid, SIGKILL)
                case .exited:
                    exited = true
                    kill(-pid, SIGKILL)
                    // What it printed just before ending may still be in the pipes.
                    deadline = ContinuousClock.now + .milliseconds(200)
                }
            }
            if exited, output < 0, errors < 0 { break loop }
            guard ContinuousClock.now >= deadline else { continue }
            if exited { break loop }
            timedOut = true
            // First politely, so it can clean up; two seconds later without asking.
            kill(-pid, asked ? SIGKILL : SIGTERM)
            asked = true; deadline = ContinuousClock.now + .seconds(2)
        }
        for end in [input, output, errors] where end >= 0 { close(end) }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0, errno == EINTR {}
        let signal = status & 0x7f
        return ProcessResult(status: signal == 0 ? (status >> 8) & 0xff : 128 + signal, text: kept.text, errorText: keptErrors.text, omitted: kept.omitted + keptErrors.omitted,
                             timedOut: timedOut, seconds: (ContinuousClock.now - started) / .seconds(1))
    }
    /// Moves whatever is ready and returns the signals received. Blocks at most `limit`.
    private mutating func wait(_ limit: Duration) -> [WakePipe.Signal] {
        var files = [pollfd(fd: wake.reader, events: Int16(POLLIN), revents: 0), pollfd(fd: output, events: Int16(POLLIN), revents: 0),
                     pollfd(fd: errors, events: Int16(POLLIN), revents: 0), pollfd(fd: input, events: Int16(POLLOUT), revents: 0)]
        let milliseconds = Int32(min(limit / .milliseconds(1), 3_600_000).rounded(.up))
        guard poll(&files, nfds_t(files.count), milliseconds) > 0 else { return [] }
        if files[1].revents != 0 { Self.drain(&output, into: &kept) }
        if files[2].revents != 0 { Self.drain(&errors, into: &keptErrors) }
        if files[3].revents != 0 { feed() }
        return files[0].revents != 0 ? wake.received() : []
    }
    private static func drain(_ file: inout Int32, into output: inout CappedOutput) {
        var buffer = [UInt8](repeating: 0, count: 32_768)
        let count = read(file, &buffer, buffer.count)
        if count > 0 { output.append(buffer[..<count]) }
        else if count == 0 || (errno != EAGAIN && errno != EINTR) { close(file); file = -1 }
    }
    private mutating func feed() {
        let written = pending.withUnsafeBytes { write(input, $0.baseAddress, $0.count) }
        if written > 0 { pending = Data(pending.dropFirst(written)) }
        if pending.isEmpty || (written < 0 && errno != EAGAIN && errno != EINTR) { close(input); input = -1 }
    }
}
