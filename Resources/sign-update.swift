// Signs a disk image, so that Mac Hub accepts it as an update. Writes <image>.sig next to it; both go into the release.
// The secret key stays in the Keychain and comes in through a pipe:
//   security find-generic-password -s "Mac Hub update key" -w | swift Resources/sign-update.swift dist/MacHub-<version>.dmg
import CryptoKit
import Foundation

func stop(_ text: String) -> Never { print(text); exit(1) }
guard CommandLine.arguments.count == 2, let secret = readLine().flatMap({ Data(base64Encoded: $0) }),
      let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: secret) else { stop("No disk image or no key") }
// Signed with another key, every Mac Hub would refuse the update.
guard try String(contentsOfFile: "Sources/MacHub/Updater.swift", encoding: .utf8).contains(key.publicKey.rawRepresentation.base64EncodedString())
    else { stop("This is not the key that Mac Hub knows") }
let image = URL(fileURLWithPath: CommandLine.arguments[1])
let signature = try key.signature(for: Data(contentsOf: image)).base64EncodedString()
try Data(signature.utf8).write(to: image.appendingPathExtension("sig"))
print("Signed \(image.lastPathComponent)")
