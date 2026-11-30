.PHONY: test

test:
	cd Tools && PYTHONDONTWRITEBYTECODE=1 python3 -m unittest -v test_geometry test_resources
