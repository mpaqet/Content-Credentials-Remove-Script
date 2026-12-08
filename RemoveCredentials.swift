import Foundation
import AppKit

// Offline, lossless C2PA removal for JPEG and ISO BMFF video/audio containers.
// Replace each recognized C2PA UUID box with an equal-length, zero-filled
// `free` box. Never shift media bytes or rewrite track/sample tables.
struct Failure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}
struct Box { let start: Int; let size: Int; let header: Int; let type: String }
let c2pa = Data([0xd8,0xfe,0xc3,0xd6,0x1b,0x0e,0x48,0x3c,0x92,0x97,0x58,0x28,0x87,0x7e,0xc4,0x81])
let containers: Set<String> = ["moov", "trak", "mdia", "minf", "stbl", "udta", "meta", "moof", "traf", "mfra", "edts", "dinf"]
func number(_ data: Data, _ at: Int, _ count: Int) -> UInt64 {
    data[at..<at+count].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
}
func scan(_ data: Data, _ start: Int, _ end: Int, _ depth: Int = 0) throws -> [Box] {
    guard depth < 32 else { throw Failure("Container nesting is too deep.") }
    var at = start
    var result: [Box] = []
    while at < end {
        guard end - at >= 8 else { throw Failure("Truncated container header at byte \(at).") }
        var size = number(data, at, 4)
        let type = String(bytes: data[at+4..<at+8], encoding: .isoLatin1) ?? ""
        var header = 8
        if size == 1 {
            guard end - at >= 16 else { throw Failure("Truncated extended header.") }
            size = number(data, at+8, 8); header = 16
        } else if size == 0 { size = UInt64(end-at) }
        guard size >= UInt64(header), size <= UInt64(end-at) else { throw Failure("Invalid container size at byte \(at).") }
        let box = Box(start: at, size: Int(size), header: header, type: type)
        if type == "uuid" {
            guard box.size >= header+16 else { throw Failure("Truncated UUID box.") }
            if data[at+header..<at+header+16] == c2pa { result.append(box) }
        } else if containers.contains(type) {
            let childStart = at+header+(type == "meta" ? 4 : 0)
            guard childStart <= at+Int(size) else { throw Failure("Truncated metadata header.") }
            result += try scan(data, childStart, at+Int(size), depth+1)
        }
        at += Int(size)
    }
    return result
}

// Walk every JPEG scan, respecting byte stuffing and restart markers. Select
// only JPEG XT APP11 packets belonging to a C2PA JUMBF manifest store.
func jpegCredentials(_ data: Data) throws -> [Range<Int>] {
    guard data.count >= 4, data[0] == 0xff, data[1] == 0xd8 else { throw Failure("Invalid JPEG signature.") }
    let storeType = Data([0x63,0x32,0x70,0x61,0x00,0x11,0x00,0x10,0x80,0x00,0x00,0xaa,0x00,0x38,0x9b,0x71])
    var groups: [UInt64: (header: Data, sequence: UInt64, credential: Bool)] = [:]
    var ranges: [Range<Int>] = []
    var at = 2
    var entropy = false
    var sawScan = false
    while at < data.count {
        if entropy {
            while at < data.count {
                if data[at] != 0xff { at += 1; continue }
                var next = at+1
                while next < data.count && data[next] == 0xff { next += 1 }
                guard next < data.count else { throw Failure("Truncated JPEG scan.") }
                if data[next] == 0 || (0xd0...0xd7).contains(data[next]) { at = next+1; continue }
                break
            }
        }
        let wasEntropy = entropy
        entropy = false
        let start = at
        guard at < data.count, data[at] == 0xff else { throw Failure("Invalid JPEG marker.") }
        while at < data.count && data[at] == 0xff { at += 1 }
        guard at < data.count else { throw Failure("Truncated JPEG marker.") }
        let marker = data[at]; at += 1
        if marker == 0xd9 {
            guard sawScan else { throw Failure("JPEG contains no image scan.") }
            return ranges
        }
        if marker == 0x01 { entropy = wasEntropy; continue }
        guard marker != 0 && marker != 0xd8 && !(0xd0...0xd7).contains(marker), data.count-at >= 2 else { throw Failure("Invalid JPEG segment.") }
        let length = Int(number(data, at, 2))
        guard length >= 2, length <= data.count-at else { throw Failure("Truncated JPEG segment.") }
        let payload = at+2
        let end = at+length
        if marker == 0xeb, end-payload >= 16, data[payload..<payload+2] == Data([0x4a,0x50]) {
            let instance = number(data, payload+2, 2)
            let sequence = number(data, payload+4, 4)
            let boxStart = payload+8
            let extended = number(data, boxStart, 4) == 1
            let headerSize = extended ? 16 : 8
            guard end-boxStart >= headerSize else { throw Failure("Truncated JPEG XT header.") }
            let header = Data(data[boxStart..<boxStart+headerSize])
            if sequence == 1 {
                let description = boxStart+headerSize
                var credential = false
                if data[boxStart+4..<boxStart+8] == Data("jumb".utf8), end-description >= 8 {
                    let descriptionSize = number(data, description, 4)
                    let descriptionHeader = descriptionSize == 1 ? 16 : 8
                    let uuidStart = description+descriptionHeader
                    if data[description+4..<description+8] == Data("jumd".utf8), end-uuidStart >= 17,
                       data[uuidStart..<uuidStart+16] == storeType {
                        // A manifest store carries the C2PA type UUID. Reject a
                        // damaged description rather than claiming no credentials.
                        guard end-uuidStart >= 22, data[uuidStart+16] & 2 != 0,
                              data[uuidStart+17..<uuidStart+22] == Data([0x63,0x32,0x70,0x61,0]) else {
                            throw Failure("Malformed JPEG C2PA description.")
                        }
                        credential = true
                    }
                }
                groups[instance] = (header, sequence, credential)
                if credential { ranges.append(start..<end) }
            } else if let group = groups[instance], group.credential {
                guard sequence == group.sequence+1, header == group.header else { throw Failure("Invalid JPEG C2PA continuation.") }
                ranges.append(start..<end)
                groups[instance] = (header, sequence, true)
            }
        }
        at = end
        if marker == 0xda { sawScan = true; entropy = true }
        if marker == 0xdc { entropy = wasEntropy }
    }
    throw Failure("JPEG is missing its end marker.")
}

