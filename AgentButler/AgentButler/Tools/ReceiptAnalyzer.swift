import Foundation
import Vision
import UIKit

/// Analyzes receipt photos using Vision framework for OCR and on-device model for categorization.
final class ReceiptAnalyzer: Sendable {

    struct ReceiptData: Sendable {
        let vendor: String
        let amount: Double
        let date: Date?
        let items: [String]
        let category: String
    }

    func analyze(image: UIImage) async -> ReceiptData? {
        guard let cgImage = image.cgImage else { return nil }

        let extractedText = await performOCR(on: cgImage)
        guard !extractedText.isEmpty else { return nil }

        return parseReceipt(from: extractedText)
    }

    private func performOCR(on image: CGImage) async -> String {
        // Dispatch synchronous, CPU-intensive OCR to a GCD queue to avoid
        // blocking the Swift cooperative thread pool.
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true

                let handler = VNImageRequestHandler(cgImage: image, options: [:])
                do {
                    try handler.perform([request])
                } catch {
                    continuation.resume(returning: "")
                    return
                }

                let text = (request.results ?? []).compactMap { observation in
                    observation.topCandidates(1).first?.string
                }.joined(separator: "\n")
                continuation.resume(returning: text)
            }
        }
    }

    private func parseReceipt(from text: String) -> ReceiptData {
        let lines = text.components(separatedBy: "\n")
        let vendor = lines.first ?? "Unknown Vendor"

        // Find amount patterns like $XX.XX or XX.XX
        var amounts: [Double] = []
        let nsText = text as NSString
        guard let regex = try? NSRegularExpression(pattern: #"\$?(\d+\.\d{2})"#) else {
            return ReceiptData(vendor: vendor, amount: 0, date: Date(), items: [], category: "General")
        }
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        for match in matches {
            if match.numberOfRanges > 1 {
                let valueStr = nsText.substring(with: match.range(at: 1))
                if let value = Double(valueStr) {
                    amounts.append(value)
                }
            }
        }
        let amount = amounts.max() ?? 0.0

        // Simple category inference
        let lowerText = text.lowercased()
        let category: String
        if lowerText.contains("coffee") || lowerText.contains("restaurant") || lowerText.contains("cafe") {
            category = "Meals & Entertainment"
        } else if lowerText.contains("uber") || lowerText.contains("lyft") || lowerText.contains("gas") {
            category = "Transportation"
        } else if lowerText.contains("office") || lowerText.contains("staples") {
            category = "Office Supplies"
        } else {
            category = "General"
        }

        return ReceiptData(
            vendor: vendor,
            amount: amount,
            date: Date(),
            items: lines.filter { $0.contains("$") },
            category: category
        )
    }
}
