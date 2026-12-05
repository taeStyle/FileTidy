// 얼굴이 비슷한 사진끼리 묶는다. 모두 맥 안에서 처리하고, 누구인지는 알아내지 않는다.
import Accelerate
import Foundation
import ImageIO
import Vision

struct Face { var v: [Float]; var quality: Float }
/// 이미 정리한 인물. 다음에 같은 얼굴이 나오면 같은 폴더로 보낸다. 이름을 합치면 같은 이름이 여러 개일 수 있다.
struct Person: Codable { var name: String; var v: [Float] }

enum Faces {
    static var others: String { T("기타 인물", "Other people") }
    private static let size = 128
    private static let sameFace: Float = 0.86, samePerson: Float = 0.93, minPhotos = 3
    private static let lock = NSLock()
    private static var cache: [String: Face?] = [:] // 미리보기를 다시 눌러도 처음부터 읽지 않도록

    /// 얼굴 특징은 Apple 이 공개하지 않은 기능으로 얻는다. macOS 가 바뀌어 쓸 수 없으면 nil.
    private static let printRequest: VNImageBasedRequest.Type? = {
        guard let c = NSClassFromString("VNCreateFaceprintRequest") as? VNImageBasedRequest.Type, c.instancesRespond(to: NSSelectorFromString("setInputFaceObservations:")),
              VNFaceObservation.instancesRespond(to: NSSelectorFromString("faceprint")) else { return nil }
        return c
    }()
    static var available: Bool { printRequest != nil }

