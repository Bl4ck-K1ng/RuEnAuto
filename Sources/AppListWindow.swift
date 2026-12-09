// AppListWindow.swift
// Build 7: the window "Приложения терминального режима", opened from the RU/EN Auto menu.
// It lists the apps where letters go straight to the app (terminal mode), each with its
// own "auto-fix" switch. Apps are added with "+" or by dragging them from Finder onto the
// list, and removed with "−". The choices are the same settings the menu changes.
//
// Build 8: the window comes up in front of other apps' windows. The input method is a
// background process and macOS may refuse to activate it, so the window is ordered front
// regardless and floats until it is clicked (then it behaves like a normal window).

import Cocoa
import UniformTypeIdentifiers

final class AppListWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate,
    NSWindowDelegate {
    static let shared = AppListWindowController(state: AppState.shared)

    private struct Row {
        let id: String
        let name: String
        let icon: NSImage?
    }

    private let state: AppState
    private var rows: [Row] = []
    private let table = NSTableView()
    private var positioned = false

    private init(state: AppState) {
        self.state = state
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 380),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "RU/EN Auto: приложения терминального режима"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 460, height: 280)
        window.collectionBehavior = [.moveToActiveSpace]
        super.init(window: window)
        window.delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(appBecameActive(_:)),
                                               name: NSApplication.didBecomeActiveNotification, object: nil)
        buildContent()
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    /// Shows the window in front of other apps, with the list read again. The menu it is
    /// opened from is still closing at this moment and would put the app behind it back in
    /// front, so the window comes up a moment later.
    func show() {
        reload()
        if !positioned {
            window?.center()
            positioned = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.bringToFront()
        }
    }

    private func bringToFront() {
        guard let window = window else { return }
        // Above other apps' windows even if macOS does not let this background process become
        // the active app; back to a normal window once it is clicked.
        window.level = .floating
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        showWindow(nil)
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        Diagnostics.shared.write("app-list window shown active=\(NSApp.isActive)")
    }

    /// Once the window has really been brought forward (the user clicked it, or macOS let
    /// this process become active), it no longer needs to float above other apps.
    func windowDidBecomeKey(_ notification: Notification) {
        if NSApp.isActive {
            window?.level = .normal
        }
    }

    @objc private func appBecameActive(_ notification: Notification) {
        if window?.isVisible == true {
            window?.level = .normal
        }
    }

    // MARK: - Layout

    private func buildContent() {
        guard let content = window?.contentView else { return }

        let note = NSTextField(wrappingLabelWithString:
            "В этих приложениях буквы сразу уходят в программу, без черновика: так работают htop, mc и tmux. "
            + "«Автоисправление»: слово на неверном языке после пробела стирается и печатается заново. "
            + "Не включайте его, если запускаете там htop, mc или iftop: исправление придёт к ним как нажатия клавиш. "
            + "Добавить приложение: кнопка «+» или перетащите его из Finder в список.")
        note.translatesAutoresizingMaskIntoConstraints = false

        let nameColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        nameColumn.title = "Приложение"
        nameColumn.width = 360
        nameColumn.minWidth = 200
        let fixColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("fix"))
        fixColumn.title = "Автоисправление"
        fixColumn.width = 140
        fixColumn.minWidth = 120
        table.addTableColumn(nameColumn)
        table.addTableColumn(fixColumn)
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 24
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.registerForDraggedTypes([.fileURL])

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let addButton = NSButton(title: "+", target: self, action: #selector(addApps(_:)))
        addButton.toolTip = "Добавить приложение"
        addButton.translatesAutoresizingMaskIntoConstraints = false
        let removeButton = NSButton(title: "−", target: self, action: #selector(removeApps(_:)))
        removeButton.toolTip = "Убрать выбранные приложения из списка"
        removeButton.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(note)
        content.addSubview(scroll)
        content.addSubview(addButton)
        content.addSubview(removeButton)
        NSLayoutConstraint.activate([
            note.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            note.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            note.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            scroll.topAnchor.constraint(equalTo: note.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            scroll.bottomAnchor.constraint(equalTo: addButton.topAnchor, constant: -8),
            addButton.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            addButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            addButton.widthAnchor.constraint(equalToConstant: 36),
            removeButton.leadingAnchor.constraint(equalTo: addButton.trailingAnchor, constant: 6),
            removeButton.centerYAnchor.constraint(equalTo: addButton.centerYAnchor),
            removeButton.widthAnchor.constraint(equalToConstant: 36),
        ])
    }

    // MARK: - Data

    /// The apps in terminal mode: those chosen in the menu or here, and the known terminals that
    /// are installed unless the user removed them.
    static func terminalAppIDs(_ state: AppState) -> [String] {
        let choices = state.terminalChoices
        var ids = Set(choices.filter { $0.value }.map { $0.key })
        for id in ControlPrefix.terminals where choices[id] == nil {
            if NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil {
                ids.insert(id)
            }
        }
        return Array(ids)
    }

    private static func row(for id: String) -> Row {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
            return Row(id: id, name: id, icon: nil)
        }
        var name = FileManager.default.displayName(atPath: url.path)
        if name.hasSuffix(".app") {
            name = String(name.dropLast(4))
        }
        return Row(id: id, name: name, icon: NSWorkspace.shared.icon(forFile: url.path))
    }

    private func reload() {
        rows = AppListWindowController.terminalAppIDs(state).map { AppListWindowController.row(for: $0) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        table.reloadData()
    }

    private func add(_ ids: [String]) {
        let own = Bundle.main.bundleIdentifier
        for id in ids where id != own {
            state.setTerminalMode(id, true)
            Diagnostics.shared.write("app=\(id) terminal-mode=on by=window")
        }
        reload()
    }

    /// Bundle IDs of the .app files on a pasteboard (dragged from Finder).
    static func bundleIDs(from pasteboard: NSPasteboard) -> [String] {
        let objects = pasteboard.readObjects(forClasses: [NSURL.self],
                                             options: [.urlReadingFileURLsOnly: true]) ?? []
        var ids: [String] = []
        for case let url as URL in objects where url.pathExtension == "app" {
            if let id = Bundle(url: url)?.bundleIdentifier {
                ids.append(id)
            }
        }
        return ids
    }

    // MARK: - Actions

    @objc private func addApps(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.title = "Приложения для терминального режима"
        panel.prompt = "Добавить"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard let window = window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self = self else { return }
            self.add(panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier })
        }
    }

    @objc private func removeApps(_ sender: Any?) {
        let ids = table.selectedRowIndexes.compactMap { $0 < rows.count ? rows[$0].id : nil }
        for id in ids {
            state.setTerminalMode(id, false)
            state.setAutoFix(id, false)
            Diagnostics.shared.write("app=\(id) terminal-mode=off by=window")
        }
        reload()
    }

    @objc private func toggleFix(_ sender: NSButton) {
        guard sender.tag >= 0 && sender.tag < rows.count else { return }
        let id = rows[sender.tag].id
        let on = sender.state == .on
        state.setAutoFix(id, on)
        Diagnostics.shared.write("app=\(id) auto-fix=\(on ? "on" : "off") by=window")
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0 && row < rows.count, let column = tableColumn else { return nil }
        let item = rows[row]
        if column.identifier.rawValue == "fix" {
            let box = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleFix(_:)))
            box.state = state.isAutoFix(item.id) ? .on : .off
            box.tag = row
            box.toolTip = item.id
            return box
        }
        let cell = NSTableCellView()
        let image = NSImageView()
        image.image = item.icon
        image.translatesAutoresizingMaskIntoConstraints = false
        let text = NSTextField(labelWithString: item.name)
        text.lineBreakMode = .byTruncatingTail
        text.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(image)
        cell.addSubview(text)
        cell.imageView = image
        cell.textField = text
        cell.toolTip = item.id
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 18),
            image.heightAnchor.constraint(equalToConstant: 18),
            text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
            text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard !AppListWindowController.bundleIDs(from: info.draggingPasteboard).isEmpty else { return [] }
        tableView.setDropRow(-1, dropOperation: .on)
        return .copy
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        let ids = AppListWindowController.bundleIDs(from: info.draggingPasteboard)
        guard !ids.isEmpty else { return false }
        add(ids)
        return true
    }
}
