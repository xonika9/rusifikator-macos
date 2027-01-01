import AppKit
import SwiftUI

struct TextAccessoryButton: Equatable {
    let size: CGSize
    let inset: CGFloat
    let isEnabled: Bool
}

struct AlignedTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool

    let placeholder: String
    let isEditable: Bool
    let isSelectable: Bool
    let preservesScrollPosition: Bool
    let trailingAccessoryButton: TextAccessoryButton?
    let accessibilityLabel: String?
    let accessibilityHint: String?

    init(
        text: Binding<String>,
        isFocused: Binding<Bool> = .constant(false),
        placeholder: String = "",
        isEditable: Bool = true,
        isSelectable: Bool = true,
        preservesScrollPosition: Bool = false,
        trailingAccessoryButton: TextAccessoryButton? = nil,
        accessibilityLabel: String? = nil,
        accessibilityHint: String? = nil
    ) {
        _text = text
        _isFocused = isFocused
        self.placeholder = placeholder
        self.isEditable = isEditable
        self.isSelectable = isSelectable
        self.preservesScrollPosition = preservesScrollPosition
        self.trailingAccessoryButton = trailingAccessoryButton
        self.accessibilityLabel = accessibilityLabel
        self.accessibilityHint = accessibilityHint
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, isFocused: $isFocused)
    }

    func makeNSView(context: Context) -> AlignedTextContainer {
        let container = AlignedTextContainer()
        let coordinator = context.coordinator
        container.textView.delegate = coordinator
        container.textView.onBecomeFirstResponder = { [weak coordinator] in
            coordinator?.handleBecomeFirstResponder()
        }
        container.textView.onResignFirstResponder = { [weak coordinator] in
            coordinator?.handleResignFirstResponder()
        }
        container.onWindowChange = { [weak coordinator] in
            coordinator?.updateUndoObservation()
        }
        coordinator.placeholderLabel = container.placeholderLabel
        coordinator.container = container
        configureStaticProperties(container)
        updateDynamicProperties(container)
        coordinator.updateUndoObservation()
        return container
    }

    static func dismantleNSView(_ container: AlignedTextContainer, coordinator: Coordinator) {
        container.onWindowChange = nil
        container.textView.onBecomeFirstResponder = nil
        container.textView.onResignFirstResponder = nil
        container.textView.delegate = nil
        coordinator.dismantle()
    }

    func updateNSView(_ container: AlignedTextContainer, context: Context) {
        context.coordinator.text = $text
        context.coordinator.isFocused = $isFocused
        updateDynamicProperties(container)
        context.coordinator.updateUndoObservation()

        let previousText = container.textView.string
        let incomingText = text as NSString
        // Сравнение Swift String каноническое: оно нормализует Unicode на
        // каждом символе. Для нередактируемого предпросмотра хватает
        // буквального сравнения: текст приходит из модели, а не из ввода.
        let textIsUnchanged = isEditable
            ? previousText == text
            : incomingText.isEqual(to: previousText)
        if !textIsUnchanged {
            let clip = container.scrollView.contentView
            let previousOrigin = clip.bounds.origin
            // Потоковый предпросмотр дописывает текст в конец. Дописывание
            // сохраняет уже разложенный префикс, а присваивание всей строки
            // заставляет TextKit разложить документ заново. Полная раскладка
            // ниже выполняется в любом случае: ползунок должен знать объём.
            if !isEditable,
               let storage = container.textView.textStorage,
               storage.length > 0,
               incomingText.hasPrefix(previousText) {
                let appended = incomingText.substring(from: storage.length)
                storage.beginEditing()
                storage.replaceCharacters(
                    in: NSRange(location: storage.length, length: 0),
                    with: NSAttributedString(
                        string: appended,
                        attributes: container.textView.typingAttributes
                    )
                )
                storage.endEditing()
            } else {
                container.textView.string = text
            }
            if isEditable {
                container.textView.undoManager?.removeAllActions()
            }
            container.layOutWholeText()
            if preservesScrollPosition {
                var bounds = clip.bounds
                bounds.origin = previousOrigin
                clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
                container.scrollView.reflectScrolledClipView(clip)
            }
        }

        if !isFocused {
            context.coordinator.clearPendingResign()
        }
        guard isEditable, let window = container.window else {
            return
        }
        if isFocused, !context.coordinator.hasPendingResign, window.firstResponder !== container.textView {
            window.makeFirstResponder(container.textView)
        }
    }

    private func configureStaticProperties(_ container: AlignedTextContainer) {
        let textView = container.textView
        textView.textColor = NSColor(AppTheme.text)
        textView.insertionPointColor = NSColor(AppTheme.accent)
        textView.font = .systemFont(ofSize: 13)
        textView.textContainerInset = NSSize(width: 10, height: 9)
        textView.textContainer?.lineFragmentPadding = 0

        container.placeholderLabel.font = .systemFont(ofSize: 13)
        container.placeholderLabel.textColor = NSColor(AppTheme.textSoft)
    }

    private func updateDynamicProperties(_ container: AlignedTextContainer) {
        let textView = container.textView
        container.trailingAccessoryButton = trailingAccessoryButton
        if textView.isEditable != isEditable {
            textView.isEditable = isEditable
        }
        if textView.allowsUndo != isEditable {
            textView.allowsUndo = isEditable
        }
        if textView.isSelectable != isSelectable {
            textView.isSelectable = isSelectable
        }
        if !isSelectable {
            let selection = textView.selectedRange()
            if selection.location != 0 || selection.length != 0 {
                textView.setSelectedRange(NSRange(location: 0, length: 0))
            }
            if textView.window?.firstResponder === textView {
                textView.window?.makeFirstResponder(nil)
            }
        }
        textView.setAccessibilityPlaceholderValue(placeholder)
        if textView.accessibilityLabel() != accessibilityLabel {
            textView.setAccessibilityLabel(accessibilityLabel)
        }
        if textView.accessibilityHelp() != accessibilityHint {
            textView.setAccessibilityHelp(accessibilityHint)
        }

        if container.placeholderLabel.stringValue != placeholder {
            container.placeholderLabel.stringValue = placeholder
        }
        container.placeholderLabel.isHidden = !text.isEmpty || placeholder.isEmpty
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var isFocused: Binding<Bool>
        weak var placeholderLabel: NSTextField?
        weak var container: AlignedTextContainer?
        private weak var observedUndoManager: UndoManager?
        private var resignGeneration: UInt64 = 0
        private var pendingResignGeneration: UInt64?

        var hasPendingResign: Bool {
            pendingResignGeneration != nil
        }

        init(text: Binding<String>, isFocused: Binding<Bool>) {
            self.text = text
            self.isFocused = isFocused
        }

        deinit {
            let center = NotificationCenter.default
            center.removeObserver(self, name: .NSUndoManagerDidUndoChange, object: nil)
            center.removeObserver(self, name: .NSUndoManagerDidRedoChange, object: nil)
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else {
                return
            }
            syncText(from: textView)
        }

        func updateUndoObservation() {
            let targetUndoManager: UndoManager? = if let textView = container?.textView, textView.isEditable {
                textView.undoManager
            } else {
                nil
            }
            guard targetUndoManager !== observedUndoManager else {
                return
            }
            stopObservingUndo()
            guard let targetUndoManager else {
                return
            }
            observedUndoManager = targetUndoManager
            let center = NotificationCenter.default
            // В TextKit 2 на macOS 26 отмена и повтор могут менять строку
            // NSTextView без вызова textDidChange(_:), поэтому слушаем
            // уведомления UndoManager отдельно.
            center.addObserver(
                self,
                selector: #selector(handleUndoOrRedo(_:)),
                name: .NSUndoManagerDidUndoChange,
                object: targetUndoManager
            )
            center.addObserver(
                self,
                selector: #selector(handleUndoOrRedo(_:)),
                name: .NSUndoManagerDidRedoChange,
                object: targetUndoManager
            )
        }

        func stopObservingUndo() {
            let center = NotificationCenter.default
            center.removeObserver(self, name: .NSUndoManagerDidUndoChange, object: nil)
            center.removeObserver(self, name: .NSUndoManagerDidRedoChange, object: nil)
            observedUndoManager = nil
        }

        @objc private func handleUndoOrRedo(_ notification: Notification) {
            guard let container,
                  container.textView.isEditable,
                  let observedUndoManager,
                  notification.object as? UndoManager === observedUndoManager else {
                return
            }
            let textView = container.textView
            guard textView.string != text.wrappedValue else {
                return
            }
            syncText(from: textView)
        }

        private func syncText(from textView: NSTextView) {
            let currentText = textView.string
            text.wrappedValue = currentText
            if let placeholderLabel {
                placeholderLabel.isHidden = !currentText.isEmpty || placeholderLabel.stringValue.isEmpty
            }

            container?.layOutWholeText()
        }

        func clearPendingResign() {
            pendingResignGeneration = nil
        }

        func dismantle() {
            pendingResignGeneration = nil
            container = nil
            placeholderLabel = nil
            stopObservingUndo()
        }

        func handleBecomeFirstResponder() {
            pendingResignGeneration = nil
            updateUndoObservation()
            guard !isFocused.wrappedValue else {
                return
            }
            Task { @MainActor [weak self] in
                guard let self,
                      let textView = self.container?.textView,
                      textView.window?.firstResponder === textView else {
                    return
                }
                self.isFocused.wrappedValue = true
            }
        }

        func handleResignFirstResponder() {
            guard isFocused.wrappedValue, pendingResignGeneration == nil else {
                return
            }
            resignGeneration &+= 1
            let generation = resignGeneration
            pendingResignGeneration = generation
            Task { @MainActor [weak self] in
                guard let self, self.pendingResignGeneration == generation else {
                    return
                }
                self.pendingResignGeneration = nil
                guard let textView = self.container?.textView,
                      textView.window?.firstResponder !== textView else {
                    return
                }
                self.isFocused.wrappedValue = false
            }
        }

        func textDidBeginEditing(_ notification: Notification) {
            pendingResignGeneration = nil
            if !isFocused.wrappedValue {
                isFocused.wrappedValue = true
            }
        }

        func textDidEndEditing(_ notification: Notification) {
            handleResignFirstResponder()
        }
    }
}

