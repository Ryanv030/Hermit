import CryptoKit
import Foundation

// Catch a valid signature from a different Keychain account or CI secret.
let args = CommandLine.arguments
guard args.count == 4,
      let signature = Data(base64Encoded: args[2]),
      let encoded = try? String(contentsOfFile: args[3], encoding: .utf8),
      let key = Data(base64Encoded: encoded.trimmingCharacters(in: .whitespacesAndNewlines)),
      let verifier = try? Curve25519.Signing.PublicKey(rawRepresentation: key),
      let archive = try? Data(contentsOf: URL(fileURLWithPath: args[1]), options: .mappedIfSafe),
      verifier.isValidSignature(signature, for: archive) else {
    fputs("Archive signature does not match the public key in Hermit.\n", stderr)
    exit(1)
}
print("Verified archive against Hermit’s public key.")
