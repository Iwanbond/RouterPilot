import CommonCrypto
import CryptoKit
import Foundation

public enum BackupCryptoError: LocalizedError, Equatable {
    case emptyPassword
    case invalidMagic
    case corruptedData
    case invalidPasswordOrData

    public var errorDescription: String? {
        switch self {
        case .emptyPassword:
            return L("Пароль не может быть пустым")
        case .invalidMagic:
            return L("Неверный формат резервной копии: сигнатура RPBK01 не найдена")
        case .corruptedData:
            return L("Поврежденные данные резервной копии")
        case .invalidPasswordOrData:
            return L("Неверный пароль или поврежденная резервная копия")
        }
    }
}

public enum BackupCrypto: Sendable {
    public static let magic = Data("RPBK01".utf8) // 6 bytes
    public static let saltLength = 16
    public static let nonceLength = 12
    public static let tagLength = 16
    public static let pbkdf2Iterations: UInt32 = 100_000
    public static let keyLength = 32

    /// Minimum length: Magic (6) + Salt (16) + Nonce (12) + Tag (16) = 50 bytes.
    public static let minEncryptedLength = magic.count + saltLength + nonceLength + tagLength

    public static func deriveKey(password: String, salt: Data) throws -> SymmetricKey {
        guard !password.isEmpty else {
            throw BackupCryptoError.emptyPassword
        }
        guard salt.count == saltLength else {
            throw BackupCryptoError.corruptedData
        }

        var derivedKey = [UInt8](repeating: 0, count: keyLength)
        var passwordData = Array(password.utf8)
        let saltArray = Array(salt)
        defer {
            derivedKey.withUnsafeMutableBytes { buf in
                if let base = buf.baseAddress { _ = memset_s(base, buf.count, 0, buf.count) }
            }
            passwordData.withUnsafeMutableBytes { buf in
                if let base = buf.baseAddress { _ = memset_s(base, buf.count, 0, buf.count) }
            }
        }

        let status = CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2),
            passwordData,
            passwordData.count,
            saltArray,
            saltArray.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
            pbkdf2Iterations,
            &derivedKey,
            derivedKey.count
        )

        guard status == kCCSuccess else {
            throw BackupCryptoError.corruptedData
        }

        return SymmetricKey(data: derivedKey)
    }

    public static func encrypt(data: Data, password: String) throws -> Data {
        guard !password.isEmpty else {
            throw BackupCryptoError.emptyPassword
        }

        var salt = [UInt8](repeating: 0, count: saltLength)
        let status = SecRandomCopyBytes(kSecRandomDefault, salt.count, &salt)
        guard status == errSecSuccess else {
            throw BackupCryptoError.corruptedData
        }
        let saltData = Data(salt)

        let key = try deriveKey(password: password, salt: saltData)
        let nonce = AES.GCM.Nonce()

        let sealedBox = try AES.GCM.seal(data, using: key, nonce: nonce)

        guard let combined = sealedBox.combined else {
            throw BackupCryptoError.corruptedData
        }

        // combined: Nonce (12 bytes) + Ciphertext + Tag (16 bytes)
        var result = Data()
        result.reserveCapacity(magic.count + saltLength + combined.count)
        result.append(magic)
        result.append(saltData)
        result.append(combined)

        return result
    }

    public static func decrypt(encryptedData: Data, password: String) throws -> Data {
        guard !password.isEmpty else {
            throw BackupCryptoError.emptyPassword
        }

        guard encryptedData.count >= minEncryptedLength else {
            throw BackupCryptoError.corruptedData
        }

        guard encryptedData.prefix(magic.count) == magic else {
            throw BackupCryptoError.invalidMagic
        }

        let saltStart = encryptedData.index(encryptedData.startIndex, offsetBy: magic.count)
        let saltEnd = encryptedData.index(saltStart, offsetBy: saltLength)
        let salt = encryptedData[saltStart..<saltEnd]

        let combined = encryptedData[saltEnd..<encryptedData.endIndex]

        let key = try deriveKey(password: password, salt: salt)

        do {
            let sealedBox = try AES.GCM.SealedBox(combined: combined)
            return try AES.GCM.open(sealedBox, using: key)
        } catch {
            throw BackupCryptoError.invalidPasswordOrData
        }
    }
}
