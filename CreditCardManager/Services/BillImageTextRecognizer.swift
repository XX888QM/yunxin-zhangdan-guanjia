import CoreGraphics
import Foundation
import Vision

/// 截图文字识别：只用系统 Vision 在手机本地识别，图片和文字都不离开设备。
enum BillImageTextRecognizer {
    static func recognizeText(in image: CGImage) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let request = VNRecognizeTextRequest { request, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                let observations = (request.results as? [VNRecognizedTextObservation]) ?? []
                // Vision 坐标原点在左下：按行从上到下、同行从左到右拼接。
                let lines = observations
                    .compactMap { observation -> (box: CGRect, text: String)? in
                        guard let text = observation.topCandidates(1).first?.string else { return nil }
                        return (observation.boundingBox, text)
                    }
                    .sorted { lhs, rhs in
                        if abs(lhs.box.midY - rhs.box.midY) > 0.01 { return lhs.box.midY > rhs.box.midY }
                        return lhs.box.minX < rhs.box.minX
                    }
                    .map(\.text)
                continuation.resume(returning: lines.joined(separator: "\n"))
            }
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.usesLanguageCorrection = true
            do {
                try VNImageRequestHandler(cgImage: image).perform([request])
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}
