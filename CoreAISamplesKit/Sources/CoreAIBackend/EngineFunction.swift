import CoreAI

enum EngineFunction {
    typealias RowArray = (scalarType: NDArray.ScalarType, shape: [Int], make: (Int) -> NDArray)
    typealias Run = (EngineCall, inout Context, inout NDArray, inout OutputRows) throws -> Void

    case model(InferenceFunction)
    case fake(Run, outputs: [(name: String, array: RowArray?)])

    var outputs: [(name: String, array: RowArray?)] {
        switch self {
        case .model(let function):
            function.descriptor.outputNames.map { name in
                guard case .ndArray(let descriptor) = function.descriptor.outputDescriptor(of: name) else {
                    return (name, nil)
                }
                return (
                    name,
                    (
                        descriptor.scalarType, descriptor.shape,
                        { NDArray(descriptor: descriptor.resolvingDynamicDimensions([1, $0, descriptor.shape[2]])) }
                    )
                )
            }
        case .fake(_, let outputs): outputs
        }
    }
}
