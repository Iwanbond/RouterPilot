import Foundation
import Security
@_exported import RouterPilotSSH

// Preserves file location at Sources/RouterPilotKit/SSH/Keychain.swift.
// Secure storage implementation is in RouterPilotSSH.Keychain so it is
// accessible to both SSHSessionPool (host-key pinning) and RouterPilotKit.
