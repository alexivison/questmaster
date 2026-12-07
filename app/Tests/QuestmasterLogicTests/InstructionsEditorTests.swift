import Foundation
import QuestmasterCore

struct InstructionsEditorTests {
    static func run() {
        aFreshStateShowsNothingUntilRead()
        aReadLoadsTheFilesText()
        typingMakesAnUnsavedDraftAndTypingItBackClearsIt()
        anUntouchedDefaultIsNotADraft()
        saveSendsTheDraftOverItsBaseRevAndLoadsTheReply()
        aSaveIsRefusedWhileOverTheLimitOrWithControlCharacters()
        partsOfferRevertSaveRemoveAndOpenInEditor()
        aChangedFileRefreshesACleanFieldAndRaisesAConflictOverADraft()
        aConflictIsSettledByLoadingTheFileOrOverwriting()
        aConflictingSaveAsksForAReadNotAnError()
        aRefusedSaveKeepsTheDraftAndShowsItsReason()
        aFailedReadIsNotRetriedUntilTheRevMoves()
        aSnapshotThatLagsTheFileDoesNotReadInALoop()
        removingAFileDropsTheDraftAndReadsAgain()
        counterReadsBytesAgainstTheLimit()
        buildersSendTextVerbatimAndNameTheProject()
        decodersReadTheReplyShapes()
        aCodedErrorCarriesItsCodeAndIsADefiniteRejection()
        print("InstructionsEditorTests: all tests passed")
    }

    private static let file = InstructionsContent(text: "Be brief.\n", exists: true, isDefault: false, rev: "aaaaaaaaaaaaaaaa")
    private static let defaultText = InstructionsContent(text: "Built-in default.\n", exists: false, isDefault: true, rev: "")

    private static func loaded(_ content: InstructionsContent = file) -> InstructionsEditorState {
        var state = InstructionsEditorState()
        state.beginLoad()
        state.finishLoad(.success(content))
        return state
    }

    private static func aFreshStateShowsNothingUntilRead() {
        let state = InstructionsEditorState()
        expect(state.text.isEmpty && !state.isLoaded && state.hasFile == nil, "a fresh state should have read nothing")
        expect(state.needsRead(initial: true), "a slot that was never read should read when it is first shown")
        expect(!state.needsRead(initial: false), "a snapshot change alone should not read a slot that was never shown")
    }

    private static func aReadLoadsTheFilesText() {
        let state = loaded()
        expect(state.text == "Be brief.\n" && state.isLoaded && state.hasFile == true, "a read should load the file's text")
        expect(!state.isDirty && state.pendingLabel == nil, "a loaded field is clean")
        expect(!state.needsRead(initial: true), "a loaded slot is not read again when shown")
    }

    private static func typingMakesAnUnsavedDraftAndTypingItBackClearsIt() {
        var state = loaded()
        state.edit("Be brief.\nBe kind.\n")
        expect(state.isDirty && state.pendingLabel == "unsaved" && state.text == "Be brief.\nBe kind.\n", "typing should make an unsaved draft")
        state.edit("Be brief.\n")
        expect(!state.isDirty && state.draft == nil && state.pendingLabel == nil, "typing the file's text back should leave no draft")
        var unread = InstructionsEditorState()
        unread.edit("lost")
        expect(unread.text.isEmpty, "text typed before the first read has nothing to differ from and is ignored")
    }

    private static func anUntouchedDefaultIsNotADraft() {
        var state = loaded(defaultText)
        expect(state.text == "Built-in default.\n" && state.hasFile == false && !state.isDirty, "an untouched default shows its text and is clean")
        expect(state.parts(hasFile: false, canOpenEditor: false) == [.field], "a clean default offers no Save and no Reset")
        state.edit("Built-in default.\nMore.\n")
        expect(state.isDirty && state.canSave, "editing the default makes a draft that can be saved")
        expect(state.beginSave()?.baseRev == "", "the first save of a default is based on no file")
    }

