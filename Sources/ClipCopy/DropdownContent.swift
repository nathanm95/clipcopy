import AppKit

/// A view whose y axis runs top to bottom, for laying out rows in reading order.
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// A scroll view that always uses overlay scroll bars. With a mouse plugged in, macOS would
/// otherwise show a permanent scroll bar that covers the Aa, T and × buttons.
final class OverlayScrollView: NSScrollView {
    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }
}

/// The dropdown's contents from top to bottom: search, clips, a details line, and commands.
/// The clips sit in a scroll view, ending with a "Show 20 more…" row while older ones are left.
/// Kept apart from the panel so the render test can draw it without a menu bar.
@MainActor
final class DropdownContent {
    static let width: CGFloat = 360
    private static let padding: CGFloat = 5

    let view = FlippedView()
    let header = SearchHeaderView(width: DropdownContent.width)
    let scrollView = OverlayScrollView()
    private let listView = FlippedView()
    private(set) var rows: [ClipRowView] = []
    /// More clips (or matches) exist than are shown, so the "Show more" row is there.
    private(set) var hasMore = false
    private let emptyField = NSTextField(labelWithString: "")
    private let detailsField = NSTextField(labelWithString: "")
    private var moreRow: CommandRowView!
    private var clearRow: CommandRowView!
    private var loginRow: CommandRowView!
    private var quitRow: CommandRowView!
    private let separators = [SeparatorView(width: DropdownContent.width), SeparatorView(width: DropdownContent.width),
                              SeparatorView(width: DropdownContent.width)]
    private var summaryText = ""
    private var maxListHeight: CGFloat = .greatestFiniteMagnitude

    var onCopy: ((Int64, ClipboardWriter.Style) -> Void)?
    var onDelete: ((Int64) -> Void)?
    var onShowMore: (() -> Void)?
    var onClearHistory: (() -> Void)?
    var onToggleLogin: (() -> Void)?
    var onQuit: (() -> Void)?

    /// The clip highlighted by the pointer or the arrow keys.
    var selectedIndex: Int? {
        didSet { applySelection() }
    }

    init() {
        moreRow = CommandRowView(title: "Show more…", width: Self.width) { [weak self] in self?.onShowMore?() }
        moreRow.isSecondary = true
        clearRow = CommandRowView(title: "Clear History…", width: Self.width) { [weak self] in self?.onClearHistory?() }
        loginRow = CommandRowView(title: "Open at Login", width: Self.width) { [weak self] in self?.onToggleLogin?() }
        quitRow = CommandRowView(title: "Quit ClipCopy", shortcut: "⌘Q", width: Self.width) { [weak self] in self?.onQuit?() }
        for field in [emptyField, detailsField] {
            field.lineBreakMode = .byTruncatingTail
            field.maximumNumberOfLines = 1
        }
        emptyField.font = .menuFont(ofSize: 0)
        emptyField.textColor = .disabledControlTextColor
        detailsField.font = .systemFont(ofSize: 11)
        detailsField.textColor = .secondaryLabelColor
        for commandRow in [moreRow!, clearRow!, loginRow!, quitRow!] {
            commandRow.onHover = { [weak self] in self?.selectedIndex = nil }
        }
        scrollView.drawsBackground = false
        scrollView.contentView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        // Menus don't bounce at the ends.
        scrollView.verticalScrollElasticity = .none
        scrollView.documentView = listView
    }

    func setLoginEnabled(_ enabled: Bool) {
        loginRow.checked = enabled
    }

