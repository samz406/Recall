import AppKit
import SwiftUI
import RecallKit

@MainActor
private final class CaptureFeedbackState: ObservableObject {
    @Published var writing = false
    @Published var note = ""
}

/// Shown after capture completes, so the feedback cannot cover the saved screenshot.
/// Nonactivating: the user's working app keeps keyboard focus unless the user explicitly
/// taps "Add a note" or presses the record shortcut a second time while the toast is open.
@MainActor final class CaptureFeedbackPresenter {
    private var panel: NSPanel?
    private var dismissal: Task<Void, Never>?
    private var feedbackState: CaptureFeedbackState?
    private var hasNoteAction = false
    private var returnToProcessID: Int32?

    var isShowingNotePrompt: Bool {
        panel?.isVisible == true && hasNoteAction && feedbackState?.writing == false
    }

    func dismiss(restoreFocus: Bool = false) {
        dismissal?.cancel()
        dismissal = nil
        panel?.orderOut(nil)
        hasNoteAction = false
        feedbackState = nil
        let pid = returnToProcessID
        returnToProcessID = nil
        if restoreFocus, let pid, pid != ProcessInfo.processInfo.processIdentifier {
            NSRunningApplication(processIdentifier: pid)?.activate()
        }
    }

    /// Invoked when the user presses the record shortcut a second time while the capture toast is visible.
    /// Switches the floating toast directly into keyboard note entry without taking a duplicate screenshot.
    @discardableResult
    func focusNoteEditor() -> Bool {
        guard let panel, panel.isVisible, hasNoteAction, let state = feedbackState else { return false }
        dismissal?.cancel()
        dismissal = nil
        state.writing = true
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    func show(
        _ message: String,
        subtitle: String? = nil,
        shortcutHint: String? = nil,
        target: CaptureTarget?,
        reminderTitle: String? = nil,
        reviewReminder: (() -> Void)? = nil,
        undo: (() -> Void)? = nil,
        addNote: ((String) -> Void)? = nil
    ) {
        dismiss()
        let state = CaptureFeedbackState()
        self.feedbackState = state
        self.hasNoteAction = addNote != nil
        self.returnToProcessID = target?.processID

        let baseHeight: CGFloat = addNote == nil ? 98 : 144
        let height: CGFloat = subtitle == nil ? baseHeight : baseHeight + 18
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 410, height: height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.becomesKeyOnlyIfNeeded = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.level = .floating
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let rootView = CaptureFeedbackView(
            state: state,
            message: message,
            subtitle: subtitle,
            shortcutHint: shortcutHint,
            undo: undo.map { action in
                { [weak self] in
                    self?.dismiss(restoreFocus: true)
                    action()
                }
            },
            reminderTitle: reminderTitle,
            reviewReminder: reviewReminder.map { action in
                { [weak self] in
                    self?.dismiss()
                    NSApp.activate(ignoringOtherApps: true)
                    action()
                }
            },
            addNote: addNote.map { save in
                { [weak self] note in
                    let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
                    self?.dismiss(restoreFocus: true)
                    if !trimmed.isEmpty { save(trimmed) }
                }
            },
            onCancelWriting: { [weak self] in
                self?.dismiss(restoreFocus: true)
            },
            holdOpen: { [weak self] in
                self?.dismissal?.cancel()
                self?.dismissal = nil
                self?.panel?.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
        ).recallColors()

        window.contentView = NSHostingView(rootView: rootView)
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == target?.displayID
        } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            window.setFrameOrigin(NSPoint(x: frame.maxX - 430, y: frame.maxY - height - 20))
        }
        panel = window
        window.orderFrontRegardless()
        dismissal = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(reviewReminder == nil ? 6 : 10)) } catch { return }
            self?.dismiss()
        }
    }
}

private struct CaptureFeedbackView: View {
    @ObservedObject var state: CaptureFeedbackState
    let message: String
    let subtitle: String?
    let shortcutHint: String?
    let undo: (() -> Void)?
    let reminderTitle: String?
    let reviewReminder: (() -> Void)?
    var addNote: ((String) -> Void)? = nil
    var onCancelWriting: () -> Void = {}
    var holdOpen: () -> Void = {}
    @FocusState private var noteFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: undo == nil ? "info.circle" : "checkmark.circle.fill")
                    .foregroundStyle(RecallPalette.accent)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 3) {
                    Text(message)
                        .font(.callout.weight(.medium))
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(RecallPalette.secondary)
                            .lineLimit(1)
                    }
                }
                if let undo {
                    Button(RecallLocalization.text("撤销"), action: undo)
                        .buttonStyle(.plain)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(RecallPalette.accent)
                }
            }
            if let addNote {
                if state.writing {
                    HStack(spacing: 8) {
                        TextField(
                            RecallLocalization.both("为什么存这条？回车保存，Esc 取消", "Why keep this? Return to save, Esc to cancel"),
                            text: $state.note
                        )
                        .textFieldStyle(.roundedBorder)
                        .focused($noteFocused)
                        .onSubmit { addNote(state.note) }
                        .onExitCommand { onCancelWriting() }
                        Button(RecallLocalization.both("保存", "Save")) { addNote(state.note) }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(state.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .onAppear {
                        DispatchQueue.main.async { noteFocused = true }
                    }
                } else {
                    HStack(spacing: 8) {
                        Button(RecallLocalization.both("加一句备注", "Add a note")) {
                            holdOpen()
                            state.writing = true
                        }
                        .buttonStyle(.plain)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RecallPalette.accent)
                        if let reminderTitle, let reviewReminder {
                        Button(reminderTitle, action: reviewReminder).controlSize(.small)
                    } else if let shortcutHint, !shortcutHint.isEmpty {
                            Text("·")
                                .font(.caption)
                                .foregroundStyle(RecallPalette.secondary.opacity(0.6))
                            Text(RecallLocalization.both("再按 \(shortcutHint) 直接打字", "Press \(shortcutHint) again to type"))
                                .font(.caption)
                                .foregroundStyle(RecallPalette.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 410)
        .background(RecallPalette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(RecallPalette.border, lineWidth: 1))
        .shadow(color: RecallPalette.shadow.opacity(0.18), radius: 14, y: 6)
        .onChange(of: state.writing) { _, isWriting in
            if isWriting {
                DispatchQueue.main.async { noteFocused = true }
            }
        }
    }
}
