import Darwin
import Foundation

struct ProviderOrigin: Equatable, Sendable {
    enum Error: Swift.Error, Equatable {
        case requiresHTTPS
        case missingHost
        case invalidHost
        case credentialsNotAllowed
        case invalidPort
    }

    let host: String
    let port: Int

    init(url: URL) throws {
        guard let components = URLComponents(
            url: url,
            resolvingAgainstBaseURL: false
        ) else {
            throw Error.missingHost
        }
        guard components.scheme?.lowercased() == "https" else {
            throw Error.requiresHTTPS
        }
        guard components.user == nil, components.password == nil else {
            throw Error.credentialsNotAllowed
        }
        guard let rawHost = components.host?.lowercased(), !rawHost.isEmpty else {
            throw Error.missingHost
        }

        let host = try Self.validatedHost(rawHost)
        let port = try Self.validatedPort(in: url)
        self.host = host
        self.port = port
    }

    private static func validatedHost(_ host: String) throws -> String {
        if host.contains(":") || host.hasPrefix("[") || host.hasSuffix("]") {
            guard host.hasPrefix("[") == host.hasSuffix("]") else {
                throw Error.invalidHost
            }
            let literal = host.hasPrefix("[")
                ? String(host.dropFirst().dropLast())
                : host
            var address = in6_addr()
            // Restrict before inet_pton because Darwin accepts `%zone` suffixes and
            // encodes or drops them in the parsed address instead of rejecting them.
            guard !literal.isEmpty,
                  literal.unicodeScalars.allSatisfy({
                      ($0.value >= 48 && $0.value <= 57)
                          || ($0.value >= 97 && $0.value <= 102)
                          || $0 == ":" || $0 == "."
                  }),
                  literal.withCString({ inet_pton(AF_INET6, $0, &address) == 1 })
            else {
                throw Error.invalidHost
            }
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard let canonical = buffer.withUnsafeMutableBufferPointer({ bufferPointer -> String? in
                guard let baseAddress = bufferPointer.baseAddress,
                      let formatted = inet_ntop(
                          AF_INET6,
                          &address,
                          baseAddress,
                          socklen_t(bufferPointer.count)
                      )
                else {
                    return nil
                }
                return String(cString: formatted)
            }) else {
                throw Error.invalidHost
            }
            return canonical
        }

        for scalar in host.unicodeScalars {
            if scalar.value < 0x80 {
                let isAllowedASCII = scalar.value >= 97 && scalar.value <= 122
                    || scalar.value >= 48 && scalar.value <= 57
                    || scalar == "-" || scalar == "." || scalar == "_"
                guard isAllowedASCII else {
                    throw Error.invalidHost
                }
            } else {
                switch scalar.properties.generalCategory {
                case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter,
                     .modifierLetter, .otherLetter, .nonspacingMark,
                     .spacingMark, .enclosingMark, .decimalNumber:
                    continue
                default:
                    throw Error.invalidHost
                }
            }
        }
        return host
    }

    private static func validatedPort(in url: URL) throws -> Int {
        guard let schemeSeparator = url.absoluteString.range(of: "://") else {
            throw Error.invalidHost
        }
        let remainder = url.absoluteString[schemeSeparator.upperBound...]
        let authorityEnd = remainder.firstIndex(where: { "/?#".contains($0) })
            ?? remainder.endIndex
        let authority = remainder[..<authorityEnd]

        let portText: Substring
        if authority.hasPrefix("[") {
            guard let closingBracket = authority.firstIndex(of: "]") else {
                throw Error.invalidHost
            }
            let suffix = authority[authority.index(after: closingBracket)...]
            guard !suffix.isEmpty else { return 443 }
            guard suffix.first == ":" else {
                throw Error.invalidHost
            }
            portText = suffix.dropFirst()
        } else {
            let parts = authority.split(
                separator: ":",
                omittingEmptySubsequences: false
            )
            guard parts.count <= 2 else {
                throw Error.invalidHost
            }
            guard parts.count == 2 else { return 443 }
            portText = parts[1]
        }

        let isNumeric = !portText.isEmpty && portText.unicodeScalars.allSatisfy {
            $0.value >= 48 && $0.value <= 57
        }
        guard isNumeric, let port = Int(portText), (1...65535).contains(port)
        else {
            throw Error.invalidPort
        }
        return port
    }

    var canonicalString: String {
        let renderedHost = host.contains(":") ? "[\(host)]" : host
        if port != 443 {
            return "https://\(renderedHost):\(port)"
        }
        return "https://\(renderedHost)"
    }

    func permits(_ url: URL) -> Bool {
        (try? ProviderOrigin(url: url)) == self
    }

    static func canonicalString(for url: URL) throws -> String {
        try ProviderOrigin(url: url).canonicalString
    }
}
