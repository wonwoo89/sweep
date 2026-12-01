// Ed25519 helper for update signing. Secrets go through stdin/stdout only.
//   swift scripts/update-sign.swift keygen             -> line 1: private key, line 2: public key (base64)
//   swift scripts/update-sign.swift pubkey   < priv    -> public key for a private key
//   swift scripts/update-sign.swift sign FILE < priv   -> base64 signature of FILE
//   swift scripts/update-sign.swift verify FILE SIGFILE PUBKEYFILE
import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("update-sign: \(message)\n".utf8))
    exit(1)
}

func readPrivateKey() -> Curve25519.Signing.PrivateKey {
    let text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
    guard let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw)
    else { fail("stdin is not a base64 Ed25519 private key") }
    return key
}

func readFile(_ path: String) -> Data {
    guard let d = FileManager.default.contents(atPath: path) else { fail("cannot read \(path)") }
    return d
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "keygen":
    let key = Curve25519.Signing.PrivateKey()
    print(key.rawRepresentation.base64EncodedString())
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "pubkey":
    print(readPrivateKey().publicKey.rawRepresentation.base64EncodedString())
case "sign" where args.count == 2:
    let key = readPrivateKey()
    guard let sig = try? key.signature(for: readFile(args[1])) else { fail("signing failed") }
    print(sig.base64EncodedString())
case "verify" where args.count == 4:
    let data = readFile(args[1])
    let text = { (p: String) in String(decoding: readFile(p), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
    guard let sig = Data(base64Encoded: text(args[2])), let raw = Data(base64Encoded: text(args[3])),
          let pub = try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
    else { fail("bad signature or public key encoding") }
    guard pub.isValidSignature(sig, for: data) else { fail("signature does NOT match") }
    print("signature ok")
default:
    fail("usage: keygen | pubkey | sign FILE | verify FILE SIGFILE PUBKEYFILE")
}
