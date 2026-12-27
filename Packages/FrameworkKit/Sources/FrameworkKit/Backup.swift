import CommonCrypto
import Compression
import CryptoKit
import Foundation

// MARK: - Archive model

/// Everything in one or more assessments, independent of the app's storage layer.
public struct BackupArchive: Codable, Sendable, Equatable {
    public static let currentFormatVersion = 1

    public var formatVersion: Int
    public var createdAt: Date
    public var appVersion: String
    public var assessments: [AssessmentRecord]

    public init(createdAt: Date = Date(), appVersion: String, assessments: [AssessmentRecord]) {
        self.formatVersion = Self.currentFormatVersion
        self.createdAt = createdAt
        self.appVersion = appVersion
        self.assessments = assessments
    }
}

public struct AssessmentRecord: Codable, Sendable, Equatable {
    public var id: UUID
    public var name: String
    public var organization: String
    public var notes: String
    public var createdAt: Date
    public var updatedAt: Date
    public var enabledFrameworkIDs: [String]
    public var scopes: [String: ScopeSelection]
    public var csfCurrentTier: Int?
    public var csfTargetTier: Int?
    public var responses: [ResponseRecord]
    public var parameterValues: [ParameterValueRecord]
    public var evidence: [EvidenceRecord]

    public init(id: UUID, name: String, organization: String, notes: String, createdAt: Date, updatedAt: Date,
                enabledFrameworkIDs: [String], scopes: [String: ScopeSelection], csfCurrentTier: Int?,
                csfTargetTier: Int?, responses: [ResponseRecord], parameterValues: [ParameterValueRecord],
                evidence: [EvidenceRecord]) {
        self.id = id
        self.name = name
        self.organization = organization
        self.notes = notes
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.enabledFrameworkIDs = enabledFrameworkIDs
        self.scopes = scopes
        self.csfCurrentTier = csfCurrentTier
        self.csfTargetTier = csfTargetTier
        self.responses = responses
        self.parameterValues = parameterValues
        self.evidence = evidence
    }
}

public struct ResponseRecord: Codable, Sendable, Equatable {
    public var frameworkID: String
    public var requirementID: String
    public var status: RequirementStatus
    public var notApplicableReason: String
    public var owner: String
    public var targetDate: Date?
    public var notes: String
    public var targetStatusRaw: String?
    public var priorityRaw: String?
    public var appliedFromFrameworkID: String?
    public var appliedFromRequirementID: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var evidenceIDs: [UUID]
    /// Added after the first release of the format; absent in older files.
    public var checklist: [ChecklistMark]?

    public init(frameworkID: String, requirementID: String, status: RequirementStatus, notApplicableReason: String,
                owner: String, targetDate: Date?, notes: String, targetStatusRaw: String?, priorityRaw: String?,
                appliedFromFrameworkID: String?, appliedFromRequirementID: String?, createdAt: Date, updatedAt: Date,
                evidenceIDs: [UUID], checklist: [ChecklistMark]? = nil) {
        self.frameworkID = frameworkID
        self.requirementID = requirementID
        self.status = status
        self.notApplicableReason = notApplicableReason
        self.owner = owner
        self.targetDate = targetDate
        self.notes = notes
        self.targetStatusRaw = targetStatusRaw
        self.priorityRaw = priorityRaw
        self.appliedFromFrameworkID = appliedFromFrameworkID
        self.appliedFromRequirementID = appliedFromRequirementID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.evidenceIDs = evidenceIDs
        self.checklist = checklist
    }
}

public struct ParameterValueRecord: Codable, Sendable, Equatable {
    public var frameworkID: String
    public var parameterID: String
    public var value: String
    public var updatedAt: Date

    public init(frameworkID: String, parameterID: String, value: String, updatedAt: Date) {
        self.frameworkID = frameworkID
        self.parameterID = parameterID
        self.value = value
        self.updatedAt = updatedAt
    }
}

