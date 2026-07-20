import Foundation
import UIKit
import Vision

/// Analyzes an uploaded image using Apple's on-device Vision ML
/// to detect objects, scenes, and text — then builds a dynamic itinerary.
final class ImageAnalysisService {
    
    // MARK: - Public API
    
    /// Analyzes an image and returns a list of TimelineBlocks for the itinerary.
    func analyze(image: UIImage) async throws -> [TimelineBlock] {
        // Downscale to prevent memory crash on large photos (48MP+)
        let resized = resizeImage(image, maxDimension: 1024)
        
        guard let cgImage = resized.cgImage else {
            throw AnalysisError.invalidImage
        }
        
        // Run OCR first (most reliable)
        let text = try await recognizeText(in: cgImage)
        
        // Then classification (can fail/cancel — non-fatal)
        var labels: [String] = []
        do {
            labels = try await classifyImage(cgImage)
        } catch {
            print("⚠️ Image classification failed (non-fatal): \(error.localizedDescription)")
            // Continue with OCR results only
        }
        
        // Build the itinerary from detected content
        return buildItinerary(labels: labels, ocrText: text)
    }
    
    // MARK: - Image Resizing
    
    /// Resizes image to fit within maxDimension while preserving aspect ratio.
    private func resizeImage(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let size = image.size
        guard max(size.width, size.height) > maxDimension else { return image }
        
        let scale = maxDimension / max(size.width, size.height)
        let newSize = CGSize(width: size.width * scale, height: size.height * scale)
        
        let renderer = UIGraphicsImageRenderer(size: newSize)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
    
    // MARK: - Vision Classification
    
    private func classifyImage(_ cgImage: CGImage) async throws -> [String] {
        try await withCheckedThrowingContinuation { continuation in
            // Guard against double-resume: perform() is synchronous and calls
            // the completion handler during execution. If it also throws,
            // the catch block would resume a second time → crash.
            var hasResumed = false
            
            let request = VNClassifyImageRequest { request, error in
                guard !hasResumed else { return }
                hasResumed = true
                
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                
                guard let results = request.results as? [VNClassificationObservation] else {
                    continuation.resume(returning: [])
                    return
                }
                
                // Get labels with reasonable confidence
                let labels = results
                    .filter { $0.confidence > 0.3 }
                    .prefix(15)
                    .map { $0.identifier.replacingOccurrences(of: "_", with: " ").capitalized }
                
                continuation.resume(returning: Array(labels))
            }
            
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                guard !hasResumed else { return }
                hasResumed = true
                continuation.resume(throwing: error)
            }
        }
    }
    
    // MARK: - OCR Text Recognition
    
    private func recognizeText(in cgImage: CGImage) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            var hasResumed = false
            
            let request = VNRecognizeTextRequest { request, error in
                guard !hasResumed else { return }
                hasResumed = true
                
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                
                guard let observations = request.results as? [VNRecognizedTextObservation] else {
                    continuation.resume(returning: "")
                    return
                }
                
                let strings = observations.compactMap { obs in
                    obs.topCandidates(1).first?.string
                }.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                
                continuation.resume(returning: strings.joined(separator: "\n"))
            }
            
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                guard !hasResumed else { return }
                hasResumed = true
                continuation.resume(throwing: error)
            }
        }
    }
    
    // MARK: - Itinerary Builder
    
    /// Maps detected labels and OCR text into a structured itinerary.
    private func buildItinerary(labels: [String], ocrText: String) -> [TimelineBlock] {
        let combined = (labels + ocrText.components(separatedBy: .newlines))
            .map { $0.lowercased() }
        
        // Feed all detected text/labels into TextParserService which uses the full VenueDatabase
        let textParser = TextParserService()
        let combinedText = combined.joined(separator: " ")
        var blocks = textParser.parse(text: combinedText)
        
        // If TextParserService didn't find enough matches (e.g. image was just a blurry texture),
        // we force some default blocks from VenueDatabase to ensure a rich itinerary is always shown.
        if blocks.count < 3 {
            blocks = ItineraryGenerator.generate(vibe: nil, activities: [], company: nil)
        }
        
        return blocks
    }
    
    // MARK: - Helpers
    
    private func formatTime(_ hour: Int) -> String {
        let h = hour % 12 == 0 ? 12 : hour % 12
        let period = hour >= 12 ? "PM" : "AM"
        return "\(h):00 \(period)"
    }
    

    
    // MARK: - Errors
    
    enum AnalysisError: LocalizedError {
        case invalidImage
        case analysisFailed
        
        var errorDescription: String? {
            switch self {
            case .invalidImage: return "Could not process the selected image."
            case .analysisFailed: return "Image analysis failed."
            }
        }
    }
}
