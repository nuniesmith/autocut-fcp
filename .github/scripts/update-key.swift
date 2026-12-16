import CryptoKit
import Foundation

// Keep the first public key pinned so a replaced secret cannot strand installed copies.
guard let seed = Data(base64Encoded: ProcessInfo.processInfo.environment["SPARKLE_PRIVATE_KEY"] ?? ""),
      let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed) else {
    print("Expected a base64-encoded 32-byte Sparkle signing seed")
    exit(1)
}
let file = URL(fileURLWithPath: "dist/sparkle.pub")
let value = key.publicKey.rawRepresentation.base64EncodedString() + "\n"
if FileManager.default.fileExists(atPath: file.path) {
    guard try String(contentsOf: file, encoding: .utf8) == value else {
        print("Restore the original Sparkle signing secret before publishing")
        exit(1)
    }
} else {
    try value.write(to: file, atomically: true, encoding: .utf8)
}
