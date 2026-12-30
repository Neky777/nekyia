import Foundation
import Darwin
import CryptoKit

extension Project {
    var workspaceStation: StationWorkspace? {
        guard let station, validStation, remote?.valid == true, station.target.contains("@"),
              path != "/", !path.contains("/../") else {return nil}
        return StationWorkspace(link:station)
    }
    var hasProjectTools: Bool { (remote == nil && station == nil) || workspaceStation != nil }
}

// One bounded, one-shot query through the signed Rust adapter. No cwd, git
// lookup, filesystem watcher, or fallback to a local file for a station path.
struct StationWorkspace: PrismFileBackend {
    let link: StationLink
    var rootPath:String {link.path}

    struct Request: Encodable {
        let op:String
        var path:String?
        var query:String?
        var limit:Int?
        var data:Data?
        var expected:String?
        var side:String?
        var original:String?
        var hash:String?
        // Only a deliberate force save emits an explicit null revision.
        func encode(to encoder:Encoder) throws {
            var box = encoder.container(keyedBy:Keys.self)
            try box.encode(op,forKey:.op)
            try box.encodeIfPresent(path,forKey:.path)
            try box.encodeIfPresent(query,forKey:.query)
            try box.encodeIfPresent(limit,forKey:.limit)
            try box.encodeIfPresent(data,forKey:.data)
            if op == "write" {try box.encode(expected,forKey:.expected)}
            try box.encodeIfPresent(side,forKey:.side)
            try box.encodeIfPresent(original,forKey:.original)
            try box.encodeIfPresent(hash,forKey:.hash)
        }
        private enum Keys:String,CodingKey {case op,path,query,limit,data,expected,side,original,hash}
    }
    private struct Input:Encodable { let version = 1; let link:StationLink; let request:Request }
    private struct Reply<Result:Decodable>:Decodable {let version:Int; let result:Result?; let error:String?}
    private struct RemoteError:Error { let code:String }

    private func send<T:Decodable>(_ request:Request) throws -> T {
        guard let folder = Bundle.main.executableURL?.deletingLastPathComponent() else {throw PrismFileError.stationOffline}
        let task = Process()
        task.executableURL = folder.appendingPathComponent("prism-workspace")
        task.environment = ["HOME":NSHomeDirectory(),"PATH":"/usr/bin:/bin"]
        task.standardError = FileHandle.nullDevice
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let input = try encoder.encode(Input(link:link,request:request))
        guard input.count <= 3*1024*1024 else {throw PrismFileError.invalidPath}
        let socket = try OpenSSH.stream(task)
        defer { try? socket.close() }
        try socket.write(contentsOf:input)
        shutdown(socket.fileDescriptor,SHUT_WR)
        let line = try OpenSSH.line(socket,prefix:"NKY58 ")
        guard let size = Int(String(decoding:line,as:UTF8.self)), (1...6*1024*1024).contains(size) else {throw PrismFileError.stationOffline}
        let reply = try JSONDecoder().decode(Reply<T>.self,from:OpenSSH.read(socket,size))
        guard reply.version == 1 else {throw PrismFileError.stationOffline}
        if let code = reply.error {throw RemoteError(code:code)}
        guard let result = reply.result else {throw PrismFileError.stationOffline}
        return result
    }

    private func file<T:Decodable>(_ request:Request) throws -> T {
        if let path = request.path, !path.isEmpty || request.op != "list" {
            guard try !PrismFilePath.validate(path).contains(".git") else {throw PrismFileError.invalidPath}
        }
        do {return try send(request)}
        catch let failure as RemoteError {
            switch failure.code {
            case "invalidPath":throw PrismFileError.invalidPath
            case "notFound":throw PrismFileError.notFound
            case "notDirectory":throw PrismFileError.notDirectory
            case "notRegularFile":throw PrismFileError.notRegularFile
            case "symbolicLink":throw PrismFileError.symbolicLink
            case "accessDenied":throw PrismFileError.accessDenied
            case "binaryFile":throw PrismFileError.binaryFile
            case "invalidUTF8":throw PrismFileError.invalidUTF8
            case "tooLarge":throw PrismFileError.tooLarge(limit:PrismFileLimits.maxFileBytes)
            case "conflict":throw PrismFileError.conflict
            case "binding":throw PrismFileError.stationChanged
            case "io":throw PrismFileError.io(code:EIO)
            default:throw PrismFileError.stationOffline
            }
        } catch {
            throw request.op == "write" ? PrismFileError.stationUnconfirmed : PrismFileError.stationOffline
        }
    }

    private struct Listing:Decodable {
        let entries:[PrismFileEntry]
        let truncated:Bool
        func checked(parent:String?,limit:Int) throws -> [PrismFileEntry] {
            var seen = Set<String>()
            guard entries.count <= limit else {throw PrismFileError.invalidPath}
            for item in entries {
                let parts = try PrismFilePath.validate(item.path)
                guard item.name == parts.last, !parts.contains(".git"),seen.insert(item.path).inserted,
                      parent == nil || parts.dropLast().joined(separator:"/") == parent else {throw PrismFileError.invalidPath}
            }
            return entries
        }
    }

