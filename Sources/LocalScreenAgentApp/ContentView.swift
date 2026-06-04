import AppKit
import LocalScreenAgentCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var settingsStore: AppSettingsStore
    @EnvironmentObject private var chatModel: ChatViewModel
    @EnvironmentObject private var permissionStatus: PermissionStatusStore
    @State private var isShowingSettings = false
    @FocusState private var isPromptFocused: Bool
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
        .sheet(
            isPresented: Binding(
                get: { chatModel.pendingTerminalApproval != nil },
                set: { isPresented in
                    if !isPresented {
                        chatModel.resolveTerminalApproval(approved: false)
                    }
                }
            )
        ) {
            if let approval = chatModel.pendingTerminalApproval {
                TerminalApprovalView(
                    request: approval.request,
                    onApprove: {
                        chatModel.resolveTerminalApproval(approved: true)
                    },
                    onDeny: {
                        chatModel.resolveTerminalApproval(approved: false)
                    }
                )
                .interactiveDismissDisabled()
            }
        }
        .onAppear {
            permissionStatus.refresh()
        }
        .onReceive(permissionRefreshTimer) { _ in
            permissionStatus.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            focusPromptIfAvailable()
        }
        .onChange(of: chatModel.isRunning) { isRunning in
            if !isRunning {
                focusPromptIfAvailable()
            }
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
                chatModel.clearHistory()
            } label: {
                Label("Clear", systemImage: "trash")
                    .font(.system(size: 14, weight: .medium))
            }
            .controlSize(.large)
            .disabled(chatModel.isRunning || chatModel.messages.count <= 1)
            .help("Clear chat history")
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
                        MessageRow(message: message) {
                            chatModel.toggleMessageCollapse(message.id)
                        }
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
                scrollToBottom(proxy, animated: false)
            }
            .onChange(of: chatModel.messages.last?.id) { _ in
                scrollToBottom(proxy)
            }
            .onChange(of: chatModel.messages.last?.text) { _ in
                scrollToBottom(proxy)
            }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool = true) {
        DispatchQueue.main.async {
            performScrollToBottom(proxy, animated: animated)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            performScrollToBottom(proxy, animated: animated)
        }
    }

    private func performScrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        if animated {
            withAnimation(.easeOut(duration: 0.18)) {
                proxy.scrollTo(bottomID, anchor: .bottom)
            }
        } else {
            proxy.scrollTo(bottomID, anchor: .bottom)
        }
    }

    private var promptBar: some View {
        HStack(alignment: .center, spacing: 12) {
            TextField("Ask the agent to control the screen", text: $chatModel.input)
                .textFieldStyle(.plain)
                .font(.system(size: 18))
                .focused($isPromptFocused)
                .padding(.horizontal, 13)
                .padding(.vertical, 11)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(isPromptFocused ? Color.accentColor.opacity(0.75) : Color.primary.opacity(0.16), lineWidth: 1)
                )
                .disabled(chatModel.isRunning)
                .onSubmit {
                    chatModel.send(settings: settingsStore.settings)
                }

            Button {
                if chatModel.isRunning {
                    chatModel.stop()
                } else {
                    chatModel.send(settings: settingsStore.settings)
                }
            } label: {
                Image(systemName: chatModel.isRunning ? "stop.fill" : "paperplane.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.borderedProminent)
            .tint(chatModel.isRunning ? .red : .accentColor)
            .controlSize(.large)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!chatModel.isRunning && chatModel.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .help(chatModel.isRunning ? "Stop" : "Send")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func focusPromptIfAvailable() {
        guard !chatModel.isRunning, NSApplication.shared.isActive else {
            return
        }
        DispatchQueue.main.async {
            isPromptFocused = true
        }
    }
}

private struct TerminalApprovalView: View {
    let request: LocalScreenAgentTerminalCommandApprovalRequest
    let onApprove: () -> Void
    let onDeny: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "terminal")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Approve Terminal Command")
                        .font(.system(size: 20, weight: .semibold))
                    Text("The agent wants to run this local command.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Command")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                ScrollView {
                    Text(request.command)
                        .textSelection(.enabled)
                        .font(.system(size: 13, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(minHeight: 100, maxHeight: 180)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                )
            }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("Working Directory")
                        .foregroundStyle(.secondary)
                    Text(request.workingDirectory)
                        .textSelection(.enabled)
                        .font(.system(size: 13, design: .monospaced))
                }
                GridRow {
                    Text("Timeout")
                        .foregroundStyle(.secondary)
                    Text("\(Int(request.timeoutSeconds.rounded()))s")
                        .font(.system(size: 13, design: .monospaced))
                }
            }
            .font(.system(size: 13))

            HStack {
                Spacer()
                Button("Deny") {
                    onDeny()
                }
                .keyboardShortcut(.cancelAction)

                Button("Run Command") {
                    onApprove()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(width: 560)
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
    let onToggleCollapsed: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            if message.role == .user {
                Spacer(minLength: 110)
            }

            HStack(alignment: message.role == .thinking && message.isCollapsed ? .center : .top, spacing: 9) {
                roleIcon

                VStack(alignment: message.role == .thinking && message.isCollapsed ? .center : .leading, spacing: 6) {
                    if message.role == .thinking {
                        Button {
                            onToggleCollapsed()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: message.isCollapsed ? "chevron.right" : "chevron.down")
                                    .font(.system(size: 10, weight: .bold))
                                Text(label)
                                    .font(.system(size: 12, weight: .semibold))
                                    .textCase(.uppercase)
                            }
                            .foregroundStyle(labelColor)
                        }
                        .buttonStyle(.plain)

                        if !message.isCollapsed {
                            Text(message.text)
                                .textSelection(.enabled)
                                .font(.system(size: 14, design: .monospaced))
                                .foregroundStyle(foreground)
                                .lineSpacing(2)
                        }
                    } else {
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
            }
            .padding(.vertical, 11)
            .padding(.horizontal, 13)
            .background(background)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(borderColor, lineWidth: message.role == .tool ? 1.2 : 0.6)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .frame(maxWidth: message.role == .tool || message.role == .thinking ? 680 : 610, alignment: rowAlignment)

            if message.role != .user {
                Spacer(minLength: 110)
            }
        }
    }

    private var rowAlignment: Alignment {
        if message.role == .user {
            return .trailing
        }
        return .leading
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
        case .thinking:
            Image(systemName: "text.bubble.fill")
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Color(nsColor: .systemPurple))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        case .tool:
            if message.isActive {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 24, height: 24)
                    .background(Color.yellow)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
                Image(systemName: "wrench.and.screwdriver.fill")
                    .foregroundStyle(.black)
                    .frame(width: 24, height: 24)
                    .background(Color.yellow)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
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
        case .thinking:
            return message.isCollapsed ? "Thinking Complete" : "Thinking"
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
        case .thinking:
            return Color(nsColor: .systemPurple).opacity(0.12)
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
        case .thinking:
            return Color(nsColor: .systemPurple)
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
        case .thinking:
            return Color(nsColor: .systemPurple).opacity(0.45)
        case .tool:
            return Color.orange.opacity(0.55)
        case .error:
            return Color.red.opacity(0.45)
        default:
            return Color.primary.opacity(0.08)
        }
    }
}
