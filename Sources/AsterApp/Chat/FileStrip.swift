import AsterKit
import ImageIO
import SwiftUI

/// The pictures and files of a message. A click opens a quick look, never the file's own app.
struct FileStrip: View {
    var files: [TranscriptRow.File]
    var message: UUID
    var chat: ChatModel
    var state: TranscriptState
    var trailing = false
    var body: some View {
        Flow(spacing: Theme.Space.s, trailing: trailing) {
            ForEach(files) { file in
                Button { show(file) } label: {
                    if file.isImage, let blob = chat.blob(file, in: message) { Thumbnail(data: blob.data, side: trailing ? 88 : 200) } else { FileChip(name: file.name, bytes: file.bytes) }
                }
                .buttonStyle(.plain).help(file.name).accessibilityLabel(LF("Ver %@", file.name))
            }
        }
    }
    private func show(_ file: TranscriptRow.File) {
        guard let blob = chat.blob(file, in: message) else { return }
        do { state.preview = try PreviewFile.write(blob) } catch { chat.composer.problem = error.localizedDescription }
    }
}

struct FileChip: View {
    var name: String, bytes: Int
    var body: some View {
        HStack(spacing: Theme.Space.s) {
            Image(systemName: symbol).foregroundStyle(Theme.inkSoft).frame(width: 16)
            VStack(alignment: .leading, spacing: 0) {
                Text(name).font(Theme.body).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
                Text(Format.bytes(bytes)).font(Theme.caption).foregroundStyle(Theme.inkSoft).monospacedDigit()
            }
        }
        .padding(.horizontal, Theme.Space.m).frame(minWidth: 120, maxWidth: 240, minHeight: 44, alignment: .leading)
        .background(Theme.raised, in: .rect(cornerRadius: Theme.Radius.card)).overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Theme.line))
    }
    private var symbol: String {
        switch (name as NSString).pathExtension.lowercased() {
        case "pdf", "doc", "docx", "txt", "md": "doc.text"
        case "csv", "xls", "xlsx", "numbers": "tablecells"
        case "mp3", "wav", "m4a": "waveform"
        case "zip": "doc.zipper"
        default: "doc"
        }
    }
}

/// A picture decoded at the size it is shown, away from the main thread.
struct Thumbnail: View {
    var data: Data
    var side: CGFloat
    @State private var image: CGImage?
    @Environment(\.displayScale) private var scale
    var body: some View {
        Group {
            if let image { Image(decorative: image, scale: scale).resizable().scaledToFill() } else { Theme.raised }
        }
        .frame(width: side, height: side).clipShape(.rect(cornerRadius: Theme.Radius.card)).overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Theme.line))
        .contentShape(.rect)
        .task(id: data.count) { image = await Self.decode(data, pixels: Int(side * scale)) }
    }
    @concurrent private static func decode(_ data: Data, pixels: Int) async -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: pixels * 2] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }
}

/// Writes a blob where the quick look can read it. The system empties this folder.
enum PreviewFile {
    static func write(_ blob: Blob) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Aster/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The name comes from outside: only its last part, so it cannot leave the folder.
        let name = (blob.name as NSString).lastPathComponent
        let file = folder.appending(path: name.isEmpty || name == "/" || name == ".." ? "archivo" : name)
        try blob.data.write(to: file, options: .completeFileProtectionUnlessOpen)
        return file
    }
}
