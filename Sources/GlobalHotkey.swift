import Foundation
import Carbon

/// 免辅助功能权限的 macOS 原生全局快捷键注册器（默认 `⌘⇧C` 呼出/收起菜单栏面板）。
final class GlobalHotkeyManager {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var onTrigger: (() -> Void)?

    private static weak var activeInstance: GlobalHotkeyManager?

    func register(keyCode: UInt32 = UInt32(kVK_ANSI_C),
                  modifiers: UInt32 = UInt32(cmdKey | shiftKey),
                  onTrigger: @escaping () -> Void) {
        unregister()
        self.onTrigger = onTrigger
        Self.activeInstance = self

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, _, _ in
            DispatchQueue.main.async {
                GlobalHotkeyManager.activeInstance?.onTrigger?()
            }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &eventType, nil, &handlerRef)

        let hotKeyID = EventHotKeyID(signature: OSType(0x4C554D4F), id: 1) // 'LUMO'
        RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
        onTrigger = nil
    }

    deinit {
        unregister()
    }
}
