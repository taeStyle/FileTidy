// 파일 정리 핵심 기능. 화면 코드와 분리되어 있어 Tests.swift 로 따로 시험한다.
//
// 안전 원칙
// - 기존 파일을 덮어쓰지 않는다.
// - 파일을 완전히 삭제하지 않는다. 예외: 다른 드라이브로 "이동"할 때, 내용이 같은지 확인한 뒤의 원본.
// - 한 일은 바로 기록해서, 중간에 꺼져도 되돌릴 수 있다.
import AVFoundation
import CryptoKit
import Foundation
import ImageIO

// MARK: - 설정

enum Kind: String, Codable, CaseIterable, Identifiable {
    case photo, video, document, audio, archive, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .photo: return T("사진", "Photos")
        case .video: return T("동영상", "Videos")
        case .document: return T("문서", "Documents")
        case .audio: return T("음악", "Music")
        case .archive: return T("압축·설치 파일", "Archives & Installers")
        case .custom: return T("기타", "Other")
        }
    }
    var exts: [String] {
        switch self {
        case .photo: return ["jpg", "jpeg", "png", "heic", "heif", "webp", "gif", "tif", "tiff", "bmp", "avif", "dng", "cr2", "cr3", "nef", "arw", "raf", "orf"]
        case .video: return ["mp4", "mov", "m4v", "avi", "mkv", "wmv", "webm", "mpg", "mpeg", "3gp", "flv"]
        case .document: return ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "hwp", "hwpx", "txt", "md", "rtf", "csv", "pages", "numbers", "key"]
        case .audio: return ["mp3", "m4a", "wav", "flac", "aac", "ogg", "aiff"]
        case .archive: return ["zip", "7z", "rar", "tar", "gz", "tgz", "dmg", "pkg", "iso"]
        case .custom: return []
        }
    }
    var isMedia: Bool { self == .photo || self == .video }
}

enum Criterion: String, Codable, CaseIterable, Identifiable {
    case person, kind, resolution, size, date
    var id: String { rawValue }
    var title: String {
        switch self {
        case .person: return T("인물", "People")
        case .kind: return T("종류", "Type")
        case .resolution: return T("해상도", "Resolution")
        case .size: return T("용량", "Size")
        case .date: return T("날짜", "Date")
        }
    }
}

struct Settings: Codable, Equatable {
    var dest = ""
    var includeSub = true
    var kinds: Set<Kind> = [.photo, .video]
    var offExts: Set<String> = []
    var customExts = ""
    var order: [Criterion] = Criterion.allCases
    var use: Set<Criterion> = [.kind, .resolution]
    var splitByExt = false
    var sizeMB = 1.5
    var monthly = true
    var move = false
    var rename = false
    var skipDuplicates = true
    var onlyNew = true

    /// 예전 버전에서 저장한 설정에 새로 생긴 분류 기준을 더한다.
    var upToDate: Settings { var s = self; s.order = Criterion.allCases.filter { !order.contains($0) } + order; return s }

    func kind(ofExt ext: String) -> Kind? {
        for k in Kind.allCases where k != .custom && kinds.contains(k) && k.exts.contains(ext) && !offExts.contains(ext) { return k }
        let custom = customExts.lowercased().split(whereSeparator: { ", .;".contains($0) }).map(String.init)
        return kinds.contains(.custom) && custom.contains(ext) ? .custom : nil
    }

    func folder(for f: FileItem) -> String {
        var parts: [String] = []
        for c in order where use.contains(c) {
            switch c {
            case .person: if let p = f.person { parts.append(p) }
            case .kind: parts.append(f.kind.title)
            case .resolution: if f.kind.isMedia { parts.append(f.resolutionName) }
            case .size:
                let t = sizeMB.formatted(.number.precision(.fractionLength(0...2)).grouping(.never).locale(Locale(identifier: "en_US")))
                parts.append(Double(f.size) >= sizeMB * 1_000_000 ? T("\(t)MB 이상", "\(t)MB and up") : T("\(t)MB 미만", "Under \(t)MB"))
            case .date: parts.append(Stamp.string(f.date, monthly ? "yyyy-MM" : "yyyy"))
            }
        }
        if splitByExt { parts.append(f.url.pathExtension.uppercased()) }
        return parts.joined(separator: "/")
    }
}

