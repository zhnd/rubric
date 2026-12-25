import AppKit
import PDFKit

extension RubricNSView {
    func buildBlankPageContextMenu(on page: PDFPage?, at pagePoint: CGPoint?) -> NSMenu {
        blankContextPage = page
        blankContextPagePoint = pagePoint
        if let page, let pagePoint {
            let noteBounds = PDFAnnotationEngine.clampedStickyNoteBounds(at: pagePoint, on: page)
            blankContextAnchorRect = CoordinateMapper.convertToView(noteBounds, on: page, in: self)
        } else {
            blankContextAnchorRect = nil
        }

        let menu = NSMenu(title: "PDF View")

        if page != nil {
            let noteItem = NSMenuItem(title: "在此添加便签…", action: #selector(handleBlankAddStickyNote), keyEquivalent: "")
            noteItem.target = self
            menu.addItem(noteItem)
        }

        let isBookmarked = isCurrentPageBookmarkedProvider?() ?? false
        let bookmarkItem = NSMenuItem(
            title: isBookmarked ? "取消本页书签" : "收藏本页书签",
            action: #selector(handleBlankToggleBookmark),
            keyEquivalent: ""
        )
        bookmarkItem.target = self
        menu.addItem(bookmarkItem)

        menu.addItem(.separator())

        let fitItem = NSMenuItem(title: "适应窗口", action: #selector(handleBlankZoomToFit), keyEquivalent: "")
        fitItem.target = self
        fitItem.state = autoScales ? .on : .off
        menu.addItem(fitItem)

        let actualItem = NSMenuItem(title: "实际大小", action: #selector(handleBlankActualSize), keyEquivalent: "")
        actualItem.target = self
        menu.addItem(actualItem)

        let zoomInItem = NSMenuItem(title: "放大", action: #selector(handleBlankZoomIn), keyEquivalent: "")
        zoomInItem.target = self
        menu.addItem(zoomInItem)

        let zoomOutItem = NSMenuItem(title: "缩小", action: #selector(handleBlankZoomOut), keyEquivalent: "")
        zoomOutItem.target = self
        menu.addItem(zoomOutItem)

        menu.addItem(.separator())

        let singleItem = NSMenuItem(title: "单页", action: #selector(handleBlankLayoutSingle), keyEquivalent: "")
        singleItem.target = self
        singleItem.state = (displayMode == .singlePage) ? .on : .off
        menu.addItem(singleItem)

        let contItem = NSMenuItem(title: "单页连续", action: #selector(handleBlankLayoutContinuous), keyEquivalent: "")
        contItem.target = self
        contItem.state = (displayMode == .singlePageContinuous) ? .on : .off
        menu.addItem(contItem)

        let twoUpItem = NSMenuItem(title: "双页连续", action: #selector(handleBlankLayoutTwoUp), keyEquivalent: "")
        twoUpItem.target = self
        twoUpItem.state = (displayMode == .twoUpContinuous) ? .on : .off
        menu.addItem(twoUpItem)

        return menu
    }

    func buildSelectionContextMenu(hasOverlappingMarkup: Bool) -> NSMenu {
        let menu = NSMenu(title: "PDF Selection")

        let highlightRoot = NSMenuItem(title: "高亮", action: nil, keyEquivalent: "")
        let colorSubmenu = NSMenu(title: "高亮颜色")
        for color in PDFMarkupColor.allCases {
            let item = NSMenuItem(
                title: color.label,
                action: #selector(handleColorHighlightMenuAction(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = color.rawValue
            item.image = Self.makeColorDotImage(color: color)
            colorSubmenu.addItem(item)
        }
        highlightRoot.submenu = colorSubmenu
        menu.addItem(highlightRoot)

        let underlineItem = NSMenuItem(title: "下划线", action: #selector(handleUnderlineAction), keyEquivalent: "")
        underlineItem.target = self
        menu.addItem(underlineItem)

        let strikeItem = NSMenuItem(title: "删除线", action: #selector(handleStrikeOutAction), keyEquivalent: "")
        strikeItem.target = self
        menu.addItem(strikeItem)

        if hasOverlappingMarkup {
            let removeItem = NSMenuItem(title: "移除标记", action: #selector(handleRemoveMarkupAction), keyEquivalent: "")
            removeItem.target = self
            menu.addItem(removeItem)
        }

        let addNoteItem = NSMenuItem(title: "高亮并加批注…", action: #selector(handleAddNoteAction), keyEquivalent: "")
        addNoteItem.target = self
        menu.addItem(addNoteItem)

        menu.addItem(.separator())

        let lookupItem = NSMenuItem(title: "查词", action: #selector(handleLookupAction), keyEquivalent: "")
        lookupItem.target = self
        menu.addItem(lookupItem)

        let translateItem = NSMenuItem(title: "翻译", action: #selector(handleTranslateAction), keyEquivalent: "")
        translateItem.target = self
        menu.addItem(translateItem)

        let askItem = NSMenuItem(title: "问 Agent", action: #selector(handleAskAgentAction), keyEquivalent: "")
        askItem.target = self
        menu.addItem(askItem)

        menu.addItem(.separator())

        let copyItem = NSMenuItem(title: "复制", action: #selector(handleCopyAction), keyEquivalent: "c")
        copyItem.target = self
        menu.addItem(copyItem)

        return menu
    }

    func buildAnnotationContextMenu(for annotation: PDFAnnotation, on page: PDFPage) -> NSMenu {
        contextTargetAnnotation = annotation
        contextTargetPage = page

        let menu = NSMenu(title: "Annotation")
        let activeColor = PDFMarkupColor.nearest(to: annotation.color)
        let activeKind = PDFMarkupKind(pdfAnnotationType: annotation.type) ?? .highlight

        for color in PDFMarkupColor.allCases {
            let item = NSMenuItem(
                title: color.label,
                action: #selector(handleAnnotationColorChange(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = color.rawValue
            item.image = Self.makeColorDotImage(color: color)
            item.state = (color == activeColor) ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let removeTitle = activeKind == .note ? "删除便签" : "移除\(activeKind.label)"
        let deleteItem = NSMenuItem(title: removeTitle, action: #selector(handleAnnotationDelete), keyEquivalent: "")
        deleteItem.target = self
        menu.addItem(deleteItem)

        let hasNote = !(annotation.contents?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let noteItem = NSMenuItem(
            title: hasNote ? "编辑附注…" : "添加附注…",
            action: #selector(handleEditAnnotationAction),
            keyEquivalent: ""
        )
        noteItem.target = self
        menu.addItem(noteItem)

        if activeKind.isTextMarkup {
            let kindRoot = NSMenuItem(title: "切换类型", action: nil, keyEquivalent: "")
            let kindMenu = NSMenu(title: "切换类型")
            for targetKind in PDFMarkupKind.textMarkupCases {
                let item = NSMenuItem(
                    title: targetKind.label,
                    action: #selector(handleAnnotationKindChange(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = targetKind.rawValue
                item.state = (targetKind == activeKind) ? .on : .off
                kindMenu.addItem(item)
            }
            kindRoot.submenu = kindMenu
            menu.addItem(kindRoot)
        }

        menu.addItem(.separator())

        let agentItem = NSMenuItem(title: "将批注发给 Agent", action: #selector(handleAnnotationSendToAgent), keyEquivalent: "")
        agentItem.target = self
        menu.addItem(agentItem)

        return menu
    }

    private static func makeColorDotImage(color: PDFMarkupColor) -> NSImage {
        let size = NSSize(width: 12, height: 12)
        return NSImage(size: size, flipped: false) { rect in
            let path = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
            color.nsColor(for: .underline).setFill()
            path.fill()
            NSColor.labelColor.withAlphaComponent(0.25).setStroke()
            path.lineWidth = 0.75
            path.stroke()
            return true
        }
    }

    // MARK: - Objective-C Menu Actions

    @objc private func handleLookupAction() { onContextAction?(.lookup) }
    @objc private func handleTranslateAction() { onContextAction?(.translate) }
    @objc private func handleAskAgentAction() { onContextAction?(.askAgent) }
    @objc private func handleUnderlineAction() { onContextAction?(.markup(.underline, continuousMarkupTool.color)) }
    @objc private func handleStrikeOutAction() { onContextAction?(.markup(.strikeOut, continuousMarkupTool.color)) }
    @objc private func handleRemoveMarkupAction() { onContextAction?(.removeMarkup) }
    @objc private func handleAddNoteAction() { onContextAction?(.addNote(continuousMarkupTool.color)) }
    @objc private func handleCopyAction() { onContextAction?(.copy) }

    @objc private func handleColorHighlightMenuAction(_ sender: NSMenuItem) {
        let raw = sender.representedObject as? String ?? ""
        let color = PDFMarkupColor(rawValue: raw) ?? continuousMarkupTool.color
        onContextAction?(.markup(.highlight, color))
    }

    @objc private func handleEditAnnotationAction() {
        guard let annotation = contextTargetAnnotation, let page = contextTargetPage else { return }
        onAnnotationContextAction?(annotation, page, .edit)
    }

    @objc private func handleAnnotationColorChange(_ sender: NSMenuItem) {
        guard let annotation = contextTargetAnnotation,
              let page = contextTargetPage,
              let raw = sender.representedObject as? String,
              let color = PDFMarkupColor(rawValue: raw) else { return }
        onAnnotationContextAction?(annotation, page, .changeColor(color))
    }

    @objc private func handleAnnotationKindChange(_ sender: NSMenuItem) {
        guard let annotation = contextTargetAnnotation,
              let page = contextTargetPage,
              let raw = sender.representedObject as? String,
              let kind = PDFMarkupKind(rawValue: raw) else { return }
        onAnnotationContextAction?(annotation, page, .changeKind(kind))
    }

    @objc private func handleAnnotationSendToAgent() {
        guard let annotation = contextTargetAnnotation, let page = contextTargetPage else { return }
        onAnnotationContextAction?(annotation, page, .sendToAgent)
    }

    @objc private func handleAnnotationDelete() {
        guard let annotation = contextTargetAnnotation, let page = contextTargetPage else { return }
        onAnnotationContextAction?(annotation, page, .delete)
    }

    @objc private func handleBlankAddStickyNote() {
        onBlankContextAction?(.addStickyNote, blankContextPage, blankContextPagePoint, blankContextAnchorRect)
    }

    @objc private func handleBlankToggleBookmark() {
        onBlankContextAction?(.toggleBookmark, blankContextPage, blankContextPagePoint, blankContextAnchorRect)
    }

    @objc private func handleBlankZoomToFit() { onBlankContextAction?(.zoomToFit, nil, nil, nil) }
    @objc private func handleBlankActualSize() { onBlankContextAction?(.actualSize, nil, nil, nil) }
    @objc private func handleBlankZoomIn() { onBlankContextAction?(.zoomIn, nil, nil, nil) }
    @objc private func handleBlankZoomOut() { onBlankContextAction?(.zoomOut, nil, nil, nil) }
    @objc private func handleBlankLayoutSingle() { onBlankContextAction?(.displayLayout(.singlePage), nil, nil, nil) }
    @objc private func handleBlankLayoutContinuous() { onBlankContextAction?(.displayLayout(.singlePageContinuous), nil, nil, nil) }
    @objc private func handleBlankLayoutTwoUp() { onBlankContextAction?(.displayLayout(.twoUpContinuous), nil, nil, nil) }
}
