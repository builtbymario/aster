import AsterKit
import Foundation
import Testing
@testable import AsterAI

@Suite struct JSONRPCProcessTests {
    private func start(_ folder: ProgramFolder, _ script: String, clock: any Clock<Duration> = NeverClock(), lineLimit: Int = 1 << 20, handlers: JSONRPCProcess.Handlers = .init()) throws -> JSONRPCProcess {
        let path = try folder.program("agent", script)
        // `sh` reads its script while it runs, so the folder must last as long as the process.
        var handlers = handlers
        let closed = handlers.closed
        handlers.closed = { withExtendedLifetime(folder) { closed() } }
        return try JSONRPCProcess(ProcessLaunch(executable: path, environment: ["HOME": folder.url.path, "PATH": "/usr/bin:/bin"], directory: folder.url.path),
                                  options: .init(name: "Prueba", lineLimit: lineLimit, clock: clock), handlers: handlers)
    }

    @Test func matchesAnswersInAnyOrderAndSkipsWhatIsNotJSON() async throws {
        let folder = try ProgramFolder(), seen = Locked<[String]>([])
        let rpc = try start(folder, """
        echo 'Welcome to the agent'
        read a; read b
        echo '{"method":"note","params":{"n":1}}'
        echo '{broken'
        echo '{"jsonrpc":"2.0","id":2,"result":"second"}'
        echo '{"error":{"code":-32000,"message":"Authentication required"},"id":1}'
        read c
        """, handlers: .init(notification: { method, _ in seen.withLock { $0.append(method) } }))
        let first = Task { try await rpc.request("one") }
        // The ids follow the order of the calls.
        while rpc.sent < 1 { await Task.yield() }
        #expect(try await rpc.request("two") == "second" && seen.current == ["note"])
        await #expect(throws: RPCError(code: -32000, message: "Authentication required")) { try await first.value }
        rpc.stop()
        await rpc.waitUntilClosed()
    }
    @Test func answersTheProgramsQuestionsWithoutStoppingTheRest() async throws {
        let folder = try ProgramFolder(), gate = Latch<Void>()
        let rpc = try start(folder, """
        read a
        echo '{"jsonrpc":"2.0","id":"q1","method":"ask","params":{}}'
        echo '{"jsonrpc":"2.0","id":7,"method":"unknown"}'
        read answer; echo "$answer" >> "$HOME/log"
        echo '{"jsonrpc":"2.0","id":1,"result":true}'
        read answer; echo "$answer" >> "$HOME/log"
        echo '{"jsonrpc":"2.0","method":"done"}'
        read end
        """, handlers: .init(notification: { _, _ in gate.resolve(()) }, request: { method, _ in
            guard method == "ask" else { throw RPCError.methodNotFound(method) }
            await gate.wait()
            return ["yes": true]
        }))
        #expect(try await rpc.request("go") == true)
        gate.resolve(())
        while folder.log.count < 2 { try await Task.sleep(for: .milliseconds(2)) }
        let answers = try folder.log.map { try JSONValue(parsing: $0) }
        #expect(answers[0]["id"] == 7 && answers[0].at("error", "code") == -32601)
        #expect(answers[1]["id"] == "q1" && answers[1].at("result", "yes") == true && answers[1]["jsonrpc"] == "2.0")
        rpc.stop()
    }
    @Test func aCrashFailsEveryCallWithWhatItSaid() async throws {
        let closed = Locked(0)
        let rpc = try start(ProgramFolder(), "read a; read b; printf '\\033[31mno disk space\\033[0m\\n' >&2; exit 3", handlers: .init(closed: { closed.withLock { $0 += 1 } }))
        let calls = ["one", "two"].map { method in Task { try await rpc.request(method, timeout: nil) } }
        for call in calls {
            guard case .failure(let error as AsterError) = await call.result else { Issue.record("it should fail"); continue }
            #expect(error.code == .server && error.message.contains("no disk space") && !error.message.contains("\u{1B}"))
        }
        #expect(await errorCode { _ = try await rpc.request("late") } == .server)
        #expect(closed.current == 1)
    }
    @Test func limitsTheWaitAndTheSizeOfALine() async throws {
        let slow = try start(ProgramFolder(), "read a; read b", clock: ImmediateClock())
        #expect(await errorCode { _ = try await slow.request("never") } == .timeout)
        slow.stop()
        let endless = try start(ProgramFolder(), "read a; while :; do printf 'xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx'; done", lineLimit: 10_000)
        #expect(await errorCode { _ = try await endless.request("go", timeout: nil) } == .server)
    }
    @Test func cancellingACallLeavesTheOthersAlone() async throws {
        let rpc = try start(ProgramFolder(), "read a; read b; echo '{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":1}'; read c")
        let lost = Task { try await rpc.request("one", timeout: nil) }
        while rpc.sent < 1 { await Task.yield() }
        lost.cancel()
        await #expect(throws: CancellationError.self) { try await lost.value }
        #expect(try await rpc.request("two") == 1)
        rpc.stop()
    }
    @Test func makesAFastProgramWait() async throws {
        let count = Locked(0), gate = Latch<Void>()
        let path = try ProgramFolder(), script = "read a; i=0; while [ $i -lt 3000 ]; do echo '{\"jsonrpc\":\"2.0\",\"method\":\"tick\"}'; i=$((i+1)); done; echo '{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":true}'; read b"
        let rpc = try start(path, script, handlers: .init(notification: { _, _ in await gate.wait(); count.withLock { $0 += 1 } }))
        let end = Task { try await rpc.request("go", timeout: nil) }
        while rpc.sent < 1 { await Task.yield() }
        #expect(count.current == 0)
        gate.resolve(())
        #expect(try await end.value == true)
        #expect(count.current == 3000)
        rpc.stop()
    }
    @Test func endsAProgramThatWillNotLeaveAndItsChildren() async throws {
        let folder = try ProgramFolder()
        let rpc = try start(folder, """
        trap '' TERM
        sleep 600 &
        echo $! >> "$HOME/log"
        echo '{"jsonrpc":"2.0","id":1,"result":true}'
        while :; do sleep 600; done
        """, clock: ImmediateClock())
        // With this clock the call may time out first: only the end matters here.
        _ = try? await rpc.request("hello", timeout: nil)
        rpc.stop()
        await rpc.waitUntilClosed()
        let child = try #require(folder.log.first.flatMap(Int32.init))
        // A killed child stays listed until init collects it, which a busy machine may delay.
        var tries = 0
        while Self.isRunning(child), tries < 10_000 { tries += 1; try await Task.sleep(for: .milliseconds(2)) }
        #expect(!Self.isRunning(child))
    }
    private static func isRunning(_ pid: Int32) -> Bool {
        guard kill(pid, 0) == 0 else { return false }
        let state = (try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8))?.split(separator: ")").last?.split(separator: " ").first
        return state != "Z"
    }
    @Test func reportsAProgramThatCannotStart() throws {
        #expect(throws: AsterError.self) { try JSONRPCProcess(ProcessLaunch(executable: "/nowhere/agent"), options: .init(name: "Nada"), handlers: .init()) }
    }
}

@Suite struct ProgramsTests {
    @Test func findsProgramsAndGivesThemACleanEnvironment() throws {
        let folder = try ProgramFolder(), path = try folder.program("agent", "")
        let programs = Programs(environment: folder.environment.merging(["PATH": ".:relative:" + folder.url.path + "/bin", "OPENAI_API_KEY": "sk", "LC_ALL": "es_ES"]) { $1 })
        #expect(programs.find(["missing", "agent"]) == path && programs.find(["missing"]) == nil)
        let environment = programs.environment(for: path, adding: ["EXTRA": "1"])
        #expect(environment["SECRET_KEY"] == nil && environment["OPENAI_API_KEY"] == nil && environment["EXTRA"] == "1" && environment["LC_ALL"] == "es_ES")
        #expect(environment["PATH"]?.hasPrefix(folder.url.path + "/bin:") == true && environment["PATH"]?.contains("relative") == false)
        #expect(!Programs.canRun(folder.url.path) && !Programs.canRun("agent"))
    }
}