enum Stamp {
    private static let lock = NSLock()
    private static var cache: [String: DateFormatter] = [:]
    private static func formatter(_ f: String) -> DateFormatter {
        if let d = cache[f] { return d }
        let d = DateFormatter(); d.locale = Locale(identifier: "en_US_POSIX"); d.calendar = Calendar(identifier: .gregorian); d.dateFormat = f
        cache[f] = d
        return d
    }
    static func string(_ d: Date, _ f: String) -> String { lock.withLock { formatter(f).string(from: d) } }
    static func date(_ s: String, _ f: String) -> Date? { lock.withLock { formatter(f).date(from: s) } }
}

// MARK: - 진행 상황과 취소

final class Job {
    private let lock = NSLock()
    private var stopped = false
    private var last = Date.distantPast
    private let report: (String, Double?) -> Void
    init(report: @escaping (String, Double?) -> Void = { _, _ in }) { self.report = report }
    var cancelled: Bool { lock.withLock { stopped } }
    func cancel() { lock.withLock { stopped = true } }
    func progress(_ text: String, _ done: Int = 0, of total: Int = 0) {
        let show = lock.withLock { () -> Bool in
            guard -last.timeIntervalSinceNow > 0.1 else { return false }
            last = Date(); return true
        }
        if show { report(text, total > 0 ? Double(done) / Double(total) : nil) }
    }
}

struct Failure: LocalizedError { let text: String; init(_ t: String) { text = t }; var errorDescription: String? { text } }

// MARK: - 파일 찾기

struct FileItem: Identifiable, Hashable {
    var url: URL
    var size: Int64
    var modified: Date
    var kind: Kind
    var width = 0, height = 0
    var shot: Date?
    var person: String?
    var id: String { url.path }
    var date: Date { shot ?? modified }
    var long: Int { max(width, height) }
    var short: Int { min(width, height) }
    var resolutionName: String {
        switch long {
        case 0: return T("해상도 모름", "Unknown resolution")
        case 3840...: return T("4K 이상", "4K and up")
        case 1920...: return "Full HD"
        case 1280...: return "HD"
        default: return T("HD 미만", "Under HD")
        }
    }
    static func == (a: FileItem, b: FileItem) -> Bool { a.url == b.url }
    func hash(into h: inout Hasher) { h.combine(url) }
}

struct Scan { var items: [FileItem] = []; var cloudOnly: [URL] = []; var errors: [String] = [] }

func realPath(_ p: String) -> String {
    guard let r = realpath(p, nil) else { return URL(fileURLWithPath: p).standardizedFileURL.path }
    defer { free(r) }
    return String(cString: r)
}
func isInside(_ child: String, _ parent: String) -> Bool { child.hasPrefix(parent.hasSuffix("/") ? parent : parent + "/") }

func scan(_ sources: [String], includeSub: Bool, excluding dest: String?, job: Job, kindOf: (String) -> Kind?) -> Scan {
    var out = Scan(), seen = Set<String>()
    var opts: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
    if !includeSub { opts.insert(.skipsSubdirectoryDescendants) }
    for source in sources {
        let root = realPath(source)
        let skip = dest.flatMap { isInside($0, root) ? $0 : nil } // 정리된 결과를 다시 정리하지 않는다
        guard let en = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: [.isRegularFileKey], options: opts,
            errorHandler: { u, e in out.errors.append("\(u.path): \(e.localizedDescription)"); return true }) else { continue }
        for case let u as URL in en {
            if job.cancelled { return out }
            if u.path == skip { en.skipDescendants(); continue }
            guard let kind = kindOf(u.pathExtension.lowercased()) else { continue }
            var st = stat()
            guard lstat(u.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, seen.insert(u.path).inserted else { continue }
            if st.st_flags & 0x4000_0000 != 0 { out.cloudOnly.append(u); continue } // 읽으면 iCloud 에서 내려받게 되는 파일
            let m = Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9)
            out.items.append(FileItem(url: u, size: Int64(st.st_size), modified: m, kind: kind))
            job.progress(T("파일 찾는 중… \(out.items.count)개", "Finding files… \(out.items.count)"))
        }
    }
    return out
}

