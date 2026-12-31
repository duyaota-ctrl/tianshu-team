import AppKit
import TianshuCore

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let menu = NSMenu()
let applicationItem = NSMenuItem()
applicationItem.submenu = NSMenu()
applicationItem.submenu?.addItem(withTitle: "隐藏天枢", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
let hideOthers = applicationItem.submenu?.addItem(withTitle: "隐藏其他应用", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
hideOthers?.keyEquivalentModifierMask = [.command, .option]
applicationItem.submenu?.addItem(withTitle: "全部显示", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
applicationItem.submenu?.addItem(.separator())
applicationItem.submenu?.addItem(withTitle: "退出天枢", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
menu.addItem(applicationItem)
let fileItem = NSMenuItem()
fileItem.submenu = NSMenu(title: "文件")
fileItem.submenu?.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
menu.addItem(fileItem)
let editItem = NSMenuItem()
editItem.submenu = NSMenu(title: "编辑")
let undo = editItem.submenu?.addItem(withTitle: "撤销", action: #selector(CommandEditor.undoCommandEdit(_:)), keyEquivalent: "z")
let redo = editItem.submenu?.addItem(withTitle: "重做", action: #selector(CommandEditor.redoCommandEdit(_:)), keyEquivalent: "z")
redo?.keyEquivalentModifierMask = [.command, .shift]
editItem.submenu?.addItem(.separator())
editItem.submenu?.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
editItem.submenu?.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
editItem.submenu?.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
editItem.submenu?.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
menu.addItem(editItem)
let viewItem = NSMenuItem()
let viewMenu = NSMenu(title: "显示")
viewItem.submenu = viewMenu
let dashboard = Dashboard()
let newTabItem = fileItem.submenu?.insertItem(withTitle: "新建 SSH 终端", action: #selector(Dashboard.newTerminal), keyEquivalent: "t", at: 0)
newTabItem?.target = dashboard
for (title, key, step) in [("放大文字", "+", 1), ("放大文字", "=", 1), ("缩小文字", "-", -1), ("恢复默认字号", "0", 0)] {
    let item = viewMenu.addItem(withTitle: title, action: #selector(Dashboard.adjustTextSize(_:)), keyEquivalent: key)
    item.tag = step
    item.target = dashboard
    if key == "=" {
        item.isHidden = true
        item.allowsKeyEquivalentWhenHidden = true
    }
}
viewMenu.addItem(.separator())
let fullscreen = viewMenu.addItem(withTitle: "切换全屏", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
fullscreen.keyEquivalentModifierMask = [.control, .command]
menu.addItem(viewItem)
let windowItem = NSMenuItem()
let windowMenu = NSMenu(title: "窗口")
windowItem.submenu = windowMenu
windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
menu.addItem(windowItem)
app.windowsMenu = windowMenu
app.mainMenu = menu
undo?.target = dashboard.commandEditor
redo?.target = dashboard.commandEditor
let searchItem = editItem.submenu?.addItem(withTitle: "搜索环境", action: #selector(Dashboard.focusEnvironmentSearch), keyEquivalent: "f")
searchItem?.target = dashboard
let findOutputItem = editItem.submenu?.addItem(withTitle: "查找输出", action: #selector(Dashboard.findOutput), keyEquivalent: "f")
findOutputItem?.keyEquivalentModifierMask = [.command, .shift]
findOutputItem?.target = dashboard
app.delegate = dashboard
app.run()