func credentialCount(_ data: Data, jpeg: Bool) throws -> Int {
    if jpeg { return try jpegCredentials(data).count }
    return try scan(data, 0, data.count).count
}

func clean(_ input: URL, outputDirectory: URL?) throws -> String {
    let name = input.lastPathComponent
    let jpeg = ["jpg", "jpeg"].contains(input.pathExtension.lowercased())
    guard jpeg || ["mp4", "mov", "m4v", "m4a"].contains(input.pathExtension.lowercased()) else {
        throw Failure("\(name): unsupported format (use JPG, JPEG, MP4, MOV, M4V, or M4A).")
    }
    let attributes = try FileManager.default.attributesOfItem(atPath: input.path)
    guard attributes[.type] as? FileAttributeType == .typeRegular else { throw Failure("\(name): select a regular file.") }
    var data = try Data(contentsOf: input)
    guard data.count >= 8 else { throw Failure("\(name): file is too short.") }
    let count: Int
    if jpeg {
        let ranges = try jpegCredentials(data)
        count = ranges.count
        for range in ranges.reversed() { data.removeSubrange(range) }
    } else {
        let boxes = try scan(data, 0, data.count)
        count = boxes.count
        for box in boxes {
            data.replaceSubrange(box.start+4..<box.start+8, with: Data("free".utf8))
            data.resetBytes(in: box.start+box.header..<box.start+box.size)
        }
    }
    guard count > 0 else { return "\(name): no embedded C2PA credentials found; no copy created." }
    guard try credentialCount(data, jpeg: jpeg) == 0 else { throw Failure("Removal verification failed.") }
    let directory = outputDirectory ?? input.deletingLastPathComponent()
    let stem = input.deletingPathExtension().lastPathComponent + " - no credentials"
    // Exclusive reservation prevents overwriting existing files, including races.
    var output: URL?
    for index in 0..<10000 {
        let suffix = index == 0 ? "" : " (\(index+1))"
        let candidate = directory.appendingPathComponent(stem+suffix+"."+input.pathExtension)
        let fd = open(candidate.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        if fd >= 0 { close(fd); output = candidate; break }
        if errno != EEXIST { throw Failure("Cannot create output in \(directory.path): \(String(cString: strerror(errno)))") }
    }
    guard let output else { throw Failure("Too many existing output copies.") }
    do {
        try data.write(to: output, options: .atomic)
        let verified = try Data(contentsOf: output, options: .mappedIfSafe)
        guard verified == data, try credentialCount(verified, jpeg: jpeg) == 0 else { throw Failure("Saved copy failed verification.") }
    } catch {
        try? FileManager.default.removeItem(at: output)
        throw error
    }
    return "\(name): removed \(count) C2PA \(jpeg ? "JPEG segment(s)" : "container(s)"). Saved \(output.lastPathComponent)"
}

var arguments = Array(CommandLine.arguments.dropFirst())
let ui = arguments.first == "--ui"
if ui { arguments.removeFirst() }
var directory: URL?
if arguments.first == "--output-dir" {
    guard arguments.count >= 3 else { fputs("Missing output directory or input file.\n", stderr); exit(2) }
    directory = URL(fileURLWithPath: arguments[1], isDirectory: true)
    arguments.removeFirst(2)
}
if arguments.first == "--" { arguments.removeFirst() }
if arguments.isEmpty {
    print("Usage: remove-content-credentials [--ui] [--output-dir DIRECTORY] [--] FILE ...")
    exit(2)
}
var messages: [String] = []
var failed = false
for path in arguments {
    do { messages.append(try clean(URL(fileURLWithPath: path), outputDirectory: directory)) }
    catch { failed = true; messages.append("\(URL(fileURLWithPath: path).lastPathComponent): \(error.localizedDescription)") }
}
print(messages.joined(separator: "\n"))
if ui {
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApplication.shared.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.messageText = failed ? "Content Credentials: some files need attention" : "Content Credentials"
    alert.informativeText = messages.joined(separator: "\n\n")
    alert.alertStyle = failed ? .warning : .informational
    alert.addButton(withTitle: "OK")
    alert.runModal()
}
exit(failed ? 1 : 0)
