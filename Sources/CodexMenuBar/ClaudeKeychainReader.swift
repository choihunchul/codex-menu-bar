import Foundation
import Security

/// Use the same stable Apple-signed reader as Claude Code. An ad-hoc app has a
/// different partition identity on every build, even after "Always Allow".
enum ClaudeKeychainReader {
    static func read(allowPrompt: Bool, service: String = "Claude Code-credentials") -> (Data?, OSStatus) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnRef as String: true,
            kSecReturnAttributes as String: true,
            kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return (nil, status) }
        guard let attributes = result as? [String: Any],
              let account = attributes[kSecAttrAccount as String] as? String,
              let reference = attributes[kSecValueRef as String] else { return (nil, errSecDecode) }
        let item = unsafeBitCast(reference as CFTypeRef, to: SecKeychainItem.self)
        var keychain: SecKeychain?
        guard SecKeychainItemCopyKeychain(item, &keychain) == errSecSuccess,
              let keychain else { return (nil, errSecInvalidKeychain) }
        var access: SecAccess?
        guard SecKeychainItemCopyAccess(item, &access) == errSecSuccess,
              let access else { return (nil, errSecInteractionNotAllowed) }
        var list: CFArray?
        guard SecAccessCopyACLList(access, &list) == errSecSuccess,
              let acls = list as? [SecACL] else { return (nil, errSecInteractionNotAllowed) }
        var trusted = false
        var partitionAllowed = true
        for acl in acls {
            let authorizations = SecACLCopyAuthorizations(acl) as? [String] ?? []
            var applications: CFArray?
            var description: CFString?
            var selector = SecKeychainPromptSelector()
            guard SecACLCopyContents(acl, &applications, &description, &selector) == errSecSuccess else { continue }
            if authorizations.contains(kSecACLAuthorizationPartitionID as String) {
                partitionAllowed = allowsSecurityPartition(description as String?)
            }
            if authorizations.contains(kSecACLAuthorizationDecrypt as String), selector.rawValue == 0 {
                if applications == nil { trusted = true }
                for app in (applications as? [SecTrustedApplication]) ?? [] {
                    var data: CFData?
                    guard SecTrustedApplicationCopyData(app, &data) == errSecSuccess, let data,
                          String(data: data as Data, encoding: .utf8)?.trimmingCharacters(in: .controlCharacters) == "/usr/bin/security"
                    else { continue }
                    trusted = true
                }
            }
        }
        var keychainStatus: SecKeychainStatus = 0
        guard SecKeychainGetStatus(keychain, &keychainStatus) == errSecSuccess else { return (nil, errSecInteractionNotAllowed) }
        // Do not launch a command that would display a password dialog in the
        // background. A broken partition cannot be repaired by "Always Allow".
        guard canReadWithoutPrompt(partitionAllowed: partitionAllowed, trusted: trusted,
                                   unlocked: keychainStatus & UInt32(kSecUnlockStateStatus) != 0) ||
                (allowPrompt && partitionAllowed) else { return (nil, errSecInteractionNotAllowed) }
        var length: UInt32 = 4096
        var path = [CChar](repeating: 0, count: Int(length))
        guard SecKeychainGetPath(keychain, &length, &path) == errSecSuccess else { return (nil, errSecInvalidKeychain) }
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-a", account, "-s", service, "-w", String(cString: path)]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return (nil, errSecNotAvailable) }
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + (allowPrompt ? 120 : 5), execute: timeout)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timeout.cancel()
        guard process.terminationReason == .exit, process.terminationStatus == 0,
              let text = String(data: data, encoding: .utf8) else { return (nil, errSecInteractionNotAllowed) }
        return (Data(text.trimmingCharacters(in: .whitespacesAndNewlines).utf8), errSecSuccess)
    }

    static func canReadWithoutPrompt(partitionAllowed: Bool, trusted: Bool, unlocked: Bool) -> Bool {
        partitionAllowed && trusted && unlocked
    }

    static func allowsSecurityPartition(_ hex: String?) -> Bool {
        guard let hex, hex.count.isMultiple(of: 2) else { return false }
        var data = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let end = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<end], radix: 16) else { return false }
            data.append(byte)
            index = end
        }
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let partitions = plist["Partitions"] as? [String] else { return false }
        return partitions.contains("apple-tool:")
    }
}
