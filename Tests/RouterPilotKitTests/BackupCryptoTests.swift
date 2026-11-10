import XCTest
@testable import RouterPilotKit

final class BackupCryptoTests: XCTestCase {
    func testEncryptDecryptRoundtrip() throws {
        let originalText = "uci set network.wan.proto='dhcp'\nuci commit network\n"
        let data = Data(originalText.utf8)
        let password = "SuperSecretPassword123!"

        let encrypted = try BackupCrypto.encrypt(data: data, password: password)

        // Verify container header
        XCTAssertGreaterThanOrEqual(encrypted.count, BackupCrypto.minEncryptedLength)
        let magic = encrypted.prefix(6)
        XCTAssertEqual(magic, Data("RPBK01".utf8))

        // Decrypt
        let decrypted = try BackupCrypto.decrypt(encryptedData: encrypted, password: password)
        XCTAssertEqual(decrypted, data)
        XCTAssertEqual(String(data: decrypted, encoding: .utf8), originalText)
    }

    func testUnicodeAndComplexPassword() throws {
        let originalText = "Тестовая резервная копия роутера с ключами WireGuard 🔑"
        let data = Data(originalText.utf8)
        let password = "СложныйПароль!@#$%^&*()_+🔒🛡️"

        let encrypted = try BackupCrypto.encrypt(data: data, password: password)
        let decrypted = try BackupCrypto.decrypt(encryptedData: encrypted, password: password)
        XCTAssertEqual(decrypted, data)
        XCTAssertEqual(String(data: decrypted, encoding: .utf8), originalText)
    }

    func testEmptyPasswordThrows() {
        let data = Data("test data".utf8)
        XCTAssertThrowsError(try BackupCrypto.encrypt(data: data, password: "")) { error in
            XCTAssertEqual(error as? BackupCryptoError, .emptyPassword)
        }

        let dummyEncrypted = Data("RPBK01".utf8) + Data(repeating: 0, count: 50)
        XCTAssertThrowsError(try BackupCrypto.decrypt(encryptedData: dummyEncrypted, password: "")) { error in
            XCTAssertEqual(error as? BackupCryptoError, .emptyPassword)
        }
    }

    func testWrongPasswordRejection() throws {
        let data = Data("confidential router keys".utf8)
        let encrypted = try BackupCrypto.encrypt(data: data, password: "CorrectPassword1")

        XCTAssertThrowsError(try BackupCrypto.decrypt(encryptedData: encrypted, password: "WrongPassword2")) { error in
            XCTAssertEqual(error as? BackupCryptoError, .invalidPasswordOrData)
        }
    }

    func testBadMagicRejection() throws {
        let data = Data("some config".utf8)
        var encrypted = try BackupCrypto.encrypt(data: data, password: "password")

        // Corrupt magic header
        encrypted[0] = UInt8(ascii: "X")
        XCTAssertThrowsError(try BackupCrypto.decrypt(encryptedData: encrypted, password: "password")) { error in
            XCTAssertEqual(error as? BackupCryptoError, .invalidMagic)
        }
    }

    func testShortDataRejection() {
        let shortData = Data("RPBK01".utf8)
        XCTAssertThrowsError(try BackupCrypto.decrypt(encryptedData: shortData, password: "password")) { error in
            XCTAssertEqual(error as? BackupCryptoError, .corruptedData)
        }
    }

    func testTamperedCiphertextRejection() throws {
        let data = Data("unaltered router backup content".utf8)
        var encrypted = try BackupCrypto.encrypt(data: data, password: "password123")

        // Tamper with one byte in the ciphertext payload
        let targetIndex = encrypted.count - 10
        encrypted[targetIndex] ^= 0xFF

        XCTAssertThrowsError(try BackupCrypto.decrypt(encryptedData: encrypted, password: "password123")) { error in
            XCTAssertEqual(error as? BackupCryptoError, .invalidPasswordOrData)
        }
    }

    func testPythonDecryptScriptCompatibility() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let testContent = "RouterPilot Backup 2026: wireguard awg0 private key test"
        let data = Data(testContent.utf8)
        let password = "CrossPlatformPassword456"

        let encrypted = try BackupCrypto.encrypt(data: data, password: password)

        let backupPath = tempDir.appendingPathComponent("backup.rpbackup").path
        let outputPath = tempDir.appendingPathComponent("output.tar.gz").path
        try encrypted.write(to: URL(fileURLWithPath: backupPath))

        // Run python3 scripts/decrypt-backup.py <backupPath> <outputPath> --password <password>
        let scriptPath = URL(fileURLWithPath: #file)
            .deletingLastPathComponent() // Tests/RouterPilotKitTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // Project root
            .appendingPathComponent("scripts/decrypt-backup.py")
            .path

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [scriptPath, backupPath, outputPath, "--password", password]

        let pipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = pipe
        process.standardError = errPipe

        try process.run()
        process.waitUntilExit()

        let stderr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(process.terminationStatus, 0, "Python decrypt script failed with stderr: \(stderr)")

        let decryptedData = try Data(contentsOf: URL(fileURLWithPath: outputPath))
        XCTAssertEqual(decryptedData, data)
        XCTAssertEqual(String(data: decryptedData, encoding: .utf8), testContent)
    }
}