/// 사진과 동영상의 해상도, 사진의 촬영 날짜를 읽는다.
func readDetails(_ items: inout [FileItem], job: Job) {
    let total = items.count, lock = NSLock()
    var done = 0
    items.withUnsafeMutableBufferPointer { buf in
        let p = buf.baseAddress
        DispatchQueue.concurrentPerform(iterations: total) { i in
            guard !job.cancelled, let p else { return }
            autoreleasepool {
                if p[i].kind == .photo, let s = CGImageSourceCreateWithURL(p[i].url as CFURL, nil),
                   let d = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any] {
                    p[i].width = d[kCGImagePropertyPixelWidth] as? Int ?? 0
                    p[i].height = d[kCGImagePropertyPixelHeight] as? Int ?? 0
                    if let t = (d[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] as? String {
                        p[i].shot = Stamp.date(t, "yyyy:MM:dd HH:mm:ss")
                    }
                } else if p[i].kind == .video, let t = AVURLAsset(url: p[i].url).tracks(withMediaType: .video).first {
                    p[i].width = Int(abs(t.naturalSize.width)); p[i].height = Int(abs(t.naturalSize.height))
                }
            }
            let n = lock.withLock { done += 1; return done }
            job.progress(T("사진·동영상 정보 읽는 중… \(n)/\(total)", "Reading photo and video info… \(n)/\(total)"), n, of: total)
        }
    }
}

// MARK: - 똑같은 파일 찾기

func digest(_ url: URL, limit: Int? = nil) -> String? {
    guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? h.close() }
    var sha = SHA256(), left = limit ?? Int.max, ok = true
    while left > 0 {
        let more = autoreleasepool { () -> Bool in
            do {
                guard let d = try h.read(upToCount: min(left, 1 << 20)), !d.isEmpty else { return false }
                sha.update(data: d); left -= d.count
                return true
            } catch { ok = false; return false }
        }
        if !more { break }
    }
    return ok ? sha.finalize().map { String(format: "%02x", $0) }.joined() : nil
}

/// 내용이 완전히 같은 파일끼리 묶는다. 크기 → 앞부분 → 전체 순서로 비교해 필요한 만큼만 읽는다.
func identicalGroups(_ files: [(url: URL, size: Int64)], job: Job) -> [[Int]] {
    let bySize = Dictionary(grouping: files.indices.filter { files[$0].size > 0 }, by: { files[$0].size }).values.filter { $0.count > 1 }
    var out: [[Int]] = [], done = 0
    let total = bySize.reduce(0) { $0 + $1.count }
    for g in bySize {
        if job.cancelled { return [] }
        done += g.count
        job.progress(T("똑같은 파일 찾는 중… \(done)/\(total)", "Looking for identical files… \(done)/\(total)"), done, of: total)
        for q in Dictionary(grouping: g, by: { digest(files[$0].url, limit: 65536) ?? "?\($0)" }).values where q.count > 1 {
            if files[q[0]].size <= 65536 { out.append(q); continue }
            out += Dictionary(grouping: q, by: { job.cancelled ? "?\($0)" : digest(files[$0].url) ?? "?\($0)" }).values.filter { $0.count > 1 }
        }
    }
    return out
}

// MARK: - 저장소 (기록, 이미 정리한 파일 목록)

enum Store {
    static var root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FileTidy")
    static var journals: URL { root.appendingPathComponent("journal") }

