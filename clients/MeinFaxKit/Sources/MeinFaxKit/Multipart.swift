import Foundation

struct MultipartBody {
    let boundary = "MeinFax-" + UUID().uuidString
    private(set) var data = Data()

    var contentType: String { "multipart/form-data; boundary=\(boundary)" }

    mutating func field(_ name: String, _ value: String) {
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
    }

    mutating func file(_ name: String, filename: String, contentType: String, _ bytes: Data) {
        let safe = filename.replacingOccurrences(of: "\"", with: "_").replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(safe)\"\r\n"
               + "Content-Type: \(contentType)\r\n\r\n")
        data.append(bytes)
        append("\r\n")
    }

    mutating func finish() { append("--\(boundary)--\r\n") }

    private mutating func append(_ s: String) { data.append(Data(s.utf8)) }
}
