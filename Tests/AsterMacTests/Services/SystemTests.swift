import AsterKit
import AsterPulse
import Darwin
import Foundation
import Testing
@testable import AsterMac

@Suite struct ProcessRunnerTests {
    private func shell(_ script: String, timeout: Duration = .seconds(20), limit: Int = 64_000, input: Data = Data(), directory: String? = nil) async throws -> ProcessResult {
        try await ProcessRunner.run(ProcessRequest(executable: "/bin/zsh", arguments: ["-c", script], directory: directory, input: input, timeout: timeout, outputLimit: limit))
    }
    private func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

    @Test func returnsBothStreamsAndTheExitCode() async throws {
        let result = try await shell("echo hola; echo mal >&2; exit 3")
        #expect(result.text == "hola\n" && result.errorText == "mal\n" && result.status == 3 && !result.timedOut)
    }
    @Test func theProgramSeesOnlyTheGivenEnvironment() async throws {
        setenv("ASTER_TEST_SECRET", "no", 1); defer { unsetenv("ASTER_TEST_SECRET") }
        let result = try await shell("env; pwd", directory: "/usr/bin")
        #expect(!result.text.contains("ASTER_TEST_SECRET") && result.text.contains("HOME=") && result.text.hasSuffix("/usr/bin\n"))
    }
    @Test func aLargeInputAndOutputDoNotBlock() async throws {
        let input = Data(repeating: UInt8(ascii: "a"), count: 1_000_000)
        let result = try await shell("cat", limit: 100, input: input)
        #expect(result.status == 0 && result.omitted == 1_000_000 - 100)
    }
    @Test func aTimeoutKillsTheWholeGroup() async throws {
        let result = try await shell("sleep 300 & echo $!; trap '' TERM; sleep 300", timeout: .milliseconds(300))
        let child = try #require(pid_t(result.text.trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(result.timedOut && result.status == 128 + SIGKILL && result.seconds < 10)
        #expect(!isAlive(child))
    }
    @Test func nothingIsLeftBehindWhenTheCommandEnds() async throws {
        let result = try await shell("sleep 300 & echo $!")
        let child = try #require(pid_t(result.text.trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(!result.timedOut && result.seconds < 10)
        for _ in 0..<200 where isAlive(child) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!isAlive(child))
    }
    @Test func cancellingEndsItAtOnce() async throws {
        let started = ContinuousClock.now
        let task = Task { try await shell("sleep 300") }
        try await Task.sleep(for: .milliseconds(100)); task.cancel()
        let result = try? await task.value
        #expect(ContinuousClock.now - started < .seconds(10) && result?.status != 0)
    }
    @Test func aMissingProgramIsAnError() async {
        await #expect(throws: AsterError.self) { try await ProcessRunner.run(ProcessRequest(executable: "/no/existe")) }
    }
}

@Suite struct AppleScriptRunnerTests {
    @Test func textSurvivesTheRoundTrip() async throws {
        let text = "Ñandú \"entre comillas\" \\ barra\ncon líneas\ty 👩‍💻 -- not a comment"
        #expect(try await AppleScriptRunner().run("return my clean(\(AppleScript.literal(text)))", app: "x") == text)
    }
    @Test func anAppCannotForgeAField() async throws {
        let output = try await AppleScriptRunner().run("return my clean(\"a\" & character id 31 & \"b\" & character id 30 & \"c\")", app: "x")
        #expect(output == "a b c")
    }
    @Test func datesAreStamped() async throws {
        let output = try await AppleScriptRunner().run("set d to current date\nreturn my stamp(d)", app: "x")
        let date = try #require(AppleScript.date(output))
        #expect(abs(date.timeIntervalSinceNow) < 60)
    }
    @Test func errorsBecomeAsterErrors() async {
        await #expect { try await AppleScriptRunner().run("error \"x\" number -1728", app: "Mail") } throws: { ($0 as? AsterError)?.code == .notFound }
        await #expect { try await AppleScriptRunner().run("delay 60", app: "Mail", timeout: .milliseconds(200)) } throws: { ($0 as? AsterError)?.code == .timeout }
    }
}

@Suite struct PulseHostTests {
    @Test func awayWinsOverBusy() {
        #expect(PresenceFacts().presence(awayAfter: 300) == .active)
        #expect(PresenceFacts(locked: true, microphoneInUse: true).presence(awayAfter: 300) == .away)
        #expect(PresenceFacts(idleSeconds: 900, presenting: true).presence(awayAfter: 300) == .busy, "Somebody presenting does not touch the keyboard")
        #expect(PresenceFacts(idleSeconds: 301).presence(awayAfter: 300) == .away)
        #expect(PresenceFacts(focusOn: true).presence(awayAfter: 300) == .busy)
        #expect(PresenceReader.isPresenting(processes: ["coreaudiod", "zoom.us"]) && !PresenceReader.isPresenting(processes: ["Safari", "caffeinate"]))
    }
    @Test func theNetworkOnlyCountsWhenItComesBack() {
        var gate = NetworkGate()
        #expect([true, true, false, false, true, true].map { gate.cameBack(online: $0) } == [false, false, false, false, true, false])
        var offline = NetworkGate()
        #expect([false, true].map { offline.cameBack(online: $0) } == [false, true])
    }
    @Test func sleepsUntilTheDateAndStopsWhenCancelled() async throws {
        let host = MacPulseHost()
        try await host.sleep(until: Date(timeIntervalSinceNow: -5), tolerance: 0)
        let started = Date()
        try await host.sleep(until: started.addingTimeInterval(0.05), tolerance: 0)
        #expect(Date().timeIntervalSince(started) >= 0.045)
        let long = Task { try await host.sleep(until: .distantFuture, tolerance: 60) }
        try await Task.sleep(for: .milliseconds(20)); long.cancel()
        await #expect(throws: CancellationError.self) { try await long.value }
    }
    @Test func readsThisMac() async {
        let host = MacPulseHost()
        _ = await host.power(); _ = await host.presence()
        #expect(await !host.notificationsAllowed(), "Tests run outside an app bundle")
        let changes = host.environmentChanges()
        var iterator = changes.makeAsyncIterator()
        NotificationCenter.default.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        #expect(await iterator.next() != nil)
    }
}

@Suite struct FileWatcherTests {
    @Test func reportsAChangeInAFolder() async throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("aster-watch-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let watcher = FileWatcher(paths: { [folder.path] }, latency: 0.05, includesOwnChanges: true)
        let changes = watcher.changes()
        let writer = Task {
            // FSEvents starts reporting a moment after the stream starts.
            for number in 0..<50 { try await Task.sleep(for: .milliseconds(100)); try Data("x".utf8).write(to: folder.appendingPathComponent("nota\(number).txt")) }
        }
        defer { writer.cancel() }
        for await paths in changes where paths.contains(where: { $0.contains("nota") }) { return }
        Issue.record("No change was reported")
    }
}
