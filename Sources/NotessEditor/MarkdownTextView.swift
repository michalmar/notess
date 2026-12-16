import AppKit
import NotessCore
import UniformTypeIdentifiers

/// The editor's `NSTextView`: live Markdown formatting and clickable task boxes.
///
/// Do not access `layoutManager` here: it switches the view to TextKit 1.
public final class MarkdownTextView: NSTextView {
    let highlighter = MarkdownHighlighter()
    lazy var headingFolding = HeadingFolding(textView: self)
    lazy var taskCheckboxes = TaskCheckboxes(textView: self)
    lazy var taskDueDateChips = TaskDueDateChips(textView: self)
    var linkCache = LinkCache()
    private var scrollObserver: NSObjectProtocol?
    private var pointerTrackingArea: NSTrackingArea?
    /// Called when disclosure changes the read-only view's fitting height.
    var onHeadingLayoutChange: (() -> Void)? {
        get { headingFolding.onLayoutChange }
        set { headingFolding.onLayoutChange = newValue }
    }

    public override func layout() {
        super.layout()
        headingFolding.layoutButtons()
        positionInlineImageViews(layingOutViewport: false)
        taskCheckboxes.layout()
        taskDueDateChips.layout()
        refreshPointingHand()
    }

    public override func accessibilityChildren() -> [Any]? {
        (super.accessibilityChildren() ?? []) + taskCheckboxes.accessibilityChildren
    }

    /// See `MarkdownTextView+Pointer.swift`.
    public override func cursorUpdate(with event: NSEvent) {
        if !updatePointingHand(at: convert(event.locationInWindow, from: nil)) {
            super.cursorUpdate(with: event)
        }
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTrackingArea { removeTrackingArea(pointerTrackingArea) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        pointerTrackingArea = area
    }

    public override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        if !updatePointingHand(at: convert(event.locationInWindow, from: nil)) { restoreTextCursor() }
    }

