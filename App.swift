import QuickLook
import SwiftUI
import UniformTypeIdentifiers

func loadPhotos(_ job: Job, _ src: [String]) throws -> [FileItem] {
    guard !src.isEmpty else { throw Failure("살펴볼 폴더를 먼저 추가하세요.") }
    var f = scan(src, includeSub: true, excluding: nil, job: job) { Kind.photo.exts.contains($0) ? .photo : nil }.items
    readDetails(&f, job: job)
    if job.cancelled { throw CancellationError() }
    return f
}

// MARK: - 상태

enum Tool: String, CaseIterable, Identifiable {
    case organize, similar, small
    var id: String { rawValue }
    var title: String { ["organize": "파일 정리", "similar": "비슷한 사진", "small": "작은 사진"][rawValue]! }
    var icon: String { ["organize": "folder", "similar": "photo.on.rectangle", "small": "arrow.down.right.and.arrow.up.left"][rawValue]! }
}

func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

@MainActor final class Model: ObservableObject {
    @Published var sources: [String] {
        didSet {
            guard sources != oldValue else { return }
            defaults.set(sources, forKey: "sources")
            // 폴더를 빼기만 했으면 남은 폴더의 사진은 그대로 보여준다.
            if !sources.isEmpty, Set(sources).isSubset(of: oldValue) { plan = nil; outcome = nil; keepPhotos(inside(sources)) } else { clearResults() }
        }
    }
    @Published var settings: Settings { didSet { if settings != oldValue { store(settings, "settings"); plan = nil } } }
    @Published var saved: [String: Settings] { didSet { store(saved, "saved") } }
    @Published var tool: Tool? = .organize
    @Published var status: String?
    @Published var fraction: Double?
    @Published var message: String?
    @Published var plan: Plan?
    @Published var outcome: Outcome?
    @Published var photos: [FileItem]?
    @Published var groups: [[FileItem]]?
    @Published var picked = Set<String>()   // 비슷한 사진: 휴지통으로 보낼 것
    @Published var spared = Set<String>()   // 작은 사진: 남길 것
    @Published var canUndo = Journal.latest != nil
    private let defaults: UserDefaults
    private var job: Job?
    var busy: Bool { status != nil }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func load<T: Decodable>(_ k: String) -> T? { defaults.data(forKey: k).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
        sources = (defaults.stringArray(forKey: "sources") ?? []).filter { FileManager.default.fileExists(atPath: $0) }
        settings = (load("settings") ?? Settings()).upToDate
        saved = (load("saved") ?? [:]).mapValues { (s: Settings) in s.upToDate }
    }
    private func store<T: Encodable>(_ v: T, _ k: String) { defaults.set(try? JSONEncoder().encode(v), forKey: k) }
    private func clearResults() { plan = nil; outcome = nil; photos = nil; groups = nil; picked = []; spared = [] }
    private func keepPhotos(_ keep: (FileItem) -> Bool) {
        photos = photos?.filter(keep)
        if let g = groups { (groups, picked) = narrow(g, picked: picked, keep: keep) }
    }

