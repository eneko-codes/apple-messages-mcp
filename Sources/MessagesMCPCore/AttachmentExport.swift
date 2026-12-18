import Foundation

public enum AttachmentExportOutcome: Sendable, Equatable {
    case exported(destination: String)
    case notOnThisMac(reason: String)
    case refused(reason: String)
    case unknownID
    case failed(reason: String)
    case notReached
}

public struct AttachmentExportResult: Sendable, Equatable {
    public let attachmentID: Int64
    public let name: String?
    public let outcome: AttachmentExportOutcome

    public init(attachmentID: Int64, name: String?, outcome: AttachmentExportOutcome) {
        self.attachmentID = attachmentID
        self.name = name
        self.outcome = outcome
    }
}

struct AttachmentExporter: Sendable {
    let attachmentsRoot: URL
    let downloads: URL

    static var defaultAttachmentsRoot: URL {
        UserHome.url.appendingPathComponent("Library/Messages/Attachments", isDirectory: true)
    }

    static var defaultDownloads: URL {
        UserHome.url.appendingPathComponent("Downloads", isDirectory: true)
    }

    func export(_ record: AttachmentRecord) -> AttachmentExportOutcome {
        guard let stored = record.path, !stored.isEmpty else {
            return .notOnThisMac(reason: "the database records no file for this attachment")
        }
        let root = attachmentsRoot.resolvingSymlinksInPath().standardizedFileURL
        let source = URL(fileURLWithPath: stored).resolvingSymlinksInPath().standardizedFileURL
        guard source.path.hasPrefix(root.path + "/") else {
            return .refused(
                reason: "its file is not inside \(root.path), the only folder this tool copies from")
        }
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: source.path, isDirectory: &isDirectory) else {
            return .notOnThisMac(
                reason: "the file is not on this Mac: it was offloaded to iCloud or deleted")
        }
        guard !isDirectory.boolValue,
            (try? source.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        else {
            return .refused(reason: "its path is not a regular file")
        }

        let name = Self.fileName(record.transferName, fallback: source.lastPathComponent)
        let expected = (try? manager.attributesOfItem(atPath: source.path)[.size] as? NSNumber)?.intValue ?? 0
        do {
            let destination = try copy(source, named: name, expectedBytes: expected)
            return .exported(destination: destination.path)
        } catch ExportError.incomplete(let copied, let expected) {
            return .failed(reason: "the copy held \(copied) of \(expected) bytes and was discarded")
        } catch {
            return .failed(reason: error.localizedDescription)
        }
    }

    enum ExportError: Error, Equatable {
        case incomplete(copied: Int, expected: Int)
    }

    func copy(
        _ source: URL, named name: String, expectedBytes: Int, afterStaging: () -> Void = {}
    ) throws -> URL {
        let manager = FileManager.default
        let staging = downloads.appendingPathComponent(
            ".messages-export-\(UUID().uuidString)", isDirectory: false)
        defer { try? manager.removeItem(at: staging) }
        try manager.copyItem(at: source, to: staging)
        let copied = (try manager.attributesOfItem(atPath: staging.path)[.size] as? NSNumber)?.intValue ?? 0
        guard copied == expectedBytes else {
            throw ExportError.incomplete(copied: copied, expected: expectedBytes)
        }
        afterStaging()
        var number = 1
        while number <= Self.attempts {
            let destination = downloads.appendingPathComponent(Self.numbered(name, number))
            do {
                try manager.moveItem(at: staging, to: destination)
                return destination
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                number += 1
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    static let attempts = 10_000

    static func fileName(_ stored: String?, fallback: String) -> String {
        for candidate in [stored, fallback] {
            guard let candidate else { continue }
            let last = (candidate as NSString).lastPathComponent
                .unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
                .map(String.init).joined()
                .trimmingCharacters(in: .whitespaces)
            if !last.isEmpty, last != ".", last != ".." { return last }
        }
        return "attachment"
    }

    static func numbered(_ name: String, _ number: Int) -> String {
        guard number > 1 else { return name }
        let base = (name as NSString).deletingPathExtension
        let pathExtension = (name as NSString).pathExtension
        let stem = base.isEmpty ? name : base
        return pathExtension.isEmpty || base.isEmpty
            ? "\(name) \(number)" : "\(stem) \(number).\(pathExtension)"
    }
}