    /// 사진에서 가장 크고 또렷한 얼굴
    static func main(in u: URL) -> Face? {
        let o = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary
        guard let type = printRequest, let s = CGImageSourceCreateWithURL(u as CFURL, nil), let image = CGImageSourceCreateThumbnailAtIndex(s, 0, o) else { return nil }
        let h = VNImageRequestHandler(cgImage: image), find = VNDetectFaceCaptureQualityRequest()
        guard (try? h.perform([find])) != nil,
              let best = (find.results ?? []).filter({ $0.boundingBox.width * Double(image.width) >= 60 && ($0.faceCaptureQuality ?? 0) >= 0.25 })
                .max(by: { $0.boundingBox.width < $1.boundingBox.width }) else { return nil }
        let r = type.init()
        r.setValue([best], forKey: "inputFaceObservations")
        guard (try? h.perform([r])) != nil, let f = r.results?.first as? VNFaceObservation, let p = f.value(forKey: "faceprint") as? NSObject,
              p.responds(to: NSSelectorFromString("descriptorData")), let d = p.value(forKey: "descriptorData") as? Data, d.count == size * 4 else { return nil }
        return Face(v: unit(d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }), quality: best.faceCaptureQuality ?? 0)
    }
    static func unit(_ v: [Float]) -> [Float] { let n = max(sqrt(vDSP.sumOfSquares(v)), 1e-9); return vDSP.divide(v, n) }

    /// 묶음마다 대표 얼굴(평균)
    private struct Centers {
        var sum: [[Float]] = [], count: [Int] = [], flat: [Float] = []
        mutating func add(_ v: [Float], _ n: Int = 1, to k: Int?) {
            guard let k else { sum.append(v); count.append(n); flat += Faces.unit(v); return }
            sum[k] = vDSP.add(sum[k], v); count[k] += n
            flat.replaceSubrange(k * size..<(k + 1) * size, with: Faces.unit(sum[k]))
        }
        func nearest(_ v: [Float], atLeast limit: Float) -> Int? {
            guard !count.isEmpty else { return nil }
            var sim = [Float](repeating: 0, count: count.count), best: Float = 0, i: vDSP_Length = 0
            vDSP_mmul(flat, 1, v, 1, &sim, 1, vDSP_Length(count.count), 1, vDSP_Length(size))
            vDSP_maxvi(sim, 1, &best, &i, vDSP_Length(sim.count))
            return best >= limit ? Int(i) : nil
        }
    }

    /// 같은 사람으로 보이는 얼굴끼리 같은 번호를 준다.
    static func group(_ faces: [Face]) -> [Int?] {
        var c = Centers(), label = [Int?](repeating: nil, count: faces.count)
        for i in faces.indices.sorted(by: { (faces[$0].quality, $1) > (faces[$1].quality, $0) }) { c.add(faces[i].v, to: c.nearest(faces[i].v, atLeast: sameFace)) }
        for _ in 0..<4 {
            var merged = Centers() // 나뉜 묶음을 합치고, 사진마다 가장 가까운 묶음을 다시 고른다
            for k in c.count.indices.sorted(by: { (c.count[$0], $1) > (c.count[$1], $0) }) { merged.add(c.sum[k], c.count[k], to: merged.nearest(unit(c.sum[k]), atLeast: samePerson)) }
            label = faces.map { merged.nearest($0.v, atLeast: sameFace) }
            c = Centers()
            var index: [Int: Int] = [:]
            for (i, l) in label.enumerated() {
                guard let l else { continue }
                c.add(faces[i].v, to: index[l])
                if index[l] == nil { index[l] = c.count.count - 1 }
                label[i] = index[l]
            }
        }
        return label
    }

    /// 사진마다 인물 이름을 붙이고, 새로 찾은 인물을 더한 목록을 돌려준다. 얼굴이 없으면 이름도 없다.
    static func name(_ items: inout [FileItem], known: [Person], taken: Set<String>, job: Job) throws -> [Person] {
        guard available else { throw Failure(T("이 macOS에서는 인물별 분류를 쓸 수 없습니다. 분류 기준에서 인물을 꺼 주세요.", "Sorting by people isn't available on this version of macOS. Turn off People in Sort by.")) }
        let photos = items.indices.filter { items[$0].kind == .photo }, list = items
        var done = 0
        DispatchQueue.concurrentPerform(iterations: photos.count) { n in
            guard !job.cancelled else { return }
            let f = list[photos[n]], key = "\(f.url.path)|\(f.size)|\(f.modified.timeIntervalSince1970)"
            if lock.withLock({ cache[key] }) == nil {
                let face = autoreleasepool { main(in: f.url) }
                lock.withLock { cache[key] = .some(face) }
            }
            let c = lock.withLock { done += 1; return done }
            job.progress(T("얼굴 확인하는 중… \(c)/\(photos.count)", "Checking faces… \(c)/\(photos.count)"), c, of: photos.count)
        }
        if job.cancelled { throw CancellationError() }
        let found = photos.compactMap { i -> (Int, Face)? in
            let f = list[i]
            return (cache["\(f.url.path)|\(f.size)|\(f.modified.timeIntervalSince1970)"] ?? nil).map { (i, $0) }
        }
        return label(&items, found, known: known, taken: taken)
    }

    static func label(_ items: inout [FileItem], _ found: [(Int, Face)], known: [Person], taken: Set<String>) -> [Person] {
        var people = known, old = Centers(), new: [(Int, Face)] = []
        for p in known { old.add(p.v, to: nil) }
        for (i, f) in found {
            if let k = old.nearest(f.v, atLeast: sameFace) { items[i].person = known[k].name } else { new.append((i, f)) }
        }
        var groups: [Int: [Int]] = [:]
        for (n, l) in group(new.map(\.1)).enumerated() { if let l { groups[l, default: []].append(n) } else { items[new[n].0].person = others } }
        var used = taken.union(known.map(\.name)), number = 1
        for g in groups.values.sorted(by: { ($0.count, $1[0]) > ($1.count, $0[0]) }) {
            var name = others
            if g.count >= minPhotos {
                repeat { name = String(format: T("인물 %03d", "Person %03d"), number); number += 1 } while used.contains(name)
                used.insert(name)
                people.append(Person(name: name, v: unit(g.dropFirst().reduce(new[g[0]].1.v) { vDSP.add($0, new[$1].1.v) })))
            }
            for n in g { items[new[n].0].person = name }
        }
        return people
    }
}
