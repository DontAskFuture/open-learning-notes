import AppKit
import CoreEngine
import CoreModels
import SwiftUI

// MARK: - AppKit Delegate (Adaptive Appearance, Deep Idle & Graceful CoreEngine Teardown)

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var appState: AppState?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        appState?.applyAppKitAppearance()
        NSApp.activate(ignoringOtherApps: true)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.appState?.applyAppKitAppearance()
            if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
                window.makeKeyAndOrderFront(nil)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState?.speechDictation.stop()
        guard let state = appState, let engine = state.engine else { return }
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            await engine.stopGitBackupScheduler()
            await engine.shutdown()
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 2.0)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if appState?.isDeepIdle == true {
            appState?.isDeepIdle = false
        }
    }
}

// MARK: - Native macOS 15 Application Entry Point

@main
struct OpenLearningNotesApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var appState = AppState()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        WindowGroup("Open Learning Notes", id: "main") {
            MainWorkspaceView(appState: appState)
                .frame(minWidth: 1080, minHeight: 700)
                .preferredColorScheme(appState.appearanceMode.preferredColorScheme)
                .onAppear {
                    appDelegate.appState = appState
                    appState.applyAppKitAppearance()
                }
                .task {
                    appDelegate.appState = appState
                    await appState.bootIfNeeded()
                }
        }
        .defaultSize(width: 1380, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Conversation") {
                    appState.selectedSection = .qa
                    appState.startNewChat()
                }
                .keyboardShortcut("t", modifiers: .command)

                Button("New Note") {
                    Task { await appState.createNewNote() }
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("New Project…") {
                    appState.presentedProjectSheet = .create
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])

                Divider()

                Button("Pin Source…") {
                    appState.showPinSourceSheet = true
                }
                .keyboardShortcut("p", modifiers: [.command, .option])
            }

            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    appState.showSettingsSheet = true
                }
                .keyboardShortcut(",", modifiers: .command)
            }

            CommandGroup(after: .pasteboard) {
                Divider()

                Button(appState.speechDictation.isListening ? "Stop & Transcribe Voice" : (appState.speechDictation.isProcessing ? "Cancel Voice Transcription" : "Voice Dictation")) {
                    appState.toggleVoiceDictationForActiveView()
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])
            }

            CommandMenu("Navigate") {
                Button("Search Vault…") {
                    appState.showCommandPalette = true
                }
                .keyboardShortcut("k", modifiers: .command)

                Button("Toggle Fast / Deep Model") {
                    Task { await appState.toggleFastDeepModel() }
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])

                Divider()

                ForEach(WorkspaceSection.allCases) { section in
                    Button(section.title) {
                        appState.selectedSection = section
                    }
                    .keyboardShortcut(section.shortcutKey, modifiers: .command)
                }

                Divider()

                Menu("Appearance") {
                    ForEach(AppearanceMode.allCases) { mode in
                        Button {
                            appState.appearanceMode = mode
                        } label: {
                            HStack {
                                Text(mode.label)
                                if appState.appearanceMode == mode {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }

                Divider()

                Button("Check Sources for Updates") {
                    Task { await appState.pingAllSources() }
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])

                Button("Enter Low-Memory Idle") {
                    Task { await appState.enterDeepIdleMode(hideWindows: true) }
                }
                .keyboardShortcut("i", modifiers: [.command, .option])
            }
        }

        MenuBarExtra("Open Learning Notes", systemImage: "brain.head.profile") {
            MenuBarStatusContent(
                appState: appState,
                openMainWindow: {
                    appState.wakeFromDeepIdle()
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
            )
        }
        .menuBarExtraStyle(.menu)
    }
}

// MARK: - MenuBarExtra Content

private struct MenuBarStatusContent: View {
    @Bindable var appState: AppState
    let openMainWindow: () -> Void

    var body: some View {
        VStack(alignment: .leading) {
            Text(appState.activeNotebook?.title ?? "Open Learning Notes")
                .font(.headline)
            Text(appState.menuBarStatusLine)
                .font(.caption)
        }

        Divider()

        Text("Due Cards: \(appState.totalDueCards)")
        Text("Upstream Updates: \(appState.totalStaleCount)")
        Text("Sources Inbox: \(appState.pendingTriageCount)")
        Text(appState.gitBackupMenuBarSummary)

        Divider()

        Button("Open Workspace") {
            openMainWindow()
        }

        Button("Search Vault (⌘K)") {
            openMainWindow()
            appState.showCommandPalette = true
        }

        if appState.isGitBackupRemoteConfigured {
            Button(appState.isSyncingGitBackup ? "Syncing Vault…" : "Sync Vault Now") {
                Task { await appState.runGitBackupNow() }
            }
            .disabled(appState.isSyncingGitBackup || appState.engine == nil)
        } else {
            Button("Configure Git Backup…") {
                openMainWindow()
                appState.scrollToGitBackupInSettings = true
                appState.showSettingsSheet = true
            }
        }

        Button("Check Sources") {
            Task { await appState.pingAllSources() }
        }
        .disabled(appState.isPingingSources || appState.engine == nil)

        Button(appState.isDeepIdle ? "Wake Workspace" : "Enter Low-Memory Idle") {
            if appState.isDeepIdle {
                openMainWindow()
            } else {
                Task { await appState.enterDeepIdleMode(hideWindows: true) }
            }
        }

        Divider()

        Button("Quit Open Learning Notes") {
            Task {
                await appState.shutdownEngine()
                NSApp.terminate(nil)
            }
        }
        .keyboardShortcut("q", modifiers: .command)
    }
}
