import AppKit
import SwiftUI

/// Presents standalone floating IDM-style windows ("Download File Info" and "Download Status")
/// using `NSWindow` so browser handoffs never force the Main Window to open when closed to the Menu Bar.
@MainActor
final class FloatingWindowPresenter {
    private var promptWindows: [UUID: NSWindow] = [:]
    private var progressWindows: [UUID: NSWindow] = [:]
    private var observers: [UUID: NSObjectProtocol] = [:]

    func presentPrompt(_ request: DownloadPromptRequest, appState: AppState) {
        if let existing = promptWindows[request.id] {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let rootView = DownloadFileInfoView(
            request: request,
            appState: appState,
            onClose: { [weak self] in
                self?.closePrompt(id: request.id)
            }
        )
        let hostingController = NSHostingController(rootView: rootView)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 430),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Download File Info"
        window.contentViewController = hostingController
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace]
        window.level = .floating
        positionWindow(window, offsetIndex: promptWindows.count)

        let token = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.cleanupPrompt(id: request.id)
            }
        }
        observers[request.id] = token
        promptWindows[request.id] = window

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func closePrompt(id: UUID) {
        guard let window = promptWindows[id] else { return }
        window.close()
        cleanupPrompt(id: id)
    }

    func presentProgress(downloadID: UUID, appState: AppState) {
        if let existing = progressWindows[downloadID] {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let initialTitle = appState.downloads.first(where: { $0.id == downloadID })?.filename ?? "Download"
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 470, height: 340),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = initialTitle
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace]

        let rootView = DownloadProgressWindowView(
            downloadID: downloadID,
            appState: appState,
            onTitleChange: { [weak window] newTitle in
                window?.title = newTitle
            },
            onClose: { [weak self] in
                self?.closeProgress(downloadID: downloadID)
            }
        )
        window.contentViewController = NSHostingController(rootView: rootView)
        positionWindow(window, offsetIndex: progressWindows.count)

        let token = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.cleanupProgress(downloadID: downloadID)
            }
        }
        observers[downloadID] = token
        progressWindows[downloadID] = window

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func closeProgress(downloadID: UUID) {
        guard let window = progressWindows[downloadID] else { return }
        window.close()
        cleanupProgress(downloadID: downloadID)
    }

    func hasOpenProgressWindow(for downloadID: UUID) -> Bool {
        progressWindows[downloadID] != nil
    }

    private func positionWindow(_ window: NSWindow, offsetIndex: Int) {
        window.center()
        if offsetIndex > 0 {
            let step = CGFloat((offsetIndex % 5) * 24)
            var origin = window.frame.origin
            origin.x += step
            origin.y -= step
            window.setFrameOrigin(origin)
        }
    }

    private func cleanupPrompt(id: UUID) {
        if let token = observers.removeValue(forKey: id) {
            NotificationCenter.default.removeObserver(token)
        }
        promptWindows.removeValue(forKey: id)
    }

    private func cleanupProgress(downloadID: UUID) {
        if let token = observers.removeValue(forKey: downloadID) {
            NotificationCenter.default.removeObserver(token)
        }
        progressWindows.removeValue(forKey: downloadID)
    }
}
