import Foundation
import simd

/// Road and building clearances for procedural vegetation in east/south DEM metres.
struct KareliaRoadMap {
    private let side: Int
    private let extent: Float
    private let offsets: [Int32]
    private let bytes: [UInt8]

    init(data: Data, extent: Float) throws {
        let bytes = [UInt8](data)
        func uint32(_ i: Int) -> Int {
            Int(bytes[i]) | Int(bytes[i+1]) << 8 | Int(bytes[i+2]) << 16 | Int(bytes[i+3]) << 24
        }
        guard bytes.count >= 12, bytes.count < Int(Int32.max), bytes.prefix(4).elementsEqual("KRD1".utf8),
              extent.isFinite, extent > 0, extent <= 128_000,
              uint32(4) == Int(ceil(extent / 64)) else { throw CocoaError(.fileReadCorruptFile) }
        self.extent = extent
        self.bytes = bytes
        side = uint32(4)
        var offsets = [Int32](repeating: 0, count: side * side)
        var i = 12
        for _ in 0..<uint32(8) {
            guard i + 6 <= bytes.count else { throw CocoaError(.fileReadCorruptFile) }
            let cell = uint32(i)
            let count = Int(bytes[i+4]) + Int(bytes[i+5]) * 256
            guard cell < offsets.count, offsets[cell] == 0, count > 0, i + 6 + count*6 <= bytes.count
            else { throw CocoaError(.fileReadCorruptFile) }
            offsets[cell] = Int32(i + 4)
            i += 6 + count*6
        }
        guard i == bytes.count else { throw CocoaError(.fileReadCorruptFile) }
        self.offsets = offsets
    }

    func occupied(east: Float, south: Float, margin: Float) -> Bool {
        let absolute = SIMD2(east, south) + extent / 2
        guard absolute.x >= 0, absolute.y >= 0, absolute.x < extent, absolute.y < extent else { return false }
        let x = Int(absolute.x / 64), z = Int(absolute.y / 64)
        let offset = Int(offsets[z * side + x])
        guard offset > 0 else { return false }
        let local = absolute - SIMD2(Float(x * 64), Float(z * 64)) + 32
        let count = Int(bytes[offset]) + Int(bytes[offset+1]) * 256
        for i in 0..<count {
            let ref = offset + 2 + i*6
            let u = SIMD2(Float(bytes[ref]), Float(bytes[ref+1])) * 0.5
            let v = SIMD2(Float(bytes[ref+2]), Float(bytes[ref+3])) * 0.5 - u
            let t = simd_clamp(simd_dot(local-u, v) / max(0.0001, simd_length_squared(v)), 0, 1)
            let width = Float(bytes[ref+4]) * 0.25 + margin
            if simd_length_squared(local-u-v*t) <= width*width { return true }
        }
        return false
    }
}
