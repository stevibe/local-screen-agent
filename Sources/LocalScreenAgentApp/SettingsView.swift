import Foundation
import LocalScreenAgentCore
import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var settings: LocalScreenAgentSettings
    @State private var discoveredModels: [String] = []
    @State private var isLoadingModels = false
    @State private var isShowingModelList = false
    @State private var modelListError: String?

    let onSave: (LocalScreenAgentSettings) -> Void

    init(initialSettings: LocalScreenAgentSettings, onSave: @escaping (LocalScreenAgentSettings) -> Void) {
        _settings = State(initialValue: initialSettings)
        self.onSave = onSave
    }

    private var maxToolIterationsBinding: Binding<Int> {
        Binding(
            get: {
                settings.maxToolIterations
            },
            set: { newValue in
                settings.maxToolIterations = clampedToolIterations(newValue)
            }
        )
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
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            TextField("Model", text: $settings.mainModel)
                            Button {
                                Task {
                                    await loadModelList()
                                }
                            } label: {
                                if isLoadingModels {
                                    ProgressView()
                                        .controlSize(.small)
                                        .frame(width: 16, height: 16)
                                } else {
                                    Image(systemName: "magnifyingglass")
                                        .frame(width: 16, height: 16)
                                }
                            }
                            .disabled(isLoadingModels || settings.mainEndpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .help("Load model list from /models")
                            .popover(isPresented: $isShowingModelList) {
                                ModelListPopover(
                                    models: discoveredModels,
                                    selectedModel: $settings.mainModel
                                ) {
                                    isShowingModelList = false
                                }
                            }
                        }

                        if let modelListError {
                            Text(modelListError)
                                .font(.system(size: 12))
                                .foregroundStyle(.red)
                        }
                    }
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
                    HStack(spacing: 12) {
                        Text("Tool iterations")
                        Spacer()
                        Stepper("", value: maxToolIterationsBinding, in: 1...500)
                            .labelsHidden()
                        TextField("", value: maxToolIterationsBinding, format: .number)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 88)
                            .accessibilityLabel("Tool iterations")
                        Text("/ 500")
                            .foregroundStyle(.secondary)
                            .frame(width: 46, alignment: .leading)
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
                    var savedSettings = settings
                    savedSettings.maxToolIterations = clampedToolIterations(savedSettings.maxToolIterations)
                    onSave(savedSettings)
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

    private func clampedToolIterations(_ value: Int) -> Int {
        min(max(value, 1), 500)
    }

    @MainActor
    private func loadModelList() async {
        isLoadingModels = true
        modelListError = nil
        isShowingModelList = false
        defer {
            isLoadingModels = false
        }

        do {
            let modelsURL = try modelListURL(from: settings.mainEndpoint)
            var request = URLRequest(url: modelsURL)
            request.httpMethod = "GET"
            request.timeoutInterval = settings.requestTimeoutSeconds
            if !settings.mainAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                request.setValue("Bearer \(settings.mainAPIKey)", forHTTPHeaderField: "Authorization")
            }

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse,
                  (200..<300).contains(httpResponse.statusCode) else {
                throw ModelListError.failed
            }

            let models = try parseModelIDs(from: data)
            guard !models.isEmpty else {
                throw ModelListError.failed
            }

            discoveredModels = models
            if settings.mainModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                settings.mainModel = models[0]
            }
            isShowingModelList = true
        } catch {
            discoveredModels = []
            modelListError = "Cannot load the model list."
        }
    }

    private func modelListURL(from rawEndpoint: String) throws -> URL {
        let trimmed = rawEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed),
              components.scheme != nil,
              components.host != nil else {
            throw ModelListError.failed
        }

        var path = components.path
        for suffix in ["/chat/completions", "/completions"] where path.hasSuffix(suffix) {
            path.removeLast(suffix.count)
            break
        }

        if path.hasSuffix("/") {
            path.removeLast()
        }
        if !path.hasSuffix("/models") {
            path += "/models"
        }

        components.path = path.isEmpty ? "/models" : path
        components.query = nil
        components.fragment = nil

        guard let url = components.url else {
            throw ModelListError.failed
        }
        return url
    }

    private func parseModelIDs(from data: Data) throws -> [String] {
        let json = try JSONSerialization.jsonObject(with: data)
        let rawModels: Any?

        if let object = json as? [String: Any] {
            rawModels = object["data"] ?? object["models"]
        } else {
            rawModels = json
        }

        let models: [String]
        if let items = rawModels as? [[String: Any]] {
            models = items.compactMap { item in
                (item["id"] as? String) ?? (item["name"] as? String) ?? (item["model"] as? String)
            }
        } else if let items = rawModels as? [String] {
            models = items
        } else {
            models = []
        }

        var seen = Set<String>()
        return models
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .filter { seen.insert($0).inserted }
    }
}

private struct ModelListPopover: View {
    let models: [String]
    @Binding var selectedModel: String
    let onSelect: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(models, id: \.self) { model in
                    Button {
                        selectedModel = model
                        onSelect()
                    } label: {
                        HStack(spacing: 8) {
                            Text(model)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            if selectedModel == model {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
            }
            .padding(8)
        }
        .frame(width: 360, height: min(CGFloat(max(models.count, 1)) * 34 + 16, 300))
    }
}

private enum ModelListError: Error {
    case failed
}