    private static func saveSendsTheDraftOverItsBaseRevAndLoadsTheReply() {
        var state = loaded()
        expect(state.beginSave() == nil, "a clean field has nothing to save")
        state.edit("New.\n")
        guard let request = state.beginSave() else {
            fail("a draft should start a save")
        }
        expect(request == InstructionsSaveRequest(text: "New.\n", baseRev: "aaaaaaaaaaaaaaaa"), "a save should carry the draft and the rev it was read at")
        expect(state.isSaving && state.beginSave() == nil, "a save in flight cannot start another")
        state.edit("typed during the save")
        expect(state.text == "New.\n", "text typed while a save is in flight is ignored")
        let conflicted = state.finishSave(request, result: .success(InstructionsWriteReply(rev: "bbbbbbbbbbbbbbbb")))
        expect(!conflicted && !state.isSaving && !state.isDirty, "a saved draft is clean")
        expect(state.loaded?.rev == "bbbbbbbbbbbbbbbb" && state.loaded?.text == "New.\n" && state.hasFile == true, "a save should load what was saved with its new rev")
        expect(!state.needsRead(initial: false), "the snapshot learning the saved rev should not read again")
        state.observe(rev: "bbbbbbbbbbbbbbbb")
        expect(!state.needsRead(initial: false), "the observed rev equal to the loaded one needs no read")
    }

    private static func aSaveIsRefusedWhileOverTheLimitOrWithControlCharacters() {
        var state = loaded()
        state.edit(String(repeating: "x", count: 8193))
        expect(state.isOverLimit && !state.canSave && state.validationError?.contains("1 bytes over") == true, "text over the limit cannot be saved, got \(String(describing: state.validationError))")
        expect(state.beginSave() == nil, "an over-limit draft starts no save")
        expect(!state.parts(hasFile: true, canOpenEditor: false).contains(.save), "Save is not offered over the limit")
        state.edit(String(repeating: "x", count: 8192))
        expect(state.canSave && state.validationError == nil, "exactly the limit can be saved")
        state.edit("bell\u{07}")
        expect(!state.canSave && state.validationError?.contains("Control characters") == true, "a control character cannot be saved")
        state.edit("tab\tand\nline\r\n")
        expect(state.canSave, "tab and line breaks are allowed")
        expect(loaded().validationError == nil, "a clean field has nothing to validate")
    }

    private static func partsOfferRevertSaveRemoveAndOpenInEditor() {
        var state = loaded()
        expect(state.parts(hasFile: true, canOpenEditor: true) == [.field, .remove, .openEditor], "a clean slot with a file offers Clear and Open in editor")
        expect(loaded(defaultText).parts(hasFile: false, canOpenEditor: true) == [.field, .openEditor], "a slot with no file offers no Clear")
        state.edit("changed")
        expect(state.parts(hasFile: true, canOpenEditor: true) == [.field, .revert, .save, .remove, .openEditor], "a draft offers Revert and Save")
        expect(InstructionsEditorState().parts(hasFile: true, canOpenEditor: false) == [.field, .remove], "before the first read the snapshot's presence decides Clear")
    }

    private static func aChangedFileRefreshesACleanFieldAndRaisesAConflictOverADraft() {
        let other = InstructionsContent(text: "Elsewhere.\n", exists: true, isDefault: false, rev: "cccccccccccccccc")
        var clean = loaded()
        clean.observe(rev: "cccccccccccccccc")
        expect(clean.needsRead(initial: false), "a moved rev should read a loaded slot")
        clean.beginLoad()
        clean.finishLoad(.success(other))
        expect(clean.text == "Elsewhere.\n" && !clean.isConflicted, "a clean field should just refresh")

        var dirty = loaded()
        dirty.edit("Mine.\n")
        dirty.observe(rev: "cccccccccccccccc")
        dirty.beginLoad()
        dirty.finishLoad(.success(other))
        expect(dirty.isConflicted && dirty.pendingLabel == "conflict" && dirty.text == "Mine.\n", "a draft should stay and raise a conflict")
        expect(dirty.conflict == other, "the conflict holds the file's text")
        expect(!dirty.needsRead(initial: false), "the conflict's own rev is not read again")
        expect(dirty.parts(hasFile: true, canOpenEditor: false) == [.field, .loadFile, .overwrite, .remove], "a conflict offers its two choices in place of Revert and Save")
        expect(!dirty.canSave, "a conflicted draft is saved only through the overwrite choice")

        var same = loaded()
        same.edit("Elsewhere.\n")
        same.observe(rev: "cccccccccccccccc")
        same.beginLoad()
        same.finishLoad(.success(other))
        expect(!same.isConflicted && !same.isDirty && same.loaded?.rev == "cccccccccccccccc", "a draft equal to the file's new text is no conflict")
    }

