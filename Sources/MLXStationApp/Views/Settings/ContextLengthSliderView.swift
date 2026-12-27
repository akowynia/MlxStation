import SwiftUI

public struct ContextLengthStep: Identifiable, Equatable {
    public let id: Int
    public let label: String
    public let tokens: Int

    public init(id: Int, label: String, tokens: Int) {
        self.id = id
        self.label = label
        self.tokens = tokens
    }
}

public struct ContextLengthSliderView: View {
    @Binding var selectedTokens: Int

    private let steps: [ContextLengthStep] = [
        ContextLengthStep(id: 0, label: "4k", tokens: 4096),
        ContextLengthStep(id: 1, label: "8k", tokens: 8192),
        ContextLengthStep(id: 2, label: "16k", tokens: 16384),
        ContextLengthStep(id: 3, label: "32k", tokens: 32768),
        ContextLengthStep(id: 4, label: "64k", tokens: 65536),
        ContextLengthStep(id: 5, label: "128k", tokens: 131072),
        ContextLengthStep(id: 6, label: "256k", tokens: 262144)
    ]

    public init(selectedTokens: Binding<Int>) {
        self._selectedTokens = selectedTokens
    }

    private var currentStepIndex: Int {
        steps.firstIndex(where: { $0.tokens == selectedTokens }) ?? 3
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(String(localized: "settings.context.title"))
                    .font(.headline)
                Spacer()
                Text("\(selectedTokens / 1024)k tokens")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(.tint)
            }

            Slider(
                value: Binding(
                    get: { Double(currentStepIndex) },
                    set: { newVal in
                        let idx = Int(round(newVal))
                        if idx >= 0 && idx < steps.count {
                            selectedTokens = steps[idx].tokens
                        }
                    }
                ),
                in: 0...Double(steps.count - 1),
                step: 1.0
            )

            HStack {
                ForEach(steps) { step in
                    Text(step.label)
                        .font(.caption2)
                        .foregroundStyle(step.tokens == selectedTokens ? .primary : .secondary)
                        .fontWeight(step.tokens == selectedTokens ? .bold : .regular)
                    if step != steps.last {
                        Spacer()
                    }
                }
            }

            if selectedTokens > 65536 {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(String(localized: "settings.context.warning"))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                .padding(8)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }
}
