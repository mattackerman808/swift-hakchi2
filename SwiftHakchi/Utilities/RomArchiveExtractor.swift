import Foundation
import SWCompression

/// Extracts the ROM out of a .zip / .7z archive at import time, like hakchi2-CE.
/// Storing the bare ROM (instead of the archive) keeps everything downstream
/// working unchanged: CRC32 database matching, the .desktop exec line and the
/// SNES .sfrom conversion at sync.
enum RomArchiveExtractor {
    static let archiveExtensions: Set<String> = ["zip", "7z"]

    /// ROM extensions looked for inside an archive
    static let romExtensions: Set<String> = [
        "nes", "fds", "unf", "unif",
        "sfc", "smc", "fig", "swc",
        "md", "gen", "smd", "bin",
        "gb", "gbc", "gba", "n64", "z64", "v64",
    ]

    enum ExtractionError: Error, LocalizedError {
        case noRomFound(String)

        var errorDescription: String? {
            switch self {
            case .noRomFound(let name): return "No ROM file found in archive \(name)"
            }
        }
    }

    static func isArchive(_ url: URL) -> Bool {
        archiveExtensions.contains(url.pathExtension.lowercased())
    }

    /// Extracts the first ROM found in the archive into `directory` and returns its URL.
    static func extractROM(from archiveURL: URL, to directory: URL) throws -> URL {
        let data = try Data(contentsOf: archiveURL, options: .mappedIfSafe)

        let entries: [(name: String, isFile: Bool, data: Data?)]
        if archiveURL.pathExtension.lowercased() == "7z" {
            entries = try SevenZipContainer.open(container: data)
                .map { ($0.info.name, $0.info.type == .regular, $0.data) }
        } else {
            entries = try ZipContainer.open(container: data)
                .map { ($0.info.name, $0.info.type == .regular, $0.data) }
        }

        let romEntry = entries
            .filter { $0.isFile && !isJunk($0.name) }
            .first { romExtensions.contains(($0.name as NSString).pathExtension.lowercased()) }

        guard let romEntry, let romData = romEntry.data, !romData.isEmpty else {
            throw ExtractionError.noRomFound(archiveURL.lastPathComponent)
        }

        // Archive entry names may contain folders: keep only the file name
        let fileName = (romEntry.name as NSString).lastPathComponent
        let destination = directory.appendingPathComponent(fileName)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try romData.write(to: destination)
        return destination
    }

    /// macOS metadata files that zips created by Finder carry along
    private static func isJunk(_ name: String) -> Bool {
        name.hasPrefix("__MACOSX/") || (name as NSString).lastPathComponent.hasPrefix("._")
    }
}