public struct EvidenceRecord: Codable, Sendable, Equatable {
    public var id: UUID
    public var kind: String
    public var title: String
    public var text: String
    public var urlString: String
    public var storedFileName: String?
    public var originalFileName: String?
    public var contentTypeIdentifier: String?
    public var byteCount: Int
    public var createdAt: Date

    public init(id: UUID, kind: String, title: String, text: String, urlString: String, storedFileName: String?,
                originalFileName: String?, contentTypeIdentifier: String?, byteCount: Int, createdAt: Date) {
        self.id = id
        self.kind = kind
        self.title = title
        self.text = text
        self.urlString = urlString
        self.storedFileName = storedFileName
        self.originalFileName = originalFileName
        self.contentTypeIdentifier = contentTypeIdentifier
        self.byteCount = byteCount
        self.createdAt = createdAt
    }
}

/// An archive plus the evidence files it references, keyed by "<assessment UUID>/<stored file name>".
public struct BackupPayload: Sendable, Equatable {
    public var archive: BackupArchive
    public var files: [String: Data]

    public init(archive: BackupArchive, files: [String: Data]) {
        self.archive = archive
        self.files = files
    }

    public static func fileKey(assessmentID: UUID, storedFileName: String) -> String {
        "\(assessmentID.uuidString)/\(storedFileName)"
    }
}

// MARK: - Encrypted container

/// The `.fwbackup` file format.
///
///     "FWBK" (4 bytes) | version (1 byte) | PBKDF2 iterations (UInt32, big-endian) | salt (16 bytes)
///     | AES-256-GCM sealed box (12-byte nonce, ciphertext, 16-byte tag)
///
/// The key is derived from the user's password with PBKDF2-HMAC-SHA256. The header is authenticated as
/// additional data, so any change to it, the ciphertext, or a wrong password fails to open. The
/// plaintext is an LZFSE-compressed frame: a JSON manifest followed by the evidence files.
public enum BackupCodec {
    public static let magic: [UInt8] = Array("FWBK".utf8)
    public static let currentVersion: UInt8 = 1
    public static let defaultIterations: UInt32 = 600_000
    /// Rounds accepted when opening a file. The count is read before the password can be checked, so without
    /// a maximum a crafted file could keep the app busy for a very long time.
    static let acceptedIterations: ClosedRange<UInt32> = 1_000...5_000_000
    /// The device must be able to hold the authenticated frame in memory.
    public static let maximumFileBytes = 128 * 1024 * 1024
    static let maximumFrameBytes = 128 * 1024 * 1024
    static let maximumManifestBytes = 16 * 1024 * 1024
    static let maximumFiles = 10_000
    static let maximumNameBytes = 1024
    public static let minimumPasswordLength = 8
    static let saltLength = 16
    static let headerLength = 4 + 1 + 4 + 16

    public enum BackupError: Error, Equatable, LocalizedError {
        case passwordTooShort
        case notABackup
        case unsupportedVersion(UInt8)
        case wrongPasswordOrDamaged
        case damaged
        case tooLarge

        public var errorDescription: String? {
            switch self {
            case .passwordTooShort:
                return "Use a password of at least \(BackupCodec.minimumPasswordLength) characters."
            case .notABackup:
                return "This file is not a backup created by this app."
            case .unsupportedVersion:
                return "This backup was created by a newer version of the app. Update the app, then try again."
            case .wrongPasswordOrDamaged:
                return "The password is incorrect, or the backup file is damaged."
            case .tooLarge:
                return "This backup exceeds the supported size. Export fewer assessments at a time."
            case .damaged:
                return "The backup file is damaged and cannot be restored."
            }
        }
    }

