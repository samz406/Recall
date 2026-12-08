import AppKit
import SwiftUI

/// Native multiline editor: preserves selection and IME composition, Shift-Return inserts a newline.
package struct RecallChatInput: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    var placeholder: String = ""
    var focusRequest: Int = 0
    let onFocus: (Bool) -> Void
    let onSubmit: () -> Void
    let onTab: () -> Bool
    let onEscape: () -> Void
    var onMoveVertical: (Int) -> Bool = { _ in false }

    package func makeCoordinator() -> Coordinator { Coordinator(self) }
    package func makeNSView(context: Context) -> NSScrollView { makeScroll(coordinator: context.coordinator) }
    private func makeScroll(coordinator: Coordinator) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        let editor = RecallInputTextView()
        editor.placeholder = placeholder
        editor.delegate = coordinator; editor.isRichText = false; editor.drawsBackground = false
        editor.font = .systemFont(ofSize: 16); editor.textColor = .labelColor; editor.insertionPointColor = NSColor(RecallPalette.accent)
        editor.textContainerInset = .zero; editor.textContainer?.lineFragmentPadding = 0
        editor.isHorizontallyResizable = false; editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]; editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.containerSize = NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude)
        editor.isAutomaticQuoteSubstitutionEnabled = false; editor.isAutomaticDashSubstitutionEnabled = false
        editor.setAccessibilityLabel("向 Recall 提问，回车发送，Shift 加回车换行")
        scroll.documentView = editor
        return scroll
    }
    package func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        synchronize(scroll, coordinator: context.coordinator)
    }
    private func synchronize(_ scroll: NSScrollView, coordinator: Coordinator) {
        guard let editor = scroll.documentView as? RecallInputTextView else { return }
        editor.placeholder = placeholder
        // SwiftUI can refresh with the last committed binding while an IME owns marked text.
        // Replacing the native string here would destroy the composition and its selection.
        if !editor.hasMarkedText(), editor.string != text {
            editor.string = text
            editor.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        }
        editor.needsDisplay = true
        editor.setFrameSize(NSSize(width: max(1, scroll.contentSize.width), height: max(44, editor.frame.height)))
        coordinator.measure(editor)
        if coordinator.lastFocusRequest != focusRequest {
            coordinator.lastFocusRequest = focusRequest
            DispatchQueue.main.async { [weak editor] in
                guard let editor, let window = editor.window, window.firstResponder !== editor else { return }
                window.makeFirstResponder(editor)
            }
        }
    }
    @MainActor package final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: RecallChatInput
        var lastFocusRequest: Int = 0
        init(_ parent: RecallChatInput) { self.parent = parent }
        package func textDidBeginEditing(_ notification: Notification) { parent.onFocus(true) }
        package func textDidEndEditing(_ notification: Notification) { parent.onFocus(false) }
        package func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            parent.text = editor.string; measure(editor)
        }
        func measure(_ editor: NSTextView) {
            guard let manager = editor.layoutManager, let container = editor.textContainer else { return }
            manager.ensureLayout(for: container)
            let proposed = min(180, max(44, ceil(manager.usedRect(for: container).height) + 3))
            guard abs(parent.height - proposed) > 1 else { return }
            DispatchQueue.main.async { [weak self] in self?.parent.height = proposed }
        }
        package func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if textView.hasMarkedText() { return false }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                if ((textView as? RecallInputTextView)?.lastModifiers ?? NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).contains(.shift) { return false }
                parent.onSubmit(); return true
            }
            if commandSelector == #selector(NSResponder.insertTab(_:)) {
                if !parent.onTab() { textView.window?.selectNextKeyView(nil) }
                return true
            }
            if commandSelector == #selector(NSResponder.moveUp(_:)) { return parent.onMoveVertical(-1) }
            if commandSelector == #selector(NSResponder.moveDown(_:)) { return parent.onMoveVertical(1) }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) { parent.onEscape(); return true }
            return false
        }
    }
}

@MainActor
private final class RecallInputTextView: NSTextView {
    var placeholder = "" { didSet { needsDisplay = true } }
    var showsPlaceholder: Bool { string.isEmpty && !hasMarkedText() }
    var lastModifiers: NSEvent.ModifierFlags = []
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard showsPlaceholder else { return }
        (placeholder as NSString).draw(at: textContainerOrigin, withAttributes: [
            .font: font ?? NSFont.systemFont(ofSize: 16),
            .foregroundColor: NSColor(RecallPalette.secondary)
        ])
    }
    override func didChangeText() { super.didChangeText(); needsDisplay = true }
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        needsDisplay = true
    }
    override func unmarkText() { super.unmarkText(); needsDisplay = true }
    override func keyDown(with event: NSEvent) {
        lastModifiers = event.modifierFlags
        super.keyDown(with: event)
    }
}

