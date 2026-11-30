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
        let shares = cover.areaPercentages()
        precondition(shares.count == 7 && shares[1] == 25 && shares[2] == 25 && shares[3] == 25 && shares[5] == 25)
        precondition(shares[0] == 0 && shares[4] == 0 && shares[6] == 0)
        let unknown = try KareliaLandcover(extentMeters: 100, width: 2, height: 2, pixels: [0, 0, 2, 2])
        precondition(unknown.areaPercentages()[0] == 50 && unknown.areaPercentages()[2] == 50)
        print("Karelia geometry: orientation, interpolation, edges and validation verified")
    }
}
