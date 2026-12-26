.PHONY: test landscape-check karelia-check karelia-shader-check
KARELIA_PYTHON ?= python3

test:
	cd Tools && PYTHONDONTWRITEBYTECODE=1 python3 -m unittest -v test_geometry test_resources test_flight_hud

# Set LANDSCAPE_CHECK_BIN to a binary path on the selected build volume.
landscape-check:
	test -n "$(LANDSCAPE_CHECK_BIN)"
	swiftc Sources/macOS/LandscapeGeometry.swift Tools/LandscapeGeometryChecks.swift -o "$(LANDSCAPE_CHECK_BIN)"
	"$(LANDSCAPE_CHECK_BIN)"

karelia-shader-check:
	xcrun --sdk iphoneos metal -fsyntax-only Tools/KareliaFirFacingChecks.metal
	xcrun --sdk macosx metal -fsyntax-only Tools/KareliaFirFacingChecks.metal

# Set KARELIA_CHECK_BIN to a binary path on the selected build volume.
karelia-check:
	test -n "$(KARELIA_CHECK_BIN)"
	swiftc Sources/Shared/KareliaGeometry.swift Sources/Shared/KareliaRoadMap.swift Sources/KareliaApp/KareliaFlightCamera.swift Sources/KareliaApp/KareliaSceneryPreparation.swift Tools/KareliaGeometryChecks.swift -o "$(KARELIA_CHECK_BIN)"
	"$(KARELIA_CHECK_BIN)"
	cd Tools/karelia && PYTHONDONTWRITEBYTECODE=1 $(KARELIA_PYTHON) -m unittest -v test_canopy_core test_canopy test_landcover test_lake test_relief test_waterline test_transport
