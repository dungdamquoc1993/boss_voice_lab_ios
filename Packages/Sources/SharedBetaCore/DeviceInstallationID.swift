import Foundation
import Security

public protocol InstallationIDProviding: Sendable {
    func installationID() throws -> String
}

public struct DeviceInstallationID: InstallationIDProviding, Sendable {
    private let storage: any InstallationIDStorage

    public init(
        service: String = Bundle.main.bundleIdentifier ?? "BossVoiceLab",
        account: String = "client-installation-id"
    ) {
        storage = KeychainInstallationIDStorage(service: service, account: account)
    }

    init(storage: any InstallationIDStorage) {
        self.storage = storage
    }

    public func installationID() throws -> String {
        if let stored = try storage.read(), let uuid = UUID(uuidString: stored) {
            return uuid.uuidString.lowercased()
        }

        let generated = UUID().uuidString.lowercased()
        try storage.write(generated)
        if let stored = try storage.read(), let uuid = UUID(uuidString: stored) {
            return uuid.uuidString.lowercased()
        }
        return generated
    }
}

protocol InstallationIDStorage: Sendable {
    func read() throws -> String?
    func write(_ value: String) throws
}

private struct KeychainInstallationIDStorage: InstallationIDStorage, Sendable {
    let service: String
    let account: String

    func read() throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnData as String: true,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw BetaCoreError.keychain(status) }
        guard let data = result as? Data else { throw BetaCoreError.keychain(errSecDecode) }
        return String(data: data, encoding: .utf8)
    }

    func write(_ value: String) throws {
        let key: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let data = Data(value.utf8)
        let update: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(key as CFDictionary, update as CFDictionary)
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else {
            throw BetaCoreError.keychain(updateStatus)
        }
        var add = key
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        add[kSecValueData as String] = data
        let addStatus = SecItemAdd(add as CFDictionary, nil)
        guard addStatus == errSecSuccess || addStatus == errSecDuplicateItem else {
            throw BetaCoreError.keychain(addStatus)
        }
    }
}