    func addFolders(_ urls: [URL]) {
        for u in urls where (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true && !sources.contains(u.path) { sources.append(u.path) }
    }
    func chooseFolders() {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = true; p.prompt = "추가"
        if p.runModal() == .OK { addFolders(p.urls) }
    }
    func chooseDest() {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true; p.prompt = "선택"
        if p.runModal() == .OK, let u = p.url { settings.dest = u.path }
    }

    /// 오래 걸리는 일은 뒤에서 하고, 결과만 화면에 반영한다.
    func run<T>(_ title: String, _ work: @escaping @Sendable (Job) throws -> T, then: @escaping (T) -> Void) {
        guard !busy else { return }
        status = title; fraction = nil
        var mine: Job!
        mine = Job { [weak self] t, f in DispatchQueue.main.async { if let self, self.job === mine { self.status = t; self.fraction = f } } }
        let job = mine!
        self.job = job
        let awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: title)
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Result { try work(job) }
            DispatchQueue.main.async {
                ProcessInfo.processInfo.endActivity(awake)
                self.job = nil; self.status = nil; self.canUndo = Journal.latest != nil
                switch r {
                case .success(let v): then(v)
                case .failure(let e): if !(e is CancellationError) { self.message = e.localizedDescription }
                }
            }
        }
    }
    func cancel() { job?.cancel(); status = "멈추는 중…" }

    func preview() {
        let s = settings, src = sources
        outcome = nil
        run("파일 찾는 중…", { try makePlan(sources: src, s, job: $0) }) { self.plan = $0 }
    }
    func start() {
        guard let p = plan else { return }
        let s = settings
        run("준비 중…", { try execute(p, s, job: $0) }) { self.plan = nil; self.outcome = $0 }
    }
    func findPhotos() {
        let src = sources
        run("사진 찾는 중…", { try loadPhotos($0, src) }) { self.photos = $0; self.spared = [] }
    }
    func findSimilar(loose: Bool) {
        let src = sources
        run("사진 찾는 중…", { job -> [[FileItem]] in
            let g = similarGroups(try loadPhotos(job, src), loose: loose, job: job)
            if job.cancelled { throw CancellationError() }
            return g
        }) { g in
            self.groups = g
            self.picked = loose ? [] : Set(g.flatMap { $0.dropFirst().map(\.id) })
        }
    }
    /// 묶음에서 최소 한 장은 남긴다.
    func togglePick(_ f: FileItem, in group: [FileItem]) {
        if picked.contains(f.id) { picked.remove(f.id) }
        else if group.filter({ !picked.contains($0.id) }).count > 1 { picked.insert(f.id) }
        else {
            let clicked = Date()
            DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval) { // 더블클릭해서 여는 중이면 알리지 않는다
                if Peek.shared.opened < clicked { self.message = "묶음마다 사진을 한 장은 남겨야 합니다." }
            }
        }
    }
    var similarToTrash: [FileItem] {
        (groups ?? []).flatMap { g -> [FileItem] in let t = g.filter { picked.contains($0.id) }; return t.count < g.count ? t : [] }
    }
    /// 비슷한 사진이면 groups 를 넘겨, 묶음마다 한 장이 남는지 옮기기 직전에 다시 확인한다.
    func trash(_ files: [FileItem], groups: [[FileItem]]? = nil) {
        run("휴지통으로 옮기는 중…", { job -> (Outcome, Int) in
            let safe = groups.map { safeToTrash(files, in: $0) } ?? files
            return (try moveToTrash(safe, job: job), files.count - safe.count)
        }) { o, skipped in
            let gone = Set(o.done.map(\.item.id))
            self.keepPhotos { !gone.contains($0.id) }
            self.plan = nil
            self.message = "사진 \(o.done.count)장(\(bytes(o.bytes)))을 휴지통으로 옮겼습니다." + (o.failed.isEmpty ? "" : "\n\(o.failed.count)장은 옮기지 못했습니다: \(o.failed[0].reason)")
                + (skipped == 0 ? "" : "\n남길 사진이 없어졌거나 바뀐 묶음의 \(skipped)장은 그대로 뒀습니다.")
        }
    }
    func undo() {
        run("되돌리는 중…", { try undoLast(job: $0) }) { r in
            self.clearResults()
            self.message = "파일 \(r.restored)개를 되돌렸습니다." + (r.failed.isEmpty ? "" : "\n\(r.failed.count)개는 되돌리지 못했습니다: \(r.failed[0].reason)")
        }
    }
    func exportCSV() {
        guard let o = outcome else { return }
        let p = NSSavePanel(); p.allowedContentTypes = [.commaSeparatedText]; p.nameFieldStringValue = "정리 결과.csv"
        if p.runModal() == .OK, let u = p.url {
            do { try csv(o, dest: settings.dest).write(to: u, atomically: true, encoding: .utf8) } catch { message = error.localizedDescription }
        }
    }
}

// MARK: - 전체 화면 구성

