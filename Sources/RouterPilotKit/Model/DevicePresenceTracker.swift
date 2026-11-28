import Foundation

/// Event emitted when a LAN device joins or leaves a router's network (#40).
public enum DevicePresenceEvent: Equatable, Sendable {
    case joined(mac: String, name: String, ip: String)
    case left(mac: String, name: String, ip: String)
}

/// Snapshot of a tracked online device keyed by normalized lowercase MAC address.
public struct TrackedDeviceSnapshot: Equatable, Sendable {
    public var mac: String
    public var name: String
    public var ip: String

    public init(mac: String, name: String, ip: String) {
        self.mac = mac
        self.name = name
        self.ip = ip
    }
}

/// Tracks online LAN devices per router scope and emits debounced join/leave events.
@MainActor
public final class DevicePresenceTracker {
    public nonisolated static let defaultLeaveThreshold = 3

    public let leaveThreshold: Int

    private struct ScopeState {
        var initialized = false
        var present: [String: TrackedDeviceSnapshot] = [:]
        var missingCounts: [String: Int] = [:]
    }

    private var statesByScope: [String: ScopeState] = [:]

    public init(leaveThreshold: Int = defaultLeaveThreshold) {
        self.leaveThreshold = max(1, leaveThreshold)
    }

    /// Normalizes a MAC address to lowercase colon-separated `aa:bb:cc:dd:ee:ff` form,
    /// returning `nil` for empty or malformed inputs.
    public static func normalizeMAC(_ raw: String) -> String? {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: ":")
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 6 else { return nil }
        for part in parts {
            guard part.count == 2,
                  part.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else {
                return nil
            }
        }
        return trimmed
    }

    public func reset() {
        statesByScope.removeAll()
    }

    public func reset(scope: String) {
        statesByScope.removeValue(forKey: scope)
    }

    func trackedDevices(scope: String) -> [String: TrackedDeviceSnapshot] {
        statesByScope[scope]?.present ?? [:]
    }

    /// Processes a confirmed online-device snapshot for `scope`.
    /// The first snapshot for a scope establishes the baseline silently without emitting events.
    func process(scope: String, devices: [LANDevice], mutedMACs: Set<String> = []) -> [DevicePresenceEvent] {
        var onlineByMAC: [String: TrackedDeviceSnapshot] = [:]
        var orderedMACs: [String] = []
        for device in devices where device.online {
            guard let mac = Self.normalizeMAC(device.mac) else { continue }
            let ip = device.ip.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawName = device.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = rawName.isEmpty ? L("Без имени") : rawName
            if onlineByMAC[mac] == nil {
                orderedMACs.append(mac)
            }
            onlineByMAC[mac] = TrackedDeviceSnapshot(mac: mac, name: name, ip: ip)
        }

        var state = statesByScope[scope] ?? ScopeState()
        if !state.initialized {
            state.initialized = true
            state.present = onlineByMAC
            state.missingCounts = [:]
            statesByScope[scope] = state
            return []
        }

        let normalizedMuted = Set(mutedMACs.compactMap(Self.normalizeMAC))
        var events: [DevicePresenceEvent] = []

        for mac in orderedMACs {
            guard let snapshot = onlineByMAC[mac] else { continue }
            if state.present[mac] != nil {
                state.missingCounts.removeValue(forKey: mac)
                state.present[mac] = snapshot
            } else {
                state.present[mac] = snapshot
                state.missingCounts.removeValue(forKey: mac)
                if !normalizedMuted.contains(mac) {
                    events.append(.joined(mac: mac, name: snapshot.name, ip: snapshot.ip))
                }
            }
        }

        let absentMACs = state.present.keys
            .filter { onlineByMAC[$0] == nil }
            .sorted()
        for mac in absentMACs {
            guard let previous = state.present[mac] else { continue }
            let misses = (state.missingCounts[mac] ?? 0) + 1
            if misses >= leaveThreshold {
                state.present.removeValue(forKey: mac)
                state.missingCounts.removeValue(forKey: mac)
                if !normalizedMuted.contains(mac) {
                    events.append(.left(mac: mac, name: previous.name, ip: previous.ip))
                }
            } else {
                state.missingCounts[mac] = misses
            }
        }

        statesByScope[scope] = state
        return events
    }
}