    /// Shows `clips`. `matchCount` is how many clips there are in all (or match the search); if that's
    /// more than `clips`, a "Show more" row ends the list. The list scrolls once the dropdown would be
    /// taller than `maxHeight`. `keepScrollPosition` keeps the list where it was, for Show more and ×.
    func setClips(_ clips: [ClipSummary], imagesDirectory: URL, query: String, totalCount: Int, matchCount: Int,
                  maxHeight: CGFloat, keepScrollPosition: Bool = false) {
        let scrolledTo = scrollView.contentView.bounds.origin.y
        for row in rows {
            row.removeFromSuperview()
        }
        rows = []
        for (index, clip) in clips.enumerated() {
            let row = ClipRowView(clip: clip, width: Self.width, imagesDirectory: imagesDirectory)
            let id = clip.id
            row.onCopy = { [weak self] style in self?.onCopy?(id, style) }
            row.onDelete = { [weak self] in self?.onDelete?(id) }
            row.onHover = { [weak self] entered in
                guard let self else { return }
                if entered {
                    self.selectedIndex = index
                } else if self.selectedIndex == index {
                    self.selectedIndex = nil
                }
            }
            rows.append(row)
        }
        let remaining = max(0, matchCount - rows.count)
        hasMore = remaining > 0 && !rows.isEmpty
        moreRow.title = "Show \(min(DropdownController.pageSize, remaining)) more…"
        emptyField.stringValue = query.isEmpty ? "Nothing copied yet" : "No clips match “\(query)”"
        if query.isEmpty {
            summaryText = totalCount == 1 ? "1 clip saved" : "\(totalCount.formatted()) clips saved"
        } else {
            summaryText = matchCount == 1 ? "1 match" : "\(matchCount.formatted()) matches"
        }
        maxListHeight = maxHeight - fixedHeight
        selectedIndex = nil
        layout()
        let lowest = max(0, listView.frame.height - scrollView.contentSize.height)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: keepScrollPosition ? min(scrolledTo, lowest) : 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// Scrolls the list so the highlighted clip shows in full, and the "Show more" row too if it's next.
    func scrollSelectionIntoView() {
        guard let selectedIndex, selectedIndex < rows.count else { return }
        var target = rows[selectedIndex].frame
        if selectedIndex == rows.count - 1, hasMore {
            target = target.union(moreRow.frame)
        }
        // Jump straight there, as a menu does. scrollToVisible would glide during a key press,
        // which lags behind a held-down arrow key.
        let visible = scrollView.documentVisibleRect
        var top = visible.minY
        if target.minY < visible.minY {
            top = target.minY
        } else if target.maxY > visible.maxY {
            top = target.maxY - visible.height
        }
        guard top != visible.minY else { return }
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: top))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// Whether the clip at `index` is fully inside the visible part of the list.
    func isRowFullyVisible(_ index: Int) -> Bool {
        guard index < rows.count else { return false }
        return scrollView.documentVisibleRect.insetBy(dx: -0.5, dy: -0.5).contains(rows[index].frame)
    }

    /// The height of every clip row plus the "Show more" row; taller than the scroll view when it scrolls.
    var listHeight: CGFloat { listView.frame.height }

    /// Everything except the clip rows: padding, search, separators, details line and commands.
    private var fixedHeight: CGFloat {
        Self.padding * 2 + header.frame.height + SeparatorView.height * 3 + 22 + CommandRowView.height * 3
    }

    /// Positions everything top to bottom. Only the clip rows come and go; the search box stays put,
    /// because taking it out of the window, even for a moment, would drop the keyboard focus.
    /// The clips go in the scroll view, which is as tall as they are until that would pass `maxListHeight`.
    private func layout() {
        var y = Self.padding
        let fullWidth = Self.width
        func place(_ subview: NSView, height: CGFloat, x: CGFloat = 0, width: CGFloat? = nil) {
            subview.frame = NSRect(x: x, y: y, width: width ?? fullWidth, height: height)
            if subview.superview !== view {
                view.addSubview(subview)
            }
            y += height
        }

        place(header, height: header.frame.height)
        place(separators[0], height: SeparatorView.height)
        if rows.isEmpty {
            scrollView.removeFromSuperview()
            place(emptyField, height: 22, x: 14, width: Self.width - 28)
        } else {
            emptyField.removeFromSuperview()
            var listY: CGFloat = 0
            func list(_ subview: NSView, height: CGFloat) {
                subview.frame = NSRect(x: 0, y: listY, width: fullWidth, height: height)
                if subview.superview !== listView {
                    listView.addSubview(subview)
                }
                listY += height
            }
            for row in rows {
                list(row, height: row.frame.height)
            }
            if hasMore {
                list(moreRow, height: CommandRowView.height)
            } else {
                moreRow.removeFromSuperview()
            }
            listView.frame = NSRect(x: 0, y: 0, width: fullWidth, height: listY)
            place(scrollView, height: min(listY, max(rows[0].frame.height, maxListHeight)))
        }
        place(detailsField, height: 22, x: 14, width: Self.width - 28)
        place(separators[1], height: SeparatorView.height)
        place(clearRow, height: CommandRowView.height)
        place(loginRow, height: CommandRowView.height)
        place(separators[2], height: SeparatorView.height)
        place(quitRow, height: CommandRowView.height)
        y += Self.padding
        view.frame = NSRect(x: 0, y: 0, width: Self.width, height: y)
        applySelection()
    }