final class AlignedTextContainer: NSView {
    let scrollView = NSScrollView()
    let textView = AccessoryAwareTextView()
    let placeholderLabel = PassthroughLabel(labelWithString: "")
    private let accessoryCursorView = AccessoryCursorView()
    var onWindowChange: (() -> Void)?

    var trailingAccessoryButton: TextAccessoryButton? {
        didSet {
            guard trailingAccessoryButton != oldValue else {
                return
            }
            updateScrollerInsets()
            needsLayout = true
        }
    }

    var accessoryButtonFrame: NSRect? {
        guard let button = trailingAccessoryButton,
              button.size.width > 0,
              button.size.height > 0 else {
            return nil
        }
        return NSRect(
            x: bounds.maxX - button.inset - button.size.width,
            y: bounds.maxY - button.inset - button.size.height,
            width: button.size.width,
            height: button.size.height
        )
    }

    var accessoryCursor: NSCursor {
        trailingAccessoryButton?.isEnabled == true ? .pointingHand : .arrow
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(
            width: 0,
            height: CGFloat.greatestFiniteMagnitude
        )
        scrollView.documentView = textView
        textView.accessoryHost = self

        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        placeholderLabel.lineBreakMode = .byTruncatingTail
        placeholderLabel.maximumNumberOfLines = 1
        placeholderLabel.setAccessibilityElement(false)

        addSubview(scrollView)
        addSubview(placeholderLabel)

        // Область указателя лежит выше текста: из перекрывающихся областей
        // курсора система берёт ту, что принадлежит верхнему представлению.
        accessoryCursorView.isHidden = true
        addSubview(accessoryCursorView)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            placeholderLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            placeholderLabel.trailingAnchor.constraint(
                lessThanOrEqualTo: trailingAnchor,
                constant: -6
            ),
            placeholderLabel.topAnchor.constraint(equalTo: topAnchor, constant: 8)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.invalidateCursorRects(for: accessoryCursorView)
        onWindowChange?()
    }

