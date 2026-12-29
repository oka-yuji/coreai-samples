import argparse
import hashlib
from pathlib import Path


KERNEL = (
    '508effde79481f420cb8beb35f801b048d646bc4728bedea9803ecca4359611c',
    'efc364b09e631814181a47dfce9cbbb4fbc3b0d6bd35d02d1bcc4632f50b294b',
    [
        (7, 7, '''    let decodeFunction: InferenceFunction
    let secondaryOutput: String
    let adaptAfterIdle: Bool
    var lastCompletion: ContinuousClock.Instant?
'''),
        (19, 20, '''    init(
        folder: URL, tableFolder: URL, capacity: Int, chunkSize: Int,
        strategy: String = ProcessInfo.processInfo.environment["SIX_ENGINE"] ?? "single"
    ) async throws {
'''),
        (54, 54, '''        adaptAfterIdle = strategy == "idle"
        switch strategy {
        case "single":
            secondaryOutput = out
            decodeFunction = loaded
        case "alias", "idle":
            func matches(_ first: InferenceValue.Descriptor?, _ other: InferenceValue.Descriptor?) -> Bool {
                guard case .ndArray(let a) = first, case .ndArray(let b) = other else { return false }
                return a == b
            }
            guard let decode = model.functionDescriptor(for: "decode"),
                Set(decode.inputNames) == Set(specification.inputNames),
                Set(decode.stateNames) == Set(specification.stateNames),
                decode.outputNames.count == 1, let label = decode.outputNames.first,
                matches(decode.outputDescriptor(of: label), specification.outputDescriptor(of: out)),
                specification.inputNames.allSatisfy({
                    matches(specification.inputDescriptor(of: $0), decode.inputDescriptor(of: $0))
                }),
                specification.stateNames.allSatisfy({
                    matches(specification.stateDescriptor(of: $0), decode.stateDescriptor(of: $0))
                }),
                let other = try model.loadFunction(named: "decode")
            else { throw Problem.invalid("Missing or incompatible dynamic decode function") }
            secondaryOutput = label
            decodeFunction = other
        default: throw Problem.invalid("Engine")
        }
'''),
        (91, 92, '''    mutating func call(_ tokens: ArraySlice<Int32>, generating: Bool = false) async throws -> Int32 {
'''),
        (99, 100, '''        guard !generating || tokens.count == 1 else { throw Problem.invalid("decode length") }
        let active = generating ? decodeFunction : function
        try await states.run(active, inputs, &output, generating ? secondaryOutput : label)
'''),
        (114, 114, '''        let switchToDecode = !adaptAfterIdle || (lastCompletion.map { start - $0 < .seconds(3) } ?? false)
'''),
        (138, 139, '''            if step + 1 < limit {
                let tick = ContinuousClock.now
                token = try await call([token][...], generating: switchToDecode)
                row.decodeMs.append((ContinuousClock.now - tick) / .milliseconds(1))
            }
'''),
        (140, 140, '''        if adaptAfterIdle { lastCompletion = ContinuousClock.now }
'''),
    ],
)

OUTPUT = (
    '8c3f97017b753de1a1bf87d12e9ae8f5ebf800a740f33ae0d915fd3672e72f94',
    '35421721ff42cb332625ff79f53e7ead5f7c9506049889ee4468b58893b83fa2',
    [
        (6, 6, '''    var decodeMs: [Double] = []
'''),
    ],
)


def transform(raw, recipe):
    original, target, edits = recipe
    if hashlib.sha256(raw).hexdigest() != original:
        raise ValueError('Use the unmodified pinned package source')
    lines = raw.decode('utf-8').splitlines(keepends=True)
    for start, end, replacement in reversed(edits):
        lines[start:end] = [replacement]
    result = ''.join(lines).encode('utf-8')
    if hashlib.sha256(result).hexdigest() != target:
        raise ValueError('Unexpected generated source')
    return result


def kernel_recipe(early):
    if not early:
        return KERNEL
    before, _, edits = KERNEL
    target = '3d3f2e919937a28bcb16cdb6fa0a9d94d6c0ae3fc668fe4ecdd68bc569870b3a'
    changed = [(start, end, text.replace('start - $0 < .seconds(3)', 'start - $0 < .milliseconds(1750)'))
               for start, end, text in edits]
    return before, target, changed


def prepare(package, destination, *, early=False):
    root = package / 'SwiftPackage' / 'Sources' / 'TRQwenKit'
    sources = {name: transform((root / name).read_bytes(), recipe)
               for name, recipe in [('Kernel.swift', kernel_recipe(early)), ('Output.swift', OUTPUT)]}
    if destination.resolve().is_relative_to(package.resolve()):
        raise ValueError('Output must be separate from the original package')
    destination.mkdir(mode=0o700)
    for name, data in sources.items():
        with (destination / name).open('xb') as file:
            file.write(data)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(allow_abbrev=False)
    parser.add_argument('--idle-1750', action='store_true', help='Use a 1750 ms pause instead of 3000 ms in idle mode')
    parser.add_argument('package', type=Path)
    parser.add_argument('destination', type=Path)
    options = parser.parse_args()
    prepare(options.package, options.destination, early=options.idle_1750)
