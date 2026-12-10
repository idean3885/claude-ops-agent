// Secure Enclave 실측: create <blob> | use <blob>
import CryptoKit
import Foundation
import LocalAuthentication
import Security

let build = "BUILD_TAG"
let args = CommandLine.arguments
guard args.count == 3 else { print("usage: probe create|use <blob>"); exit(2) }
let blobURL = URL(fileURLWithPath: args[2])
print("build=\(build) secure-enclave-available=\(SecureEnclave.isAvailable)")
do {
    switch args[1] {
    case "create":
        var err: Unmanaged<CFError>?
        guard let ac = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                       [.privateKeyUsage, .biometryCurrentSet], &err) else {
            print("access-control-error=\(err!.takeRetainedValue())"); exit(1)
        }
        let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: ac)
        try key.dataRepresentation.write(to: blobURL)
        print("created blob-bytes=\(key.dataRepresentation.count)")
    case "use":
        let ctx = LAContext()
        ctx.localizedReason = "Nook 실측: Secure Enclave 키 사용"
        let data = try Data(contentsOf: blobURL)
        let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: data, authenticationContext: ctx)
        let peer = P256.KeyAgreement.PrivateKey()
        let t0 = Date()
        let secret = try key.sharedSecretFromKeyAgreement(with: peer.publicKey)
        let k = secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: Data("probe".utf8), outputByteCount: 32)
        print("used ok derived-bytes=\(k.bitCount / 8) seconds=\(String(format: "%.1f", Date().timeIntervalSince(t0)))")
    default:
        print("unknown mode"); exit(2)
    }
} catch {
    print("error=\(error)"); exit(1)
}