    private var laidOutWidth: CGFloat = -1
    private var laidOutAccessoryFrame: NSRect?

    override func layout() {
        super.layout()
        updateAccessoryCursorArea()

        if bounds.width != laidOutWidth {
            laidOutWidth = bounds.width
            layOutWholeText()
        }
    }

    private func updateScrollerInsets() {
        guard let button = trailingAccessoryButton else {
            scrollView.scrollerInsets = NSEdgeInsets()
            return
        }
        scrollView.scrollerInsets = NSEdgeInsets(
            top: button.inset * 2 + button.size.height,
            left: 0,
            bottom: 0,
            right: 0
        )
    }

    private func updateAccessoryCursorArea() {
        guard let frame = accessoryButtonFrame else {
            accessoryCursorView.isHidden = true
            laidOutAccessoryFrame = nil
            return
        }
        accessoryCursorView.isHidden = false
        accessoryCursorView.cursor = accessoryCursor
        guard frame != laidOutAccessoryFrame else {
            return
        }
        laidOutAccessoryFrame = frame
        accessoryCursorView.frame = frame
        window?.invalidateCursorRects(for: accessoryCursorView)
    }

    /// Раскладывает весь текст, а не только видимую часть.
    ///
    /// По умолчанию раскладка ленивая: высота документа растёт по мере
    /// прокрутки, поэтому ползунок сначала выглядит длиннее, чем должен, и
    /// уменьшается на ходу. После полной раскладки он сразу показывает
    /// настоящий объём текста.
    func layOutWholeText() {
        guard bounds.width > 0 else {
            return
        }
        if let layoutManager = textView.textLayoutManager {
            layoutManager.ensureLayout(for: layoutManager.documentRange)
            return
        }
        if let layoutManager = textView.layoutManager,
           let textContainer = textView.textContainer {
            layoutManager.ensureLayout(for: textContainer)
        }
    }
}

