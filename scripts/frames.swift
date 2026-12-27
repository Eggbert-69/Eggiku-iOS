// Finds each stretch of movement in a recording and lays its frames out on one sheet.
import AVFoundation
import AppKit

let arguments = CommandLine.arguments
let asset = AVURLAsset(url: URL(fileURLWithPath: arguments[1]))
let track = try await asset.loadTracks(withMediaType: .video)[0]
let reader = try AVAssetReader(asset: asset)
let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
reader.add(output)
reader.startReading()

let context = CIContext()
let tile = CGSize(width: 233, height: 339)
func gray(_ image: CGImage) -> [UInt8] {
    var pixels = [UInt8](repeating: 0, count: 48 * 70)
    let small = CGContext(data: &pixels, width: 48, height: 70, bitsPerComponent: 8, bytesPerRow: 48, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
    small.draw(image, in: CGRect(x: 0, y: 0, width: 48, height: 70))
    return pixels
}
struct Frame { var time: Double; var image: CGImage }
var groups: [[Frame]] = []
var last: [UInt8]?
var total = 0
while let sample = output.copyNextSampleBuffer() {
    guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
    total += 1
    let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
    let full = CIImage(cvPixelBuffer: buffer)
    let small = full.transformed(by: CGAffineTransform(scaleX: tile.width / full.extent.width, y: tile.height / full.extent.height))
    guard let image = context.createCGImage(small, from: CGRect(origin: .zero, size: tile)) else { continue }
    let now = gray(image)
    let change = last.map { zip($0, now).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } } ?? Int.max
    guard Double(change) / Double(now.count) > 0.25 else { continue }
    last = now
    if let end = groups.last?.last?.time, time - end < 0.8 { groups[groups.count - 1].append(Frame(time: time, image: image)) } else { groups.append([Frame(time: time, image: image)]) }
}
print("frames \(total), stretches \(groups.count)")
for (index, group) in groups.enumerated() {
    let gaps = zip(group, group.dropFirst()).map { $1.time - $0.time }
    print(index, "start", String(format: "%.2f", group[0].time), "frames", group.count, "length", String(format: "%.2f", group.last!.time - group[0].time), "longest gap", String(format: "%.3f", gaps.max() ?? 0))
    guard group.count > 2 else { continue }
    let every = max(1, (group.count + 39) / 40)
    let shown = group.enumerated().filter { $0.offset % every == 0 }.map(\.element), columns = 10, rows = (shown.count + columns - 1) / columns
    let sheet = CGContext(data: nil, width: columns * Int(tile.width), height: rows * Int(tile.height + 16), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    NSGraphicsContext.current = NSGraphicsContext(cgContext: sheet, flipped: false)
    for (i, frame) in shown.enumerated() {
        let x = CGFloat(i % columns) * tile.width, y = CGFloat(rows - 1 - i / columns) * (tile.height + 16)
        sheet.draw(frame.image, in: CGRect(x: x + 2, y: y, width: tile.width - 4, height: tile.height))
        (String(format: "%.3f", frame.time - group[0].time) as NSString).draw(at: CGPoint(x: x + 4, y: y + tile.height), withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.white])
    }
    let data = NSBitmapImageRep(cgImage: sheet.makeImage()!).representation(using: .jpeg, properties: [.compressionFactor: 0.7])!
    try data.write(to: URL(fileURLWithPath: arguments[2]).appendingPathComponent(String(format: "tour-%02d.jpg", index)))
}