struct ContentView: View {
    @ObservedObject var m: Model
    @State private var askUndo = false
    var body: some View {
        NavigationSplitView {
            List(Tool.allCases, selection: $m.tool) { t in Label(t.title, systemImage: t.icon).tag(t) }
                .navigationSplitViewColumnWidth(170)
                .safeAreaInset(edge: .bottom) {
                    Button("마지막 작업 되돌리기", systemImage: "arrow.uturn.backward") { askUndo = true }
                        .disabled(!m.canUndo || m.busy).padding(12)
                }
        } detail: {
            VStack(spacing: 0) {
                FolderBar(m: m)
                Divider()
                Group {
                    switch m.tool ?? .organize {
                    case .organize: OrganizeView(m: m)
                    case .similar: SimilarView(m: m)
                    case .small: SmallView(m: m)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .disabled(m.busy)
                if let s = m.status {
                    Divider()
                    HStack {
                        if let f = m.fraction { ProgressView(value: f).frame(width: 180) } else { ProgressView().controlSize(.small) }
                        Text(s).monospacedDigit()
                        Spacer()
                        Button("멈추기") { m.cancel() }
                    }.padding(12)
                }
            }
        }
        .navigationTitle((m.tool ?? .organize).title)
        .frame(minWidth: 860, minHeight: 640)
        .modifier(PeekPanel())
        .dropDestination(for: URL.self) { urls, _ in guard !m.busy else { return false }; m.addFolders(urls); return true }
        .alert("알림", isPresented: Binding(get: { m.message != nil }, set: { if !$0 { m.message = nil } })) { Button("확인") {} } message: { Text(m.message ?? "") }
        .confirmationDialog("마지막 작업을 되돌릴까요?", isPresented: $askUndo) { Button("되돌리기") { m.undo() } } message: {
            Text("복사한 파일은 휴지통으로 보내고, 옮긴 파일은 원래 자리로 돌려놓습니다.")
        }
    }
}

struct FolderBar: View {
    @ObservedObject var m: Model
    var body: some View {
        HStack {
            Text("대상 폴더").fontWeight(.medium)
            if m.sources.isEmpty { Text("폴더를 창에 끌어다 놓거나 추가하세요").foregroundStyle(.secondary) }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(m.sources, id: \.self) { s in
                        HStack(spacing: 4) {
                            Text((s as NSString).lastPathComponent)
                            Button { m.sources.removeAll { $0 == s } } label: { Image(systemName: "xmark") }
                                .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("폴더 빼기")
                        }
                        .padding(.horizontal, 8).padding(.vertical, 3).background(.quaternary, in: RoundedRectangle(cornerRadius: 6)).help(s)
                    }
                }
            }.fixedSize(horizontal: false, vertical: true)
            Button("폴더 추가…") { m.chooseFolders() }
        }
        .padding(12).disabled(m.busy)
    }
}

// MARK: - 파일 정리

struct OrganizeView: View {
    @ObservedObject var m: Model
    var body: some View {
        if let o = m.outcome { ResultView(m: m, o: o) } else if let p = m.plan { PlanView(m: m, p: p) } else { SetupView(m: m) }
    }
}

struct SetupView: View {
    @ObservedObject var m: Model
    @State private var naming = false
    @State private var name = ""

