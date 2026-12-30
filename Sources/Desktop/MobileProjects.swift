import Darwin
import Foundation

/// Project references come from the workspace. Paths and launch commands never
/// come from the phone. Listing projects must not start an agent or dial SSH.
enum MobileProjects {
    static func list(_ projects:[Project],live:(UUID)->Bool) -> [[String:Any]] {
        projects.map { project in
            let place = project.station != nil ? "Server AI" : (project.remote?.host ?? L("Этот Mac","This Mac"))
            let name = project.station == nil ? project.url.lastPathComponent : (project.stationTitle ?? project.station?.suggestedName ?? project.title)
            return ["id":project.id.uuidString, "name":name, "place":place,
                    "remote":project.remote != nil, "total":project.sessions.count,
                    "live":project.sessions.filter { live($0.id) }.count]
        }
    }

    struct Root: Sendable {
        let url: URL
        private let device: dev_t
        private let inode: ino_t

        init?(_ parent:URL) {
            guard parent.isFileURL else { return nil }
            url = parent.resolvingSymlinksInPath().standardizedFileURL
            var s = stat()
            guard lstat(url.path,&s) == 0, (s.st_mode & S_IFMT) == S_IFDIR else { return nil }
            device = s.st_dev
            inode = s.st_ino
        }

        func child(_ name:String) -> URL? {
            let value = name.trimmingCharacters(in:.whitespaces)
            guard !value.hasPrefix("."), !value.contains("\\"),
                  !name.unicodeScalars.contains(where:{
                      $0.properties.generalCategory == .control || $0.properties.isBidiControl ||
                      $0.value == 0x2028 || $0.value == 0x2029
                  }),
                  let child = try? ProjectCreation.location(parent:url,name:value),
                  child.deletingLastPathComponent().path == url.path else { return nil }
            return child
        }

        // Use the parent approved at pairing even if the Mac's default changes.
        // Refuse replacements, including links, and never reuse an existing path.
        func makeFolder(_ name:String) throws -> URL {
            guard let target = child(name) else { throw Failure.invalid }
            let fd = open(url.path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw Failure.failed }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd,&info) == 0, info.st_dev == device, info.st_ino == inode else { throw Failure.failed }
            guard mkdirat(fd,target.lastPathComponent,0o700) == 0 else {
                throw errno == EEXIST ? Failure.exists : Failure.failed
            }
            return target
        }
    }

    enum Failure:String, Error { case readonly, invalid, exists, busy, failed }

    struct Request:Sendable, Equatable {
        let request:UUID
        let name:String
        let agent:AgentKind
        init(_ data:[String:Any],root:Root?,agents:[AgentKind]) throws {
            guard let root else { throw Failure.readonly }
            guard let raw = data["request"] as? String, let request = UUID(uuidString:raw),
                  let name = data["name"] as? String, let child = root.child(name),
                  let rawAgent = data["agent"] as? String, let kind = AgentKind(rawValue:rawAgent),
                  agents.contains(kind) else { throw Failure.invalid }
            self.request = request
            self.name = child.lastPathComponent
            agent = kind
        }
    }

    /// Scoped to one rate-limited pairing (12 hours). Keep every accepted
    /// UUID for this pairing so a delayed submission can never create twice.
    /// Only the current request still has a result available on the phone.
    struct CreationHistory {
        enum Match { case new, current, consumed }
        private var accepted = Set<UUID>()
        private var latest: Request?
        func match(_ request: Request) -> Match {
            if request == latest { return .current }
            return accepted.contains(request.request) ? .consumed : .new
        }
        mutating func accept(_ request: Request) {
            accepted.insert(request.request)
            latest = request
        }
    }

    static func adding(folder:URL,kind:AgentKind,to workspace:Workspace) throws -> (Workspace, Project) {
        var updated = workspace
        let session = Session(kind.title,agent:kind)
        let project = Project(folder,color:updated.projects.count % 6,sessions:[session])
        guard updated.include(project) == project.id else { throw Failure.exists }
        guard updated.valid else { throw Failure.failed }
        return (updated,project)
    }
}
