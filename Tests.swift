// 연습용 폴더를 만들어 핵심 기능을 시험한다: ./test.sh
import AppKit
import Foundation

var bad = 0, good = 0
func check(_ ok: Bool, _ what: String, _ detail: @autoclosure () -> Any = "") {
    if ok { good += 1 } else { bad += 1; print("실패:", what, detail()) }
}
let fm = FileManager.default
func tree(_ p: String) -> [String] {
    (fm.enumerator(atPath: p)?.allObjects as? [String] ?? []).filter { var d: ObjCBool = false; return fm.fileExists(atPath: p + "/" + $0, isDirectory: &d) && !d.boolValue }
        .map { $0.precomposedStringWithCanonicalMapping }.sorted()
}
func picture(_ path: String, _ w: Int, _ h: Int, seed: Int, quality: Double = 0.9, png: Bool = false, stretch: CGFloat = 1) {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    var r = UInt64(seed) &* 0x9E3779B97F4A7C15 | 1
    func rnd() -> CGFloat { r ^= r << 13; r ^= r >> 7; r ^= r << 17; return CGFloat(r % 1000) / 1000 }
    c.setFillColor(red: rnd(), green: rnd(), blue: rnd(), alpha: 1); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    for _ in 0..<25 {
        c.setFillColor(red: rnd(), green: rnd(), blue: rnd(), alpha: 0.8)
        c.fillEllipse(in: CGRect(x: rnd() * CGFloat(w) - CGFloat(w) / 8, y: rnd() * CGFloat(h) - CGFloat(h) / 8, width: rnd() * CGFloat(w) / 2, height: rnd() * CGFloat(h) / 2))
    }
    let rep = NSBitmapImageRep(cgImage: c.makeImage()!)
    try! rep.representation(using: png ? .png : .jpeg, properties: [.compressionFactor: quality])!.write(to: URL(fileURLWithPath: path))
}

