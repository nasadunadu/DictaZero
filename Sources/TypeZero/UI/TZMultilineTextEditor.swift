import SwiftUI
import AppKit

// MARK: - AppKit IME-Safe Multiline Editor (Zero Marked-Text Interruption, Zero Caret Jumps)

enum TZEditorRole: Equatable, Sendable {
    case standard
    case homeSandbox
    case stylePreviewRawInput
}

@MainActor
extension NSTextView {
    /// Safely replaces the active dictation range `[originUTF16, originUTF16 + currentLengthUTF16)`
    /// inside any editable AppKit `NSTextView` (including `TZIMESafeTextView` and SwiftUI `TextField` field editors),
    /// clamping bounds in UTF-16 code units, firing `didChangeText()` so `@Binding` stays synced, and preserving Undo.
    @discardableResult
    func replaceSessionRange(
        originUTF16: Int,
        currentLengthUTF16: Int,
        with replacement: String
    ) -> Int {
        if hasMarkedText() {
            unmarkText()
        }
        let totalUTF16 = (string as NSString).length
        let safeOrigin = max(0, min(originUTF16, totalUTF16))
        let maxAvail = max(0, totalUTF16 - safeOrigin)
        let safeCurrentLen = max(0, min(currentLengthUTF16, maxAvail))
        let targetRange = NSRange(location: safeOrigin, length: safeCurrentLen)

        if shouldChangeText(in: targetRange, replacementString: replacement) {
            replaceCharacters(in: targetRange, with: replacement)
            didChangeText()
        } else {
            textStorage?.replaceCharacters(in: targetRange, with: replacement)
            didChangeText()
        }

        let nextTotal = (string as NSString).length
        let newLen = (replacement as NSString).length
        let nextCaret = min(safeOrigin + newLen, nextTotal)
        setSelectedRange(NSRange(location: nextCaret, length: 0))
        scrollRangeToVisible(NSRange(location: nextCaret, length: 0))
        needsDisplay = true
        return newLen
    }
}

/// Scroll view wrapper that forwards wheel events to the enclosing SwiftUI ScrollView
/// whenever the editor content does not overflow its viewport.
final class TZEditorScrollView: NSScrollView {
    override func layout() {
        super.layout()
        if let textView = documentView as? NSTextView {
            let minH = max(0, contentSize.height)
            let w = contentSize.width
            if abs(textView.minSize.height - minH) > 0.5 {
                textView.minSize = NSSize(width: 0, height: minH)
            }
            let needHeightUpdate = textView.frame.height < minH
            let needWidthUpdate = w > 1 && abs(textView.frame.width - w) > 0.5
            if needHeightUpdate || needWidthUpdate {
                let targetW = w > 1 ? w : textView.frame.width
                let targetH = max(minH, textView.frame.height)
                textView.setFrameSize(NSSize(width: targetW, height: targetH))
            }
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard let documentView = documentView else {
            super.scrollWheel(with: event)
            return
        }
        let needsVerticalScroll = documentView.bounds.height > contentView.bounds.height + 1.0
        if needsVerticalScroll {
            super.scrollWheel(with: event)
        } else {
            nextResponder?.scrollWheel(with: event)
        }
    }
}

/// NSTextView subclass that draws placeholder text purely in AppKit while strictly
/// suppressing placeholder display and attribute re-application during CJK IME composition (`hasMarkedText()`).
final class TZIMESafeTextView: NSTextView {
    var editorRole: TZEditorRole = .standard
    var onFocusChange: ((Bool) -> Void)?
    var placeholderStringText: String = "" {
        didSet {
            if oldValue != placeholderStringText {
                needsDisplay = true
            }
        }
    }
    var placeholderTextColor: NSColor = TZTheme.inkMutedNS {
        didSet {
            needsDisplay = true
        }
    }
    var editorFontSize: CGFloat = 13
    var editorLineSpacing: CGFloat = 3.5
    var editorTextColor: NSColor = TZTheme.inkPrimaryNS

