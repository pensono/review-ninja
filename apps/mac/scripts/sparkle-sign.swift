#!/usr/bin/env swift
// Ed25519 signing and metadata generator for Sparkle 2 direct-download updates.
//
// Sparkle 2 verifies update archives with pure RFC 8032 Ed25519 over the raw
// archive bytes against the 32-byte base64 public key in Info.plist
// (`SUPublicEDKey`).
//
// Usage:
//   swift scripts/sparkle-sign.swift --keygen-to-file /tmp/sparkle.key
//   SPARKLE_PRIVATE_KEY=... swift scripts/sparkle-sign.swift \
//     --sign Review-Ninja-0.2.0.zip \
//     --version 20261206010000 \
//     --short-version 0.2.0 \
//     --min-os 14.0 \
//     --out sparkle-update.json
//   swift scripts/sparkle-sign.swift \
//     --verify Review-Ninja-0.2.0.zip \
//     --signature <base64> \
//     --public-key <base64>

import CryptoKit
import Foundation

struct SparkleUpdateMetadata: Codable {
    let version: String
    let shortVersionString: String
    let minimumSystemVersion: String
    let assetName: String
    let length: Int
    let edSignature: String
}

func fail(_ message: String, code: Int32 = 1) -> Never {
    fputs("error: \(message)\n", stderr)
    exit(code)
}

func argValue(_ flag: String, in args: [String]) -> String? {
    guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
    return args[idx + 1]
}

func readPrivateKey() throws -> Curve25519.Signing.PrivateKey {
    let rawString: String
    if let env = ProcessInfo.processInfo.environment["SPARKLE_PRIVATE_KEY"],
       !env.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        rawString = env.trimmingCharacters(in: .whitespacesAndNewlines)
    } else if let line = readLine(strippingNewline: true),
              !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        rawString = line.trimmingCharacters(in: .whitespacesAndNewlines)
    } else {
        fail("SPARKLE_PRIVATE_KEY environment variable or stdin private key is required.")
    }

    guard let decoded = Data(base64Encoded: rawString) else {
        fail("SPARKLE_PRIVATE_KEY is not valid base64.")
    }

    // Support both 32-byte raw Ed25519 seed (Sparkle 2.5+ generate_keys) and
    // 64-byte seed||pubkey format (taking the first 32-byte seed).
    let seed: Data
    if decoded.count == 32 {
        seed = decoded
    } else if decoded.count == 64 {
        seed = decoded.prefix(32)
    } else {
        fail("SPARKLE_PRIVATE_KEY must decode to 32 bytes (Ed25519 seed), got \(decoded.count) bytes.")
    }

    return try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
}

func main() throws {
    let args = CommandLine.arguments

    if let keyFile = argValue("--keygen-to-file", in: args) {
        let key = Curve25519.Signing.PrivateKey()
        let privateBase64 = key.rawRepresentation.base64EncodedString()
        let publicBase64 = key.publicKey.rawRepresentation.base64EncodedString()

        let url = URL(fileURLWithPath: keyFile)
        try Data((privateBase64 + "\n").utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)

        // Print ONLY the public key so the private key is never echoed to logs.
        print(publicBase64)
        return
    }

    if let archivePath = argValue("--verify", in: args) {
        guard let sigB64 = argValue("--signature", in: args),
              let pubB64 = argValue("--public-key", in: args) else {
            fail("--verify requires --signature and --public-key", code: 64)
        }
        guard let sigData = Data(base64Encoded: sigB64),
              let pubData = Data(base64Encoded: pubB64) else {
            fail("Invalid base64 in --signature or --public-key")
        }
        let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: pubData)
        let data = try Data(contentsOf: URL(fileURLWithPath: archivePath), options: .mappedIfSafe)
        guard publicKey.isValidSignature(sigData, for: data) else {
            fail("Ed25519 signature verification failed for \(archivePath)")
        }
        print("OK: Ed25519 signature verified (\(data.count) bytes)")
        return
    }

    if let archivePath = argValue("--sign", in: args) {
        guard let version = argValue("--version", in: args),
              let shortVersion = argValue("--short-version", in: args),
              let outPath = argValue("--out", in: args) else {
            fail("--sign requires --version, --short-version, and --out", code: 64)
        }
        let minOS = argValue("--min-os", in: args) ?? "14.0"
        let privateKey = try readPrivateKey()

        let archiveURL = URL(fileURLWithPath: archivePath)
        let data = try Data(contentsOf: archiveURL, options: .mappedIfSafe)
        let signature = try privateKey.signature(for: data)

        guard privateKey.publicKey.isValidSignature(signature, for: data) else {
            fail("Internal error: generated signature failed self-verification.")
        }

        let meta = SparkleUpdateMetadata(
            version: version,
            shortVersionString: shortVersion,
            minimumSystemVersion: minOS,
            assetName: archiveURL.lastPathComponent,
            length: data.count,
            edSignature: signature.base64EncodedString()
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let jsonData = try encoder.encode(meta) + Data("\n".utf8)
        try jsonData.write(to: URL(fileURLWithPath: outPath), options: .atomic)
        print("Signed \(archiveURL.lastPathComponent) (\(data.count) bytes) -> \(outPath)")
        return
    }

    fail("Specify --keygen-to-file, --sign, or --verify", code: 64)
}

do {
    try main()
} catch {
    fail(error.localizedDescription)
}