    struct Seen: Codable, Equatable { var size: Int64; var modified: Double }
    private static func url(_ name: String, _ dest: String) -> URL {
        let id = SHA256.hash(data: Data(dest.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent("\(name)-\(id).json")
    }
    private static func ledgerURL(_ dest: String) -> URL { url("seen", dest) }
    static func people(_ dest: String) -> [Person] {
        (try? Data(contentsOf: url("people", dest))).flatMap { try? JSONDecoder().decode([Person].self, from: $0) } ?? []
    }
    static func save(_ p: [Person], _ dest: String) {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? JSONEncoder().encode(p).write(to: url("people", dest), options: .atomic)
    }
    static func ledger(_ dest: String) -> [String: Seen] {
        guard let d = try? Data(contentsOf: ledgerURL(dest)) else { return [:] }
        return (try? JSONDecoder().decode([String: Seen].self, from: d)) ?? [:]
    }
    static func save(_ l: [String: Seen], _ dest: String) {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? JSONEncoder().encode(l).write(to: ledgerURL(dest), options: .atomic)
    }
}

struct Step: Codable {
    enum Action: String, Codable { case copy, move, trash }
    var action: Action
    var from: String
    var to: String
    var size: Int64
    var modified: Double
    var dest: String? // 정리 작업이면 저장 폴더
}

/// 한 일을 한 줄씩 바로 기록한다.
final class Journal {
    let url: URL
    private let handle: FileHandle
    init() throws {
        try FileManager.default.createDirectory(at: Store.journals, withIntermediateDirectories: true)
        url = Store.journals.appendingPathComponent(Stamp.string(Date(), "yyyyMMdd-HHmmss-SSS") + ".jsonl")
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw Failure(T("작업 기록 파일을 만들 수 없습니다.", "Couldn't create the undo log.")) }
        handle = try FileHandle(forWritingTo: url)
    }
    func add(_ s: Step) throws { try handle.write(contentsOf: JSONEncoder().encode(s) + Data([10])) }
    func close() {
        try? handle.close()
        if (try? Data(contentsOf: url))?.isEmpty == true { try? FileManager.default.removeItem(at: url) }
    }

    static var latest: URL? {
        (try? FileManager.default.contentsOfDirectory(at: Store.journals, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "jsonl" }.max { $0.lastPathComponent < $1.lastPathComponent }
    }
    static func read(_ u: URL) -> [Step] {
        ((try? Data(contentsOf: u)) ?? Data()).split(separator: 10).compactMap { try? JSONDecoder().decode(Step.self, from: $0) }
    }
}

// MARK: - 계획 (미리보기)

struct Entry { var item: FileItem; var folder: String; var name: String }
struct FolderSum: Identifiable, Hashable { var folder: String; var count: Int; var bytes: Int64; var id: String { folder } }

struct Plan {
    var entries: [Entry] = []
    var duplicates: [(file: URL, same: URL)] = []
    var already = 0
    var noFace = 0
    var people: [Person] = []
    var cloudOnly: [URL] = []
    var errors: [String] = []
    var need: Int64 = 0
    var free: Int64 = 0
    var bytes: Int64 { entries.reduce(0) { $0 + $1.item.size } }
    var folders: [FolderSum] { summarize(entries) }
    /// 파일이 한두 개뿐인 폴더가 너무 많으면 분류 기준이 지나친 것이다.
    var tooFine: Bool { let f = folders, tiny = f.filter { $0.count <= 2 }.count; return tiny >= 20 && tiny * 2 > f.count }
}

func summarize(_ entries: [Entry]) -> [FolderSum] {
    Dictionary(grouping: entries, by: \.folder)
        .map { FolderSum(folder: $0.key, count: $0.value.count, bytes: $0.value.reduce(0) { $0 + $1.item.size }) }
        .sorted { $0.folder.localizedStandardCompare($1.folder) == .orderedAscending }
}

func existingAncestor(_ path: String) -> String {
    var u = URL(fileURLWithPath: path)
    while !FileManager.default.fileExists(atPath: u.path), u.path != "/" { u.deleteLastPathComponent() }
    return u.path
}
func device(_ path: String) -> dev_t { var s = stat(); return stat(path, &s) == 0 ? s.st_dev : -1 }
func nameKey(_ s: String) -> String { s.precomposedStringWithCanonicalMapping.lowercased() }

func makePlan(sources: [String], _ s: Settings, job: Job) throws -> Plan {
    guard !sources.isEmpty else { throw Failure(T("정리할 폴더를 선택하세요.", "Choose a folder to organize.")) }
    guard !s.dest.isEmpty else { throw Failure(T("저장할 폴더를 선택하세요.", "Choose a folder to save to.")) }
    guard !s.kinds.isEmpty else { throw Failure(T("정리할 파일 종류를 하나 이상 선택하세요.", "Choose at least one file type.")) }
    let dest = realPath(s.dest)
    for src in sources {
        guard FileManager.default.fileExists(atPath: src) else { throw Failure(T("폴더를 찾을 수 없습니다: \(src)", "Couldn't find the folder: \(src)")) }
        if realPath(src) == dest { throw Failure(T("저장할 폴더는 정리할 폴더와 달라야 합니다. 안에 새 폴더를 만들어 선택해도 됩니다.", "The folder to save to must be different from the folder you're organizing. A new folder inside it works too.")) }
    }
    var found = scan(sources, includeSub: s.includeSub, excluding: dest, job: job, kindOf: s.kind)
    var plan = Plan(cloudOnly: found.cloudOnly, errors: found.errors)

    let destContents = (try? FileManager.default.contentsOfDirectory(atPath: dest))?.filter { !$0.hasPrefix(".") } ?? []
    let continuing = s.onlyNew && !destContents.isEmpty
    if continuing {
        let seen = Store.ledger(dest), before = found.items.count
        found.items.removeAll { seen[$0.url.path] == Store.Seen(size: $0.size, modified: $0.modified.timeIntervalSince1970) }
        plan.already = before - found.items.count
    }

    if s.skipDuplicates {
        // 새 파일끼리, 그리고 이어서 정리하는 경우 이미 저장된 파일과도 비교한다.
        var files = found.items.map { (url: $0.url, size: $0.size) }
        let own = files.count
        if continuing {
            let sizes = Set(files.map(\.size))
            files += scan([dest], includeSub: true, excluding: nil, job: job, kindOf: s.kind).items
                .filter { sizes.contains($0.size) }.map { (url: $0.url, size: $0.size) }
        }
        var drop = Set<Int>()
        for g in identicalGroups(files, job: job) {
            let keep = g.first { $0 >= own } ?? g.max { found.items[$0].modified < found.items[$1].modified }!
            for i in g where i != keep && i < own && files[i].url.path != files[keep].url.path {
                drop.insert(i); plan.duplicates.append((files[i].url, files[keep].url))
            }
        }
        found.items = found.items.enumerated().filter { !drop.contains($0.offset) }.map(\.element)
    }
    if s.rename || s.use.contains(.resolution) || s.use.contains(.date) { readDetails(&found.items, job: job) }
    if s.use.contains(.person) {
        // 예전에 만든 인물 폴더와 번호가 겹쳐 다른 사람이 섞이지 않게 한다
        let dirs = FileManager.default.enumerator(atPath: dest)?.lazy.compactMap { ($0 as? String).map { ($0 as NSString).lastPathComponent.precomposedStringWithCanonicalMapping } }.filter { $0.hasPrefix("인물 ") || $0.hasPrefix("Person ") }
        let all = found.items.count
        plan.people = try Faces.name(&found.items, known: Store.people(dest), taken: Set(dirs.map(Array.init) ?? []), job: job)
        found.items.removeAll { $0.person == nil }
        plan.noFace = all - found.items.count
    }
    if job.cancelled { throw CancellationError() }
    plan.entries = place(found.items, s, dest)

    let near = existingAncestor(dest), dev = device(near)
    let v = try? URL(fileURLWithPath: near).resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeSupportsFileCloningKey])
    plan.free = Int64(v?.volumeAvailableCapacity ?? 0)
    let cheap = s.move || v?.volumeSupportsFileCloning == true
    plan.need = plan.entries.reduce(0) { $0 + (cheap && device($1.item.url.path) == dev ? 0 : $1.item.size) }
    return plan
}