    func applyEditorTypography(
        fontSize: CGFloat,
        lineSpacing: CGFloat,
        textColor: NSColor,
        insertionColor: NSColor
    ) {
        editorFontSize = fontSize
        editorLineSpacing = lineSpacing
        editorTextColor = textColor

        let font = NSFont.systemFont(ofSize: fontSize)
        let para = NSMutableParagraphStyle()
        para.lineSpacing = lineSpacing

        self.font = font
        self.textColor = textColor
        self.insertionPointColor = insertionColor
        self.defaultParagraphStyle = para
        self.typingAttributes = [
            .font: font,
            .foregroundColor: textColor,
            .paragraphStyle: para
        ]

        // Refresh attributes for existing committed text only when IME composition is inactive,
        // preserving the user's exact selection/caret range.
        if !hasMarkedText(), let storage = textStorage, storage.length > 0 {
            let savedRange = selectedRange()
            let fullRange = NSRange(location: 0, length: storage.length)
            storage.beginEditing()
            storage.addAttributes([
                .font: font,
                .foregroundColor: textColor,
                .paragraphStyle: para
            ], range: fullRange)
            storage.endEditing()
            let safeLoc = min(savedRange.location, storage.length)
            let safeLen = min(savedRange.length, max(0, storage.length - safeLoc))
            let clamped = NSRange(location: safeLoc, length: safeLen)
            if selectedRange() != clamped {
                setSelectedRange(clamped)
            }
        }
        needsDisplay = true
    }

    override func setMarkedText(
        _ string: Any,
        selectedRange: NSRange,
        replacementRange: NSRange
    ) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        needsDisplay = true
    }

    override func unmarkText() {
        super.unmarkText()
        needsDisplay = true
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            Task { @MainActor [weak self] in
                self?.onFocusChange?(true)
            }
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            Task { @MainActor [weak self] in
                self?.onFocusChange?(false)
            }
        }
        return resigned
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty,
              !hasMarkedText(),
              !placeholderStringText.isEmpty,
              let container = textContainer else {
            return
        }

        let font = self.font ?? NSFont.systemFont(ofSize: editorFontSize)
        let para = (defaultParagraphStyle?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        para.lineSpacing = editorLineSpacing

        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: placeholderTextColor,
            .paragraphStyle: para
        ]
        let origin = textContainerOrigin
        let padding = container.lineFragmentPadding
        let availableWidth = max(40, bounds.width - (origin.x + padding) * 2)
        let availableHeight = max(20, bounds.height - origin.y * 2)
        let drawRect = NSRect(
            x: origin.x + padding,
            y: origin.y,
            width: availableWidth,
            height: availableHeight
        )
        (placeholderStringText as NSString).draw(
            with: drawRect,
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs
        )
    }
}

