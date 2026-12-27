import SwiftUI

/// A compatibility property wrapper that provides dynamic state storage for SwiftUI views
/// without triggering SwiftUIMacros (which is absent in standalone Command Line Tools).
@propertyWrapper
public struct UIState<Value>: DynamicProperty {
    private var state: State<Value>

    public init(wrappedValue: Value) {
        self.state = State(initialValue: wrappedValue)
    }

    public init(initialValue: Value) {
        self.init(wrappedValue: initialValue)
    }

    public var wrappedValue: Value {
        get { state.wrappedValue }
        nonmutating set { state.wrappedValue = newValue }
    }

    public var projectedValue: Binding<Value> {
        state.projectedValue
    }
}

extension UIState where Value: ExpressibleByNilLiteral {
    public init() {
        self.init(wrappedValue: nil)
    }
}