    public static func encode(_ payload: BackupPayload, password: String,
                              iterations: UInt32 = defaultIterations) throws -> Data {
        guard password.count >= minimumPasswordLength else { throw BackupError.passwordTooShort }
        guard acceptedIterations.contains(iterations) else { throw BackupError.damaged }
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        var header = Data(magic)
        header.append(currentVersion)
        withUnsafeBytes(of: iterations.bigEndian) { header.append(contentsOf: $0) }
        header.append(salt)

        let key = try deriveKey(password: password, salt: salt, iterations: iterations)
        let plain = try compress(pack(payload))
        let sealed = try AES.GCM.seal(plain, using: key, authenticating: header)
        guard let combined = sealed.combined else { throw BackupError.damaged }
        guard combined.count <= maximumFileBytes - header.count else { throw BackupError.tooLarge }
        return header + combined
    }

    public static func decode(_ data: Data, password: String) throws -> BackupPayload {
        guard data.count <= maximumFileBytes else { throw BackupError.tooLarge }
        let bytes = [UInt8](data)
        guard bytes.count > headerLength, Array(bytes[0..<4]) == magic else { throw BackupError.notABackup }
        let version = bytes[4]
        guard version <= currentVersion else { throw BackupError.unsupportedVersion(version) }
        let iterations = bytes[5..<9].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        guard acceptedIterations.contains(iterations) else { throw BackupError.damaged }
        let salt = Data(bytes[9..<headerLength])
        let header = Data(bytes[0..<headerLength])
        let key = try deriveKey(password: password, salt: salt, iterations: iterations)
        let plain: Data
        do {
            let box = try AES.GCM.SealedBox(combined: Data(bytes[headerLength...]))
            plain = try AES.GCM.open(box, using: key, authenticating: header)
        } catch {
            throw BackupError.wrongPasswordOrDamaged
        }
        return try unpack(decompress(plain))
    }

    /// Read a selected file with a hard byte limit even if its initially reported size changes.
    public static func readFile(at url: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = Data()
        while let chunk = try handle.read(upToCount: min(64 * 1024, maximumFileBytes - data.count + 1)),
              !chunk.isEmpty {
            guard chunk.count <= maximumFileBytes - data.count else { throw BackupError.tooLarge }
            data.append(chunk)
        }
        return data
    }

    /// Reads the format version without the password (for messages like "made by a newer version").
    public static func isBackup(_ data: Data) -> Bool {
        data.count > headerLength && Array(data.prefix(4)) == magic
    }

    // MARK: Key derivation

