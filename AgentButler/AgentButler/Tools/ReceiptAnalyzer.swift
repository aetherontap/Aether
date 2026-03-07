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
        await withCheckedContinuation { continuation in
            let request = VNRecognizeTextRequest { request, error in
                guard let observations = request.results as? [VNRecognizedTextObservation] else {
                    continuation.resume(returning: "")
                    return
                }
                let text = observations.compactMap { observation in
                    observation.topCandidates(1).first?.string
                }.joined(separator: "\n")
                continuation.resume(returning: text)
            }
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true

            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            do {
                try handler.perform([request])
            } catch {
                continuation.resume(returning: "")
            }
        }
    }

    private func parseReceipt(from text: String) -> ReceiptData {
        // Rule-based parsing for MVP; in production, the on-device model handles this
        let lines = text.components(separatedBy: "\n")

        let vendor = lines.first ?? "Unknown Vendor"

        // Find amount patterns like $XX.XX or XX.XX
        let amountPattern = /\$?(\d+\.\d{2})/
        var amounts: [Double] = []
        for line in lines {
            if let match = line.firstMatch(of: amountPattern) {
                if let value = Double(match.1) {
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
            items: lines.filter { $0.contains("$") || $0.firstMatch(of: amountPattern) != nil },
            category: category
        )
    }
}
