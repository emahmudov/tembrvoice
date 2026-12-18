import Carbon.HIToolbox
import Testing
@testable import Tembr

struct TalkKeyTests {
    @Test func singleModifierKeysCanBeTheTalkKey() {
        #expect(Shortcut.rightOption.isSolo)
        #expect(Shortcut(keyCode: kVK_Option, modifiers: 0).isSolo)
        #expect(Shortcut(keyCode: kVK_RightCommand, modifiers: 0).isSolo)
        #expect(Shortcut(keyCode: kVK_Control, modifiers: 0).isSolo)
        #expect(Shortcut(keyCode: kVK_Function, modifiers: 0).isSolo)
        #expect(!Shortcut(keyCode: kVK_Shift, modifiers: 0).isSolo)
        #expect(!Shortcut(keyCode: kVK_Space, modifiers: controlKey).isSolo)
    }

    @Test func savedKeyComesBackWithItsName() {
        let key = Shortcut(keyCode: kVK_RightCommand, modifiers: 0)
        #expect(Shortcut(stored: key.stored) == key)
        #expect(key.display == "Right ⌘")
        #expect(Shortcut.rightOption.display == "Right ⌥")
        #expect(Shortcut(keyCode: kVK_Space, modifiers: controlKey).display == "⌃ Space")
    }

    @Test func keysThatTypeAreRefused() {
        #expect(Shortcut(keyCode: kVK_ANSI_A, modifiers: 0).typingProblem != nil)
        #expect(Shortcut(keyCode: kVK_Space, modifiers: optionKey).typingProblem != nil)
        #expect(Shortcut(keyCode: kVK_Shift, modifiers: 0).typingProblem != nil)
        #expect(Shortcut(keyCode: kVK_RightShift, modifiers: 0).typingProblem != nil)
        #expect(Shortcut(keyCode: kVK_F5, modifiers: 0).typingProblem == nil)
        #expect(Shortcut(keyCode: kVK_Space, modifiers: controlKey).typingProblem == nil)
        #expect(Shortcut(keyCode: kVK_Function, modifiers: 0).typingProblem == nil)
    }

    @Test func heldKeyStartsEndsAndCancels() {
        let key = kVK_RightCommand
        #expect(SoloKey.change(key: key, code: key, flags: 0x10, active: false) == .down)
        #expect(SoloKey.change(key: key, code: key, flags: 0x10, active: true) == .none)
        #expect(SoloKey.change(key: key, code: key, flags: 0, active: true) == .up)
        #expect(SoloKey.change(key: key, code: key, flags: 0, active: false) == .none)
        #expect(SoloKey.change(key: key, code: kVK_Shift, flags: 0x10 | 0x02, active: true) == .cancel)
        #expect(SoloKey.change(key: key, code: kVK_Command, flags: 0x08, active: false) == .none)
    }

    @Test func keyHeldWithAnotherModifierDoesNotStart() {
        let key = kVK_RightOption
        #expect(SoloKey.change(key: key, code: key, flags: 0x40 | 0x08, active: false) == .none)
        #expect(SoloKey.change(key: key, code: key, flags: 0x40 | 0x80_0000, active: false) == .none)
        #expect(SoloKey.change(key: key, code: key, flags: 0x40 | 0x1_0000, active: false) == .down)
    }

    @Test func fnKeyWorksOnItsOwn() {
        let key = kVK_Function
        #expect(SoloKey.change(key: key, code: key, flags: 0x80_0000, active: false) == .down)
        #expect(SoloKey.change(key: key, code: key, flags: 0, active: true) == .up)
    }

    @Test func keyNamesReadWellInSentences() {
        #expect(TalkKeyName.short(.rightOption) == "right ⌥")
        #expect(TalkKeyName.long(.rightOption) == "the right ⌥ key")
        #expect(TalkKeyName.long(Shortcut(keyCode: kVK_Function, modifiers: 0)) == "the fn key")
        #expect(TalkKeyName.long(Shortcut(keyCode: kVK_Space, modifiers: controlKey)) == "⌃ Space")
        let cap = TalkKeyName.cap(Shortcut(keyCode: kVK_RightCommand, modifiers: 0))
        #expect(cap.symbol == "⌘")
        #expect(cap.word == "command")
    }
}
