import Foundation

@main struct KareliaGeometryChecks {
    static func main() throws {
        let grid = try KareliaHeightField(extentMeters: 100, side: 2, heights: [10, 20, 30, 80])
        precondition(abs(grid.elevation(east: -50, south: -50) - 10) < 0.0001)
        precondition(abs(grid.elevation(east: 50, south: 50) - 80) < 0.0001)
        precondition(abs(grid.elevation(east: 0, south: 0) - 25) < 0.0001)
        precondition(abs(grid.elevation(east: 25, south: 25) - 52.5) < 0.0001)
        precondition(abs(grid.elevation(east: 500, south: 500) - 80) < 0.0001)
        do {
            _ = try KareliaHeightField(extentMeters: 100, side: 2, heights: [1])
            preconditionFailure("Invalid grid length was accepted")
        } catch {}
        let cover = try KareliaLandcover(extentMeters: 100, width: 2, height: 2, pixels: [2, 1, 5, 3])
        precondition(cover.value(east: -25, south: -25) == 2)
        precondition(cover.value(east: 25, south: -25) == 1)
        precondition(cover.value(east: -25, south: 25) == 5)
        precondition(cover.value(east: 25, south: 25) == 3)
        precondition(cover.value(east: 51, south: 0) == 0)
        print("Karelia geometry: orientation, interpolation, edges and validation verified")
    }
}