/// 파일마다 들어갈 폴더와, 겹치지 않는 이름을 정한다.
func place(_ items: [FileItem], _ s: Settings, _ dest: String) -> [Entry] {
    var used: [String: Set<String>] = [:], out: [Entry] = []
    for f in items.sorted(by: { $0.url.path < $1.url.path }) {
        let folder = s.folder(for: f), ext = f.url.pathExtension
        if used[folder] == nil {
            used[folder] = Set(((try? FileManager.default.contentsOfDirectory(atPath: dest + "/" + folder)) ?? []).map(nameKey))
        }
        var base = f.url.deletingPathExtension().lastPathComponent
        if s.rename {
            base = Stamp.string(f.date, "yyyyMMdd_HHmmss")
            if f.long > 0 { base += "_\(f.width)x\(f.height)" }
            base += String(format: "_%.2fMB", Double(f.size) / 1_000_000)
        }
        var name = base + "." + ext, n = 2
        while !used[folder]!.insert(nameKey(name)).inserted { name = "\(base)_\(n).\(ext)"; n += 1 }
        out.append(Entry(item: f, folder: folder, name: name))
    }
    return out
}

extension Plan {
    /// 인물 이름을 바꾼다. 이미 있는 이름으로 바꾸면 두 인물이 합쳐진다.
    mutating func rename(person old: String, to new: String, _ s: Settings) {
        let name = new.trimmingCharacters(in: .whitespaces).precomposedStringWithCanonicalMapping.map { "/:".contains($0) ? "_" : String($0) }.joined()
        guard !name.isEmpty, !name.hasPrefix("."), name != old else { return }
        for i in people.indices where people[i].name == old { people[i].name = name }
        entries = place(entries.map { var f = $0.item; if f.person == old { f.person = name }; return f }, s, realPath(s.dest))
    }
}

// MARK: - 실행

struct Outcome {
    var done: [Entry] = []
    var bytes: Int64 { done.reduce(0) { $0 + $1.item.size } }
    var failed: [(path: String, reason: String)] = []
    var cancelled = false
    var folders: [FolderSum] { summarize(done) }
}

