import AppKit
import Carbon

/// 캡처 중에 열린 이모지 창을 닫는다 (#1488). fn(🌐)을 단독으로 누르면 macOS 가 앞에 있는 앱에 이모지 창을 연다.
/// fn + F1 로 시작한 캡처가 앞으로 온 뒤 fn 이 떼어지면 그렇게 열리고, 한 번 열린 창은 이 앱에 남아 캡처할 때마다 다시 나타난다.
enum EmojiPalette {
    /// 이 앱에 온 fn 신호를 처리하기 전에 버리고, 그래도 열렸으면 닫는다. 이 앱은 fn 을 쓰지 않는다.
    static func ignoreFnKey() {
        NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            guard event.keyCode == UInt16(kVK_Function) || event.keyCode == 179 else { return event }   // 179: 🌐
            closeSoon()
            return nil
        }
    }

    static func closeIfOpen() {
        let filter = [kTISPropertyInputSourceType as String: kTISTypeCharacterPalette as String] as CFDictionary
        guard let sources = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource] else { return }
        for source in sources {
            guard let value = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsSelected),
                  CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(value).takeUnretainedValue()) else { continue }
            TISDeselectInputSource(source)
        }
    }

    /// 창은 앱이 앞으로 온 뒤나 fn 을 뗀 뒤 조금 늦게 열린다.
    static func closeSoon() {
        for delay in [0.0, 0.1, 0.4] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: closeIfOpen)
        }
    }
}
