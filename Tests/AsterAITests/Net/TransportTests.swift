import AsterKit
import Foundation
import Testing

@Suite(.serialized) struct TransportTests {
    @Test func deliversHeadersBeforeTheBodyAndReusesTheConnection() async throws {
        let gate = DispatchSemaphore(value: 0)
        let server = try LoopbackServer { _, write in
            _ = write(LoopbackServer.chunked)
            gate.wait()
            _ = write(LoopbackServer.chunk("data: uno\n\n")) && write(LoopbackServer.chunk("data: dos\n\n")) && write("0\r\n\r\n")
        }
        let transport = URLSessionTransport()
        for _ in 0..<3 {
            let (response, body) = try await transport.open(HTTPRequest("POST", try server.url("/stream"), body: Data("{}".utf8)))
            #expect(response.status == 200 && response.headers["content-type"] == "text/event-stream")
            gate.signal()
            var texts: [String] = []
            for try await event in body.serverSentEvents() { texts.append(event.text) }
            #expect(texts == ["uno", "dos"])
        }
        #expect(server.connections.current == 1)
    }

    @Test func sendsNoCookiesBack() async throws {
        let seen = Locked<[String?]>([])
        let server = try LoopbackServer { request, write in
            seen.withLock { $0.append(request.headers["cookie"]) }
            _ = write("HTTP/1.1 200 OK\r\nSet-Cookie: a=1\r\nContent-Length: 2\r\n\r\nok")
        }
        let transport = URLSessionTransport()
        for _ in 0..<2 { _ = try await transport.send(HTTPRequest("GET", try server.url("/"))) }
        #expect(seen.current == [nil, nil])
    }

    @Test func leavesRedirectsToTheCallerWhenAsked() async throws {
        let server = try LoopbackServer { request, write in
            _ = write(request.path == "/a" ? "HTTP/1.1 302 Found\r\nLocation: /b\r\nContent-Length: 0\r\n\r\n" : "HTTP/1.1 200 OK\r\nContent-Length: 1\r\n\r\nB")
        }
        let transport = URLSessionTransport()
        let (kept, _) = try await transport.send(HTTPRequest("GET", try server.url("/a"), followRedirects: false))
        #expect(kept.status == 302 && kept.headers["location"] == "/b")
        let (followed, body) = try await transport.send(HTTPRequest("GET", try server.url("/a")))
        #expect(followed.status == 200 && body == Data("B".utf8))
    }

    @Test func redirectsToAnotherOriginLoseTheKeys() async throws {
        let seen = Locked<[String: String]>([:])
        let other = try LoopbackServer { request, write in
            seen.withLock { $0 = request.headers }
            _ = write("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n")
        }
        let target = try other.url("/").absoluteString
        let server = try LoopbackServer { _, write in _ = write("HTTP/1.1 302 Found\r\nLocation: \(target)\r\nContent-Length: 0\r\n\r\n") }
        _ = try await URLSessionTransport().send(HTTPRequest("GET", try server.url("/"), headers: ["x-api-key": "secreto", "Accept": "text/plain"]))
        #expect(seen.current["x-api-key"] == nil && seen.current["accept"] == "text/plain")
    }

    @Test func cancellingTheReaderClosesTheConnection() async throws {
        let (closed, signal) = AsyncStream.makeStream(of: Void.self)
        let server = try LoopbackServer { _, write in
            _ = write(LoopbackServer.chunked)
            while write(LoopbackServer.chunk("data: x\n\n")) { usleep(2000) }
            signal.yield()
        }
        let transport = URLSessionTransport()
        let url = try server.url("/")
        let (started, first) = AsyncStream.makeStream(of: Void.self)
        let reading = Task {
            let (_, body) = try await transport.open(HTTPRequest("GET", url))
            for try await _ in body { first.yield() }
            // The stream may end quietly when its reader is cancelled.
            try Task.checkCancellation()
        }
        for await _ in started { break }
        reading.cancel()
        await #expect(throws: CancellationError.self) { try await reading.value }
        for await _ in closed { break }
    }

    @Test func aCancelledDownloadIsNeverTakenForAWholeOne() async throws {
        let (started, first) = AsyncStream.makeStream(of: Void.self)
        let server = try LoopbackServer { _, write in
            _ = write(LoopbackServer.chunked)
            while write(LoopbackServer.chunk("medio")) { first.yield(); usleep(2000) }
        }
        let request = HTTPRequest("GET", try server.url("/"))
        let reading = Task { try await URLSessionTransport().send(request).1 }
        for await _ in started { break }
        reading.cancel()
        await #expect(throws: (any Error).self) { try await reading.value }
    }

    @Test func droppingTheBodyClosesTheConnection() async throws {
        let (closed, signal) = AsyncStream.makeStream(of: Void.self)
        let server = try LoopbackServer { _, write in
            _ = write(LoopbackServer.chunked)
            while write(LoopbackServer.chunk("data: x\n\n")) { usleep(2000) }
            signal.yield()
        }
        let transport = URLSessionTransport()
        do { let (_, body) = try await transport.open(HTTPRequest("GET", try server.url("/"))); for try await _ in body { break } }
        for await _ in closed { break }
    }

    @Test func aSlowReaderGetsEverythingInOrder() async throws {
        let line = String(repeating: "0123456789abcdef", count: 4096)
        let requests = Locked(0)
        let server = try LoopbackServer { _, write in
            requests.withLock { $0 += 1 }
            _ = write(LoopbackServer.chunked)
            for _ in 0..<96 { guard write(LoopbackServer.chunk(line)) else { return } }
            _ = write("0\r\n\r\n")
        }
        let (_, body) = try await URLSessionTransport().open(HTTPRequest("GET", try server.url("/")))
        try await Task.sleep(for: .milliseconds(100))
        var received = Data()
        for try await chunk in body { received.append(chunk) }
        #expect(requests.current == 1)
        #expect(received.count == 96 * line.utf8.count)
        #expect(received == Data(String(repeating: line, count: 96).utf8))
    }

    @Test func silenceEndsInATimeout() async throws {
        let gate = DispatchSemaphore(value: 0)
        let server = try LoopbackServer { _, write in _ = write(LoopbackServer.chunked) && write(LoopbackServer.chunk("a")); gate.wait() }
        defer { gate.signal() }
        let error = await #expect(throws: AsterError.self) {
            let (_, body) = try await URLSessionTransport().open(HTTPRequest("GET", try server.url("/"), idleTimeout: 1))
            for try await _ in body {}
        }
        #expect(error?.code == .timeout)
    }

    @Test func aClosedPortSaysWhatToCheck() async throws {
        let url = try LoopbackServer { _, _ in }.url("/")
        try await Task.sleep(for: .milliseconds(20))
        let error = await #expect(throws: AsterError.self) { try await URLSessionTransport().send(HTTPRequest("GET", url)) }
        #expect(error?.code == .network && error?.message.contains("127.0.0.1") == true)
    }

    @Test func refusesOtherSchemes() async throws {
        let url = try #require(URL(string: "file:///etc/passwd"))
        let error = await #expect(throws: AsterError.self) { try await URLSessionTransport().send(HTTPRequest("GET", url)) }
        #expect(error?.code == .invalidInput)
    }
}