final class AccessoryCursorView: NSView {
    var cursor: NSCursor = .pointingHand {
        didSet {
            guard cursor !== oldValue else {
                return
            }
            window?.invalidateCursorRects(for: self)
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursor)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

/// Текстовое поле, которое уступает угол с кнопкой.
///
/// Каретку над текстом `NSTextView` ставит и по областям курсора, и на каждом
/// движении мыши. Второй путь перебивает любые чужие области, поэтому поле
/// должно уступать угол с кнопкой само.
final class AccessoryAwareTextView: NSTextView {
    weak var accessoryHost: AlignedTextContainer?
    var onBecomeFirstResponder: (() -> Void)?
    var onResignFirstResponder: (() -> Void)?

    override var acceptsFirstResponder: Bool {
        (isEditable || isSelectable) && super.acceptsFirstResponder
    }

    override func becomeFirstResponder() -> Bool {
        guard isEditable || isSelectable else { return false }
        let became = super.becomeFirstResponder()
        if became {
            onBecomeFirstResponder?()
        }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            onResignFirstResponder?()
        }
        return resigned
    }

    override func copy(_ sender: Any?) {
        guard isSelectable else { return }
        super.copy(sender)
    }

    override func selectAll(_ sender: Any?) {
        guard isSelectable else { return }
        super.selectAll(sender)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard isSelectable else { return nil }
        return super.menu(for: event)
    }

    override func mouseMoved(with event: NSEvent) {
        guard applyAccessoryCursor(for: event) else {
            super.mouseMoved(with: event)
            return
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        guard applyAccessoryCursor(for: event) else {
            super.cursorUpdate(with: event)
            return
        }
    }

    private func applyAccessoryCursor(for event: NSEvent) -> Bool {
        guard let host = accessoryHost,
              let frame = host.accessoryButtonFrame else {
            return false
        }
        let point = host.convert(event.locationInWindow, from: nil)
        guard frame.contains(point) else {
            return false
        }
        host.accessoryCursor.set()
        return true
    }
}

final class PassthroughLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    nonisolated override func accessibilityChildren() -> [Any]? {
        []
    }
}
