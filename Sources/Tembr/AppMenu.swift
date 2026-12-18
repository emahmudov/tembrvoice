import AppKit

@MainActor
final class AppMenu: NSObject, NSMenuItemValidation {
    private weak var model: AppModel?
    var showMainWindow: () -> Void = {}
    var showOnboarding: () -> Void = {}

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    func install() {
        let name = appDisplayName
        let main = NSMenu()

        let app = NSMenu(title: name)
        app.addItem(item(L("关于 \(name)"), #selector(about)))
        app.addItem(.separator())
        app.addItem(item(L("设置…"), #selector(openSettings), ","))
        app.addItem(item(L("AI 服务…"), #selector(openAI)))
        app.addItem(.separator())
        app.addItem(item(L("隐藏 \(name)"), #selector(NSApplication.hide(_:)), "h", target: NSApp))
        app.addItem(item(L("隐藏其他"), #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option], target: NSApp))
        app.addItem(item(L("全部显示"), #selector(NSApplication.unhideAllApplications(_:)), target: NSApp))
        app.addItem(.separator())
        app.addItem(item(L("退出 \(name)"), #selector(NSApplication.terminate(_:)), "q", target: NSApp))
        add(app, to: main)

        let file = NSMenu(title: L("文件"))
        file.addItem(item(L("导入录音或视频…"), #selector(importFiles), "o"))
        file.addItem(item(L("停止转写"), #selector(stopImport)))
        file.addItem(.separator())
        file.addItem(item(L("会议记录"), #selector(openRecords)))
        add(file, to: main)

        let notes = NSMenu(title: L("纪要"))
        notes.addItem(item(L("停止记录"), #selector(toggleRecording), "r"))
        notes.addItem(item(L("立即更新纪要"), #selector(updateNotes), "u"))
        notes.addItem(item(L("收起后的新内容"), #selector(catchUp), "j"))
        notes.addItem(.separator())
        notes.addItem(item(L("复制纪要"), #selector(copyNotes), "c", [.command, .shift]))
        let export = NSMenu(title: L("导出"))
        export.addItem(item("Markdown…", #selector(exportNotes(_:)), "e", tag: 0))
        export.addItem(item("Word…", #selector(exportNotes(_:)), tag: 1))
        export.addItem(item(L("SRT 字幕…"), #selector(exportNotes(_:)), tag: 2))
        let exportItem = NSMenuItem(title: L("导出"), action: nil, keyEquivalent: "")
        exportItem.submenu = export
        notes.addItem(exportItem)
        notes.addItem(.separator())
        notes.addItem(item(L("会议记录"), #selector(openRecords), "0"))
        add(notes, to: main)

        let display = NSMenu(title: L("显示"))
        display.addItem(item(L("实时纪要"), #selector(setDisplay(_:)), tag: 0))
        display.addItem(item(L("字幕条"), #selector(setDisplay(_:)), tag: 1))
        display.addItem(item(L("不显示"), #selector(setDisplay(_:)), tag: 2))
        display.addItem(.separator())
        display.addItem(item(L("小卡"), #selector(setSize(_:)), "1", tag: 0))
        display.addItem(item(L("侧栏"), #selector(setSize(_:)), "2", tag: 1))
        display.addItem(item(L("纪要和原话并排"), #selector(setSize(_:)), "3", tag: 2))
        display.addItem(.separator())
        display.addItem(item(L("始终置顶"), #selector(toggleOnTop)))
        display.addItem(item(L("共享屏幕时对方可见"), #selector(toggleCapturable)))
        add(display, to: main)

        let edit = NSMenu(title: L("编辑"))
        edit.addItem(item(L("撤销"), Selector(("undo:")), "z", chain: true))
        edit.addItem(item(L("重做"), Selector(("redo:")), "z", [.command, .shift], chain: true))
        edit.addItem(.separator())
        edit.addItem(item(L("剪切"), #selector(NSText.cut(_:)), "x", chain: true))
        edit.addItem(item(L("拷贝"), #selector(NSText.copy(_:)), "c", chain: true))
        edit.addItem(item(L("粘贴"), #selector(NSText.paste(_:)), "v", chain: true))
        edit.addItem(item(L("全选"), #selector(NSText.selectAll(_:)), "a", chain: true))
        edit.addItem(.separator())
        edit.addItem(item(L("搜索文字记录"), #selector(search), "f"))
        add(edit, to: main)

        let window = NSMenu(title: L("窗口"))
        window.addItem(item(L("最小化"), #selector(NSWindow.performMiniaturize(_:)), "m", chain: true))
        window.addItem(item(L("关闭"), #selector(NSWindow.performClose(_:)), "w", chain: true))
        window.addItem(.separator())
        window.addItem(item(L("实时纪要"), #selector(openNotes)))
        window.addItem(item(L("会议记录"), #selector(openRecords)))
        add(window, to: main)

        let help = NSMenu(title: L("帮助"))
        help.addItem(item(L("新手引导"), #selector(onboarding)))
        add(help, to: main)

        NSApp.mainMenu = main
        NSApp.windowsMenu = window
        NSApp.helpMenu = help
    }

    private func item(_ title: String, _ action: Selector, _ key: String = "",
                      _ mods: NSEvent.ModifierFlags = .command, tag: Int = 0,
                      target: AnyObject? = nil, chain: Bool = false) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = mods
        i.tag = tag
        i.target = chain ? nil : (target ?? self)
        return i
    }

    private func add(_ menu: NSMenu, to main: NSMenu) {
        let top = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        top.submenu = menu
        main.addItem(top)
    }

    func dockMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(item(L("停止记录"), #selector(toggleRecording)))
        m.addItem(item(L("实时纪要"), #selector(openNotes)))
        m.addItem(item(L("会议记录"), #selector(openRecords)))
        m.addItem(item(L("设置…"), #selector(openSettings)))
        return m
    }

    // MARK: State

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let model else { return false }
        let notesWindow = model.notesWindow
        let session = model.store.session(model.store.liveID ?? model.notes.shownID)
        switch item.action {
        case #selector(stopImport):
            return model.importer.busy
        case #selector(toggleRecording):
            item.title = model.running ? L("停止记录") : L("开始记录")
            return true
        case #selector(updateNotes):
            return model.store.liveID != nil && model.ling.hasKey && model.notes.state != .updating
        case #selector(catchUp):
            return notesWindow.isVisible && !model.notes.notes.isEmpty
        case #selector(copyNotes):
            return !model.notes.notes.isEmpty
        case #selector(exportNotes(_:)):
            return session.map { !$0.lines.isEmpty } ?? false
        case #selector(setDisplay(_:)):
            item.state = ["notes", "bar", "none"][item.tag] == model.settings.displayMode ? .on : .off
            return true
        case #selector(setSize(_:)):
            item.state = notesWindow.isVisible && notesWindow.layout == NotesWindowController.Layout.allCases[item.tag] ? .on : .off
            return true
        case #selector(toggleOnTop):
            item.state = notesWindow.onTop ? .on : .off
            return true
        case #selector(toggleCapturable):
            item.state = model.settings.notesCapturable ? .on : .off
            return true
        case #selector(search):
            return notesWindow.isVisible
        default:
            return true
        }
    }

    // MARK: Actions

    @objc private func about() { AboutPanel.show() }

    @objc private func openSettings() { model?.openSettings() }
    @objc private func openAI() { model?.openSettings(.ai) }
    @objc private func openRecords() { showMainWindow() }
    @objc private func onboarding() { showOnboarding() }
    @objc private func importFiles() { model?.chooseImportFiles() }
    @objc private func stopImport() { model?.importer.cancelAll() }
    @objc private func openNotes() { model?.openNotesWindow() }

    @objc private func toggleRecording() {
        guard let model else { return }
        model.setRunning(!model.running)
    }

    @objc private func updateNotes() { model?.notes.updateNow() }

    @objc private func catchUp() { model?.notesWindow.send(.catchUp) }

    @objc private func copyNotes() {
        guard let model else { return }
        RichCopy.notes(model.notes.notes, title: model.notes.notes.title)
    }

    @objc private func exportNotes(_ sender: NSMenuItem) {
        guard let model, let s = model.store.session(model.store.liveID ?? model.notes.shownID) else { return }
        model.export(s, kind: ["md", "word", "srt"][sender.tag])
    }

    @objc private func setDisplay(_ sender: NSMenuItem) { model?.setDisplayMode(["notes", "bar", "none"][sender.tag]) }

    @objc private func setSize(_ sender: NSMenuItem) {
        guard let model else { return }
        model.openNotesWindow()
        model.notesWindow.send(.layout(NotesWindowController.Layout.allCases[sender.tag]))
    }

    @objc private func toggleOnTop() {
        guard let w = model?.notesWindow else { return }
        w.onTop.toggle()
    }

    @objc private func toggleCapturable() {
        guard let model else { return }
        model.setNotesCapturable(!model.settings.notesCapturable)
    }

    @objc private func search() { model?.notesWindow.send(.search) }

    // MARK: Tembr menus

    func installTembr() {
        let name = appDisplayName
        let main = NSMenu()

        let app = NSMenu(title: name)
        app.addItem(item("About \(name)", #selector(about)))
        app.addItem(.separator())
        app.addItem(item("Settings…", #selector(openSettings), ","))
        app.addItem(item("Set Up \(name)…", #selector(onboarding)))
        app.addItem(.separator())
        app.addItem(item("Hide \(name)", #selector(NSApplication.hide(_:)), "h", target: NSApp))
        app.addItem(item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option], target: NSApp))
        app.addItem(item("Show All", #selector(NSApplication.unhideAllApplications(_:)), target: NSApp))
        app.addItem(.separator())
        app.addItem(item("Quit \(name)", #selector(NSApplication.terminate(_:)), "q", target: NSApp))
        add(app, to: main)

        let edit = NSMenu(title: "Edit")
        edit.addItem(item("Undo", Selector(("undo:")), "z", chain: true))
        edit.addItem(item("Redo", Selector(("redo:")), "z", [.command, .shift], chain: true))
        edit.addItem(.separator())
        edit.addItem(item("Cut", #selector(NSText.cut(_:)), "x", chain: true))
        edit.addItem(item("Copy", #selector(NSText.copy(_:)), "c", chain: true))
        edit.addItem(item("Paste", #selector(NSText.paste(_:)), "v", chain: true))
        edit.addItem(item("Select All", #selector(NSText.selectAll(_:)), "a", chain: true))
        add(edit, to: main)

        let window = NSMenu(title: "Window")
        window.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m", chain: true))
        window.addItem(item("Close", #selector(NSWindow.performClose(_:)), "w", chain: true))
        add(window, to: main)

        let help = NSMenu(title: "Help")
        help.addItem(item("Copy Diagnostic Report", #selector(copyDiagnostics)))
        help.addItem(item("Show Log File in Finder", #selector(showLog)))
        add(help, to: main)

        NSApp.mainMenu = main
        NSApp.windowsMenu = window
        NSApp.helpMenu = help
    }

    func tembrDockMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(item("Settings…", #selector(openSettings)))
        m.addItem(item("Set Up \(appDisplayName)…", #selector(onboarding)))
        return m
    }

    @objc private func copyDiagnostics() {
        guard let model else { return }
        var lines = ["\(appDisplayName) \(DevBuild.version)", "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
                     "speak: \(model.settings.speakFromLang.code) → \(model.targetCode), interpreting \(model.settings.speakEnabled ? "on" : "off")",
                     "virtual mic: \(model.virtualMic?.name ?? "none"), call apps: \(model.micUsers.map { "\($0.name)=\($0.state)" }.joined(separator: ", "))",
                     "issue: \(model.interpretIssue.map { $0.title } ?? "none"), last delay: \(model.lastSpeakLatency.map { String(format: "%.2f s", $0) } ?? "-")"]
        lines.append(model.diagnostics.report(version: DevBuild.version, service: model.settings.aiConfig))
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }

    @objc private func showLog() {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: DevBuild.logPath)])
    }
}