    private func has(_ k: Kind) -> Binding<Bool> {
        Binding(get: { m.settings.kinds.contains(k) }, set: { if $0 { m.settings.kinds.insert(k) } else { m.settings.kinds.remove(k) } })
    }
    private var media: Binding<Bool> {
        Binding(get: { m.settings.kinds.isSuperset(of: [.photo, .video]) },
                set: { if $0 { m.settings.kinds.formUnion([.photo, .video]) } else { m.settings.kinds.subtract([.photo, .video]) } })
    }
    private func uses(_ c: Criterion) -> Binding<Bool> {
        Binding(get: { m.settings.use.contains(c) }, set: { if $0 { m.settings.use.insert(c) } else { m.settings.use.remove(c) } })
    }
    private var example: String {
        let k = Kind.allCases.first { m.settings.kinds.contains($0) } ?? .photo
        let ext = k.exts.first { !m.settings.offExts.contains($0) } ?? "abc"
        let f = FileItem(url: URL(fileURLWithPath: "/예시.\(ext)"), size: 3_200_000, modified: Date(), kind: k, width: k.isMedia ? 3840 : 0, height: k.isMedia ? 2160 : 0, person: "인물 001")
        let dir = m.settings.folder(for: f).replacingOccurrences(of: "/", with: " / ")
        return (dir.isEmpty ? "" : dir + " / ") + "파일.\(ext)"
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text("추천 설정").fontWeight(.medium)
                        Button("사진·동영상을 해상도별로") { media.wrappedValue = true; m.settings.kinds = [.photo, .video]; m.settings.use = [.kind, .resolution] }
                        Button("사진·동영상을 날짜별로") { m.settings.kinds = [.photo, .video]; m.settings.use = [.kind, .date] }
                        Button("다운로드 폴더를 종류별로") {
                            let d = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
                            m.sources = [d.path]
                            var s = m.settings
                            s.kinds = Set(Kind.allCases).subtracting([.custom]); s.use = [.kind]; s.includeSub = false; s.dest = d.appendingPathComponent("정리됨").path
                            m.settings = s
                        }
                        Spacer()
                        Menu("내 설정") {
                            ForEach(m.saved.keys.sorted(), id: \.self) { k in Button(k) { m.settings = m.saved[k]! } }
                            if !m.saved.isEmpty {
                                Menu("삭제") { ForEach(m.saved.keys.sorted(), id: \.self) { k in Button(k) { m.saved[k] = nil } } }
                                Divider()
                            }
                            Button("지금 설정 저장…") { name = ""; naming = true }
                        }.fixedSize()
                    }
                    HStack {
                        Text("저장할 폴더").fontWeight(.medium)
                        Text(m.settings.dest.isEmpty ? "선택하지 않음" : (m.settings.dest as NSString).abbreviatingWithTildeInPath)
                            .foregroundStyle(m.settings.dest.isEmpty ? .secondary : .primary).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("선택…") { m.chooseDest() }
                    }
                    HStack(alignment: .top, spacing: 16) {
                        GroupBox("파일 종류") {
                            VStack(alignment: .leading, spacing: 8) {
                                Toggle("미디어 전체", isOn: media)
                                ForEach([Kind.photo, .video]) { KindRow(m: m, kind: $0, on: has($0)).padding(.leading, 20) }
                                ForEach([Kind.document, .audio, .archive]) { KindRow(m: m, kind: $0, on: has($0)) }
                                HStack {
                                    Toggle("직접 입력", isOn: has(.custom))
                                    TextField("psd, ai", text: $m.settings.customExts).disabled(!m.settings.kinds.contains(.custom))
                                }
                            }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        GroupBox("분류 기준 (끌어서 순서 변경)") {
                            VStack(alignment: .leading, spacing: 8) {
                                List {
                                    ForEach(m.settings.order) { c in
                                        HStack {
                                            Toggle(c.title, isOn: uses(c))
                                            Spacer()
                                            if c == .person { Text("같은 얼굴끼리, 사진만").font(.callout).foregroundStyle(.secondary) }
                                            if c == .size {
                                                TextField("용량", value: $m.settings.sizeMB, format: .number).frame(width: 50).multilineTextAlignment(.trailing)
                                                Text("MB")
                                            }
                                            if c == .date {
                                                Picker("날짜", selection: $m.settings.monthly) { Text("연-월").tag(true); Text("연도").tag(false) }.labelsHidden().fixedSize()
                                            }
                                            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                                        }.frame(height: 24)
                                    }
                                    .onMove { m.settings.order.move(fromOffsets: $0, toOffset: $1) }
                                }
                                .listStyle(.plain).scrollDisabled(true).scrollContentBackground(.hidden).frame(height: 176)
                                Toggle("확장자별로 한 번 더 나누기", isOn: $m.settings.splitByExt)
                            }.padding(8)
                        }
                    }
                    GroupBox("처리 방식") {
                        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
                            GridRow {
                                Picker("방식", selection: $m.settings.move) { Text("복사 (원본 유지)").tag(false); Text("이동").tag(true) }.pickerStyle(.segmented).labelsHidden().fixedSize()
                                Toggle("하위 폴더 포함", isOn: $m.settings.includeSub)
                            }
                            GridRow {
                                Toggle("똑같은 파일은 하나만 정리", isOn: $m.settings.skipDuplicates)
                                Toggle("새 파일만 정리", isOn: $m.settings.onlyNew).help("이 저장 폴더로 이미 정리한 파일은 건너뜁니다.")
                            }
                            GridRow { Toggle("파일 이름을 날짜_해상도_용량으로 바꾸기", isOn: $m.settings.rename).gridCellColumns(2) }
                        }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.padding(16)
            }
            Divider()
            HStack {
                Text("예: \(example)").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("미리보기") { m.preview() }.keyboardShortcut(.defaultAction).disabled(m.sources.isEmpty || m.settings.dest.isEmpty || m.settings.kinds.isEmpty)
            }.padding(12)
        }
        .alert("설정 저장", isPresented: $naming) {
            TextField("이름", text: $name)
            Button("저장") { if !name.isEmpty { m.saved[name] = m.settings } }
            Button("취소", role: .cancel) {}
        }
    }
}

struct KindRow: View {
    @ObservedObject var m: Model
    let kind: Kind
    @Binding var on: Bool
    @State private var open = false
    var body: some View {
        HStack {
            Toggle(kind.title, isOn: $on)
            Spacer()
            let off = kind.exts.filter { m.settings.offExts.contains($0) }.count
            Button(off == 0 ? kind.exts.prefix(3).joined(separator: ", ").uppercased() + "…" : "\(kind.exts.count - off)/\(kind.exts.count)개 확장자") { open = true }
                .buttonStyle(.link).disabled(!on)
                .popover(isPresented: $open) {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(80), alignment: .leading), count: 3), alignment: .leading) {
                        ForEach(kind.exts, id: \.self) { e in
                            Toggle(e.uppercased(), isOn: Binding(get: { !m.settings.offExts.contains(e) },
                                                                set: { if $0 { m.settings.offExts.remove(e) } else { m.settings.offExts.insert(e) } }))
                        }
                    }.padding(16)
                }
        }
    }
}

