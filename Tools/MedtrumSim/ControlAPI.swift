import Foundation

/// A small HTTP server on the loopback interface, for the rig: what the patch is doing, and a few things to do to it.
/// The same paths as medtrum-sim's (`GET /status`, `POST /patch`), so the rig's scripts work with either.
final class ControlAPI {
    typealias Handler = (_ method: String, _ path: String, _ query: [String: String]) -> (Int, Any)

    private let port: UInt16
    private let handler: Handler

    init(port: UInt16, handler: @escaping Handler) {
        self.port = port
        self.handler = handler
    }

    func start() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(fd, 8) == 0 else {
            throw SimulatorError("control API: cannot listen on 127.0.0.1:\(port): \(String(cString: strerror(errno)))")
        }
        log("api: listening on 127.0.0.1:\(port)")
        Thread.detachNewThread { [handler] in
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 {
                    continue
                }
                Self.serve(client, handler)
            }
        }
    }

    private static func serve(_ fd: Int32, _ handler: Handler) {
        defer { close(fd) }
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var request = Data()
        var chunk = [UInt8](repeating: 0, count: 8192)
        while request.range(of: Data("\r\n\r\n".utf8)) == nil, request.count < 65536 {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 {
                return
            }
            request.append(contentsOf: chunk[0 ..< n])
        }
        guard let head = String(data: request, encoding: .utf8)?.components(separatedBy: "\r\n").first else {
            return
        }
        let parts = head.split(separator: " ")
        guard parts.count >= 2 else {
            return
        }
        let method = String(parts[0])
        let target = URLComponents(string: String(parts[1]))
        var query: [String: String] = [:]
        for item in target?.queryItems ?? [] {
            query[item.name] = item.value ?? ""
        }

        let (status, body) = handler(method, target?.path ?? "/", query)
        let json = (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .prettyPrinted])) ?? Data("{}".utf8)
        let reason = status == 200 ? "OK" : status == 404 ? "Not Found" : "Bad Request"
        let header = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\n" +
            "Content-Length: \(json.count + 1)\r\nConnection: close\r\n\r\n"
        let response = Data(header.utf8) + json + Data([0x0A])
        response.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let n = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if n <= 0 {
                    return
                }
                offset += n
            }
        }
    }
}