    public override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        scrollObserver = nil
        guard let clipView = enclosingScrollView?.contentView else { return }
        // Scrolling moves targets under a still mouse.
        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: clipView, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.needsLayout = true
                self?.refreshPointingHand()
            }
        }
    }

    @objc public func toggleHeadingFold(_ sender: Any?) {
        let location = (sender as? NSMenuItem)?.representedObject as? Int ?? selectedRange().location
        guard isSelectable, headingFolding.canToggle(at: location) else {
            NSSound.beep()
            return
        }
        headingFolding.toggle(at: location)
    }

    func addHeadingFoldItem(to menu: NSMenu, at location: Int) {
        guard isSelectable else { return }
        if headingFolding.canToggle(at: location) {
            let item = NSMenuItem(
                title: "Sbalit nebo rozbalit nadpis",
                action: #selector(toggleHeadingFold(_:)), keyEquivalent: ""
            )
            item.target = self
            item.representedObject = location
            menu.insertItem(.separator(), at: 0)
            menu.insertItem(item, at: 0)
        }
    }

    public var onCopyHeadingLink: ((NSRange) -> Void)?

    func addHeadingLinkItem(to menu: NSMenu, at location: Int) {
        guard isSelectable, !hasMarkedText(), onCopyHeadingLink != nil,
              let heading = HeadingSection.split(string).first(where: {
                  $0.headingRange != nil && location >= $0.range.location
                      && (location < $0.bodyRange.location || location == $0.headingRange?.upperBound)
              }), let range = heading.headingRange else { return }
        let item = NSMenuItem(
            title: "Kopírovat odkaz na nadpis", action: #selector(copyHeadingLink(_:)), keyEquivalent: ""
        )
        item.target = self
        item.representedObject = NSValue(range: range)
        menu.insertItem(item, at: 0)
    }

    @objc private func copyHeadingLink(_ sender: NSMenuItem) {
        guard isSelectable, let range = (sender.representedObject as? NSValue)?.rangeValue,
              let onCopyHeadingLink else {
            NSSound.beep()
            return
        }
        onCopyHeadingLink(range)
    }

    // MARK: Find in note

    lazy var find = EditorFind(textView: self)

    /// Cmd+F: opens the find bar for this note and focuses its query field.
    @objc public func showFind(_ sender: Any?) {
        guard isSelectable else {
            NSSound.beep()
            return
        }
        find.show()
    }

    /// The Edit ▸ Find items (Find, Find Next, Find Previous, Use Selection for Find)
    /// drive the in-note find bar instead of AppKit's own, which also offers replacement.
    public override func performFindPanelAction(_ sender: Any?) {
        let tag = (sender as? NSValidatedUserInterfaceItem)?.tag ?? NSTextFinder.Action.showFindInterface.rawValue
        // Replacement is out of scope: its actions are ignored.
        switch NSTextFinder.Action(rawValue: tag) {
        case .nextMatch: find.step(forward: true)
        case .previousMatch: find.step(forward: false)
        case .setSearchString: find.useSelectionAsQuery()
        case .showFindInterface: showFind(sender)
        default: NSSound.beep()
        }
    }

    /// The ranges the open find bar highlights, in note order.
    var findMatches: [NSRange] { find.matches }

    func findHighlightRects(for range: NSRange) -> [NSRect] { find.rects(for: range) }

    public override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        find.drawHighlights(in: rect)
    }

    public override func scrollRangeToVisible(_ range: NSRange) {
        headingFolding.reveal(range)
        super.scrollRangeToVisible(range)
    }
    public var onPasteImage: ((Data, String) -> String?)?
    public var inlineImageData: ((String) -> Data?)?
    public var onOpenImagePreview: ((ImagePreviewContent) -> Void)?
    var imageGalleryEnclosingHeadings: [String] = []
    public var onImageLoadFailure: ((String) -> Void)?
    /// Called after inline images changed the height the text needs.
    var onInlineImagesLaidOut: (() -> Void)?
    public var noteURL: URL? {
        didSet {
            guard oldValue != noteURL else { return }
            imageCache.removeAll()
            reportedImageFailures.removeAll()
            scheduleInlineImageRefresh()
            tagCompleter.dismiss()
        }
    }

    // MARK: Tag completion

    /// Where Tag completion looks up saved Tags; nil turns completion off.
    public var tagSuggestionSource: TagSuggestionSource? {
        didSet {
            if oldValue?.id != tagSuggestionSource?.id {
                tagCompleter.sourceDidChange()
            } else if oldValue?.revision != tagSuggestionSource?.revision {
                tagCompleter.vocabularyDidRefresh()
            }
        }
    }
    /// Called when a Tag lookup fails; completion stays closed and editing continues.
    public var onTagSuggestionFailure: ((Error) -> Void)?
    lazy var tagCompleter = TagCompleter(textView: self)
    /// Where the text changed since the last `didChangeText()` (after the
    /// change), for Tag completion.
    private var pendingEditedRange: NSRange?
    /// True while undo or redo reports its change, which must not open completion.
    private var isReportingUndoOrRedo = false
    /// True while a Tag completion is being inserted, which must not reopen completion.
    private var isApplyingTagCompletion = false

    /// Replaces a Tag with an accepted suggestion as one undoable edit.
    /// The Tag prefix the caret is in, if the editor can complete it now.
    func tagCompletionContextAtCaret() -> TagCompletionContext? {
        guard isEditable, !hasMarkedText(), let textStorage else { return nil }
        let selection = selectedRange()
        guard selection.length == 0 else { return nil }
        return highlighter.lexer.tagCompletionContext(at: selection.location, in: textStorage.mutableString)
    }

    func applyTagCompletion(replacing range: NSRange, with tag: String) -> Bool {
        isApplyingTagCompletion = true
        defer { isApplyingTagCompletion = false }
        return replace(range, with: tag, actionName: "Doplnit štítek")
    }

    /// The Tag suggestions shown under the caret (`#tag`), empty when closed.
    var visibleTagSuggestions: [String] { tagCompleter.visibleRows }

    /// The highlighted suggestion (`#tag`), the one Tab accepts.
    var selectedTagSuggestion: String? { tagCompleter.selectedRow }

    /// The suggestions in view in the list, i.e. not scrolled away (`#tag`).
    var tagSuggestionsInView: [String] { tagCompleter.rowsInView }

    public override var isEditable: Bool {
        didSet {
            if !isEditable { tagCompleter.dismiss() }
            needsLayout = true
        }
    }

    public override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { needsLayout = true }
        return became
    }

    public override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            tagCompleter.dismiss()
            // Leaving the editor turns the caret line's Due Dates back into chips.
            needsLayout = true
        }
        return resigned
    }

    /// Up and Down move the highlight in open Tag suggestions instead of the caret.
    public override func moveUp(_ sender: Any?) {
        if tagCompleter.moveSelection(by: -1) { return }
        super.moveUp(sender)
    }

    public override func moveDown(_ sender: Any?) {
        if tagCompleter.moveSelection(by: 1) { return }
        super.moveDown(sender)
    }

    /// Escape closes open Tag suggestions without editing.
    public override func cancelOperation(_ sender: Any?) {
        if find.isOpen, tagCompleter.visibleRows.isEmpty {
            find.close()
            return
        }
        let wasShowing = !tagCompleter.visibleRows.isEmpty
        tagCompleter.dismiss()
        // NSTextView does not implement cancelOperation(_:), so calling super
        // raises; pass Escape up the responder chain as if unhandled here.
        if !wasShowing { nextResponder?.doCommand(by: #selector(NSResponder.cancelOperation(_:))) }
    }

    @MainActor
    private final class InlineImageView: NSImageView {
        var onClick: (() -> Void)?

        override func mouseDown(with event: NSEvent) {
            onClick?()
        }
    }

    @MainActor
    private final class InlineImagePreview {
        let source: String
        var range: NSRange
        var paragraphRange: NSRange
        let image: NSImage
        let imageView = InlineImageView()

        init(source: String, range: NSRange, paragraphRange: NSRange, image: NSImage) {
            self.source = source
            self.range = range
            self.paragraphRange = paragraphRange
            self.image = image
        }
    }

    private var inlineImagePreviews: [InlineImagePreview] = []
    private var imageCache: [String: NSImage] = [:]
    private var reportedImageFailures: Set<String> = []

    var displayedInlineImageCount: Int { inlineImagePreviews.count }

    /// Each drawn preview's Markdown source range and image frame (view coordinates).
    var visibleInlineImageFrames: [(range: NSRange, frame: NSRect)] {
        inlineImagePreviews.filter { !$0.imageView.isHidden }.map { ($0.range, $0.imageView.frame) }
    }

    /// Called when the user clicks a `[[wiki-link]]`; the click then does not move the caret.
    public var onWikiLinkClick: ((WikiLink) -> Void)? {
        didSet { refreshPointingHand() }
    }
    public var onOpenWebLink: ((URL) -> Void)? {
        didSet { refreshPointingHand() }
    }
    /// Called with a Command-clicked Local Path Link; the editor never
    /// resolves or opens the path itself. Without it paths are plain text.
    public var onOpenLocalPath: ((LocalPathLink) -> Void)? {
        didSet { refreshPointingHand() }
    }
    /// Read-only views open web and Local Path Links on an ordinary click.
    var opensWebLinksOnPlainClick = false
    /// Called with the normalised name of a clicked `#tag` when the button comes
    /// up; the click then does not move the caret. Without it Tags are plain text.
    public var onTagClick: ((String) -> Void)? {
        didSet { refreshPointingHand() }
    }
    /// A Tag click waiting for mouse-up; dragging away selects text instead.
    private var pendingTagClick: (name: String, mouseDown: NSEvent)?
    /// Replaces the hand-off to `NSTextView`'s selection tracking in tests,
    /// whose host cannot run that tracking loop.
    var tagDragSelectionOverride: ((_ mouseDown: NSEvent, _ drag: NSEvent) -> Void)?

    /// Fonts and colours; setting a different style restyles the whole note,
    /// unless only the surface colours (background, selection, caret) change.
    public var markdownStyle: MarkdownEditorStyle {
        get { highlighter.style }
        set {
            if newValue.withoutSurfaceColors == highlighter.style.withoutSurfaceColors {
                // Restyling would invalidate TextKit 2 layout and re-estimate
                // the document height for a change that needs only a redraw.
                applySurfaceColors(newValue.colors)
                highlighter.style = newValue
                return
            }
            let anchor = readingAnchor()
            applySurfaceColors(newValue.colors)
            font = newValue.font
            if let textStorage {
                highlighter.setStyle(newValue, for: textStorage)
            }
            typingAttributes = highlighter.baseAttributes
            restore(anchor)
        }
    }

    /// AppKit's own selection and caret colours, kept while a style overrides them.
    private var nativeSurfaceColors: (selection: [NSAttributedString.Key: Any], caret: NSColor?)?

    private func applySurfaceColors(_ colors: MarkdownEditorStyle.Colors) {
        backgroundColor = colors.background
        if colors.selection == nil, colors.insertionPoint == nil {
            guard let native = nativeSurfaceColors else { return }
            selectedTextAttributes = native.selection
            insertionPointColor = native.caret
            nativeSurfaceColors = nil
            return
        }
        let native = nativeSurfaceColors ?? (selection: selectedTextAttributes, caret: insertionPointColor)
        nativeSurfaceColors = native
        var selection = native.selection
        if let color = colors.selection { selection[.backgroundColor] = color }
        selectedTextAttributes = selection
        insertionPointColor = colors.insertionPoint ?? native.caret
    }

    /// Called with the incremental magnification of a trackpad pinch over the
    /// editor (0.1 is 10% bigger); the owner decides what zoom that means.
    public var onMagnify: ((CGFloat) -> Void)?

    public override func magnify(with event: NSEvent) {
        handleMagnification(event.magnification)
    }

    func handleMagnification(_ magnification: CGFloat) {
        onMagnify?(magnification)
    }

    // MARK: Reading anchor

    /// The first visible character and how far its line sits below the top of
    /// the viewport, so the same text stays in view when relayout moves it.
    private struct ReadingAnchor {
        var location: Int
        var offset: CGFloat
        var lineHeight: CGFloat
    }

    private func readingAnchor() -> ReadingAnchor? {
        guard let scrollView = enclosingScrollView, window != nil,
              let textLayoutManager, let content = textLayoutManager.textContentManager,
              textStorage?.length ?? 0 > 0 else { return nil }
        let top = scrollView.contentView.bounds.minY
        // Scrolled to the top, the top stays the top.
        guard top > 0.5 else { return nil }
        let probe = NSPoint(x: textContainerOrigin.x + 1, y: top + 1)
        let location = min(characterIndexForInsertion(at: probe), textStorage!.length - 1)
        guard let frame = lineFrame(ofCharacterAt: location, textLayoutManager, content) else { return nil }
        return ReadingAnchor(location: location, offset: frame.minY - top, lineHeight: frame.height)
    }

    private func restore(_ anchor: ReadingAnchor?) {
        guard let anchor, let scrollView = enclosingScrollView,
              let textLayoutManager, let content = textLayoutManager.textContentManager else { return }
        // Fragment positions below unlaid-out text are estimates: lay out everything above the anchor.
        if let end = content.location(content.documentRange.location, offsetBy: min(anchor.location + 1, textStorage?.length ?? 0)),
           let range = NSTextRange(location: content.documentRange.location, end: end) {
            textLayoutManager.ensureLayout(for: range)
        }
        guard let frame = lineFrame(ofCharacterAt: anchor.location, textLayoutManager, content) else { return }
        scrollView.layoutSubtreeIfNeeded()
        let scale = anchor.lineHeight > 0 ? frame.height / anchor.lineHeight : 1
        let clip = scrollView.contentView
        let maxY = max(0, bounds.height - clip.bounds.height)
        let y = min(max(0, frame.minY - anchor.offset * scale), maxY)
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
        scrollView.reflectScrolledClipView(clip)
    }

    /// The frame of the line holding the character at `location`, in view coordinates.
    private func lineFrame(
        ofCharacterAt location: Int,
        _ textLayoutManager: NSTextLayoutManager,
        _ content: NSTextContentManager
    ) -> NSRect? {
        guard let start = content.location(content.documentRange.location, offsetBy: location),
              let end = content.location(start, offsetBy: 1),
              let range = NSTextRange(location: start, end: end) else { return nil }
        var result: NSRect?
        textLayoutManager.enumerateTextSegments(in: range, type: .standard, options: []) { _, frame, _, _ in
            result = frame.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
            return false
        }
        return result
    }

    /// Connects the highlighter to the text storage; called once after creation.
    func attachHighlighter() {
        observeUndoAndRedo()
        highlighter.didStyleText = { [weak self] range, editedRange, delta in
            guard let self else { return }
            needsLayout = true
            headingFolding.refresh(editedRange: editedRange, delta: delta)
            if let editedRange {
                hasUnreportedTextEdit = true
                updateInlineImages(in: range, editedRange: editedRange, changeInLength: delta)
            } else {
                refreshInlineImages()
            }
        }
        textStorage?.delegate = highlighter
        textLayoutManager?.delegate = highlighter
        (textLayoutManager?.textContentManager as? NSTextContentStorage)?.delegate = headingFolding
        font = highlighter.style.font
        typingAttributes = highlighter.baseAttributes
    }

    // MARK: Change reporting

    /// True after a character edit the delegate has not been told about yet.
    private var hasUnreportedTextEdit = false

    public override var string: String {
        get { super.string }
        set {
            super.string = newValue
            hasUnreportedTextEdit = false
            pendingEditedRange = nil
            tagCompleter.dismiss()
            headingFolding.reset()
            find.textDidChange()
        }
    }

    /// Remembers where a typing, deleting or replacing edit puts its new text.
    public override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        headingFolding.reveal(affectedCharRange)
        guard super.shouldChangeText(in: affectedCharRange, replacementString: replacementString) else { return false }
        if let replacementString {
            let edited = NSRange(location: affectedCharRange.location, length: (replacementString as NSString).length)
            pendingEditedRange = pendingEditedRange.map { NSUnionRange($0, edited) } ?? edited
        }
        return true
    }

    public override func didChangeText() {
        let isUndoOrRedo = isReportingUndoOrRedo || undoManager?.isUndoing == true || undoManager?.isRedoing == true
        let editedRange = isUndoOrRedo ? nil : pendingEditedRange
        hasUnreportedTextEdit = false
        pendingEditedRange = nil
        super.didChangeText()
        refreshPointingHand()
        find.textDidChange()
        if !isApplyingTagCompletion {
            tagCompleter.textDidChange(editedRange: editedRange)
        }
    }

    /// On TextKit 2, undo and redo change the text without `didChangeText()`,
    /// so the delegate (and the note's unsaved state) would miss them.
    private func observeUndoAndRedo() {
        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(undoManagerDidChangeText(_:)),
                name: name,
                object: nil
            )
        }
    }

    @objc private func undoManagerDidChangeText(_ notification: Notification) {
        guard hasUnreportedTextEdit,
              let undoManager,
              notification.object as? UndoManager === undoManager else { return }
        isReportingUndoOrRedo = true
        defer { isReportingUndoOrRedo = false }
        didChangeText()
    }

    public override func mouseDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.shift, .command, .option, .control])
        if event.clickCount == 1, modifiers.isEmpty,
           toggleTask(atPoint: convert(event.locationInWindow, from: nil)) {
            return
        }
        if event.clickCount == 1, modifiers.isEmpty,
           openInlineImage(atPoint: convert(event.locationInWindow, from: nil)) {
            return
        }
        if event.clickCount == 1, modifiers.isEmpty || modifiers == .command,
           let link = wikiLink(atPoint: convert(event.locationInWindow, from: nil)) {
            onWikiLinkClick?(link)
            return
        }
        if openWebLink(with: event, at: convert(event.locationInWindow, from: nil)) { return }
        if openLocalPath(with: event, at: convert(event.locationInWindow, from: nil)) { return }
        if beginTagClick(with: event, at: convert(event.locationInWindow, from: nil)) { return }
        super.mouseDown(with: event)
    }

    public override func mouseDragged(with event: NSEvent) {
        guard let pending = pendingTagClick else { return super.mouseDragged(with: event) }
        let start = pending.mouseDown.locationInWindow
        let now = event.locationInWindow
        guard hypot(now.x - start.x, now.y - start.y) >= 3 else { return }
        pendingTagClick = nil
        if let tagDragSelectionOverride { return tagDragSelectionOverride(pending.mouseDown, event) }
        // Replays the gesture into NSTextView's own selection tracking loop.
        NSApp.postEvent(event, atStart: true)
        super.mouseDown(with: pending.mouseDown)
    }

    public override func mouseUp(with event: NSEvent) {
        guard let pending = pendingTagClick else { return super.mouseUp(with: event) }
        pendingTagClick = nil
        onTagClick?(pending.name)
    }

    /// Starts a plain or Command single click on a Tag, which opens it on
    /// mouse-up; other gestures return false so `NSTextView` can select text.
    func beginTagClick(with event: NSEvent, at point: NSPoint) -> Bool {
        pendingTagClick = nil
        let modifiers = event.modifierFlags.intersection([.shift, .command, .option, .control])
        guard event.clickCount == 1, modifiers.isEmpty || modifiers == .command,
              onTagClick != nil, let tag = tag(atPoint: point) else {
            return false
        }
        pendingTagClick = (tag.normalizedName, event)
        return true
    }

    /// The visible Tag whose text lies under `point` (view coordinates), if any.
    func tag(atPoint point: NSPoint) -> Tag? {
        guard onTagClick != nil, textStorage != nil else { return nil }
        let tags = cachedTags()
        guard !tags.isEmpty else { return nil }
        let index = characterIndexForInsertion(at: point)
        let candidates = [index, index - 1].filter { $0 >= 0 && $0 < (string as NSString).length }
        for candidate in candidates where !headingFolding.hides(candidate) {
            guard let tag = tags.first(where: { NSLocationInRange(candidate, $0.range) }),
                  boxRect(NSRange(location: candidate, length: 1)).insetBy(dx: -2, dy: -2).contains(point)
            else { continue }
            return tag
        }
        return nil
    }

    /// Editable notes require Command+click; read-only timeline cards also
    /// accept an ordinary click.
    func openWebLink(with event: NSEvent, at point: NSPoint) -> Bool {
        let modifiers = event.modifierFlags.intersection([.shift, .command, .option, .control])
        guard event.clickCount == 1,
              modifiers == .command || (modifiers.isEmpty && opensWebLinksOnPlainClick),
              let onOpenWebLink, let url = webLink(atPoint: point) else {
            return false
        }
        onOpenWebLink(url)
        return true
    }

    /// Activates a Local Path Link with the same gesture as a web link.
    func openLocalPath(with event: NSEvent, at point: NSPoint) -> Bool {
        let modifiers = event.modifierFlags.intersection([.shift, .command, .option, .control])
        guard event.clickCount == 1,
              modifiers == .command || (modifiers.isEmpty && opensWebLinksOnPlainClick),
              let onOpenLocalPath, let link = localPathLink(atPoint: point) else {
            return false
        }
        onOpenLocalPath(link)
        return true
    }

    /// The visible Local Path Link whose text lies under `point` (view coordinates), if any.
    func localPathLink(atPoint point: NSPoint) -> LocalPathLink? {
        guard onOpenLocalPath != nil, textStorage != nil else { return nil }
        let links = cachedLocalPathLinks()
        guard !links.isEmpty else { return nil }
        let index = characterIndexForInsertion(at: point)
        let candidates = [index, index - 1].filter { $0 >= 0 && $0 < (string as NSString).length }
        for candidate in candidates where !headingFolding.hides(candidate) {
            guard let link = links.first(where: { NSLocationInRange(candidate, $0.range) }),
                  boxRect(NSRange(location: candidate, length: 1)).insetBy(dx: -2, dy: -2).contains(point)
            else { continue }
            return link
        }
        return nil
    }

    /// The wiki-link whose text lies under `point` (view coordinates), if any.
    func wikiLink(atPoint point: NSPoint) -> WikiLink? {
        guard onWikiLinkClick != nil, textStorage != nil, string.contains("[[") else { return nil }
        let index = characterIndexForInsertion(at: point)
        let candidates = [index, index - 1].filter { $0 >= 0 && $0 < (string as NSString).length }
        guard !candidates.isEmpty else { return nil }
        let links = WikiLink.links(in: string)
        for candidate in candidates {
            guard let link = links.first(where: { NSLocationInRange(candidate, $0.range) }),
                  boxRect(NSRange(location: candidate, length: 1)).insetBy(dx: -2, dy: -2).contains(point)
            else { continue }
            return link
        }
        return nil
    }

    /// The HTTP(S) destination whose visible link text lies under `point`.
    func webLink(atPoint point: NSPoint) -> URL? {
        guard textStorage != nil else { return nil }
        let text = string as NSString
        let index = characterIndexForInsertion(at: point)
        let candidates = [index, index - 1].filter { $0 >= 0 && $0 < text.length }
        guard !candidates.isEmpty else { return nil }
        let links = WebLink.links(in: string)

        for candidate in candidates {
            guard boxRect(NSRange(location: candidate, length: 1))
                .insetBy(dx: -2, dy: -2).contains(point) else { continue }
            if let link = links.first(where: { NSLocationInRange(candidate, $0.range) }) {
                return link.url
            }
        }
        return nil
    }

    public override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(frame.size.width - newSize.width) > 0.5
        super.setFrameSize(newSize)
        if widthChanged {
            scheduleInlineImageLayout(updateSpacing: true)
        }
        tagCompleter.reposition()
    }

    // MARK: Table delimiter rows

    /// A table's delimiter row is hidden except while the caret is on it, so
    /// it stays visible to edit (alignment colons, a table being typed).
    public override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        for range in ranges { headingFolding.reveal(range.rangeValue) }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        // The caret moving with a typed or deleted character is part of that
        // edit; `didChangeText()` refreshes completion for it.
        if !hasUnreportedTextEdit { tagCompleter.selectionDidChange() }
        // The Due Dates of the lines the selection enters show their Markdown.
        needsLayout = true
        guard isEditable, let textStorage else { return }
        highlighter.selectionDidChange(to: selectedRange(), in: textStorage)
    }

    // MARK: Image paste

    /// Called when clipboard image data cannot be turned into a PNG; nothing is inserted.
    public var onPasteImageFailure: ((Error) -> Void)?

    /// Called when Copy as HTML cannot export the selection; the clipboard is unchanged.
    public var onCopyAsHTMLFailure: ((Error) -> Void)?

    /// The pasteboard Paste reads and Copy as HTML writes; tests substitute a private one.
    var pasteboard: NSPasteboard = .general

    /// The Edit ▸ Paste item (and so Cmd+V) is enabled by AppKit only for the
    /// types a plain-text view reads, which exclude images: without this, Paste
    /// stays disabled for a screenshot on the clipboard and `paste(_:)` never runs.
    public override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(toggleHeadingFold(_:)) {
            return isSelectable && headingFolding.canToggle(at: selectedRange().location)
        }
        if item.action == #selector(performFindPanelAction(_:)) || item.action == #selector(showFind(_:)) {
            return isSelectable
        }
        return validateSourceLineCommand(item.action) ?? validatePaste(item.action) ?? validateCopyAsHTML(item.action)
            ?? validateTableCommand(item.action)
            ?? super.validateUserInterfaceItem(item)
    }

    public override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(performFindPanelAction(_:)) || menuItem.action == #selector(showFind(_:)) {
            return isSelectable
        }
        if menuItem.action == #selector(toggleHeadingFold(_:)) {
            let location = menuItem.representedObject as? Int ?? selectedRange().location
            return isSelectable && headingFolding.canToggle(at: location)
        }
        return validateSourceLineCommand(menuItem.action) ?? validatePaste(menuItem.action) ?? validateCopyAsHTML(menuItem.action)
            ?? validateTableCommand(menuItem.action)
            ?? super.validateMenuItem(menuItem)
    }

    /// Whether Paste is enabled, or `nil` to leave the decision to AppKit.
    private func validatePaste(_ action: Selector?) -> Bool? {
        if action == #selector(pasteAsPlainText(_:)) {
            // AppKit enables Paste and Match Style only for plain-text types.
            if richClipboard.offersRichText { return isEditable }
            return validatePrivatePasteboardText()
        }
        guard action == #selector(paste(_:)) else { return nil }
        if richClipboard.offersRichText { return isEditable }
        if canPasteImage { return true }
        // AppKit validates against the general pasteboard only.
        return validatePrivatePasteboardText()
    }

    /// Whether the text paste actions are enabled for a test pasteboard, or `nil`
    /// to leave the decision to AppKit, which validates the general pasteboard only.
    private func validatePrivatePasteboardText() -> Bool? {
        guard pasteboard != .general else { return nil }
        return isEditable && pasteboard.availableType(from: readablePasteboardTypes) != nil
    }

    /// Pastes clipboard image data as a Markdown image on its own line; text
    /// (including text that comes with an image preview) pastes as usual.
    public override func paste(_ sender: Any?) {
        guard canPasteImage, let onPasteImage else {
            pasteText(sender)
            return
        }
        guard let png = Self.pngData(from: pasteboard) else {
            NSSound.beep()
            onPasteImageFailure?(ImagePasteError.unreadableImage)
            return
        }
        guard let markdown = onPasteImage(png, "png") else {
            pasteText(sender)
            return
        }
        let range = selectedRange()
        let replacement = NoteAttachment.standaloneLine(markdown, replacing: range, in: string)
        replace(range, with: replacement, actionName: "Vložit obrázek")
    }

    private func pasteText(_ sender: Any?) {
        guard isEditable else { return }
        if richClipboard.offersRichText {
            guard let text = richClipboard.linkPreservingText() else {
                // Do not retry failed rich decodes through AppKit's HTML importer.
                NSSound.beep()
                return
            }
            replace(selectedRange(), with: text, actionName: "Vložit")
            return
        }
        if pasteboard == .general {
            super.paste(sender)
        } else {
            readSelection(from: pasteboard)
        }
    }

    private var richClipboard: RichClipboard { RichClipboard(pasteboard: pasteboard) }

    /// Paste and Match Style: only the visible text, never link conversion.
    /// AppKit's own version reads the general pasteboard regardless of ours.
    public override func pasteAsPlainText(_ sender: Any?) {
        guard isEditable else { return }
        let richClipboard = richClipboard
        guard richClipboard.offersRichText || pasteboard != .general else {
            super.pasteAsPlainText(sender)
            return
        }
        if let text = richClipboard.visibleText() {
            replace(selectedRange(), with: text, actionName: "Vložit")
        } else if richClipboard.offersRichText {
            NSSound.beep()
        }
    }

    /// True when Paste would insert an image: the view is editable, has an image
    /// handler, and the clipboard holds image data but no plain text. Files
    /// copied in Finder are not images to paste.
    private var canPasteImage: Bool {
        guard isEditable, onPasteImage != nil, let types = pasteboard.types else { return false }
        guard !types.contains(.string), !types.contains(.fileURL) else { return false }
        return types.contains { Self.isImageType($0) }
    }

    private static func isImageType(_ type: NSPasteboard.PasteboardType) -> Bool {
        UTType(type.rawValue)?.conforms(to: .image) == true
    }

    /// The clipboard image as PNG: PNG data as is, any other image type converted losslessly.
    private static func pngData(from pasteboard: NSPasteboard) -> Data? {
        if let data = pasteboard.data(forType: .png), NSBitmapImageRep(data: data) != nil {
            return data
        }
        for type in pasteboard.types ?? [] where type != .png && isImageType(type) {
            if let data = pasteboard.data(forType: type),
               let bitmap = NSBitmapImageRep(data: data),
               let png = bitmap.representation(using: .png, properties: [:]) {
                return png
            }
        }
        return nil
    }

    /// Replaces `range` like typing would (undoable as one step, notifies the
    /// delegate) and selects `selection`, by default the caret after the new text.
    @discardableResult
    func replace(_ range: NSRange, with replacement: String, selection: NSRange? = nil, actionName: String) -> Bool {
        guard let textStorage, shouldChangeText(in: range, replacementString: replacement) else {
            return false
        }
        breakUndoCoalescing()
        textStorage.replaceCharacters(in: range, with: replacement)
        didChangeText()
        breakUndoCoalescing()
        setSelectedRange(selection ?? NSRange(location: range.location + (replacement as NSString).length, length: 0))
        undoManager?.setActionName(actionName)
        scrollRangeToVisible(selectedRange())
        return true
    }

    func scheduleInlineImageRefresh() {
        NSObject.cancelPreviousPerformRequests(
            withTarget: self,
            selector: #selector(refreshInlineImages),
            object: nil
        )
        perform(#selector(refreshInlineImages), with: nil, afterDelay: 0.05)
    }

    @objc func refreshInlineImages() {
        guard let textStorage else { return }

        for preview in inlineImagePreviews {
            if preview.paragraphRange.upperBound <= textStorage.length {
                setParagraphSpacing(imagesHeight: 0, in: preview.paragraphRange)
            }
            preview.imageView.removeFromSuperview()
        }
        inlineImagePreviews.removeAll()

        guard let noteURL, textStorage.length > 0 else { return }
        addInlineImagePreviews(
            in: NSRange(location: 0, length: textStorage.length),
            noteURL: noteURL
        )
        updateParagraphSpacing(for: Set(inlineImagePreviews.map(\.paragraphRange)))
        layoutInlineImageViews()
        onInlineImagesLaidOut?()
    }

    private func updateInlineImages(
        in styledRange: NSRange,
        editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard let textStorage, let noteURL else { return }
        let oldRange = NSRange(
            location: editedRange.location,
            length: max(0, editedRange.length - delta)
        )
        let removedByEdit = inlineImagePreviews.filter {
            NSIntersectionRange($0.range, oldRange).length > 0
        }
        let oldEnd = oldRange.upperBound
        for preview in inlineImagePreviews
        where !removedByEdit.contains(where: { $0 === preview }) && preview.range.location >= oldEnd {
            preview.range.location += delta
            preview.paragraphRange.location += delta
        }

        let removedByStyling = inlineImagePreviews.filter {
            NSIntersectionRange($0.range, styledRange).length > 0
        }
        let removed = removedByEdit + removedByStyling.filter { candidate in
            !removedByEdit.contains { $0 === candidate }
        }
        for preview in removed {
            preview.imageView.removeFromSuperview()
        }
        inlineImagePreviews.removeAll { preview in
            removed.contains { $0 === preview }
        }

        let range = NSIntersectionRange(
            styledRange,
            NSRange(location: 0, length: textStorage.length)
        )
        guard range.length > 0 else {
            scheduleInlineImageLayout()
            return
        }
        addInlineImagePreviews(in: range, noteURL: noteURL)
        let paragraphs = Set(inlineImagePreviews.compactMap { preview in
            NSIntersectionRange(preview.paragraphRange, range).length > 0
                ? preview.paragraphRange
                : nil
        })
        updateParagraphSpacing(for: paragraphs)
        scheduleInlineImageLayout()
        onInlineImagesLaidOut?()
    }

    private func addInlineImagePreviews(in range: NSRange, noteURL: URL) {
        guard let textStorage else { return }
        let string = textStorage.string as NSString
        textStorage.enumerateAttribute(.notessImageSource, in: range) { value, imageRange, _ in
            guard let source = value as? String,
                  let image = self.image(source: source, noteURL: noteURL) else { return }
            let paragraphRange = string.paragraphRange(for: imageRange)
            let preview = InlineImagePreview(
                source: source,
                range: imageRange,
                paragraphRange: paragraphRange,
                image: image
            )
            preview.imageView.image = image
            preview.imageView.imageScaling = .scaleProportionallyUpOrDown
            preview.imageView.isEditable = false
            preview.imageView.onClick = { [weak self, weak preview] in
                guard let self, let preview else { return }
                self.open(preview)
            }
            self.addSubview(preview.imageView)
            self.inlineImagePreviews.append(preview)
        }
    }

    /// Space the last paragraph's images need below it. TextKit does not count
    /// paragraph spacing after the final paragraph in its usage bounds.
    var trailingInlineImageHeight: CGFloat {
        guard let length = textStorage?.length else { return 0 }
        return inlineImagePreviews
            .filter { $0.paragraphRange.upperBound >= length && !headingFolding.hides($0.range.location) }
            .reduce(0) { $0 + fittedSize(for: $1.image).height + 8 }
    }

    /// Space below a paragraph for its image previews, added to the spacing it
    /// already has (a heading's), which is kept in `notessBaseParagraphSpacing`.
    private func setParagraphSpacing(imagesHeight: CGFloat, in range: NSRange) {
        guard let textStorage, range.length > 0, range.upperBound <= textStorage.length else { return }
        let base = textStorage.attribute(.notessBaseParagraphSpacing, at: range.location, effectiveRange: nil) as? CGFloat ?? 0
        let existing = textStorage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
        // Keeps the rest of the paragraph's style, such as a list item's indent.
        let style = (existing?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        style.paragraphSpacing = base + imagesHeight
        if style == NSParagraphStyle.default {
            textStorage.removeAttribute(.paragraphStyle, range: range)
        } else {
            textStorage.addAttribute(.paragraphStyle, value: style, range: range)
        }
    }

    private func updateParagraphSpacing(for paragraphRanges: Set<NSRange>) {
        guard let textStorage else { return }
        for paragraphRange in paragraphRanges where paragraphRange.upperBound <= textStorage.length {
            let previews = inlineImagePreviews.filter { $0.paragraphRange == paragraphRange }
            setParagraphSpacing(
                imagesHeight: previews.reduce(0) { $0 + fittedSize(for: $1.image).height + 8 },
                in: paragraphRange
            )
        }
    }

    private func scheduleInlineImageLayout(updateSpacing: Bool = false) {
        NSObject.cancelPreviousPerformRequests(
            withTarget: self,
            selector: #selector(layoutInlineImageViews),
            object: nil
        )
        if updateSpacing {
            updateParagraphSpacing(for: Set(inlineImagePreviews.map(\.paragraphRange)))
        }
        perform(#selector(layoutInlineImageViews), with: nil, afterDelay: 0)
    }

    @objc private func layoutInlineImageViews() {
        layoutSubtreeIfNeeded()
        positionInlineImageViews(layingOutViewport: true)
    }

    /// Places each preview in the space its paragraph's spacing reserves: below
    /// the paragraph's last line, which for a wrapped image link is not the line
    /// the link starts on.
    ///
    /// Like the heading fold buttons, only previews in the viewport are placed;
    /// the rest are hidden until `layout()` runs for a scroll that reaches them.
    /// Elsewhere TextKit 2 only estimates positions, and screen rects there are
    /// empty. A viewport layout moves fragments that spacing changes left
    /// stale, so `layingOutViewport` runs one unless the caller is the view's
    /// own layout pass. Without a scroll view (read-only) all text is laid out.
    private func positionInlineImageViews(layingOutViewport: Bool) {
        guard !inlineImagePreviews.isEmpty, let textStorage, let textLayoutManager,
              let content = textLayoutManager.textContentManager else { return }
        let controller = textLayoutManager.textViewportLayoutController
        if layingOutViewport {
            if enclosingScrollView == nil {
                textLayoutManager.ensureLayout(for: textLayoutManager.documentRange)
            }
            controller.layoutViewport()
        }
        let documentStart = content.documentRange.location
        let viewport: NSRange? = enclosingScrollView == nil
            ? NSRange(location: 0, length: textStorage.length)
            : controller.viewportRange.map { range in
                let start = content.offset(from: documentStart, to: range.location)
                return NSRange(location: start, length: content.offset(from: documentStart, to: range.endLocation) - start)
            }

        let text = textStorage.string as NSString
        var paragraphOffsets: [Int: CGFloat] = [:]
        for preview in inlineImagePreviews.sorted(by: { $0.range.location < $1.range.location }) {
            let paragraph = preview.range.upperBound <= text.length
                ? paragraphContents(of: preview.range, in: text)
                : nil
            guard let paragraph, let viewport,
                  NSIntersectionRange(paragraph, viewport).length > 0,
                  !headingFolding.hides(preview.range.location),
                  let anchor = imageAnchor(below: paragraph, textLayoutManager, content) else {
                preview.imageView.isHidden = true
                continue
            }
            preview.imageView.isHidden = false
            let size = fittedSize(for: preview.image)
            let offset = paragraphOffsets[paragraph.location, default: 0]
            preview.imageView.frame = NSRect(
                x: anchor.x,
                y: anchor.y + 8 + offset,
                width: size.width,
                height: size.height
            )
            paragraphOffsets[paragraph.location] = offset + size.height + 8
        }
    }

    /// The paragraph around `range`, without its line break.
    private func paragraphContents(of range: NSRange, in text: NSString) -> NSRange {
        var start = 0
        var contentsEnd = 0
        text.getParagraphStart(&start, end: nil, contentsEnd: &contentsEnd, for: range)
        return NSRange(location: start, length: contentsEnd - start)
    }

    /// Where images below a laid-out paragraph start: its lines' leading edge
    /// and the bottom of its last line, in view coordinates.
    private func imageAnchor(
        below paragraph: NSRange,
        _ textLayoutManager: NSTextLayoutManager,
        _ content: NSTextContentManager
    ) -> NSPoint? {
        guard paragraph.length > 0,
              let start = content.location(content.documentRange.location, offsetBy: paragraph.location),
              let end = content.location(start, offsetBy: paragraph.length),
              let range = NSTextRange(location: start, end: end) else { return nil }
        var minX = CGFloat.infinity
        var maxY = -CGFloat.infinity
        textLayoutManager.enumerateTextSegments(in: range, type: .standard, options: []) { _, frame, _, _ in
            minX = min(minX, frame.minX)
            maxY = max(maxY, frame.maxY)
            return true
        }
        guard minX.isFinite, maxY.isFinite else { return nil }
        return NSPoint(x: minX + textContainerOrigin.x, y: maxY + textContainerOrigin.y)
    }

    private func image(source: String, noteURL: URL) -> NSImage? {
        if let cached = imageCache[source] {
            return cached
        }
        let image = localImageData(source: source, noteURL: noteURL).flatMap(NSImage.init(data:))
        if let image {
            imageCache[source] = image
            reportedImageFailures.remove(source)
        } else {
            reportImageLoadFailure(source: source)
        }
        return image
    }

    /// The bytes of an image stored with the note: data staged for the unsaved
    /// note first, then the file relative to the note. Nil when the source is
    /// not a safe relative path or nothing can be read.
    func localImageData(source: String, noteURL: URL?) -> Data? {
        let unescaped = unescapeMarkdownPath(source)
        let decoded = unescaped.removingPercentEncoding ?? unescaped
        guard isSafeRelativePath(decoded) else { return nil }
        if let data = inlineImageData?(source) { return data }
        guard let noteURL else { return nil }
        let url = noteURL.deletingLastPathComponent()
            .appending(path: decoded, directoryHint: .notDirectory)
            .standardizedFileURL
        return try? Data(contentsOf: url)
    }

    private func reportImageLoadFailure(source: String) {
        guard reportedImageFailures.insert(source).inserted else { return }
        onImageLoadFailure?("Obrázek „\(source)“ se nepodařilo načíst.")
    }

    private func openInlineImage(atPoint point: NSPoint) -> Bool {
        guard let preview = inlineImagePreviews.first(where: {
            !$0.imageView.isHidden && $0.imageView.frame.contains(point)
        }) else { return false }
        open(preview)
        return true
    }

    /// Opens the preview on the note's Image Gallery, built from the current
    /// text so unsaved, folded and offscreen images are all included.
    private func open(_ preview: InlineImagePreview) {
        let gallery = ImageGallery(markdown: string, enclosingHeadings: imageGalleryEnclosingHeadings)
        guard let index = gallery.index(containing: preview.range.location) else {
            onOpenImagePreview?(ImagePreviewContent(source: preview.source, image: preview.image))
            return
        }
        let noteURL = noteURL
        onOpenImagePreview?(
            ImagePreviewContent(
                gallery: gallery,
                startIndex: index,
                image: preview.image,
                loadImage: { [weak self] occurrence in
                    self?.galleryImage(source: occurrence.source, noteURL: noteURL)
                }
            )
        )
    }

    /// An image for the gallery. Unlike inline loading it does not report
    /// failures: the preview shows them itself.
    private func galleryImage(source: String, noteURL: URL?) -> NSImage? {
        if let cached = imageCache[source] {
            return cached
        }
        let image = localImageData(source: source, noteURL: noteURL).flatMap(NSImage.init(data:))
        if let image {
            imageCache[source] = image
        }
        return image
    }

    private func isSafeRelativePath(_ path: String) -> Bool {
        return !path.hasPrefix("/")
            && URL(string: path)?.scheme == nil
    }

    private func unescapeMarkdownPath(_ path: String) -> String {
        var result = ""
        var escaping = false
        for character in path {
            if escaping {
                result.append(character)
                escaping = false
            } else if character == "\\" {
                escaping = true
            } else {
                result.append(character)
            }
        }
        if escaping { result.append("\\") }
        return result
    }

    private func fittedSize(for image: NSImage) -> NSSize {
        guard image.size.width > 0, image.size.height > 0 else { return .zero }
        let availableWidth = max(120, bounds.width - textContainerInset.width * 2)
        let scale = min(1, min(availableWidth / image.size.width, 240 / image.size.height))
        return NSSize(width: image.size.width * scale, height: image.size.height * scale)
    }

    func rect(forCharacterRange range: NSRange) -> NSRect {
        guard let window else { return .zero }
        let screenRect = firstRect(forCharacterRange: range, actualRange: nil)
        return convert(window.convertFromScreen(screenRect), from: nil)
    }

    /// Toggles the task box under `point` (view coordinates), if any.
    func toggleTask(atPoint point: NSPoint) -> Bool {
        guard isEditable else { return false }
        layoutSubtreeIfNeeded()
        return taskCheckboxes.toggle(at: point)
    }

    /// Toggles the `[ ]`/`[x]` box containing the character at `index`.
    /// Changes the text like typing would (undoable, marks the note as
    /// unsaved); nothing is written to disk.
    @discardableResult
    public func toggleTask(at index: Int) -> Bool {
        guard isEditable, let textStorage,
              let change = highlighter.lexer.taskToggle(at: index, in: textStorage.mutableString) else { return false }
        return apply(change)
    }

    private func apply(_ change: (range: NSRange, replacement: String)) -> Bool {
        guard let textStorage, shouldChangeText(in: change.range, replacementString: change.replacement) else {
            return false
        }
        breakUndoCoalescing()
        let selection = selectedRanges
        textStorage.replaceCharacters(in: change.range, with: change.replacement)
        didChangeText()
        selectedRanges = selection
        undoManager?.setActionName("Přepnout úkol")
        return true
    }

    /// The rectangle of `range` in view coordinates.
    private func boxRect(_ range: NSRange) -> NSRect {
        rect(forCharacterRange: range)
    }
}
