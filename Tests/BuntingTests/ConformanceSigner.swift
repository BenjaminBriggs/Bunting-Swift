import Foundation
import Security

/// Signs arbitrary `config.json` bytes at test time, in the detached RFC 7797 form
/// the admin publishes, with the conformance bundle's committed test-only key
/// (`Conformance/keys/test-signing-key.pem`, kid `conformance-key`). Lets store and
/// CLI tests serve any artifact, such as one with entries the decoder skips, as a
/// genuinely signed config. None of this key material is real.
enum ConformanceSigner {
    static let kid = "conformance-key"

    struct SigningFailure: Error, CustomStringConvertible {
        let description: String
    }

    /// The SPKI public-key PEM matching the signing key.
    static func publicKeyPEM() throws -> String {
        try String(contentsOf: keyURL("test-signing-key.pub"), encoding: .utf8)
    }

    /// A compact detached JWS (`header..signature`) over the exact `payload` bytes.
    static func sign(_ payload: Data) throws -> String {
        let header = Data(#"{"alg":"RS256","kid":"\#(kid)","b64":false,"crit":["b64"]}"#.utf8)
        let protectedSegment = base64URL(header)
        var signingInput = Data(protectedSegment.utf8)
        signingInput.append(0x2E)  // "."
        signingInput.append(payload)

        var error: Unmanaged<CFError>?
        guard
            let signature = SecKeyCreateSignature(
                try privateKey(), .rsaSignatureMessagePKCS1v15SHA256, signingInput as CFData, &error)
        else {
            throw SigningFailure(description: "signing failed: \(String(describing: error?.takeRetainedValue()))")
        }
        return "\(protectedSegment)..\(base64URL(signature as Data))"
    }

    private static func keyURL(_ name: String) throws -> URL {
        guard
            let url = Bundle.module.url(
                forResource: name, withExtension: "pem", subdirectory: "Conformance/keys")
        else {
            throw SigningFailure(description: "missing Conformance/keys/\(name).pem")
        }
        return url
    }

    /// Loads the PKCS#8 PEM private key as a `SecKey` (Security wants the inner PKCS#1 key).
    private static func privateKey() throws -> SecKey {
        let pem = try String(contentsOf: keyURL("test-signing-key"), encoding: .utf8)
        let body = pem.components(separatedBy: .newlines)
            .filter { $0.hasPrefix("-----") == false }
            .joined()
        guard let der = Data(base64Encoded: body), let pkcs1 = pkcs1(fromPKCS8: [UInt8](der)) else {
            throw SigningFailure(description: "test-signing-key.pem is not a PKCS#8 RSA key")
        }
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(pkcs1 as CFData, attributes as CFDictionary, &error) else {
            throw SigningFailure(description: "SecKeyCreateWithData failed: \(String(describing: error?.takeRetainedValue()))")
        }
        return key
    }

    /// `PrivateKeyInfo ::= SEQUENCE { version INTEGER, algorithm AlgorithmIdentifier, privateKey OCTET STRING }`;
    /// returns the OCTET STRING's contents (the PKCS#1 `RSAPrivateKey`).
    private static func pkcs1(fromPKCS8 der: [UInt8]) -> Data? {
        var index = 0
        func readHeader() -> (tag: UInt8, start: Int, length: Int)? {
            guard index + 2 <= der.count else { return nil }
            let tag = der[index]
            var length = Int(der[index + 1])
            index += 2
            if length & 0x80 != 0 {
                let count = length & 0x7F
                guard index + count <= der.count else { return nil }
                length = 0
                for _ in 0..<count {
                    length = (length << 8) | Int(der[index])
                    index += 1
                }
            }
            return (tag, index, length)
        }

        guard let outer = readHeader(), outer.tag == 0x30 else { return nil }
        guard let version = readHeader(), version.tag == 0x02 else { return nil }
        index = version.start + version.length
        guard let algorithm = readHeader(), algorithm.tag == 0x30 else { return nil }
        index = algorithm.start + algorithm.length
        guard let key = readHeader(), key.tag == 0x04, key.start + key.length <= der.count else { return nil }
        return Data(der[key.start..<(key.start + key.length)])
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