    static func deriveKey(password: String, salt: Data, iterations: UInt32) throws -> SymmetricKey {
        let normalized = password.precomposedStringWithCanonicalMapping
        var derived = [UInt8](repeating: 0, count: 32)
        let saltBytes = [UInt8](salt)
        let status = normalized.withCString { pw -> Int32 in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pw, strlen(pw), saltBytes, saltBytes.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), iterations, &derived, derived.count)
        }
        guard status == Int32(kCCSuccess) else { throw BackupError.damaged }
        return SymmetricKey(data: derived)
    }

    // MARK: Framing

    static func pack(_ payload: BackupPayload) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let manifest = try encoder.encode(payload.archive)
        guard manifest.count <= maximumManifestBytes, payload.files.count <= maximumFiles else {
            throw BackupError.tooLarge
        }
        var out = Data()
        appendUInt64(UInt64(manifest.count), to: &out)
        out.append(manifest)
        let names = payload.files.keys.sorted()
        appendUInt64(UInt64(names.count), to: &out)
        for name in names {
            let nameBytes = Data(name.utf8)
            let file = payload.files[name] ?? Data()
            guard !nameBytes.isEmpty, nameBytes.count <= maximumNameBytes,
                  nameBytes.count + 16 <= maximumFrameBytes - out.count,
                  file.count <= maximumFrameBytes - out.count - nameBytes.count - 16 else {
                throw BackupError.tooLarge
            }
            appendUInt64(UInt64(nameBytes.count), to: &out)
            out.append(nameBytes)
            appendUInt64(UInt64(file.count), to: &out)
            out.append(file)
        }
        return out
    }

    static func unpack(_ data: Data) throws -> BackupPayload {
        guard data.count <= maximumFrameBytes else { throw BackupError.tooLarge }
        var reader = ByteReader(bytes: [UInt8](data))
        let manifestLength = try reader.readLength()
        guard manifestLength <= maximumManifestBytes else { throw BackupError.tooLarge }
        let manifest = try reader.read(count: manifestLength)
        let archive: BackupArchive
        do {
            archive = try JSONDecoder().decode(BackupArchive.self, from: Data(manifest))
        } catch {
            throw BackupError.damaged
        }
        guard archive.formatVersion <= BackupArchive.currentFormatVersion else {
            throw BackupError.unsupportedVersion(UInt8(clamping: archive.formatVersion))
        }
        var files: [String: Data] = [:]
        let count = try reader.readLength()
        guard count <= maximumFiles, count <= reader.remaining / 16 else { throw BackupError.damaged }
        for _ in 0..<count {
            let nameLength = try reader.readLength()
            guard nameLength > 0, nameLength <= maximumNameBytes else { throw BackupError.damaged }
            let name = try reader.read(count: nameLength)
            let body = try reader.read(count: try reader.readLength())
            guard let key = String(bytes: name, encoding: .utf8), files[key] == nil else {
                throw BackupError.damaged
            }
            files[key] = Data(body)
        }
        guard reader.isAtEnd else { throw BackupError.damaged }
        return BackupPayload(archive: archive, files: files)
    }

    static func appendUInt64(_ value: UInt64, to data: inout Data) {
        withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
    }

    static func compress(_ data: Data) throws -> Data {
        do { return try (data as NSData).compressed(using: .lzfse) as Data } catch { throw BackupError.damaged }
    }

    /// Decode into a small reusable buffer instead of allowing NSData to allocate an
    /// attacker-controlled decompressed size all at once.
    static func decompress(_ data: Data, limit: Int = maximumFrameBytes) throws -> Data {
        guard !data.isEmpty, limit >= 0, limit <= maximumFrameBytes else { throw BackupError.damaged }
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_LZFSE) == COMPRESSION_STATUS_OK else {
            throw BackupError.damaged
        }
        defer { compression_stream_destroy(stream) }
        let bufferSize = 64 * 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        return try data.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
            guard let start = source.bindMemory(to: UInt8.self).baseAddress else { throw BackupError.damaged }
            stream.pointee.src_ptr = start
            stream.pointee.src_size = source.count
            var output = Data()
            while true {
                stream.pointee.dst_ptr = buffer
                stream.pointee.dst_size = bufferSize
                let previousInput = stream.pointee.src_size
                let status = compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = bufferSize - stream.pointee.dst_size
                guard produced <= limit - output.count else { throw BackupError.tooLarge }
                if produced > 0 { output.append(buffer, count: produced) }
                if status == COMPRESSION_STATUS_END {
                    guard stream.pointee.src_size == 0 else { throw BackupError.damaged }
                    return output
                }
                guard status == COMPRESSION_STATUS_OK,
                      produced > 0 || stream.pointee.src_size < previousInput else { throw BackupError.damaged }
            }
        }
    }
}

/// Bounds-checked sequential reader.
struct ByteReader {
    let bytes: [UInt8]
    var offset = 0

    var isAtEnd: Bool { offset == bytes.count }
    var remaining: Int { bytes.count - offset }

    mutating func read(count: Int) throws -> ArraySlice<UInt8> {
        guard count >= 0, count <= bytes.count - offset else { throw BackupCodec.BackupError.damaged }
        defer { offset += count }
        return bytes[offset..<(offset + count)]
    }

    mutating func readUInt64() throws -> UInt64 {
        try read(count: 8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    }

    /// A length from the file. One too large for `Int` means the file is damaged; converting it directly would crash.
    mutating func readLength() throws -> Int {
        guard let length = Int(exactly: try readUInt64()) else { throw BackupCodec.BackupError.damaged }
        return length
    }
}
