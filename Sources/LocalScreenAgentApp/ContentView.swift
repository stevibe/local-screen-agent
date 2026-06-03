import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var settingsStore: AppSettingsStore
    @EnvironmentObject private var chatModel: ChatViewModel
    @EnvironmentObject private var permissionStatus: PermissionStatusStore
    @State private var isShowingSettings = false
    private let bottomID = "chat-bottom"
    private let permissionRefreshTimer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            chatHistory
            Divider()
            promptBar
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .toolbar {
            ToolbarItemGroup {
                Button {
                    isShowingSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .help("Settings")
            }
        }
        .sheet(isPresented: $isShowingSettings) {
            SettingsView(initialSettings: settingsStore.settings) { newSettings in
                settingsStore.update(newSettings)
            }
        }
        .onAppear {
            permissionStatus.refresh()
        }
        .onReceive(permissionRefreshTimer) { _ in
            permissionStatus.refresh()
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "cursorarrow.motionlines")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.tint)
                .frame(width: 34, height: 34)
                .background(Color.accentColor.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text("Local Screen Agent")
                    .font(.system(size: 18, weight: .semibold))
                Text(chatModel.isRunning ? "Running tools on the visible screen" : "Ready to control the visible screen")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            PermissionButton(
                title: "Screen",
                systemImage: "display",
                isGranted: permissionStatus.isScreenRecordingGranted
            ) {
                permissionStatus.openScreenRecordingSettings()
            }

            PermissionButton(
                title: "Access",
                systemImage: "cursorarrow.rays",
                isGranted: permissionStatus.isAccessibilityGranted
            ) {
                permissionStatus.openAccessibilitySettings()
            }

            Button {
                isShowingSettings = true
            } label: {
                Label("Settings", systemImage: "gearshape")
                    .font(.system(size: 14, weight: .medium))
            }
            .controlSize(.large)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var chatHistory: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(chatModel.messages) { message in
                        MessageRow(message: message)
                            .id(message.id)
                    }
                    Color.clear
                        .frame(height: 1)
                        .id(bottomID)
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 18)
            }
            .background(
                LinearGradient(
                    colors: [
                        Color(nsColor: .textBackgroundColor),
                        Color(nsColor: .controlBackgroundColor).opacity(0.55),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .onAppear {
                proxy.scrollTo(bottomID, anchor: .bottom)
            }
            .onChange(of: chatModel.messages.count) { _ in
                DispatchQueue.main.async {
                    withAnimation(.easeOut(duration: 0.18)) {
                        proxy.scrollTo(bottomID, anchor: .bottom)
                    }
                }
            }
        }
    }

    private var promptBar: some View {
        HStack(alignment: .center, spacing: 12) {
            TextField("Ask the agent to control the screen", text: $chatModel.input)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 17))
                .controlSize(.large)
                .disabled(chatModel.isRunning)
                .onSubmit {
                    chatModel.send(settings: settingsStore.settings)
                }

            Button {
                chatModel.send(settings: settingsStore.settings)
            } label: {
                Image(systemName: chatModel.isRunning ? "hourglass" : "paperplane.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(chatModel.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || chatModel.isRunning)
            .help("Send")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct PermissionButton: View {
    let title: String
    let systemImage: String
    let isGranted: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .semibold))
                Circle()
                    .fill(isGranted ? Color.green : Color.red)
                    .frame(width: 8, height: 8)
                Text(title)
                    .font(.system(size: 13, weight: .medium))
            }
            .padding(.horizontal, 2)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .help(isGranted ? "\(title) permission granted" : "\(title) permission missing. Click to open System Settings.")
    }
}

private struct MessageRow: View {
    let message: ChatMessage

    var body: some View {
        HStack(alignment: .top) {
            if message.role == .user {
                Spacer(minLength: 110)
            }

            HStack(alignment: .top, spacing: 9) {
                roleIcon

                VStack(alignment: .leading, spacing: 6) {
                    Text(label)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(labelColor)
                        .textCase(.uppercase)
                    Text(message.text)
                        .textSelection(.enabled)
                        .font(message.role == .tool ? .system(size: 14, design: .monospaced) : .system(size: 16))
                        .foregroundStyle(foreground)
                        .lineSpacing(2)
                }
            }
            .padding(.vertical, 11)
            .padding(.horizontal, 13)
            .background(background)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(borderColor, lineWidth: message.role == .tool ? 1.2 : 0.6)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .frame(maxWidth: message.role == .tool ? 680 : 610, alignment: message.role == .user ? .trailing : .leading)

            if message.role != .user {
                Spacer(minLength: 110)
            }
        }
    }

    @ViewBuilder
    private var roleIcon: some View {
        switch message.role {
        case .user:
            Image(systemName: "person.fill")
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Color.accentColor)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        case .assistant:
            Image(systemName: "sparkles")
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Color(nsColor: .systemBlue))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        case .tool:
            Image(systemName: "wrench.and.screwdriver.fill")
                .foregroundStyle(.black)
                .frame(width: 24, height: 24)
                .background(Color.yellow)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        case .error:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Color.red)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }

    private var label: String {
        switch message.role {
        case .user:
            return "You"
        case .assistant:
            return "Agent"
        case .tool:
            return "Tool Call"
        case .error:
            return "Error"
        }
    }

    private var background: Color {
        switch message.role {
        case .user:
            return Color.accentColor.opacity(0.14)
        case .assistant:
            return Color(nsColor: .controlBackgroundColor)
        case .tool:
            return Color.yellow.opacity(0.16)
        case .error:
            return Color.red.opacity(0.14)
        }
    }

    private var foreground: Color {
        message.role == .error ? .red : .primary
    }

    private var labelColor: Color {
        switch message.role {
        case .tool:
            return Color.orange
        case .error:
            return Color.red
        default:
            return Color.secondary
        }
    }

    private var borderColor: Color {
        switch message.role {
        case .tool:
            return Color.orange.opacity(0.55)
        case .error:
            return Color.red.opacity(0.45)
        default:
            return Color.primary.opacity(0.08)
        }
    }
}
