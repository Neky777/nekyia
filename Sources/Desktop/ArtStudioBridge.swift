import AppKit
import UniformTypeIdentifiers

enum ArtStudioBridge {
    // Same validation and serialization for human and agent edits. No shell,
    // no arbitrary commands, no inheritance of the terminal environment.
    nonisolated static func publish(_ tool:URL,root:URL,action:String,data:Data) -> String? {
        guard ["draw","edit","review","reference","document"].contains(action) else {return nil}
        let p = Process(),input = Pipe(),output = Pipe()
        p.executableURL = tool
        p.environment = ["NEKYIA_CANVAS_DIR":root.path]
        p.arguments = [action]
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            try input.fileHandleForWriting.write(contentsOf:data)
            try input.fileHandleForWriting.close()
            let response = output.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard p.terminationStatus == 0,let receipt = try JSONSerialization.jsonObject(with:response) as? [String:Any] else {return nil}
            return receipt["id"] as? String
        } catch {
            try? input.fileHandleForWriting.close()
            return nil
        }
    }

    // A card can never supply an executable or a destination URL. Materialize
    // the file only after the exporter has reopened and verified the graph.
    nonisolated private static func writeFig(_ tool:URL,root:URL,data:Data,to url:URL) throws {
        let p = Process(), input = Pipe(), output = Pipe(), errors = Pipe()
        p.executableURL = tool
        p.environment = ["NEKYIA_CANVAS_DIR":root.path,"HOME":FileManager.default.homeDirectoryForCurrentUser.path]
        p.arguments = ["fig"]
        p.standardInput = input
        p.standardOutput = output
        p.standardError = errors
        try p.run()
        do {
            try input.fileHandleForWriting.write(contentsOf:data)
            try input.fileHandleForWriting.close()
        } catch {
            try? input.fileHandleForWriting.close()
            throw error
        }
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        let message = errors.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0, bytes.starts(with:[0x50,0x4b,3,4]) else {
            let detail = String(decoding:message.prefix(512),as:UTF8.self)
                .replacingOccurrences(of:"nekyia-canvas: ",with:"")
                .trimmingCharacters(in:.whitespacesAndNewlines)
            throw NSError(domain:"NEKYIA.Canvas",code:1,userInfo:[NSLocalizedDescriptionKey:detail.isEmpty ? "Export failed" : detail])
        }
        try bytes.write(to:url,options:.atomic)
    }

    @MainActor static func exportFig(_ tool:URL,root:URL,id:String,data:Data,in window:NSWindow) {
        let panel = NSSavePanel()
        if let type = UTType(filenameExtension:"fig") {panel.allowedContentTypes = [type]}
        panel.nameFieldStringValue = "NEKYIA-"+String(id.prefix(8))+".fig"
        panel.message = L("Сохранить редактируемый макет для Figma","Save an editable design for Figma")
        panel.beginSheetModal(for:window) { result in
            guard result == .OK, let destination = panel.url else {return}
            Task { @MainActor in
                do {
                    try await Task.detached(priority:.userInitiated) {
                        try writeFig(tool,root:root,data:data,to:destination)
                    }.value
                    NSWorkspace.shared.activateFileViewerSelecting([destination])
                } catch {
                    let alert = NSAlert()
                    alert.messageText = L("Не удалось сохранить .fig","Couldn’t save the .fig file")
                    alert.informativeText = error.localizedDescription
                    _ = await alert.beginSheetModal(for:window)
                }
            }
        }
    }

    @MainActor static func export(_ store:ArtStore,id:String,in window:NSWindow) {
        Task {
            guard let card = try? await Task.detached(operation:{try store.page(including:id).first{$0.id == id}}).value else {return}
            let data:Data
            let type:UTType
            if card.kind == "image" {
                let parts = card.content.split(separator:",",maxSplits:1)
                guard parts.count == 2,let bytes = Data(base64Encoded:String(parts[1])) else {return}
                data = bytes
                type = parts[0].contains("webp") ? .webP : (parts[0].contains("jpeg") ? .jpeg : .png)
            } else {
                data = Data(card.content.utf8)
                type = card.kind == "text" ? .plainText : (card.kind == "svg" ? .svg : .html)
            }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [type]
            panel.nameFieldStringValue = "NEKYIA-"+String(id.prefix(8))+"."+(type.preferredFilenameExtension ?? "txt")
            panel.message = L("Сохранить исходник выбранной версии", "Save the selected version's source")
            panel.beginSheetModal(for:window) { result in
                guard result == .OK,let dest = panel.url else {return}
                do {try data.write(to:dest,options:.atomic)}
                catch {NSApp.presentError(error)}
            }
        }
    }
}