func fileStamp(_ path: String) -> (size: Int64, modified: Double)? {
    var st = stat()
    guard lstat(path, &st) == 0 else { return nil }
    return (Int64(st.st_size), Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9)
}

func execute(_ plan: Plan, _ s: Settings, job: Job) throws -> Outcome {
    let fm = FileManager.default
    if plan.need > plan.free { throw Failure(T("저장할 드라이브의 공간이 부족합니다.", "Not enough space on the destination drive.")) }
    try fm.createDirectory(atPath: s.dest, withIntermediateDirectories: true)
    let dest = realPath(s.dest), dev = device(dest)
    let journal = try Journal()
    var out = Outcome(), ledger = Store.ledger(dest)
    defer { journal.close(); Store.save(ledger, dest); if !plan.people.isEmpty && !out.done.isEmpty { Store.save(plan.people, dest) } }

    for (i, e) in plan.entries.enumerated() {
        if job.cancelled { out.cancelled = true; break }
        job.progress(s.move ? T("이동 중… \(i + 1)/\(plan.entries.count)", "Moving… \(i + 1)/\(plan.entries.count)") : T("복사 중… \(i + 1)/\(plan.entries.count)", "Copying… \(i + 1)/\(plan.entries.count)"), i, of: plan.entries.count)
        let src = e.item.url, dir = URL(fileURLWithPath: dest).appendingPathComponent(e.folder), dst = dir.appendingPathComponent(e.name)
        do {
            guard let now = fileStamp(src.path), now.size == e.item.size else { throw Failure(T("미리보기 이후에 파일이 바뀌었거나 없어졌습니다.", "The file changed or disappeared after the preview.")) }
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            if s.move && device(src.path) == dev {
                try fm.moveItem(at: src, to: dst) // 같은 이름이 있으면 덮어쓰지 않고 실패한다
            } else {
                // 중간에 멈춰도 불완전한 파일이 남지 않도록, 임시 이름으로 복사한 뒤 이름을 바꾼다.
                let part = dir.appendingPathComponent(".filetidy-\(UUID().uuidString)")
                do {
                    try fm.copyItem(at: src, to: part)
                    guard fileStamp(part.path)?.size == e.item.size else { throw Failure(T("복사된 파일의 크기가 다릅니다.", "The copy is a different size.")) }
                    if s.move, !fm.contentsEqual(atPath: src.path, andPath: part.path) { throw Failure(T("복사된 내용이 원본과 다릅니다.", "The copy doesn't match the original.")) }
                    try fm.moveItem(at: part, to: dst)
                } catch { try? fm.removeItem(at: part); throw error }
            }
            let z = fileStamp(dst.path) ?? now
            do {
                try journal.add(Step(action: s.move ? .move : .copy, from: src.path, to: dst.path, size: z.size, modified: z.modified, dest: dest))
            } catch { out.failed.append((src.path, T("정리했지만 기록하지 못해 되돌릴 수 없습니다.", "Sorted, but couldn't be logged, so it can't be undone."))); out.done.append(e); out.cancelled = true; break }
            if s.move && fm.fileExists(atPath: src.path) { try fm.removeItem(at: src) } // 다른 드라이브로 이동, 위에서 내용 확인함
            ledger[src.path] = Store.Seen(size: e.item.size, modified: e.item.modified.timeIntervalSince1970)
            out.done.append(e)
        } catch { out.failed.append((src.path, error.localizedDescription)) }
    }
    return out
}

/// 휴지통으로 옮긴다. 휴지통을 쓸 수 없는 드라이브면 지우지 않고 실패로 남긴다.
func moveToTrash(_ files: [FileItem], job: Job) throws -> Outcome {
    let journal = try Journal()
    defer { journal.close() }
    var out = Outcome()
    for (i, f) in files.enumerated() {
        if job.cancelled { out.cancelled = true; break }
        job.progress(T("휴지통으로 옮기는 중… \(i + 1)/\(files.count)", "Moving to Trash… \(i + 1)/\(files.count)"), i, of: files.count)
        do {
            guard let now = fileStamp(f.url.path), now.size == f.size else { throw Failure(T("확인한 이후에 파일이 바뀌었거나 없어졌습니다.", "The file changed or disappeared after you checked it.")) }
            var where_: NSURL?
            try FileManager.default.trashItem(at: f.url, resultingItemURL: &where_)
            out.done.append(Entry(item: f, folder: T("휴지통", "Trash"), name: f.url.lastPathComponent))
            try journal.add(Step(action: .trash, from: f.url.path, to: where_?.path ?? "", size: now.size, modified: now.modified))
        } catch { out.failed.append((f.url.path, error.localizedDescription)) }
    }
    return out
}