/// 폴더 목록과, 고른 폴더에 들어가는 파일들
struct FolderTable: View {
    let rows: [FolderSum]
    let entries: [Entry]
    let url: (Entry) -> URL
    var rename: ((String, String) -> Void)?
    var skip: ((URL) -> Void)?
    @State private var picked: String?
    @State private var naming = false
    @State private var name = ""
    var body: some View {
        let person = entries.first { $0.folder == picked }?.item.person
        let files = entries.filter { $0.folder == picked }.map { (item: $0.item, url: url($0)) }
        let all = files.map(\.url)
        Table(rows, selection: $picked) {
            TableColumn("폴더") { Text($0.folder.isEmpty ? "저장할 폴더" : $0.folder.replacingOccurrences(of: "/", with: " / ")) }
            TableColumn("파일") { Text($0.count.formatted()).monospacedDigit() }.width(80)
            TableColumn("용량") { Text(bytes($0.bytes)).monospacedDigit() }.width(100)
        }
        .onAppear { picked = picked ?? rows.first?.id }
        .onChange(of: rows.map(\.id)) { _, ids in if !ids.contains(picked ?? "") { picked = ids.first } }
        if !files.isEmpty {
            ScrollView(.horizontal) {
                LazyHStack { ForEach(files, id: \.url) { f in FileCell(url: f.url, size: f.item.size, all: all, skip: skip) } }
            }.frame(height: 150)
            HStack {
                Text(peekHint).font(.callout).foregroundStyle(.secondary)
                Spacer()
                if let rename, let person, person != Faces.others {
                    Button("인물 이름 바꾸기…") { name = person; naming = true }
                        .alert("\(person)의 이름", isPresented: $naming) {
                            TextField("이름", text: $name)
                            Button("바꾸기") { rename(person, name); picked = nil }
                            Button("취소", role: .cancel) {}
                        } message: { Text("다른 인물과 같은 이름을 넣으면 한 폴더로 합쳐집니다.") }
                }
            }
        }
    }
}

struct PlanView: View {
    @ObservedObject var m: Model
    let p: Plan
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("파일 \(p.entries.count.formatted())개, \(bytes(p.bytes))를 \(m.settings.move ? "이동" : "복사")합니다").font(.title2)
            VStack(alignment: .leading, spacing: 4) {
                if p.noFace > 0 { Text("얼굴을 알아볼 수 없는 사진과 사진이 아닌 파일 \(p.noFace.formatted())개는 원래 자리에 둡니다.") }
                if p.already > 0 { Text("이미 정리한 파일 \(p.already.formatted())개는 건너뜁니다.") }
                if !p.duplicates.isEmpty { Text("똑같은 파일 \(p.duplicates.count.formatted())개는 정리하지 않고 원래 자리에 둡니다.") }
                if !p.cloudOnly.isEmpty { Text("iCloud에만 있는 파일 \(p.cloudOnly.count.formatted())개는 건너뜁니다.") }
                if !p.errors.isEmpty { Text("읽지 못한 폴더가 \(p.errors.count)개 있습니다: \(p.errors[0])").foregroundStyle(.orange) }
                if p.tooFine { Text("파일이 한두 개뿐인 폴더가 많습니다. 분류 기준을 줄여 보세요.").foregroundStyle(.orange) }
                if p.need > p.free { Text("공간이 부족합니다. \(bytes(p.need))가 필요한데 \(bytes(p.free))만 남아 있습니다.").foregroundStyle(.red) }
            }.foregroundStyle(.secondary)
            FolderTable(rows: p.folders, entries: p.entries, url: { $0.item.url },
                        rename: { old, new in m.plan?.rename(person: old, to: new, m.settings) },
                        skip: { u in m.plan?.entries.removeAll { $0.item.url == u } })
            HStack {
                Button("설정으로 돌아가기") { m.plan = nil }
                Spacer()
                Button(m.settings.move ? "이동 시작" : "복사 시작") { m.start() }.keyboardShortcut(.defaultAction).disabled(p.entries.isEmpty || p.need > p.free)
            }
        }.padding(16)
    }
}