struct TZMultilineTextEditor: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String = ""
    var fontSize: CGFloat = 13
    var lineSpacing: CGFloat = 3.5
    var maxLength: Int? = nil
    var textInset: NSSize = NSSize(width: 6, height: 8)
    var role: TZEditorRole = .standard
    var onFocusChange: ((Bool) -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme

    func makeCoordinator() -> Coordinator {
        Coordinator(
            initialText: text,
            maxLength: maxLength,
            onTextChange: { nextValue in
                if text != nextValue {
                    text = nextValue
                }
            }
        )
    }

    func makeNSView(context: Context) -> TZEditorScrollView {
        let scrollView = TZEditorScrollView()
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)

        let textView = TZIMESafeTextView()
        textView.delegate = context.coordinator
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindPanel = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainerInset = textInset
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)

        textView.editorRole = role
        textView.onFocusChange = onFocusChange
        textView.placeholderStringText = placeholder
        textView.placeholderTextColor = TZTheme.inkMutedNS
        textView.string = text
        textView.applyEditorTypography(
            fontSize: fontSize,
            lineSpacing: lineSpacing,
            textColor: TZTheme.inkPrimaryNS,
            insertionColor: TZTheme.accentNS
        )

        context.coordinator.lastSyncedText = text
        context.coordinator.lastColorScheme = colorScheme
        context.coordinator.lastFontSize = fontSize
        context.coordinator.lastLineSpacing = lineSpacing

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: TZEditorScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.maxLength = maxLength
        coordinator.onTextChange = { nextValue in
            if self.text != nextValue {
                self.text = nextValue
            }
        }

        guard let textView = scrollView.documentView as? TZIMESafeTextView else { return }

        if textView.editorRole != role {
            textView.editorRole = role
        }
        textView.onFocusChange = onFocusChange
        if textView.placeholderStringText != placeholder {
            textView.placeholderStringText = placeholder
        }
        if textView.textContainerInset != textInset {
            textView.textContainerInset = textInset
        }

        let appearanceChanged = (coordinator.lastColorScheme != colorScheme)
        let typographyChanged = (coordinator.lastFontSize != fontSize || coordinator.lastLineSpacing != lineSpacing)
        if appearanceChanged {
            scrollView.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
            coordinator.lastColorScheme = colorScheme
        }

        if (appearanceChanged || typographyChanged) && !textView.hasMarkedText() {
            coordinator.lastFontSize = fontSize
            coordinator.lastLineSpacing = lineSpacing
            textView.placeholderTextColor = TZTheme.inkMutedNS
            textView.applyEditorTypography(
                fontSize: fontSize,
                lineSpacing: lineSpacing,
                textColor: TZTheme.inkPrimaryNS,
                insertionColor: TZTheme.accentNS
            )
        }

        coordinator.syncExternalTextIfNeeded(text, on: textView)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var onTextChange: (String) -> Void
        var maxLength: Int?
        var lastSyncedText: String
        var isApplyingUserEdit: Bool = false
        var lastColorScheme: ColorScheme?
        var lastFontSize: CGFloat = 0
        var lastLineSpacing: CGFloat = 0

        init(
            initialText: String,
            maxLength: Int?,
            onTextChange: @escaping (String) -> Void
        ) {
            self.lastSyncedText = initialText
            self.maxLength = maxLength
            self.onTextChange = onTextChange
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            handleTextDidChange(textView)
        }

        func handleTextDidChange(_ textView: NSTextView) {
            // 1. Protect active CJK / dead-key IME composition:
            // never sync back to SwiftUI or overwrite textView.string while marked text is active.
            if textView.hasMarkedText() {
                textView.needsDisplay = true
                return
            }

            let current = textView.string
            if let maxLength, current.count > maxLength {
                let prevRange = textView.selectedRange()
                let clamped = String(current.prefix(maxLength))
                isApplyingUserEdit = true
                defer { isApplyingUserEdit = false }

                textView.string = clamped
                let utf16Len = (clamped as NSString).length
                let safeLoc = min(prevRange.location, utf16Len)
                textView.setSelectedRange(NSRange(location: safeLoc, length: 0))
                lastSyncedText = clamped
                onTextChange(clamped)
                textView.needsDisplay = true
                return
            }

            // 2. Normal committed edit: keep AppKit's string & caret intact; never write back to textView.string.
            isApplyingUserEdit = true
            defer { isApplyingUserEdit = false }
            lastSyncedText = current
            onTextChange(current)
            textView.needsDisplay = true
        }

        func syncExternalTextIfNeeded(_ externalText: String, on textView: NSTextView) {
            guard !isApplyingUserEdit else { return }
            // Sibling UI state changes (e.g. char counters, banners) redraw SwiftUI with identical model text:
            // ignore completely so neither marked IME composition nor mid-text caret position is ever disturbed.
            guard externalText != lastSyncedText else { return }
            guard externalText != textView.string else {
                lastSyncedText = externalText
                return
            }

            if textView.hasMarkedText() {
                textView.unmarkText()
            }
            textView.string = externalText
            lastSyncedText = externalText
            if let tzTV = textView as? TZIMESafeTextView {
                tzTV.applyEditorTypography(
                    fontSize: tzTV.editorFontSize,
                    lineSpacing: tzTV.editorLineSpacing,
                    textColor: tzTV.editorTextColor,
                    insertionColor: tzTV.insertionPointColor
                )
            }
            let utf16Len = (externalText as NSString).length
            textView.setSelectedRange(NSRange(location: utf16Len, length: 0))
            textView.needsDisplay = true
        }
    }
}
