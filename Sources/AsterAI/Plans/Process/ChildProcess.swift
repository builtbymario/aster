import AsterKit
import Foundation
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

struct ProcessLaunch: Sendable, Hashable {
    /// Absolute path.
    var executable: String
    var arguments: [String] = []
    /// The whole environment: nothing is inherited, so Aster's own variables never reach an agent.
    var environment: [String: String] = [:]
    var directory: String?
}

/// A child in its own process group with three pipes. It is ended whole: what it started dies with it.
final class ChildProcess: @unchecked Sendable {
    // Safe to share: `state` and `input` are only touched while `lock` is held; the rest never changes.
    private enum State { case running, exited(Int32) }
    private let lock = NSLock()
    private var state = State.running
    private var input: Int32
    let output: Int32
    let errors: Int32
    private let pid: pid_t

    /// `onExit` runs once, on a background thread, after the whole group is gone.
    init(_ launch: ProcessLaunch, onExit: @escaping @Sendable (Int32) -> Void) throws {
        let name = (launch.executable as NSString).lastPathComponent
        let failure = AsterError(.internalError, LF("No se ha podido abrir «%@». Comprueba que está bien instalado.", name))
        var pipes: [Int32] = []
        // The descriptors are created and marked close-on-exec under the same lock as the launch, so
        // two agents that start together do not inherit each other's pipes (macOS has no `pipe2`).
        let child: pid_t? = Self.launching.withLock { _ in
            for _ in 0..<3 {
                var ends: [Int32] = [0, 0]
                guard pipe(&ends) == 0 else { return nil }
                pipes += ends
                for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
            }
            return Self.spawn(launch, input: pipes[0], output: pipes[3], errors: pipes[5])
        }
        guard let child else { pipes.forEach { close($0) }; throw failure }
        pid = child; input = pipes[1]; output = pipes[2]; errors = pipes[4]
        for end in [pipes[0], pipes[3], pipes[5]] { close(end) }
        #if !canImport(Glibc)
        _ = fcntl(input, F_SETNOSIGPIPE, 1)
        #endif
        Self.alive.withLock { _ = $0.insert(child) }
        _ = Self.endsWithAster
        Thread.detachNewThread { [self] in onExit(waitForExit()) }
    }

    private static let launching = Locked(())
    private static func spawn(_ launch: ProcessLaunch, input: Int32, output: Int32, errors: Int32) -> pid_t? {
        #if canImport(Glibc)
        var actions = posix_spawn_file_actions_t(), attributes = posix_spawnattr_t()
        let closesRest: Int32 = 0
        #else
        var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        let closesRest = POSIX_SPAWN_CLOEXEC_DEFAULT
        #endif
        posix_spawn_file_actions_init(&actions); posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }
        posix_spawn_file_actions_adddup2(&actions, input, 0)
        posix_spawn_file_actions_adddup2(&actions, output, 1)
        posix_spawn_file_actions_adddup2(&actions, errors, 2)
        if let directory = launch.directory { posix_spawn_file_actions_addchdir_np(&actions, directory) }
        #if canImport(Glibc)
        posix_spawn_file_actions_addclosefrom_np(&actions, 3)
        #endif
        // Its own group, to end it whole, and default signals whatever this thread has blocked.
        var every = sigset_t(), none = sigset_t()
        sigfillset(&every); sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attributes, &every); posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setpgroup(&attributes, 0)
        let flags = Int32(POSIX_SPAWN_SETPGROUP) | Int32(POSIX_SPAWN_SETSIGDEF) | Int32(POSIX_SPAWN_SETSIGMASK) | Int32(closesRest)
        posix_spawnattr_setflags(&attributes, Int16(flags))
        let arguments = ([launch.executable] + launch.arguments).map { strdup($0) } + [nil]
        let environment = launch.environment.map { strdup($0.key + "=" + $0.value) } + [nil]
        defer { (arguments + environment).forEach { free($0) } }
        var child: pid_t = 0
        return posix_spawn(&child, launch.executable, &actions, &attributes, arguments, environment) == 0 ? child : nil
    }

    // MARK: Ending

    private func waitForExit() -> Int32 {
        // Waits without collecting the exit code: the pid stays reserved until the group is killed,
        // so a signal can never reach an unrelated process that got the same number.
        var info = siginfo_t()
        while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) != 0, errno == EINTR {}
        kill(-pid, SIGKILL)
        var status: Int32 = 0
        lock.withLock {
            while waitpid(pid, &status, 0) < 0, errno == EINTR {}
            let signal = status & 0x7f
            status = signal == 0 ? (status >> 8) & 0xff : 128 + signal
            state = .exited(status)
        }
        Self.alive.withLock { _ = $0.remove(pid) }
        return status
    }
    /// Asks the group to end, or ends it without asking.
    func signal(force: Bool) {
        lock.withLock { if case .running = state { kill(-pid, force ? SIGKILL : SIGTERM) } }
    }
    var exitStatus: Int32? { lock.withLock { if case .exited(let status) = state { return status }; return nil } }

    /// Groups still running, for the exit of Aster itself.
    private static let alive = Locked<Set<pid_t>>([])
    /// Registered with the first launch. Agents end by themselves when their input closes, but not all of them do.
    private static let endsWithAster: Void = { atexit { ChildProcess.endAll() } }()
    static func endAll() { for pid in alive.current { kill(-pid, SIGKILL) } }

    // MARK: Input

    /// Writes everything, waiting while the child is not reading. False once it is gone. Blocks: call it off the cooperative pool.
    func write(_ data: Data) -> Bool {
        let descriptor = lock.withLock { input }
        guard descriptor >= 0 else { return false }
        return data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = Self.writeQuietly(descriptor, bytes.baseAddress.map { $0 + sent }, bytes.count - sent)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                sent += count
            }
            return true
        }
    }
    /// End of input, which well-behaved servers take as the order to leave. Same thread as `write`.
    func closeInput() {
        let descriptor = lock.withLock { let current = input; input = -1; return current }
        if descriptor >= 0 { close(descriptor) }
    }
    private static func writeQuietly(_ descriptor: Int32, _ bytes: UnsafeRawPointer?, _ count: Int) -> Int {
        #if canImport(Glibc)
        // Linux cannot turn SIGPIPE off for one pipe: block it here and collect it if the child has gone.
        var pipe = sigset_t(), earlier = sigset_t()
        sigemptyset(&pipe); sigaddset(&pipe, SIGPIPE)
        pthread_sigmask(SIG_BLOCK, &pipe, &earlier)
        let written = Glibc.write(descriptor, bytes, count), problem = errno
        if written < 0, problem == EPIPE { var now = timespec(); _ = sigtimedwait(&pipe, nil, &now) }
        pthread_sigmask(SIG_SETMASK, &earlier, nil)
        errno = problem
        return written
        #else
        return Darwin.write(descriptor, bytes, count)
        #endif
    }
}