    private func applySelection() {
        for (index, row) in rows.enumerated() {
            row.isHighlighted = index == selectedIndex
        }
        if let selectedIndex, selectedIndex < rows.count {
            detailsField.stringValue = ClipRowView.detailsLine(for: rows[selectedIndex].clip)
        } else {
            detailsField.stringValue = summaryText
        }
    }

    func moveSelection(by step: Int) {
        guard !rows.isEmpty else { return }
        if let current = selectedIndex {
            selectedIndex = min(max(current + step, 0), rows.count - 1)
        } else {
            selectedIndex = step > 0 ? 0 : rows.count - 1
        }
        scrollSelectionIntoView()
    }
}

/// A thin line between sections, like a menu separator.
final class SeparatorView: NSView {
    static let height: CGFloat = 11

    init(width: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Self.height))
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: 14, y: floor(bounds.midY), width: bounds.width - 28, height: 1).fill()
    }
}

/// A plain command row, such as "Clear History…", that highlights under the pointer like a menu item.
final class CommandRowView: NSView {
    static let height: CGFloat = 22

    var onHover: (() -> Void)?
    var checked = false {
        didSet { checkView.isHidden = !checked }
    }
    var title: String {
        get { titleField.stringValue }
        set {
            titleField.stringValue = newValue
            setAccessibilityLabel(newValue)
        }
    }
    /// Grey title, so a row like "Show 20 more…" doesn't look like a clip.
    var isSecondary = false {
        didSet { titleField.textColor = restingTitleColor }
    }
    private var restingTitleColor: NSColor { isSecondary ? .secondaryLabelColor : .labelColor }
    private let action: () -> Void
    private let titleField: NSTextField
    private let shortcutField: NSTextField?
    private let checkView: NSImageView
    private var isHighlighted = false {
        didSet {
            titleField.textColor = isHighlighted ? .selectedMenuItemTextColor : restingTitleColor
            shortcutField?.textColor = isHighlighted ? .selectedMenuItemTextColor : .secondaryLabelColor
            checkView.contentTintColor = isHighlighted ? .selectedMenuItemTextColor : .labelColor
            needsDisplay = true
        }
    }

    init(title: String, shortcut: String? = nil, width: CGFloat, action: @escaping () -> Void) {
        self.action = action
        titleField = NSTextField(labelWithString: title)
        titleField.font = .menuFont(ofSize: 0)
        shortcutField = shortcut.map { NSTextField(labelWithString: $0) }
        checkView = NSImageView(image: NSImage(systemSymbolName: "checkmark", accessibilityDescription: "On")
            ?? NSImage(size: NSSize(width: 12, height: 12)))
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Self.height))

        let titleHeight = ceil(titleField.intrinsicContentSize.height)
        titleField.frame = NSRect(x: 14, y: (Self.height - titleHeight) / 2, width: width - 80, height: titleHeight)
        addSubview(titleField)
        if let shortcutField {
            shortcutField.font = .menuFont(ofSize: 0)
            shortcutField.textColor = .secondaryLabelColor
            shortcutField.alignment = .right
            shortcutField.frame = NSRect(x: width - 74, y: titleField.frame.minY, width: 60, height: titleHeight)
            addSubview(shortcutField)
        }
        checkView.frame = NSRect(x: width - 30, y: (Self.height - 14) / 2, width: 14, height: 14)
        checkView.isHidden = true
        addSubview(checkView)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        isHighlighted = true
        onHover?()
    }

    override func mouseExited(with event: NSEvent) {
        isHighlighted = false
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        isHighlighted = false
        action()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isHighlighted else { return }
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 0), xRadius: 5, yRadius: 5).fill()
    }
}