@main struct Tests {
    static func main() throws {
        Lang.forced = .en
        let en = FileItem(url: URL(fileURLWithPath: "/a.jpg"), size: 3_000_000, modified: Date(), kind: .photo, width: 4000, height: 3000)
        check(Settings().folder(for: en) == "Photos/4K and up", "영어로 고르면 폴더 이름도 영어", Settings().folder(for: en))
        Lang.forced = .ko // 폴더 이름을 한국어로 확인한다
        let base = realPath(NSTemporaryDirectory()) + "/filetidy-test-\(getpid())"
        Store.root = URL(fileURLWithPath: base + "/store")
        let src = base + "/원본", out = base + "/정리"
        defer { try? fm.removeItem(atPath: base) }
        try fm.createDirectory(atPath: src + "/하위", withIntermediateDirectories: true)
        picture(src + "/big.jpg", 4000, 3000, seed: 1)
        picture(src + "/fhd.jpg", 1080, 1920, seed: 2)
        picture(src + "/tiny.png", 320, 240, seed: 3, png: true)
        picture(src + "/하위/big.jpg", 2000, 1000, seed: 4)
        try fm.copyItem(atPath: src + "/fhd.jpg", toPath: src + "/하위/fhd 복사본.jpg")
        try "hello".write(toFile: src + "/note.txt", atomically: true, encoding: .utf8)
        try "x".write(toFile: src + "/data.psd", atomically: true, encoding: .utf8)
        try "broken".write(toFile: src + "/broken.jpg", atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(atPath: src + "/link.jpg", withDestinationPath: src + "/big.jpg")
        let before = tree(src), job = Job()

        // 해상도별 복사
        var s = Settings(); s.dest = out
        var p = try makePlan(sources: [src], s, job: job)
        check(p.entries.count == 5 && p.duplicates.count == 1, "미리보기 개수", (p.entries.count, p.duplicates.count))
        check(!fm.fileExists(atPath: out), "미리보기는 아무것도 만들지 않음")
        var o = try execute(p, s, job: job)
        check(o.failed.isEmpty && o.done.count == 5, "복사", o.failed)
        check(tree(out).contains("사진/4K 이상/big.jpg") && tree(out).contains("사진/해상도 모름/broken.jpg") && tree(out).contains("사진/HD 미만/tiny.png"), "해상도 폴더", tree(out))
        check(tree(src) == before, "원본 유지")
        check(!tree(out).contains { $0.contains(".filetidy") }, "임시 파일 없음")

        // 새 파일만
        picture(src + "/new.jpg", 4100, 3000, seed: 9)
        p = try makePlan(sources: [src], s, job: job)
        check(p.entries.map(\.name) == ["new.jpg"], "새 파일만 정리", p.entries.map(\.name))
        // 이미 정리본에 있는 내용이면 다른 이름으로 들어와도 중복
        try fm.copyItem(atPath: src + "/big.jpg", toPath: src + "/다른이름.jpg")
        p = try makePlan(sources: [src], s, job: job)
        check(p.entries.map(\.name) == ["new.jpg"], "정리본과 중복 비교", p.entries.map(\.name))
        o = try execute(p, s, job: job)
        // 정리본에서 지운 파일이 다시 들어오지 않음
        try fm.removeItem(atPath: out + "/사진/HD 미만/tiny.png")
        check(try makePlan(sources: [src], s, job: job).entries.isEmpty, "정리본에서 지운 파일은 다시 복사하지 않음")

        // 되돌리기: 마지막 작업(new.jpg)만
        var u = try undoLast(job: job)
        check(u.restored == 1 && u.failed.isEmpty && !tree(out).contains("사진/4K 이상/new.jpg") && fm.fileExists(atPath: src + "/new.jpg"), "복사 되돌리기", u)
        check(try makePlan(sources: [src], s, job: job).entries.map(\.name) == ["new.jpg"], "되돌린 파일은 다시 새 파일")

        // 같은 이름은 덮어쓰지 않음, 이름이 겹치면 번호
        s.use = []; s.onlyNew = false; s.dest = base + "/한곳"
        try fm.createDirectory(atPath: s.dest, withIntermediateDirectories: true)
        try "keep".write(toFile: s.dest + "/BIG.JPG", atomically: true, encoding: .utf8)
        p = try makePlan(sources: [src], s, job: job)
        o = try execute(p, s, job: job)
        check(o.failed.isEmpty && (try? String(contentsOfFile: s.dest + "/BIG.JPG", encoding: .utf8)) == "keep", "덮어쓰지 않음", o.failed)
        check(tree(s.dest).filter { $0.lowercased().hasPrefix("big") }.count >= 2, "겹치는 이름에 번호", tree(s.dest))

        // 미리보기 뒤에 같은 이름이 생겨도 덮어쓰지 않음
        s.dest = base + "/경쟁"
        p = try makePlan(sources: [src], s, job: job)
        try fm.createDirectory(atPath: s.dest, withIntermediateDirectories: true)
        try "mine".write(toFile: s.dest + "/" + p.entries[0].name, atomically: true, encoding: .utf8)
        o = try execute(p, s, job: job)
        check(o.failed.count == 1 && (try? String(contentsOfFile: s.dest + "/" + p.entries[0].name, encoding: .utf8)) == "mine", "나중에 생긴 파일도 보호", o.failed)

        // 이동과 되돌리기, 이름 바꾸기, 저장 폴더가 원본 안에 있는 경우
        let was = tree(src)
        s = Settings(); s.dest = src + "/정리됨"; s.move = true; s.rename = true; s.kinds = Set(Kind.allCases); s.customExts = ".psd, ai"; s.skipDuplicates = false; s.use = [.kind, .date, .size]
        p = try makePlan(sources: [src], s, job: job)
        o = try execute(p, s, job: job)
        check(o.failed.isEmpty && tree(src).allSatisfy { $0.hasPrefix("정리됨/") || $0 == "link.jpg" }, "이동", (o.failed, tree(src)))
        check(tree(src).contains { $0.hasPrefix("정리됨/기타/") && $0.hasSuffix(".psd") }, "직접 입력한 확장자", tree(src))
        check(try makePlan(sources: [src], s, job: job).entries.isEmpty, "결과 폴더는 다시 정리하지 않음")
        u = try undoLast(job: job)
        check(u.failed.isEmpty && Set(tree(src)) == Set(was), "이동 되돌리기", (u.failed, Set(was).symmetricDifference(tree(src))))

        // 막아야 하는 설정
        s.dest = src
        check((try? makePlan(sources: [src], s, job: job)) == nil, "같은 폴더에 저장 금지")
        let c = Job(); c.cancel(); s.dest = base + "/취소"
        check((try? makePlan(sources: [src], s, job: c)) == nil, "취소")

        // 작은 사진 → 휴지통 → 되돌리기
        var photos = scan([src], includeSub: true, excluding: nil, job: job) { Kind.photo.exts.contains($0) ? .photo : nil }.items
        readDetails(&photos, job: job)
        let small = photos.filter { isSmall($0, 640, 480) }
        check(small.map { $0.url.lastPathComponent } == ["tiny.png"], "작은 사진만 고름", small.map(\.url.lastPathComponent))
        check(isSmall(FileItem(url: URL(fileURLWithPath: "/a"), size: 1, modified: Date(), kind: .photo, width: 480, height: 640), 640, 480), "세로 사진도 같은 기준")
        o = try moveToTrash(small, job: job)
        check(o.failed.isEmpty && !fm.fileExists(atPath: src + "/tiny.png"), "휴지통으로 이동", o.failed)
        u = try undoLast(job: job)
        check(u.failed.isEmpty && fm.fileExists(atPath: src + "/tiny.png"), "휴지통에서 되돌리기", u.failed)

        // 비슷한 사진: 크기·화질·형식만 다른 사진은 묶고, 다른 사진은 묶지 않음
        let sim = base + "/비슷"
        try fm.createDirectory(atPath: sim, withIntermediateDirectories: true)
        for i in 0..<40 {
            picture(sim + "/\(i)-a.jpg", 1600, 1200, seed: 100 + i)
            picture(sim + "/\(i)-b.jpg", 800, 600, seed: 100 + i, quality: 0.4)
            if i % 2 == 0 { picture(sim + "/\(i)-c.png", 400, 300, seed: 100 + i, png: true) }
        }
        photos = scan([sim], includeSub: true, excluding: nil, job: job) { _ in .photo }.items
        readDetails(&photos, job: job)
        let g = similarGroups(photos, loose: false, job: job)
        func id(_ f: FileItem) -> String { String(f.url.lastPathComponent.split(separator: "-")[0]) }
        check(g.count == 40 && g.allSatisfy { Set($0.map(id)).count == 1 } && g.reduce(0) { $0 + $1.count } == 100, "비슷한 사진 묶기", (g.count, g.reduce(0) { $0 + $1.count }))
        check(g.allSatisfy { $0[0].width == 1600 }, "가장 큰 사진을 남김")
        let rest = g.flatMap { $0.dropFirst() }
        check(safeToTrash(rest, in: g).count == 60, "가장 큰 사진만 남기기")
        check(safeToTrash(g[0], in: g).isEmpty, "묶음 전체는 버리지 않음")
        // 대상 폴더를 하나 빼면 그 폴더의 사진만 결과에서 빠진다
        func at(_ p: String) -> FileItem { FileItem(url: URL(fileURLWithPath: p), size: 1, modified: Date(), kind: .photo) }
        let two = [[at("/없음/가/1"), at("/없음/나/1"), at("/없음/나/2")], [at("/없음/가/3"), at("/없음/나/3")], [at("/없음/나2/4"), at("/없음/나/4"), at("/없음/나/5")]]
        let n = narrow(two, picked: Set(two.flatMap { $0.dropFirst().map(\.id) }), keep: inside(["/없음/나"]))
        check(n.groups.map { $0.map(\.id) } == [["/없음/나/1", "/없음/나/2"], ["/없음/나/4", "/없음/나/5"]], "뺀 폴더의 사진만 빠짐", n.groups)
        check(n.picked == ["/없음/나/2", "/없음/나/5"], "남길 사진이 빠지면 다음으로 큰 사진을 남김", n.picked)
        check(narrow(g, picked: [], keep: inside([sim])).groups == g && narrow(g, picked: [], keep: inside([sim, sim + "/하위"])).groups == g, "남은 폴더의 결과는 그대로")
        try fm.removeItem(at: g[0][0].url)
        check(safeToTrash(rest, in: g).count == 60 - (g[0].count - 1), "남길 사진이 없어진 묶음은 건드리지 않음")
        // 인물별 분류: 실제 얼굴 대신 만든 값으로 시험한다
        check(Faces.available, "이 macOS에서 얼굴 비교를 쓸 수 있음")
        func face(_ who: Int, _ n: Int) -> Face {
            var r = UInt64(who * 7919 + 13), q = UInt64(who * 1000 + n + 1) &* 0x9E3779B97F4A7C15 | 1
            func next(_ x: inout UInt64) -> Float { x ^= x << 13; x ^= x >> 7; x ^= x << 17; return Float(x % 2001) / 1000 - 1 }
            return Face(v: Faces.unit((0..<128).map { _ in next(&r) + 0.25 * next(&q) }), quality: 0.5)
        }
        func person(_ n: Int) -> FileItem { FileItem(url: URL(fileURLWithPath: "/없음/\(n).jpg"), size: 1, modified: Date(), kind: .photo) }
        var crowd = (0..<14).map(person)
        let who = [1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 4] // 6장, 4장, 3장, 1장
        let people = Faces.label(&crowd, who.enumerated().map { ($0.offset, face($0.element, $0.offset)) }, known: [], taken: ["인물 002"])
        check(crowd.map { $0.person! } == who.map { [1: "인물 001", 2: "인물 003", 3: "인물 004", 4: Faces.others][$0]! }, "같은 얼굴끼리 묶고 이름 붙이기", crowd.map(\.person))
        var later = (20..<24).map(person)
        let after = Faces.label(&later, [(0, face(2, 90)), (1, face(5, 91)), (2, face(5, 92)), (3, face(5, 93))], known: people, taken: [])
        check(later.map { $0.person! } == ["인물 003", "인물 002", "인물 002", "인물 002"] && after.count == 4, "다음에도 같은 인물 폴더로", later.map(\.person))
        s = Settings(); s.dest = base + "/인물"; s.use = [.person]
        p = Plan(); p.people = people; p.entries = place(crowd, s, s.dest)
        p.rename(person: "인물 001", to: "활동명(실명)", s); p.rename(person: "인물 004", to: "인물 003", s)
        check(Set(p.entries.map(\.folder)) == ["활동명(실명)", "인물 003", Faces.others] && p.entries.filter { $0.folder == "인물 003" }.count == 7, "인물 이름 바꾸기와 합치기", p.folders)
        p = try makePlan(sources: [src], s, job: job)
        check(p.entries.isEmpty && p.noFace > 0, "얼굴이 없는 파일은 건너뜀", (p.entries.count, p.noFace))
        // 다른 드라이브로 이동 (./test.sh 가 만든 임시 디스크)
        if CommandLine.arguments.count > 1 {
            let disk = CommandLine.arguments[1], from = base + "/이동원본"
            try fm.createDirectory(atPath: from, withIntermediateDirectories: true)
            for i in 0..<5 { picture(from + "/\(i).jpg", 1500, 1000, seed: 500 + i) }
            let names = tree(from), hashes = names.map { digest(URL(fileURLWithPath: from + "/" + $0)) }
            s = Settings(); s.dest = disk + "/정리"; s.move = true; s.use = []
            p = try makePlan(sources: [from], s, job: job)
            check(p.need == p.bytes && p.free > 0, "다른 드라이브는 필요한 용량 계산", (p.need, p.free))
            o = try execute(p, s, job: job)
            check(o.failed.isEmpty && tree(from).isEmpty && names.map { digest(URL(fileURLWithPath: s.dest + "/" + $0)) } == hashes, "다른 드라이브로 이동", o.failed)
            u = try undoLast(job: job)
            check(u.failed.isEmpty && names.map { digest(URL(fileURLWithPath: from + "/" + $0)) } == hashes, "다른 드라이브 이동 되돌리기", u.failed)
            p.need = p.free + 1
            check((try? execute(p, s, job: job)) == nil && tree(from) == names, "공간이 부족하면 시작하지 않음")
            picture(disk + "/t.jpg", 300, 200, seed: 7)
            var t = scan([disk], includeSub: false, excluding: nil, job: job) { _ in .photo }.items
            readDetails(&t, job: job)
            o = try moveToTrash(t, job: job)
            let kept = fm.fileExists(atPath: disk + "/t.jpg")
            print("외장 디스크 휴지통:", o.failed.isEmpty ? "옮김" : "실패로 남김, 파일 유지 \(kept)", o.failed.map(\.reason))
            check(kept != o.failed.isEmpty, "휴지통을 못 쓰면 파일을 남겨 둠")
            if o.failed.isEmpty { u = try undoLast(job: job); check(u.failed.isEmpty && fm.fileExists(atPath: disk + "/t.jpg"), "외장 디스크 휴지통 되돌리기", u.failed) }
        }
        print("통과 \(good), 실패 \(bad)")
        exit(bad == 0 ? 0 : 1)
    }
}