struct ResultView: View {
    @ObservedObject var m: Model
    let o: Outcome
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(o.cancelled ? "중간에 멈췄습니다" : "정리를 마쳤습니다").font(.title2)
            Text("파일 \(o.done.count.formatted())개, \(bytes(o.bytes))를 정리했습니다." + (o.failed.isEmpty ? "" : " \(o.failed.count.formatted())개는 실패했습니다.")).foregroundStyle(.secondary)
            FolderTable(rows: o.folders, entries: o.done) { URL(fileURLWithPath: m.settings.dest).appendingPathComponent($0.folder).appendingPathComponent($0.name) }
            if !o.failed.isEmpty {
                Text("실패한 파일").fontWeight(.medium)
                List(Array(o.failed.enumerated()), id: \.offset) { _, f in
                    VStack(alignment: .leading) { Text((f.path as NSString).abbreviatingWithTildeInPath); Text(f.reason).foregroundStyle(.secondary) }
                }.frame(height: 130)
            }
            HStack {
                Button("Finder에서 보기") { NSWorkspace.shared.open(URL(fileURLWithPath: m.settings.dest)) }
                Button("CSV로 저장…") { m.exportCSV() }
                Spacer()
                Button("완료") { m.outcome = nil }.keyboardShortcut(.defaultAction)
            }
        }.padding(16)
    }
}

// MARK: - 열기와 미리보기

let peekHint = "더블클릭하면 열리고, 세 손가락으로 탭하거나 스페이스바를 누르면 미리보기가 나옵니다."

/// 사진 위에서 더블클릭, 세 손가락 탭, 스페이스바를 쓰면 그 사진을 열거나 미리본다.
@MainActor final class Peek: ObservableObject {
    static let shared = Peek()
    @Published var url: URL?
    var list: [URL] = []
    var opened = Date.distantPast
    let areas = NSHashTable<PeekArea>.weakObjects()

    private init() {
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { e in self.handle(e) ? nil : e }
    }
    /// 처리했으면 true. 나머지는 평소처럼 버튼으로 간다.
    private func handle(_ e: NSEvent) -> Bool {
        guard let w = e.window, w.attachedSheet == nil else { return false }
        if e.type == .keyDown {
            guard e.charactersIgnoringModifiers == " ", !(w.firstResponder is NSText), let a = area(at: w.mouseLocationOutsideOfEventStream, in: w) else { return false }
            if !e.isARepeat { show(a) }
        } else {
            guard e.clickCount > 1, let a = area(at: e.locationInWindow, in: w) else { return false }
            if e.clickCount == 2 {
                a.undoClick() // 첫 번째 클릭으로 바뀐 선택을 되돌린다
                opened = Date()
                NSWorkspace.shared.open(a.url)
            }
        }
        return true
    }
    func area(at p: NSPoint, in w: NSWindow) -> PeekArea? {
        areas.allObjects.first { $0.window === w && $0.visibleRect.intersection($0.bounds).contains($0.convert(p, from: nil)) }
    }
    func show(_ a: PeekArea) { list = a.list; url = a.url }
}

struct PeekPanel: ViewModifier {
    @ObservedObject var peek = Peek.shared
    func body(content: Content) -> some View { content.quickLookPreview($peek.url, in: peek.list) }
}

/// 사진이 화면 어디에 있는지 알려주고, 세 손가락 탭만 직접 받는다. (macOS 가 이 신호는 이벤트 감시를 거치지 않고 창으로 바로 보낸다)
final class PeekArea: NSView {
    var url = URL(fileURLWithPath: "/"), list: [URL] = []
    var undoClick: () -> Void = {}
    override func hitTest(_ p: NSPoint) -> NSView? { [.quickLook, .systemDefined].contains(NSApp.currentEvent?.type) ? super.hitTest(p) : nil }
    override func quickLook(with e: NSEvent) { Peek.shared.show(self) }
}

struct PeekLayer: NSViewRepresentable {
    let url: URL, list: [URL], undoClick: () -> Void
    func makeNSView(context: Context) -> PeekArea { let v = PeekArea(); Peek.shared.areas.add(v); return v }
    func updateNSView(_ v: PeekArea, context: Context) {
        v.url = url; v.list = list
        v.undoClick = context.environment.isEnabled ? undoClick : {}
    }
}

extension View {
    func canOpen(_ url: URL, among list: [URL], skip: ((URL) -> Void)? = nil, undoClick: @escaping () -> Void = {}) -> some View {
        overlay(PeekLayer(url: url, list: list, undoClick: undoClick)).help(url.path).contextMenu {
            Button("열기") { NSWorkspace.shared.open(url) }
            Button("미리보기") { Peek.shared.list = list; Peek.shared.url = url }
            Button("Finder에서 보기") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            if let skip { Button("이번 정리에서 빼기") { skip(url) } }
        }
    }
}

// MARK: - 사진 목록

