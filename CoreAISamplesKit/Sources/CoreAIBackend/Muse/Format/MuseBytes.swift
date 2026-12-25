import Foundation

enum MuseBytes {
    private static let alphabet: [Unicode.Scalar] = {
        var next: UInt16 = 256
        return (UInt8.min...UInt8.max)
            .map { byte in
                switch byte {
                case 33...126, 161...172, 174...255: return Unicode.Scalar(byte)
                default:
                    defer { next += 1 }
                    return Unicode.Scalar(next) ?? "\u{FFFD}"
                }
            }
    }()

    private static let bytes = Dictionary(uniqueKeysWithValues: zip(alphabet, UInt8.min...UInt8.max))

    static func encode(_ text: String) -> String {
        String(String.UnicodeScalarView(text.utf8.map { alphabet[Int($0)] }))
    }

    static func append(_ piece: String, to result: inout [UInt8]) throws {
        for scalar in piece.unicodeScalars {
            guard let byte = bytes[scalar] else { throw MuseInferenceError.invalidPrediction }
            result.append(byte)
        }
    }
}