    private static func aConflictIsSettledByLoadingTheFileOrOverwriting() {
        let other = InstructionsContent(text: "Elsewhere.\n", exists: true, isDefault: false, rev: "cccccccccccccccc")
        func conflicted() -> InstructionsEditorState {
            var state = loaded()
            state.edit("Mine.\n")
            state.observe(rev: other.rev)
            state.beginLoad()
            state.finishLoad(.success(other))
            return state
        }
        var load = conflicted()
        load.loadFileText()
        expect(load.text == "Elsewhere.\n" && !load.isConflicted && !load.isDirty && load.loaded == other, "loading the file's text drops the draft and the conflict")

        var overwrite = conflicted()
        let request = overwrite.beginOverwrite()
        expect(request == InstructionsSaveRequest(text: "Mine.\n", baseRev: "cccccccccccccccc"), "an overwrite saves the draft over the file's rev, got \(String(describing: request))")
        expect(!overwrite.isConflicted && overwrite.isSaving, "an overwrite settles the conflict and saves")
        var plain = loaded()
        expect(plain.beginOverwrite() == nil, "an overwrite with no conflict does nothing")
        plain.loadFileText()
        expect(!plain.isDirty, "loading with no conflict does nothing")
    }

    private static func aConflictingSaveAsksForAReadNotAnError() {
        var state = loaded()
        state.edit("Mine.\n")
        guard let request = state.beginSave() else {
            fail("a draft should save")
        }
        let refused = ServeClientError.coded(message: "file changed", code: instructionsConflictCode)
        expect(state.finishSave(request, result: .failure(refused)), "a conflict reply should ask for a read")
        expect(state.error == nil && state.draft == "Mine.\n" && !state.isSaving, "a conflict keeps the draft and shows no error of its own")
    }

    private static func aRefusedSaveKeepsTheDraftAndShowsItsReason() {
        var state = loaded()
        state.edit("Mine.\n")
        guard let request = state.beginSave() else {
            fail("a draft should save")
        }
        let refused = ServeClientError.coded(message: "too large", code: "instructions_too_large")
        expect(!state.finishSave(request, result: .failure(refused)), "another refusal asks for no read")
        expect(state.error != nil && state.draft == "Mine.\n" && state.isDirty, "a refused save keeps the draft and says why")
        state.edit("Shorter.\n")
        expect(state.error == nil, "typing again clears the refusal")
    }

    private static func aFailedReadIsNotRetriedUntilTheRevMoves() {
        var state = loaded()
        state.observe(rev: "dddddddddddddddd")
        state.beginLoad()
        state.finishLoad(.failure(ServeClientError.protocolError("down")))
        expect(state.error != nil, "a failed read shows its reason")
        expect(!state.needsRead(initial: false), "a failed read is not asked for again for the same rev")
        state.observe(rev: "eeeeeeeeeeeeeeee")
        expect(state.needsRead(initial: false), "a moved rev reads again")
        var first = InstructionsEditorState()
        first.beginLoad()
        first.finishLoad(.failure(ServeClientError.protocolError("down")))
        expect(first.needsRead(initial: true), "a slot never loaded reads again when shown again")
    }

    private static func aSnapshotThatLagsTheFileDoesNotReadInALoop() {
        let ahead = InstructionsContent(text: "Newer.\n", exists: true, isDefault: false, rev: "ffffffffffffffff")
        var state = loaded()
        state.edit("Mine.\n")
        state.observe(rev: "aaaaaaaaaaaaaaaa")
        state.beginLoad()
        state.finishLoad(.success(ahead))
        expect(state.isConflicted, "the file ahead of the snapshot should raise the conflict")
        expect(!state.needsRead(initial: false), "a read that found the file past the snapshot's rev should wait for the snapshot")
        state.observe(rev: "ffffffffffffffff")
        expect(!state.needsRead(initial: false), "the snapshot catching up to the conflict's rev needs no read")
        state.observe(rev: "1111111111111111")
        expect(state.needsRead(initial: false), "the file moving again reads again")
    }

