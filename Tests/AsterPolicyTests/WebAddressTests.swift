import AsterKit
import Foundation
import Testing
@testable import AsterPolicy

@Suite struct WebAddressTests {
    @Test(arguments: ["http://127.0.0.1", "http://localhost", "http://LOCALHOST.", "http://api.localhost", "http://2130706433", "http://0x7f000001", "http://0x7f.1", "http://0177.0.0.1", "http://127.1", "http://127.0.1", "http://0", "http://0.0.0.0", "http://10.1.2.3", "http://172.16.0.1", "http://172.31.255.255",
                      "http://192.168.1.1", "http://169.254.169.254/latest/meta-data", "http://100.64.0.1", "http://[::1]", "http://[::]", "http://[fe80::1]", "http://[fe80::1%25en0]", "http://[fd00::1]", "http://[::ffff:127.0.0.1]", "http://[::ffff:7f00:1]", "http://[::127.0.0.1]", "http://[64:ff9b::7f00:1]",
                      "http://[2002:7f00:1::]", "http://[2001:db8::1]", "http://metadata.google.internal", "http://router", "http://nas.local", "http://x.home.arpa", "http://224.0.0.1", "http://255.255.255.255", "http://%31%32%37.0.0.1", "http://１２７.０.０.１", "http://127。0。0。1", "http://ⓛocalhost", "https:\\\\127.0.0.1",
                      "http:127.0.0.1", "http:///127.0.0.1", "http://1\t27.0.0.1", "http://192.0.2.1", "http://198.18.0.1"])
    func insideAddressesAreRefused(text: String) { #expect(WebAddressGuard().refusal(text) != nil) }

    @Test(arguments: ["ftp://example.com", "file:///etc/passwd", "javascript:alert(1)", "gopher://x.com", "https://user:pw@example.com", "https://example.com@evil.com", "https://", "http://256.1.1.1", "http://1.2.3.4.5", "nada", "", "http://exa mple.com", "https://example.com:99999", "http://a..", "http://<b>.com"])
    func brokenOrTrickyAddressesAreRefused(text: String) { #expect(WebAddressGuard().refusal(text) != nil) }

    @Test(arguments: ["https://example.com", "http://example.com:8080/a?b=http://127.0.0.1#c", "https://8.8.8.8", "https://[2606:4700::1111]/", "https://señal.es/ruta", "https://172.32.0.1", "https://example.com/@ana", "HTTPS://EXAMPLE.COM"])
    func publicAddressesPass(text: String) throws {
        #expect(WebAddressGuard().refusal(text) == nil)
        #expect(try WebAddressGuard().check(text).host() != nil)
    }

    @Test func namesThatPointInsideAreCaughtWhenResolved() {
        let web = WebAddressGuard()
        #expect(web.refusal("http://127.0.0.1.nip.io") == nil, "The name alone looks public")
        for address in ["127.0.0.1", "::1", "::ffff:10.0.0.1", "fe80::1%en0", "169.254.169.254", "", "garbage"] { #expect(web.refusal(resolved: address, for: "x.example.com") != nil, "\(address)") }
        for address in ["93.184.216.34", "2606:2800:220:1::1"] { #expect(web.refusal(resolved: address, for: "x.example.com") == nil) }
        let developer = WebAddressGuard(localHosts: ["localhost"])
        #expect(developer.refusal("http://localhost:3000") == nil && developer.refusal(resolved: "127.0.0.1", for: "localhost") == nil && developer.refusal("http://127.0.0.1") != nil)
    }

    @Test func companyListsApplyToTheRealHost() {
        var p = ManagedPolicy(); p.blockedWebHosts = ["evil.com", "señal.es"]
        let web = WebAddressGuard(policy: CompiledPolicy(p))
        for text in ["https://evil.com", "https://a.EVIL.com.", "https://ｅｖｉｌ.com", "https://e%76il.com", "https://ev\u{200B}il.com", "https://señal.es", "https://xn--seal-hqa.es"] { #expect(web.refusal(text) != nil, "\(text)") }
        #expect(web.refusal("https://notevil.com") == nil)
        #expect(throws: AsterError.self) { try web.check("https://evil.com") }
    }

    @Test func punycodeMatchesTheStandard() {
        for (text, code) in [("bücher", "bcher-kva"), ("münchen", "mnchen-3ya"), ("правда", "80aafi6cg"), ("他们为什么不说中文", "ihqwcrb4cv8a8dqg056pqjye"), ("señal", "seal-hqa")] {
            #expect(Punycode.encode(text) == code)
            #expect(Punycode.decode(code) == text)
        }
        for broken in ["99999999999", "\u{1}", "a-é", "zzzzzzzzzzzzzzzzzzzz"] { _ = Punycode.decode(broken) }
    }
}
