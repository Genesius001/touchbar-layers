// Приватный API Touch Bar (тот же, что у MTMR и Pock). Проверяется в рантайме,
// линковки с приватным фреймворком нет. Если Apple уберёт API, приложение
// просто не нарисует панель, и Touch Bar останется штатным.

import AppKit

enum PrivateTB {
    private static let dfr = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_NOW)

    static func setControlStripPresence(_ id: String, _ on: Bool) {
        guard let s = dlsym(dfr, "DFRElementSetControlStripPresenceForIdentifier") else { return }
        typealias F = @convention(c) (CFString, Bool) -> Void
        unsafeBitCast(s, to: F.self)(id as CFString, on)
    }

    private static func classIMP(_ cls: AnyClass, _ sel: String) -> IMP? {
        guard let meta = object_getClass(cls), let m = class_getInstanceMethod(meta, NSSelectorFromString(sel)) else { return nil }
        return method_getImplementation(m)
    }

    // placement 1: панель без системного крестика (крестик закрывал её в обход приложения).
    static func present(_ bar: NSTouchBar, placement: Int, trayId: String) {
        let sel = "presentSystemModalTouchBar:placement:systemTrayItemIdentifier:"
        guard let imp = classIMP(NSTouchBar.self, sel) else { return }
        typealias F = @convention(c) (AnyClass, Selector, NSTouchBar, Int, NSString) -> Void
        unsafeBitCast(imp, to: F.self)(NSTouchBar.self, NSSelectorFromString(sel), bar, placement, trayId as NSString)
    }

    static func dismiss(_ bar: NSTouchBar) { call1(NSTouchBar.self, "dismissSystemModalTouchBar:", bar) }
    static func addTrayItem(_ item: NSTouchBarItem) { call1(NSTouchBarItem.self, "addSystemTrayItem:", item) }
    static func removeTrayItem(_ item: NSTouchBarItem) { call1(NSTouchBarItem.self, "removeSystemTrayItem:", item) }

    private static func call1(_ cls: AnyClass, _ sel: String, _ arg: AnyObject) {
        guard let imp = classIMP(cls, sel) else { return }
        typealias F = @convention(c) (AnyClass, Selector, AnyObject) -> Void
        unsafeBitCast(imp, to: F.self)(cls, NSSelectorFromString(sel), arg)
    }

    static var available: Bool { classIMP(NSTouchBar.self, "presentSystemModalTouchBar:placement:systemTrayItemIdentifier:") != nil }
}
