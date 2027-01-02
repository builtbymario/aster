import AppKit
import AsterKit
import Foundation
import Testing
@testable import AsterMac

/// A folder that disappears with the test.
func withFolder<T>(_ body: (URL) async throws -> T) async throws -> T {
    let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "aster-test-" + UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    return try await body(folder)
}

@Suite struct InstallTests {
    @Test func theFoldersArePrivate() async throws {
        try await withFolder { base in
            let folders = AsterFolders(root: base.appending(path: "Aster", directoryHint: .isDirectory))
            try folders.prepare(); try folders.prepare()
            for folder in [folders.root, folders.recipes, folders.skills, folders.files, folders.remote] {
                #expect(try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int == 0o700)
            }
            #expect(folders.workspace.lastPathComponent == "aster.sqlite" && AsterFolders().root.path.hasSuffix("/Library/Application Support/Aster"))
        }
    }
    @Test func onlyOneCopyOfAsterHasTheWorkspace() async throws {
        try await withFolder { folder in
            var first = try SingleInstance.claim(folder)
            #expect(first != nil)
            #expect(try SingleInstance.claim(folder) == nil)
            first = nil
            #expect(try SingleInstance.claim(folder) != nil, "Free again when the first one ends")
        }
    }
    @Test func theLoginItemAnswersOutsideAnApp() { #expect([.off, .needsApproval].contains(LoginItem.state)) }
}

@Suite struct FileGrantsTests {
    @Test func grantsLastAndFollowTheFolder() async throws {
        try await withFolder { base in
            let store = ShelfStore(), folder = base.appending(path: "Clientes", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let added = try await FileGrants(store: store, home: base.appending(path: "casa")).add(folder, writable: false)
            _ = try await FileGrants(store: store, home: base.appending(path: "casa")).add(folder, writable: true)
            let grants = FileGrants(store: store, home: base.appending(path: "casa"))
            #expect(await grants.folders().map(\.id) == [added.id], "Adding it again only changes what may be done")
            #expect(await grants.grants().map(\.writable) == [true])
            let moved = base.appending(path: "Clientes 2026", directoryHint: .isDirectory)
            try FileManager.default.moveItem(at: folder, to: moved)
            #expect(await grants.grants().map(\.folder.lastPathComponent) == ["Clientes 2026"])
            try FileManager.default.removeItem(at: moved)
            #expect(await grants.folders().map(\.missing) == [true])
            #expect(await grants.grants().isEmpty)
            try await grants.remove(added.id)
            #expect(await grants.folders().isEmpty)
        }
    }
    @Test func placesTooBroadOrSensitiveAreRefused() async throws {
        let home = URL(fileURLWithPath: "/Users/ana", isDirectory: true)
        for path in ["/", "/Users", "/Users/ana", "/Users/ana/Library", "/Users/ana/Library/Mail", "/users/ANA/.ssh", "/System/Library", "/etc", "/Library/Preferences", "/Volumes", "/Users/ana/Library/Mobile Documents", "/Users/ana/Documents/../.ssh"] {
            #expect(FileGrants.refusal(URL(fileURLWithPath: path), home: home)?.code == .invalidInput, "\(path)")
        }
        for path in ["/Users/ana/Documents", "/Users/ana/Librarytests", "/Volumes/Disco/Fotos", "/Users/ana/Library/Mobile Documents/com~apple~CloudDocs/Trabajo", "/Users/Shared/x"] {
            #expect(FileGrants.refusal(URL(fileURLWithPath: path), home: home) == nil, "\(path)")
        }
        await #expect(throws: AsterError.self) { try await FileGrants(store: ShelfStore()).add(URL(fileURLWithPath: "/tmp/no-existe-\(UUID())"), writable: true) }
    }
}

@Suite @MainActor struct HotKeyTests {
    @Test func namesAreTheOnesOfMacOS() {
        #expect(HotKey.standard.title == "⌥Espacio" && HotKey(code: 122, modifiers: []).title == "F1")
        #expect(HotKey(code: 40, modifiers: [.command, .shift]).title.hasPrefix("⇧⌘"))
        #expect(HotKey(code: 0, modifiers: .shift).isUsable == false && HotKey(code: 0, modifiers: []).isUsable == false && HotKey(code: 122, modifiers: []).isUsable)
    }
    @Test func savesAndReadsItself() throws {
        let key = HotKey(code: 40, modifiers: [.command, .control])
        #expect(try JSONDecoder().decode(HotKey.self, from: JSONEncoder().encode(key)) == key)
    }
    @Test func conflictsKeepTheEarlierKey() throws {
        let keys = HotKeys(), rare = HotKey(code: 80, modifiers: [.control, .option, .shift, .command]), other = HotKey(code: 79, modifiers: [.control, .option, .shift, .command])
        try keys.register("dictate", rare) { _ in }
        try keys.register("estela", other) { _ in }
        #expect(throws: AsterError.self) { try keys.register("estela", rare) { _ in } }
        #expect(throws: AsterError.self) { try keys.register("estela", HotKey(code: 0, modifiers: .shift)) { _ in } }
        #expect(keys.key(of: "estela") == other)
        keys.unregister("dictate")
        try keys.register("estela", rare) { _ in }
        #expect(keys.key(of: "estela") == rare && keys.key(of: "dictate") == nil)
        keys.unregister("estela")
    }
}

@Suite @MainActor struct ClipboardTests {
    private func board() -> NSPasteboard { NSPasteboard(name: .init("aster-test-" + UUID().uuidString)) }
    @Test func textFilesAndSecrets() {
        let board = board(); defer { board.releaseGlobally() }
        board.clearContents()
        #expect(Clipboard.read(board) == .empty)
        Clipboard.write("hola", to: board)
        #expect(Clipboard.read(board) == .text("hola") && TextIntake(board)?.text == "hola")
        board.clearContents(); board.writeObjects([URL(fileURLWithPath: "/tmp/a.txt") as NSURL])
        #expect(Clipboard.read(board) == .files(["/tmp/a.txt"]) && TextIntake(board)?.files.map(\.path) == ["/tmp/a.txt"])
        board.clearContents(); board.setString("clave", forType: .string); board.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        #expect(Clipboard.read(board) == .secret)
    }
}
