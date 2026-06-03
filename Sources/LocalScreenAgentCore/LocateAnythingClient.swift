import CoreGraphics
import Foundation

struct GroundingBox {
    let x1: CGFloat
    let y1: CGFloat
    let x2: CGFloat
    let y2: CGFloat

    var rect: CGRect {
        CGRect(x: x1, y: y1, width: x2 - x1, height: y2 - y1)
    }
}

struct GroundingPoint {
    let x: CGFloat
    let y: CGFloat

    var point: CGPoint {
        CGPoint(x: x, y: y)
    }
}

struct GroundingResult {
    let answer: String
    let boxes: [GroundingBox]
    let points: [GroundingPoint]
}

protocol GroundingClient {
    func locateGUI(pngData: Data, phrase: String, outputType: String) async throws -> GroundingResult
}

struct LocateAnythingConfiguration {
    let requestTimeoutSeconds: Double
    let baseURL: String
    let groundingTemperature: Double
    let groundingGenerationMode: String
    let groundingMaxNewTokens: Int
}

final class LocateAnythingClient: GroundingClient {
    private let configuration: LocateAnythingConfiguration

    init(configuration: LocateAnythingConfiguration) {
        self.configuration = configuration
    }

    func locateGUI(pngData: Data, phrase: String, outputType: String) async throws -> GroundingResult {
        guard !configuration.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AgentError.configuration("LocateAnything endpoint is required.")
        }

        let requestURL = try predictUploadURL(from: configuration.baseURL)
        let boundary = "local-screen-agent-\(UUID().uuidString)"
        var request = URLRequest(url: requestURL)
        request.httpMethod = "POST"
        request.timeoutInterval = configuration.requestTimeoutSeconds
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = makeMultipartBody(
            boundary: boundary,
            fields: [
                "task": "ground_gui",
                "phrase": phrase,
                "output_type": outputType,
                "generation_mode": configuration.groundingGenerationMode,
                "max_new_tokens": String(configuration.groundingMaxNewTokens),
                "temperature": String(configuration.groundingTemperature),
            ],
            fileField: "image",
            filename: "screen.png",
            mimeType: "image/png",
            fileData: pngData
        )

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw AgentError.network("LocateAnything call returned a non-HTTP response.")
        }

        guard (200..<300).contains(httpResponse.statusCode) else {
            let responseBody = String(data: data, encoding: .utf8) ?? "<non-utf8 response>"
            throw AgentError.network("LocateAnything call failed with HTTP \(httpResponse.statusCode): \(responseBody)")
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AgentError.network("LocateAnything response was not a JSON object.")
        }

        return GroundingResult(
            answer: json["answer"] as? String ?? "",
            boxes: parseBoxes(json["boxes"]),
            points: parsePoints(json["points"])
        )
    }

    private func predictUploadURL(from rawBaseURL: String) throws -> URL {
        guard var url = URL(string: rawBaseURL) else {
            throw AgentError.configuration("Invalid `groundingBaseURL`: \(rawBaseURL)")
        }

        if url.path.hasSuffix("/predict-upload") {
            return url
        }

        url.appendPathComponent("predict-upload")
        return url
    }

    private func makeMultipartBody(
        boundary: String,
        fields: [String: String],
        fileField: String,
        filename: String,
        mimeType: String,
        fileData: Data
    ) -> Data {
        var body = Data()

        for (name, value) in fields {
            append("--\(boundary)\r\n", to: &body)
            append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n", to: &body)
            append("\(value)\r\n", to: &body)
        }

        append("--\(boundary)\r\n", to: &body)
        append("Content-Disposition: form-data; name=\"\(fileField)\"; filename=\"\(filename)\"\r\n", to: &body)
        append("Content-Type: \(mimeType)\r\n\r\n", to: &body)
        body.append(fileData)
        append("\r\n--\(boundary)--\r\n", to: &body)
        return body
    }

    private func append(_ string: String, to data: inout Data) {
        data.append(Data(string.utf8))
    }

    private func parseBoxes(_ rawValue: Any?) -> [GroundingBox] {
        guard let rawBoxes = rawValue as? [[String: Any]] else {
            return []
        }

        return rawBoxes.compactMap { item in
            guard let x1 = number("x1", in: item),
                  let y1 = number("y1", in: item),
                  let x2 = number("x2", in: item),
                  let y2 = number("y2", in: item) else {
                return nil
            }
            return GroundingBox(x1: x1, y1: y1, x2: x2, y2: y2)
        }
    }

    private func parsePoints(_ rawValue: Any?) -> [GroundingPoint] {
        guard let rawPoints = rawValue as? [[String: Any]] else {
            return []
        }

        return rawPoints.compactMap { item in
            guard let x = number("x", in: item),
                  let y = number("y", in: item) else {
                return nil
            }
            return GroundingPoint(x: x, y: y)
        }
    }

    private func number(_ key: String, in dictionary: [String: Any]) -> CGFloat? {
        if let value = dictionary[key] as? Double {
            return CGFloat(value)
        }
        if let value = dictionary[key] as? Int {
            return CGFloat(value)
        }
        if let value = dictionary[key] as? NSNumber {
            return CGFloat(value.doubleValue)
        }
        return nil
    }
}
