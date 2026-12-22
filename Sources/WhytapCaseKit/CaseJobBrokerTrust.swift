import Darwin
import Foundation
import Security

/// The inverse of the app's bundled-helper check. The socket pathname is a
/// rendezvous point, never proof that a job came from the user's Whytap.
enum CaseJobBrokerTrust {
    static func accepts(socket: Int32) -> Bool {
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout<audit_token_t>.size)
        guard socket >= 0,
              getsockopt(socket, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0,
              size == MemoryLayout<audit_token_t>.size,
              token.val.1 == geteuid(), token.val.5 > 0 else { return false }

        // Use the whole token (including pid version) and never locate code
        // by pid alone. Do not derive the trusted app path from argv or a plist.
        let audit = withUnsafeBytes(of: &token) { Data($0) }
        let attributes = [kSecGuestAttributeAudit: audit] as CFDictionary
        var peer: SecCode?
        var helper: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &peer) == errSecSuccess,
              let peer, SecCodeCopySelf([], &helper) == errSecSuccess, let helper,
              let own = runningIdentity(helper),
              let expected = brokerExecutable(for: own.executable),
              isCanonical(own.executable), isCanonical(expected),
              let remote = runningIdentity(peer),
              permits(own: own, peer: remote)
        else { return false }

        let app = expected.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var whole: SecStaticCode?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &whole) == errSecSuccess,
              let whole, SecStaticCodeCheckValidity(whole, flags, nil) == errSecSuccess,
              let primary = identity(whole)
        else { return false }
        if remote == primary { return true }

        // A universal binary can be running its non-native slice under Rosetta.
        // Never allow a valid single slice to override whole-bundle rejection.
        for architecture in ["arm64", "x86_64"] {
            let options = [kSecCodeAttributeArchitecture: architecture] as CFDictionary
            var slice: SecStaticCode?
            if SecStaticCodeCreateWithPathAndAttributes(app as CFURL, [], options, &slice) == errSecSuccess,
               let slice, SecStaticCodeCheckValidity(slice, [], nil) == errSecSuccess,
               identity(slice) == remote { return true }
        }
        return false
    }

    static func permits(own: Identity, peer: Identity) -> Bool {
        guard let expected = brokerExecutable(for: own.executable) else { return false }
        return peer.signer == own.signer && peer.executable.isFileURL
            && peer.executable.path == expected.path
    }

    // Foundation shortens /private/tmp to /tmp. Compare real file-system
    // paths so the signed image really occupies the expected bundle slot.
    static func isCanonical(_ file: URL) -> Bool {
        guard let actual = realpath(file.path, nil) else { return false }
        defer { free(actual) }
        return String(validatingUTF8: actual) == file.path
    }

    static func brokerExecutable(for helper: URL) -> URL? {
        let helpers = helper.deletingLastPathComponent()
        let contents = helpers.deletingLastPathComponent()
        let app = contents.deletingLastPathComponent()
        guard helper.isFileURL, helper.lastPathComponent == "whytap",
              helpers.lastPathComponent == "Helpers", contents.lastPathComponent == "Contents",
              app.pathExtension == "app"
        else { return nil }
        return contents.appendingPathComponent("MacOS/Sidekey")
    }

    enum Signer: Equatable {
        case adHoc
        case certificate(Data)
    }

    struct Identity: Equatable {
        let executable: URL
        let identifier: String
        let hash: Data
        let signer: Signer
    }

    private static func runningIdentity(_ code: SecCode) -> Identity? {
        var slice: SecStaticCode?
        guard SecCodeCheckValidity(code, [], nil) == errSecSuccess,
              SecCodeCopyStaticCode(code, [], &slice) == errSecSuccess, let slice else { return nil }
        return identity(slice)
    }

    private static func identity(_ code: SecStaticCode) -> Identity? {
        var raw: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &raw) == errSecSuccess,
              let info = raw as? [String: Any],
              let executable = info[kSecCodeInfoMainExecutable as String] as? URL,
              let identifier = info[kSecCodeInfoIdentifier as String] as? String, !identifier.isEmpty,
              let hash = info[kSecCodeInfoUnique as String] as? Data, !hash.isEmpty,
              let flags = info[kSecCodeInfoFlags as String] as? NSNumber else { return nil }
        // Production and local certificate builds sign both executables with
        // the same leaf. An absent certificate is not by itself proof of ad hoc.
        let signer: Signer
        if SecCodeSignatureFlags(rawValue: flags.uint32Value).contains(.adhoc) {
            signer = .adHoc
        } else {
            guard let chain = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
                  let leaf = chain.first else { return nil }
            signer = .certificate(SecCertificateCopyData(leaf) as Data)
        }
        return Identity(executable: executable, identifier: identifier, hash: hash, signer: signer)
    }
}
