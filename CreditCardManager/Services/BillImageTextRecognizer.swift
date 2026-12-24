import CoreGraphics
import Foundation
import Vision

/// 截图文字识别：只用系统 Vision 在手机本地识别，图片和文字都不离开设备。
enum BillImageTextRecognizer {
    struct Block {
        let text: String
        let minX: CGFloat
        let midY: CGFloat
        let height: CGFloat
    }

    static func recognizeText(in imageData: Data) async throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(data: imageData).perform([request])
        let observations = request.results ?? []
        let slopes = observations
            .filter { abs($0.topRight.y - $0.topLeft.y) > ($0.topLeft.y - $0.bottomLeft.y) / 10 && $0.topRight.x > $0.topLeft.x }
            .map { ($0.topRight.y - $0.topLeft.y) / ($0.topRight.x - $0.topLeft.x) }.sorted()
        let slope = slopes.count > 1 && slopes.count * 3 >= observations.count ? slopes[slopes.count / 2] : 0
        return joinRows(observations.compactMap { observation in
            guard let text = observation.topCandidates(1).first?.string else { return nil }
            let box = observation.boundingBox
            return Block(
                text: text, minX: box.minX, midY: box.midY - slope * box.midX,
                height: observation.topLeft.y - observation.bottomLeft.y
            )
        })
    }

    static func joinRows(_ blocks: [Block]) -> String {
        // Vision 坐标原点在左下：按行从上到下、同行从左到右拼接。
        var rows: [[Block]] = []
        for block in blocks.sorted(by: { $0.midY > $1.midY }) {
            if let first = rows.last?.first, abs(first.midY - block.midY) <= max(first.height, block.height) / 2 {
                rows[rows.count - 1].append(block)
            } else {
                rows.append([block])
            }
        }
        let gaps = zip(rows, rows.dropFirst()).map { upper, lower in
            let bottom = upper.map { $0.midY - $0.height / 2 }.min() ?? 0
            let top = lower.map { $0.midY + $0.height / 2 }.max() ?? 0
            return max(0, bottom - top)
        }
        return rows.indices.map { index in
            let line = rows[index].sorted { $0.minX < $1.minX }.map(\.text).joined(separator: "\t")
            let neighbors = [index - 1, index + 1].filter(gaps.indices.contains).map { gaps[$0] }
            guard gaps.indices.contains(index), let nearest = neighbors.min(),
                  gaps[index] > nearest * 1.3 + rows[index][0].height / 10 else { return line }
            return line + "\n"
        }.joined(separator: "\n")
    }
}
