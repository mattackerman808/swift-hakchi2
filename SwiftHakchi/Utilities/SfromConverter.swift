import Foundation

/// Converts raw SNES ROMs (.sfc / .smc) into the .sfrom container expected by
/// the SNES Classic's Canoe emulator (clover-canoe-shvc). Canoe cannot load a
/// raw ROM: it fails with error C7.
///
/// Layout (port of hakchi2-CE `SnesGame.MakeSfrom`):
///   [48-byte header 1][ROM bytes][48-byte header 2 (footer)]
enum SfromConverter {
    enum RomType: UInt8 {
        case loRom = 0x14
        case hiRom = 0x15
    }

    struct Result {
        let data: Data
        let romType: RomType
        let title: String
        /// 3 if the cartridge has battery-backed SRAM, 0 otherwise (same rule as hakchi2-CE)
        let saveCount: Int
    }

    enum ConversionError: Error, LocalizedError {
        case romTooSmall
        case unknownRomType

        var errorDescription: String? {
            switch self {
            case .romTooSmall: return "ROM is too small to be a SNES ROM"
            case .unknownRomType: return "Can't detect LoROM/HiROM, the ROM seems corrupted"
            }
        }
    }

    private static let headerSize = 48
    private static let superFxTypes: Set<UInt8> = [0x13, 0x14, 0x15, 0x1A]
    private static let dsp1Types: Set<UInt8> = [0x03, 0x05]
    private static let sa1Types: Set<UInt8> = [0x34, 0x35]

    static func convert(_ input: Data) throws -> Result {
        var rom = [UInt8](input)

        // Strip the 512-byte copier header (.smc) if present
        if rom.count % 1024 != 0 && rom.count > 512 {
            rom.removeFirst(512)
        }
        guard rom.count >= 0x8000 else { throw ConversionError.romTooSmall }

        let (header, romType) = try detectHeader(rom)

        var chip: UInt32 = 0
        var presetId: UInt16 = 0
        if superFxTypes.contains(header.romType) { chip = 0x0C }
        if dsp1Types.contains(header.romType) { presetId = 0x10BD }  // Super Mario Kart preset (DSP-1)
        if sa1Types.contains(header.romType) { presetId = 0x109C }   // Super Mario RPG preset (SA-1)

        let romSize = UInt32(rom.count)
        var out = Data(capacity: headerSize + rom.count + headerSize)

        // --- Header 1 (48 bytes, little-endian) ---
        let fileSize = romSize + UInt32(headerSize * 2)
        let romEnd = UInt32(headerSize) + romSize
        out.appendLE(UInt32(0x0000_0100))   // Unknown1
        out.appendLE(fileSize)               // FileSize
        out.appendLE(UInt32(0x30))           // Unknown2
        out.appendLE(romEnd)                 // RomEnd
        out.appendLE(fileSize)               // FooterStart
        out.appendLE(romEnd)                 // Header2 offset
        out.appendLE(fileSize)               // Header3
        out.appendLE(UInt32(0))              // Unknown3
        out.appendLE(romEnd + 27)            // Flags
        out.append(contentsOf: Array("WUP-XXXX".utf8))  // VCGameID
        out.appendLE(UInt32(0))              // Unknown4

        // --- ROM ---
        out.append(contentsOf: rom)

        // --- Header 2 / footer (48 bytes, packed, little-endian) ---
        out.append(60)                       // FPS
        out.appendLE(romSize)                // RomSize
        out.appendLE(UInt32(0))              // PcmSize
        out.appendLE(UInt32(0))              // FooterSize
        out.appendLE(presetId)               // PresetID
        out.append(2)                        // MaxControllers
        out.append(0x5A)                     // Volume
        out.append(romType.rawValue)         // RomType
        out.appendLE(chip)                   // Chip
        out.append(contentsOf: [UInt8](repeating: 0, count: 5))
        out.appendLE(UInt32(1))              // Unknown3
        out.appendLE(UInt32(1))              // Unknown4
        out.append(contentsOf: [UInt8](repeating: 0, count: 13))

        return Result(
            data: out,
            romType: romType,
            title: header.title,
            saveCount: header.sramSize > 0 ? 3 : 0
        )
    }

    // MARK: - Internal SNES header

    private struct RomHeader {
        let title: String
        let romMakeup: UInt8
        let romType: UInt8
        let sramSize: UInt8
        let checksumComplement: UInt16
        let checksum: UInt16

        var checksumValid: Bool {
            checksum != 0 && checksumComplement != 0 && (checksum ^ 0xFFFF) == checksumComplement
        }

        init?(rom: [UInt8], at offset: Int) {
            guard rom.count >= offset + 0x20 else { return nil }
            let titleBytes = Array(rom[offset..<offset + 21])
            if titleBytes.contains(0x00) || titleBytes.contains(0xFF) || titleBytes.first == 0x20 {
                title = ""
            } else {
                title = String(decoding: titleBytes, as: UTF8.self)
                    .trimmingCharacters(in: .whitespaces)
            }
            romMakeup = rom[offset + 0x15]
            romType = rom[offset + 0x16]
            sramSize = rom[offset + 0x18]
            checksumComplement = UInt16(rom[offset + 0x1C]) | UInt16(rom[offset + 0x1D]) << 8
            checksum = UInt16(rom[offset + 0x1E]) | UInt16(rom[offset + 0x1F]) << 8
        }

        /// Raw title bytes are printable ASCII
        static func isPrintable(rom: [UInt8], at offset: Int) -> Bool {
            guard rom.count >= offset + 21 else { return false }
            return rom[offset..<offset + 21].allSatisfy { $0 >= 31 && $0 <= 127 }
        }
    }

    /// LoROM/HiROM detection, same heuristics as hakchi2-CE `GetCorrectHeader`.
    private static func detectHeader(_ rom: [UInt8]) throws -> (RomHeader, RomType) {
        let lo = RomHeader(rom: rom, at: 0x7FC0)
        let hi = RomHeader(rom: rom, at: 0xFFC0)

        guard let lo else { throw ConversionError.unknownRomType }
        guard let hi else { return (lo, .loRom) }  // 32 KB ROM: only LoROM possible

        if lo.checksumValid && !hi.checksumValid { return (lo, .loRom) }
        if !lo.checksumValid && hi.checksumValid { return (hi, .hiRom) }
        if !lo.title.isEmpty && hi.title.isEmpty { return (lo, .loRom) }
        if lo.title.isEmpty && !hi.title.isEmpty { return (hi, .hiRom) }
        if lo.title == hi.title && (lo.romMakeup & 1) == 0 { return (lo, .loRom) }
        if lo.title == hi.title && (hi.romMakeup & 1) == 1 { return (hi, .hiRom) }

        let loPrintable = RomHeader.isPrintable(rom: rom, at: 0x7FC0)
        let hiPrintable = RomHeader.isPrintable(rom: rom, at: 0xFFC0)
        if loPrintable && !hiPrintable { return (lo, .loRom) }
        if !loPrintable && hiPrintable { return (hi, .hiRom) }

        throw ConversionError.unknownRomType
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt32) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    mutating func appendLE(_ value: UInt16) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