// MARK: - 되돌리기

func undoLast(job: Job) throws -> (restored: Int, failed: [(path: String, reason: String)]) {
    guard let url = Journal.latest else { throw Failure(T("되돌릴 작업이 없습니다.", "Nothing to undo.")) }
    let fm = FileManager.default, steps = Journal.read(url)
    var left: [Step] = [], failed: [(String, String)] = [], restored = 0, forget: [String: Set<String>] = [:], dirs = Set<String>()
    for (i, s) in steps.reversed().enumerated() {
        if job.cancelled { left.append(s); continue }
        job.progress(T("되돌리는 중… \(i + 1)/\(steps.count)", "Undoing… \(i + 1)/\(steps.count)"), i, of: steps.count)
        do {
            guard let now = fileStamp(s.to) else { throw Failure(T("옮겨진 파일을 찾을 수 없습니다.", "Couldn't find the moved file.")) }
            switch s.action {
            case .copy:
                guard now.size == s.size, abs(now.modified - s.modified) < 2 else { throw Failure(T("정리한 뒤에 수정된 파일이라 그대로 뒀습니다.", "Left alone because it was edited after sorting.")) }
                try fm.trashItem(at: URL(fileURLWithPath: s.to), resultingItemURL: nil)
            case .move, .trash:
                if fm.fileExists(atPath: s.from) { throw Failure(T("원래 자리에 같은 이름의 파일이 있습니다.", "A file with the same name is already in the original spot.")) }
                try fm.createDirectory(atPath: (s.from as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                try fm.moveItem(atPath: s.to, toPath: s.from)
            }
            restored += 1
            if let d = s.dest {
                forget[d, default: []].insert(s.from)
                var dir = (s.to as NSString).deletingLastPathComponent
                while isInside(dir, d) { dirs.insert(dir); dir = (dir as NSString).deletingLastPathComponent }
            }
        } catch { left.append(s); failed.append((s.to, error.localizedDescription)) }
    }
    for d in dirs.sorted(by: { $0.count > $1.count }) { rmdir(d) } // 비어 있는 폴더만 지워진다
    for (d, paths) in forget { var l = Store.ledger(d); paths.forEach { l[$0] = nil }; Store.save(l, d) }
    if left.isEmpty { try fm.removeItem(at: url) } else {
        var data = Data()
        for s in left.reversed() { data += try JSONEncoder().encode(s) + Data([10]) }
        try data.write(to: url, options: .atomic)
    }
    return (restored, failed)
}

func csv(_ o: Outcome, dest: String) -> String {
    func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
    var rows = [T("결과,원본,정리된 위치,크기(바이트),사유", "Result,Original,New location,Size (bytes),Reason")]
    rows += o.done.map { [T("완료", "Done"), q($0.item.url.path), q(dest + "/" + $0.folder + "/" + $0.name), String($0.item.size), ""].joined(separator: ",") }
    rows += o.failed.map { [T("실패", "Failed"), q($0.path), "", "", q($0.reason)].joined(separator: ",") }
    return "\u{FEFF}" + rows.joined(separator: "\n") + "\n"
}

// MARK: - 비슷한 사진

struct Look { var bits: [UInt64]; var gray: [UInt8]; var ratio: Double }

func look(_ url: URL) -> Look? {
    let o = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 96] as CFDictionary
    guard let s = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateThumbnailAtIndex(s, 0, o) else { return nil }
    func gray(_ n: Int) -> [UInt8]? {
        var px = [UInt8](repeating: 255, count: n * n)
        let ok = px.withUnsafeMutableBytes { b -> Bool in
            guard let c = CGContext(data: b.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
            c.setFillColor(gray: 1, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: n, height: n))
            c.interpolationQuality = .high
            c.draw(img, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        return ok ? px : nil
    }
    guard let a = gray(17), let g = gray(32) else { return nil }
    let mean = g.reduce(0.0) { $0 + Double($1) } / 1024
    let dev = (g.reduce(0.0) { $0 + pow(Double($1) - mean, 2) } / 1024).squareRoot()
    if dev < 4 { return nil } // 거의 단색인 사진은 서로 구분할 수 없다
    var bits = [UInt64](repeating: 0, count: 8)
    for y in 0..<16 { for x in 0..<16 {
        let i = y * 16 + x
        if a[y * 17 + x] > a[y * 17 + x + 1] { bits[i / 64] |= 1 << UInt64(i % 64) }
        if a[y * 17 + x] > a[(y + 1) * 17 + x] { bits[4 + i / 64] |= 1 << UInt64(i % 64) }
    } }
    return Look(bits: bits, gray: g, ratio: Double(img.width) / Double(img.height))
}

/// 각 묶음의 첫 번째가 남길 사진(해상도가 가장 높고, 같으면 용량이 큰 것)이다.
func similarGroups(_ input: [FileItem], loose: Bool, job: Job) -> [[FileItem]] {
    let items = input.sorted { ($0.width * $0.height, $0.size, $1.url.path) > ($1.width * $1.height, $1.size, $0.url.path) }
    let n = items.count, lock = NSLock()
    var looks = [Look?](repeating: nil, count: n), done = 0
    looks.withUnsafeMutableBufferPointer { buf in
        let p = buf.baseAddress
        DispatchQueue.concurrentPerform(iterations: n) { i in
            guard !job.cancelled, let p else { return }
            autoreleasepool { p[i] = look(items[i].url) }
            let c = lock.withLock { done += 1; return done }
            job.progress(T("사진 비교 준비 중… \(c)/\(n)", "Preparing to compare photos… \(c)/\(n)"), c, of: n)
        }
    }
    let idx = (0..<n).filter { looks[$0] != nil }, m = idx.count
    let flat = idx.flatMap { looks[$0]!.bits }, ratio = idx.map { looks[$0]!.ratio }
    let maxBits = loose ? 100 : 44, maxDiff = loose ? 16.0 : 6.0
    var taken = [Bool](repeating: false, count: m), out: [[FileItem]] = []
    flat.withUnsafeBufferPointer { f in
        for i in 0..<m where !taken[i] {
            if job.cancelled { return }
            job.progress(T("비슷한 사진 찾는 중… \(i)/\(m)", "Finding similar photos… \(i)/\(m)"), i, of: m)
            var group = [i]
            for j in (i + 1)..<max(m, i + 1) where !taken[j] {
                var d = 0
                for k in 0..<8 { d += (f[i * 8 + k] ^ f[j * 8 + k]).nonzeroBitCount; if d > maxBits { break } }
                if d > maxBits || abs(ratio[i] / ratio[j] - 1) > 0.05 { continue }
                let a = looks[idx[i]]!.gray, b = looks[idx[j]]!.gray
                var sum = 0
                for k in 0..<1024 { sum += abs(Int(a[k]) - Int(b[k])) }
                if Double(sum) / 1024 <= maxDiff { group.append(j); taken[j] = true }
            }
            if group.count > 1 { out.append(group.map { items[idx[$0]] }) }
        }
    }
    return job.cancelled ? [] : out
}

/// 버릴 사진 중에서, 같은 묶음에 남을 사진이 지금도 실제로 있는 것만 고른다.
func safeToTrash(_ files: [FileItem], in groups: [[FileItem]]) -> [FileItem] {
    let ids = Set(files.map(\.id))
    return groups.flatMap { g -> [FileItem] in
        let keeps = g.contains { !ids.contains($0.id) && fileStamp($0.url.path)?.size == $0.size }
        return keeps ? g.filter { ids.contains($0.id) } : []
    }
}

/// 폴더를 뺐을 때 결과에 남길 파일. 겹치는 다른 폴더에 아직 들어 있으면 남긴다.
func inside(_ folders: [String]) -> (FileItem) -> Bool {
    let roots = folders.map(realPath)
    return { f in roots.contains { isInside(f.url.path, $0) } }
}

/// keep 인 사진만 남기고 한 장뿐인 묶음은 없앤다. 남길 사진이 빠진 묶음은 가장 큰 사진을 새로 남긴다.
func narrow(_ groups: [[FileItem]], picked: Set<String>, keep: (FileItem) -> Bool) -> (groups: [[FileItem]], picked: Set<String>) {
    let left = groups.map { $0.filter(keep) }.filter { $0.count > 1 }
    var p = picked.intersection(left.joined().map(\.id))
    for g in left where g.allSatisfy({ p.contains($0.id) }) { p.remove(g[0].id) }
    return (left, p)
}

/// 가로·세로 방향과 상관없이 두 변이 모두 기준 이하인 사진. 해상도를 못 읽은 사진은 고르지 않는다.
func isSmall(_ f: FileItem, _ long: Int, _ short: Int) -> Bool { f.long > 0 && f.long <= long && f.short <= short }