package extension RecallChatInput {
    @MainActor static func verifyKeyboardBehavior() async throws {
        final class Probe {
            var text = "首行"; var height: CGFloat = 44; var sends = 0; var escapes = 0
            var interceptVertical = false; var verticalSteps: [Int] = []
        }
        let probe = Probe()
        let input = RecallChatInput(
            text: Binding(get: { probe.text }, set: { probe.text = $0 }),
            height: Binding(get: { probe.height }, set: { probe.height = $0 }),
            onFocus: { _ in },
            onSubmit: { probe.sends += 1 },
            onTab: { false },
            onEscape: { probe.escapes += 1 },
            onMoveVertical: { step in
                guard probe.interceptVertical else { return false }
                probe.verticalSteps.append(step)
                return true
            }
        )
        let coordinator = input.makeCoordinator()
        let scroll = input.makeScroll(coordinator: coordinator)
        let editor = scroll.documentView as! RecallInputTextView
        scroll.frame = NSRect(x: 0, y: 0, width: 400, height: 120)
        editor.setFrameSize(NSSize(width: 400, height: 44))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 120), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = scroll; window.makeKeyAndOrderFront(nil); window.makeFirstResponder(editor)
        defer { window.orderOut(nil) }
        editor.isRichText = false; editor.string = probe.text; editor.delegate = coordinator
        editor.setSelectedRange(NSRange(location: (probe.text as NSString).length, length: 0))
        func enter(shift: Bool) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? [.shift] : [], timestamp: 0, windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
            editor.keyDown(with: event)
        }
        enter(shift: true)
        guard probe.text.contains("\n"), probe.sends == 0 else { throw KeyboardFailure.contract }
        guard !coordinator.textView(editor, doCommandBy: #selector(NSResponder.moveUp(_:))),
              !coordinator.textView(editor, doCommandBy: #selector(NSResponder.moveDown(_:))),
              probe.verticalSteps.isEmpty else { throw KeyboardFailure.contract }
        probe.interceptVertical = true
        guard coordinator.textView(editor, doCommandBy: #selector(NSResponder.moveDown(_:))),
              coordinator.textView(editor, doCommandBy: #selector(NSResponder.moveUp(_:))),
              probe.verticalSteps == [1, -1] else { throw KeyboardFailure.contract }
        probe.interceptVertical = false
        enter(shift: false)
        guard probe.sends == 1 else { throw KeyboardFailure.contract }
        editor.setMarkedText("中文组词", selectedRange: NSRange(location: 0, length: 2), replacementRange: NSRange(location: NSNotFound, length: 0))
        probe.interceptVertical = true
        guard !coordinator.textView(editor, doCommandBy: #selector(NSResponder.insertNewline(_:))), probe.sends == 1 else { throw KeyboardFailure.contract }
        guard !coordinator.textView(editor, doCommandBy: #selector(NSResponder.moveDown(_:))), probe.verticalSteps == [1, -1] else { throw KeyboardFailure.contract }
        guard !coordinator.textView(editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))), probe.escapes == 0 else { throw KeyboardFailure.contract }
        probe.interceptVertical = false
        editor.unmarkText()
        guard coordinator.textView(editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))), probe.escapes == 1 else { throw KeyboardFailure.contract }
        editor.string = ""; probe.text = ""
        guard editor.showsPlaceholder else { throw KeyboardFailure.contract }
        editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        let composition = editor.string, markedRange = editor.markedRange()
        // Simulate an unrelated SwiftUI refresh before the composed text has reached its binding.
        probe.text = ""
        input.synchronize(scroll, coordinator: coordinator)
        guard editor.hasMarkedText(), editor.string == composition, editor.markedRange() == markedRange,
              !editor.showsPlaceholder else { throw KeyboardFailure.contract }
        editor.insertText("你", replacementRange: editor.markedRange())
        guard editor.string.contains("你"), !editor.showsPlaceholder else { throw KeyboardFailure.contract }
        editor.string = ""; editor.didChangeText()
        guard editor.showsPlaceholder, probe.text.isEmpty else { throw KeyboardFailure.contract }
        editor.string = String(repeating: "这是一段用于验证自动增高的合成文字。", count: 20)
        coordinator.measure(editor)
        try await Task.sleep(for: .milliseconds(20))
        guard probe.height > 44 && probe.height <= 180 else { throw KeyboardFailure.contract }
        print("PASS: native chat input keyboard routing, IME placeholder/refresh/commit/clear and bounded multiline growth")
    }
    private enum KeyboardFailure: Error { case contract }
}