    func list(_ path:String) throws -> PrismFileListing {
        let r:Listing = try file(Request(op:"list",path:path))
        return PrismFileListing(entries:try r.checked(parent:path,limit:PrismFileLimits.maxEntriesPerDirectory),truncated:r.truncated)
    }
    func search(_ query:String,limit:Int) throws -> PrismFileSearchListing {
        let cap = min(max(1,limit),PrismFileLimits.maxSearchResults)
        let r:Listing = try file(Request(op:"search",query:query,limit:cap))
        return PrismFileSearchListing(results:try r.checked(parent:nil,limit:cap),truncated:r.truncated)
    }

    private struct Blob:Decodable {
        let digest:String
        let byteCount:Int
        let data:Data?
        func verified(_ bytes:Data? = nil) throws -> PrismFileRevision {
            guard (0...PrismFileLimits.maxFileBytes).contains(byteCount),
                  digest.utf8.count == 64, digest.allSatisfy(\.isHexDigit) else {throw PrismFileError.stationOffline}
            if let bytes {
                guard bytes.count == byteCount, SHA256.hash(data:bytes).map({String(format:"%02x",$0)}).joined() == digest else {throw PrismFileError.stationOffline}
            }
            return PrismFileRevision(digest:digest,byteCount:byteCount)
        }
    }
    private func contents(_ path:String) throws -> (Data,PrismFileRevision) {
        let blob:Blob = try file(Request(op:"read",path:path))
        guard let data = blob.data else {throw PrismFileError.stationOffline}
        return (data,try blob.verified(data))
    }
    func read(_ path:String) throws -> PrismLoadedDocument {
        let (data,revision) = try contents(path)
        let decoded = try PrismTextCodec.decode(data)
        return PrismLoadedDocument(text:decoded.text,format:decoded.format,revision:revision)
    }
    func revision(_ path:String) throws -> PrismFileRevision {
        let blob:Blob = try file(Request(op:"revision",path:path))
        return try blob.verified()
    }
    func write(_ path:String,text:String,format:PrismTextFormat,expected:PrismFileRevision?) throws -> PrismFileRevision {
        let data = try PrismTextCodec.encode(text,format:format,limit:PrismFileLimits.maxFileBytes)
        let blob:Blob = try file(Request(op:"write",path:path,data:data,expected:expected?.digest))
        do {return try blob.verified(data)} catch {throw PrismFileError.stationUnconfirmed}
    }

    private func git<T:Decodable>(_ request:Request) throws -> T {
        do {return try send(request)}
        catch let failure as RemoteError {
            switch failure.code {
            case "notRepository":throw PrismGitError.notRepository
            case "gitUnavailable":throw PrismGitError.gitUnavailable
            case "outputTooLarge":throw PrismGitError.outputTooLarge
            case "timedOut":throw PrismGitError.timedOut
            case "invalidRevision":throw PrismGitError.invalidRevision
            case "binding":throw PrismGitError.commandFailed(PrismFileError.stationChanged.localizedDescription)
            default:throw PrismGitError.commandFailed(L("Не удалось прочитать Git на Server AI.","Couldn’t read Git on Server AI."))
            }
        } catch {throw PrismGitError.commandFailed(PrismFileError.stationOffline.localizedDescription)}
    }
    private struct Snapshot:Decodable {let status,log:Data; let historyPartial:Bool}
    private struct Patch:Decodable {let data:Data; let truncated:Bool}
    func snapshot() throws -> PrismGitSnapshot {
        let body:Snapshot = try git(Request(op:"gitSnapshot"))
        let root = URL(fileURLWithPath:link.path,isDirectory:true)
        let parsed = PrismGitStatusParser.parse(body.status,root:nil)
        return PrismGitSnapshot(repositoryRoot:root,projectRoot:root,
            gitDirectory:root.appendingPathComponent(".git",isDirectory:true),watchPaths:[],
            branch:parsed.branch,changes:parsed.changes,commits:PrismGitCommitParser.parse(body.log),
            historyNote:body.historyPartial ? L("История показана частично.","Partial history.") : nil,filterDrivers:[])
    }
    func diff(_ snapshot:PrismGitSnapshot,_ selection:PrismGitSelection,limit:Int) throws -> PrismGitDiff {
        let patch:Patch
        switch selection {
        case .commit(let hash):
            guard PrismGitRepository.isValidOID(hash) else {throw PrismGitError.invalidRevision}
            patch = try git(Request(op:"gitShow",hash:hash))
        case .file(let side,let path):
            guard let change = snapshot.changes.first(where:{$0.path == path && $0.kind(for:side) != nil}) else {throw PrismGitError.noSelection}
            if side == .unstaged && change.unstaged == .untracked {
                do {
                    let (data,_) = try contents(path)
                    return PrismGitDiffBuilder.untrackedData(Data(data.prefix(limit)),truncated:data.count>limit)
                } catch {throw PrismGitError.commandFailed(error.localizedDescription)}
            }
            let original = change.kind(for:side)?.isRenameOrCopy == true ? change.originalPath : nil
            patch = try git(Request(op:"gitDiff",path:path,side:side.rawValue,original:original))
        }
        return PrismGitDiffParser.parse(patch.data,truncated:patch.truncated)
    }
}