    private static func removingAFileDropsTheDraftAndReadsAgain() {
        var state = loaded()
        state.edit("Mine.\n")
        state.didRemove()
        expect(!state.isLoaded && !state.isDirty && state.text.isEmpty, "a removed file drops the draft and the loaded text")
        expect(state.needsRead(initial: true), "a removed slot is read again for its default")
    }

    private static func counterReadsBytesAgainstTheLimit() {
        var state = loaded(InstructionsContent(text: "", exists: false, isDefault: false, rev: ""))
        expect(state.counterText == "0 / 8 KiB", "an empty field reads 0, got \(state.counterText)")
        state.edit(String(repeating: "a", count: 1229))
        expect(state.counterText == "1.2 / 8 KiB" && state.byteCount == 1229, "the counter counts bytes, got \(state.counterText)")
        state.edit("日本語")
        expect(state.byteCount == 9, "the counter counts UTF-8 bytes, not characters")
        let small = loaded(InstructionsContent(text: "", exists: false, isDefault: false, rev: "", limitBytes: 4096))
        expect(small.limitBytes == 4096 && small.counterText == "0 / 4 KiB", "the limit comes from the read")
    }

    private static func buildersSendTextVerbatimAndNameTheProject() {
        do {
            let read = try ServeMutationRequests.instructionsRead(audience: "master", projectID: nil)
            expect(read.method == "instructions.read" && read.data == ["audience": "master"], "a general read names the audience alone")
            let projectRead = try ServeMutationRequests.instructionsRead(audience: "shared", projectID: "/p/a")
            expect(projectRead.data == ["audience": "shared", "project_id": "/p/a"], "a project read names its project")
            let write = try ServeMutationRequests.instructionsWrite(audience: "shared", projectID: "/p/a", text: "  keep my spaces \n\n", baseRev: "")
            expect(write.method == "instructions.write" && write.data == ["audience": "shared", "project_id": "/p/a"], "a write names its slot")
            expect(write.verbatim["text"] == "  keep my spaces \n\n", "the text is sent as typed, not trimmed")
            expect(write.verbatim["base_rev"] == "", "an empty base rev is still sent: it means no file")
            let object = write.jsonObject(id: "1")
            let payload = object["data"] as? [String: Any]
            expect(payload?["text"] as? String == "  keep my spaces \n\n" && payload?["base_rev"] as? String == "", "the wire payload carries text and base_rev")
            expect((try? ServeMutationRequests.instructionsRead(audience: " ", projectID: nil)) == nil, "an empty audience is refused")
        } catch {
            fail("builders threw: \(error)")
        }
    }

    private static func decodersReadTheReplyShapes() {
        let json = #"{"audience": "master", "text": "Hi\n", "exists": false, "default": true, "rev": "", "bytes": 3, "limit_bytes": 8192}"#
        let content = decode(InstructionsContent.self, json)
        expect(content == InstructionsContent(text: "Hi\n", exists: false, isDefault: true, rev: ""), "a read reply should decode")
        expect(decode(InstructionsWriteReply.self, #"{"audience": "master", "rev": "0123456789abcdef"}"#).rev == "0123456789abcdef", "a write reply should decode its rev")
        expect(decode(InstructionsContent.self, "{}").limitBytes == 8192, "a reply without a limit takes the default")
    }

    private static func aCodedErrorCarriesItsCodeAndIsADefiniteRejection() {
        let error = ServeClientError.coded(message: "changed", code: instructionsConflictCode)
        expect(error.code == instructionsConflictCode, "a coded error should expose its code")
        expect(ServeClientError.protocolError("x").code == nil, "other errors have no code")
        expect(error.isDefiniteServerRejection, "a coded error is a definite rejection")
        expect(error.localizedDescription.contains("changed"), "a coded error reads as its message, got \(error.localizedDescription)")
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ json: String) -> T {
        do {
            return try JSONDecoder().decode(type, from: Data(json.utf8))
        } catch {
            fail("could not decode \(T.self): \(error)")
        }
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fail(message)
        }
    }

    private static func fail(_ message: String) -> Never {
        fputs("InstructionsEditorTests failed: \(message)\n", stderr)
        Foundation.exit(1)
    }
}
