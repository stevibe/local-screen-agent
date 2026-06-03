import LocalScreenAgentCore
import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var settings: LocalScreenAgentSettings

    let onSave: (LocalScreenAgentSettings) -> Void

    init(initialSettings: LocalScreenAgentSettings, onSave: @escaping (LocalScreenAgentSettings) -> Void) {
        _settings = State(initialValue: initialSettings)
        self.onSave = onSave
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Config File") {
                    Text("~/.local-screen-agent.json")
                        .font(.system(size: 14, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                Section("Main Model") {
                    TextField("Endpoint", text: $settings.mainEndpoint)
                    SecureField("API Key", text: $settings.mainAPIKey)
                    TextField("Model", text: $settings.mainModel)
                    HStack {
                        Text("Temperature")
                        Slider(value: $settings.mainTemperature, in: 0...2, step: 0.1)
                        Text(settings.mainTemperature, format: .number.precision(.fractionLength(1)))
                            .frame(width: 34, alignment: .trailing)
                    }
                    Stepper(value: $settings.mainMaxTokens, in: 128...16000, step: 128) {
                        Text("Max tokens: \(settings.mainMaxTokens)")
                    }
                }

                Section("LocateAnything") {
                    TextField("Endpoint", text: $settings.groundingEndpoint)
                    Picker("Mode", selection: $settings.groundingGenerationMode) {
                        Text("Hybrid").tag("hybrid")
                        Text("Fast").tag("fast")
                        Text("Slow").tag("slow")
                    }
                    Picker("Output", selection: $settings.groundingOutputType) {
                        Text("Point").tag("point")
                        Text("Box").tag("box")
                    }
                    HStack {
                        Text("Temperature")
                        Slider(value: $settings.groundingTemperature, in: 0...2, step: 0.1)
                        Text(settings.groundingTemperature, format: .number.precision(.fractionLength(1)))
                            .frame(width: 34, alignment: .trailing)
                    }
                    Stepper(value: $settings.groundingMaxNewTokens, in: 256...32768, step: 256) {
                        Text("Max new tokens: \(settings.groundingMaxNewTokens)")
                    }
                }

                Section("Runtime") {
                    Stepper(value: $settings.requestTimeoutSeconds, in: 10...300, step: 10) {
                        Text("Request timeout: \(Int(settings.requestTimeoutSeconds))s")
                    }
                    Stepper(value: $settings.maxToolIterations, in: 1...20) {
                        Text("Tool iterations: \(settings.maxToolIterations)")
                    }
                }
            }
            .formStyle(.grouped)
            .font(.system(size: 14))

            Divider()

            HStack {
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                Button("Save") {
                    onSave(settings)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
            .padding()
        }
        .controlSize(.large)
        .frame(width: 620, height: 700)
    }
}