enum Thumbs {
    static let cache: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 1500; return c }()
    static func load(_ u: URL) async -> NSImage? {
        if let i = cache.object(forKey: u.path as NSString) { return i }
        return await Task.detached(priority: .userInitiated) {
            let o = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 280] as CFDictionary
            guard let s = CGImageSourceCreateWithURL(u as CFURL, nil), let c = CGImageSourceCreateThumbnailAtIndex(s, 0, o) else { return nil }
            let i = NSImage(cgImage: c, size: .zero)
            cache.setObject(i, forKey: u.path as NSString)
            return i
        }.value
    }
}

struct FileCell: View {
    let url: URL, size: Int64, all: [URL]
    var skip: ((URL) -> Void)?
    @State private var image: NSImage?
    var body: some View {
        VStack(spacing: 4) {
            Image(nsImage: image ?? NSWorkspace.shared.icon(forFile: url.path)).resizable().scaledToFit()
                .frame(width: 130, height: 90).background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            Text(url.lastPathComponent).font(.caption).lineLimit(1).truncationMode(.middle)
            Text(bytes(size)).font(.caption).foregroundStyle(.secondary)
        }
        .frame(width: 130).canOpen(url, among: all, skip: skip)
        .task(id: url) { image = await Thumbs.load(url) }
    }
}

struct PhotoCell: View {
    let f: FileItem
    let trash: Bool
    let all: [URL]
    let toggle: () -> Void
    @State private var image: NSImage?
    var body: some View {
        Button(action: toggle) {
            VStack(spacing: 4) {
                ZStack(alignment: .topTrailing) {
                    Rectangle().fill(.quaternary)
                    if let image { Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity).opacity(trash ? 0.45 : 1) }
                    Image(systemName: trash ? "trash.circle.fill" : "checkmark.circle.fill").font(.title2)
                        .symbolRenderingMode(.palette).foregroundStyle(.white, trash ? .red : .green).padding(5)
                }
                .frame(width: 140, height: 110).clipShape(RoundedRectangle(cornerRadius: 6))
                Text(verbatim: "\(f.width)×\(f.height) · \(bytes(f.size))").font(.caption).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(f.url.lastPathComponent), \(trash ? "휴지통으로 보냄" : "남김")")
        .canOpen(f.url, among: all, undoClick: toggle)
        .task(id: f.url) { image = await Thumbs.load(f.url) }
    }
}

struct TrashBar: View {
    @ObservedObject var m: Model
    let files: [FileItem]
    var groups: [[FileItem]]?
    @State private var ask = false
    var body: some View {
        Divider()
        HStack {
            VStack(alignment: .leading) { Text("사진을 누르면 남길지 휴지통으로 보낼지 바뀝니다."); Text(peekHint) }.font(.callout).foregroundStyle(.secondary)
            Spacer()
            Button("선택한 \(files.count.formatted())장을 휴지통으로 (\(bytes(files.reduce(0) { $0 + $1.size })))") { ask = true }.disabled(files.isEmpty)
        }
        .padding(12)
        .confirmationDialog("사진 \(files.count.formatted())장을 휴지통으로 옮길까요?", isPresented: $ask) {
            Button("휴지통으로 옮기기", role: .destructive) { m.trash(files, groups: groups) }
        } message: { Text("휴지통을 비우기 전까지 되돌릴 수 있습니다.") }
    }
}

// MARK: - 비슷한 사진

struct SimilarView: View {
    @ObservedObject var m: Model
    @AppStorage("loose") private var loose = false
    @State private var askAll = false
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("기준", selection: $loose) { Text("크기·화질만 다른 사진").tag(false); Text("조금 다른 사진까지").tag(true) }.pickerStyle(.segmented).fixedSize()
                Spacer()
                Button("비슷한 사진 찾기") { m.findSimilar(loose: loose) }.keyboardShortcut(.defaultAction).disabled(m.sources.isEmpty)
            }.padding(12)
            if let g = m.groups {
                if g.isEmpty { ContentUnavailableView("비슷한 사진이 없습니다", systemImage: "checkmark.circle") } else {
                    let rest = g.flatMap { $0.dropFirst() }
                    HStack {
                        Text("비슷한 사진 \(g.count.formatted())묶음. 맨 왼쪽이 가장 큰 사진입니다.").foregroundStyle(.secondary)
                        Spacer()
                        Button("가장 큰 사진만 남기고 모두 휴지통으로") { askAll = true }.buttonStyle(.borderedProminent)
                    }
                    .padding(.horizontal, 12).padding(.bottom, 12)
                    .confirmationDialog("묶음마다 맨 왼쪽 사진만 남기고 \(rest.count.formatted())장을 휴지통으로 옮길까요?", isPresented: $askAll) {
                        Button("휴지통으로 옮기기", role: .destructive) { m.trash(rest, groups: g) }
                    } message: {
                        Text("직접 고른 것과 상관없이 나머지를 모두 옮깁니다. 휴지통을 비우기 전까지 되돌릴 수 있습니다.\n\"조금 다른 사진까지\"로 찾았다면 다른 사진이 섞여 있을 수 있으니 먼저 훑어보세요.")
                    }
                    Divider()
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(g, id: \.[0].id) { group in
                                ScrollView(.horizontal) {
                                    HStack { ForEach(group) { f in PhotoCell(f: f, trash: m.picked.contains(f.id), all: group.map(\.url)) { m.togglePick(f, in: group) } } }
                                }
                                Divider()
                            }
                        }.padding(16)
                    }
                    TrashBar(m: m, files: m.similarToTrash, groups: g)
                }
            } else {
                ContentUnavailableView("비슷한 사진 찾기", systemImage: "photo.on.rectangle", description: Text("같은 사진을 묶어 보여주고, 남길 사진을 고르게 합니다.\n사진 3만 장에 2~3분쯤 걸립니다."))
            }
        }
    }
}

