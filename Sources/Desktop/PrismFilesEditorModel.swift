import Foundation
import Darwin

enum PrismSaveOutcome: Equatable, Sendable {
    case saved(PrismFileRevision)
    case unchanged
    case conflict(PrismFileRevision?)
    case failure(PrismFileError)
}

/// Editing never writes to disk. An explicit save checks the loaded revision
/// unless the user chose to overwrite a conflict.
struct PrismEditorModel: Sendable {
    let path: String
    private let backend: any PrismFileBackend
    private(set) var text: String = ""
    private(set) var format: PrismTextFormat = PrismTextFormat()
    private(set) var base: PrismFileRevision?
    private(set) var savedText: String = ""
    private(set) var loaded = false
    private(set) var conflict: PrismFileRevision?

    init(backend: any PrismFileBackend, path: String) throws {
        _ = try PrismFilePath.validate(path)
        self.backend = backend
        self.path = path
    }

    // Swift String equality folds canonically equivalent Unicode spellings.
    // Source files must preserve those edits even when the glyphs look identical.
    var isDirty: Bool { loaded && !text.utf8.elementsEqual(savedText.utf8) }

    mutating func apply(_ document: PrismLoadedDocument) {
        text = document.text
        savedText = document.text
        format = document.format
        base = document.revision
        loaded = true
        conflict = nil
    }

    mutating func load() throws {
        apply(try backend.read(path))
    }

    mutating func edit(_ next: String) {
        guard loaded else { return }
        text = next
    }

    mutating func discardChanges() {
        guard loaded else { return }
        text = savedText
    }

    mutating func save(force: Bool = false) -> PrismSaveOutcome {
        let outcome = writeSnapshot(force: force)
        finishSave(outcome, submittedText: text)
        return outcome
    }

    /// Only advance the saved baseline. An edit or undo may have arrived during I/O.
    mutating func finishSave(_ outcome: PrismSaveOutcome, submittedText: String) {
        switch outcome {
        case .saved(let revision):
            base = revision
            savedText = submittedText
            conflict = nil
        case .conflict(let revision):
            conflict = revision
        case .failure, .unchanged:
            break
        }
    }

    func writeSnapshot(force: Bool) -> PrismSaveOutcome {
        guard loaded, let base else { return .failure(.notLoaded) }
        if !isDirty && !force { return .unchanged }

        // On Server AI the compare and write belong to one request.
        if !force && !(backend is StationWorkspace) {
            do {
                let current = try backend.revision(path)
                guard current == base else {
                    return .conflict(current)
                }
            } catch let error as PrismFileError {
                switch error {
                case .notFound, .tooLarge:
                    return .conflict(nil)
                default:
                    return .failure(error)
                }
            } catch {
                return .failure(.io(code: EIO))
            }
        }

        do {
            let revision = try backend.write(path, text: text, format: format,
                                             expected: force ? nil : base)
            return .saved(revision)
        } catch let error as PrismFileError {
            if error == .conflict {
                let current = backend is StationWorkspace ? nil : try? backend.revision(path)
                return .conflict(current)
            }
            return .failure(error)
        } catch {
            return .failure(.io(code: EIO))
        }
    }
}
