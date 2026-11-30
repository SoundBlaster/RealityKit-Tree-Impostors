.PHONY: test landscape-check

test:
	cd Tools && PYTHONDONTWRITEBYTECODE=1 python3 -m unittest -v test_geometry test_resources

# Set LANDSCAPE_CHECK_BIN to a binary path on the selected build volume.
landscape-check:
	test -n "$(LANDSCAPE_CHECK_BIN)"
	swiftc Sources/macOS/LandscapeGeometry.swift Tools/LandscapeGeometryChecks.swift -o "$(LANDSCAPE_CHECK_BIN)"
	"$(LANDSCAPE_CHECK_BIN)"