// MARK: - 작은 사진

struct SmallView: View {
    @ObservedObject var m: Model
    @AppStorage("smallLong") private var long = 640
    @AppStorage("smallShort") private var short = 480
    static let examples: [(Int, Int, String)] = [
        (320, 240, "아주 작은 썸네일"), (640, 480, "웹에서 받은 작은 사진"), (1280, 720, "HD, 메신저로 줄여 보낸 사진"), (1920, 1080, "Full HD, 일반 모니터 화면 크기"),
    ]
    var body: some View {
        let all = m.photos ?? []
        let hit = all.filter { isSmall($0, long, short) }
        let urls = hit.map(\.url)
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text("이 크기 이하인 사진을 찾습니다").fontWeight(.medium)
                ForEach(Self.examples, id: \.0) { e in
                    HStack {
                        Button { long = e.0; short = e.1 } label: {
                            Label("\(String(e.0))×\(String(e.1))", systemImage: long == e.0 && short == e.1 ? "largecircle.fill.circle" : "circle").frame(width: 120, alignment: .leading)
                        }.buttonStyle(.plain)
                        Text(e.2).foregroundStyle(.secondary)
                        Spacer()
                        if m.photos != nil { Text("\(all.filter { isSmall($0, e.0, e.1) }.count.formatted())장").monospacedDigit() }
                    }
                }
                HStack {
                    Text("직접 입력")
                    TextField("가로", value: $long, format: .number.grouping(.never)).frame(width: 64)
                    Text("×")
                    TextField("세로", value: $short, format: .number.grouping(.never)).frame(width: 64)
                    Text("세로로 찍은 사진도 같은 기준으로 찾습니다.").foregroundStyle(.secondary)
                    Spacer()
                    Button("사진 찾기") { m.findPhotos() }.keyboardShortcut(.defaultAction).disabled(m.sources.isEmpty)
                }
            }.padding(16)
            Divider()
            if m.photos == nil {
                ContentUnavailableView("작은 사진 정리", systemImage: "photo", description: Text("폴더를 추가하고 사진 찾기를 누르세요.\n휴지통으로 보내기 전에 먼저 보여드립니다."))
            } else if hit.isEmpty {
                ContentUnavailableView("이 크기 이하인 사진이 없습니다", systemImage: "checkmark.circle")
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 12)], spacing: 12) {
                        ForEach(hit) { f in PhotoCell(f: f, trash: !m.spared.contains(f.id), all: urls) { if m.spared.remove(f.id) == nil { m.spared.insert(f.id) } } }
                    }.padding(16)
                }
                TrashBar(m: m, files: hit.filter { !m.spared.contains($0.id) })
            }
        }
    }
}

// MARK: - 앱

final class Delegate: NSObject, NSApplicationDelegate {
    static weak var model: Model?
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
    @MainActor func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        guard let m = Self.model, m.busy else { return .terminateNow }
        m.message = "작업 중입니다. 먼저 멈추기를 누른 뒤 종료하세요."
        return .terminateCancel
    }
}

#if !SNAPSHOT
@main
#endif
struct FileTidyApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    @StateObject private var m = Model()
    var body: some Scene {
        Window("파일 정리", id: "main") { ContentView(m: m).onAppear { Delegate.model = m } }
            .defaultSize(width: 980, height: 760)
    }
}
