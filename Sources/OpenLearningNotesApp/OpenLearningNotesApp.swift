import AppKit
import CoreEngine
import CoreModels
import SwiftUI

// MARK: - AppKit Delegate (Accessory Deep Idle + Graceful CoreEngine Teardown)

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var appState: AppState?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
                window.makeKeyAndOrderFront(nil)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Stay resident in the macOS Menu Bar when closing the last window so Deep Idle (<= 80 MB) works seamlessly.
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard let state = appState, let engine = state.engine else { return }
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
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
                .task {
                    appDelegate.appState = appState
                    await appState.bootIfNeeded()
                }
        }
        .defaultSize(width: 1360, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Note") {
                    Task { await appState.createNewNote() }
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("New Notebook...") {
                    appState.showNewNotebookSheet = true
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])

                Divider()

                Button("Pin Source...") {
                    appState.showPinSourceSheet = true
                }
                .keyboardShortcut("p", modifiers: [.command, .option])
            }

            CommandGroup(replacing: .appSettings) {
                Button("Settings & Backends...") {
                    appState.showSettingsSheet = true
                }
                .keyboardShortcut(",", modifiers: .command)
            }

            CommandMenu("Navigate") {
                Button("Command Palette (Hybrid Search)") {
                    appState.showCommandPalette = true
                }
                .keyboardShortcut("k", modifiers: .command)

                Divider()

                ForEach(WorkspaceSection.allCases) { section in
                    Button(section.title) {
                        appState.selectedSection = section
                    }
                    .keyboardShortcut(section.shortcutKey, modifiers: .command)
                }

                Divider()

                Button("Ping All Docs") {
                    Task { await appState.pingAllSources() }
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])

                Button("Enter Deep Idle (≤ 80 MB)") {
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
            Text("Status: \(appState.menuBarStatusLine)")
                .font(.caption)
        }

        Divider()

        Text("Due FSRS-6 Cards: \(appState.totalDueCards)")
        Text("Stale Upstream Diffs: \(appState.totalStaleCount)")
        Text("Reading Triage Inbox: \(appState.pendingTriageCount)")

        Divider()

        Button("Open Workspace Window") {
            openMainWindow()
        }

        Button("Command Palette (⌘K)") {
            openMainWindow()
            appState.showCommandPalette = true
        }

        Button("Ping All Docs") {
            Task { await appState.pingAllSources() }
        }
        .disabled(appState.isPingingSources || appState.engine == nil)

        Button(appState.isDeepIdle ? "Wake from Deep Idle" : "Enter Deep Idle (≤ 80 MB)") {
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
