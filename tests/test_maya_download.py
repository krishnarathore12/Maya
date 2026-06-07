import os
import tempfile

import importlib.util

SPEC = importlib.util.spec_from_file_location(
    "maya_download",
    os.path.join(os.path.dirname(__file__), "..", "maya_download.py"),
)
mod = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(mod)


def test_dir_size_sums_files():
    with tempfile.TemporaryDirectory() as d:
        with open(os.path.join(d, "a"), "wb") as f:
            f.write(b"x" * 100)
        sub = os.path.join(d, "sub")
        os.makedirs(sub)
        with open(os.path.join(sub, "b"), "wb") as f:
            f.write(b"y" * 50)
        assert mod.dir_size(d) == 150


def test_fraction_clamps_and_handles_zero_total():
    assert mod.fraction(0, 0) == 0.0
    assert mod.fraction(50, 100) == 0.5
    assert mod.fraction(200, 100) == 0.999


if __name__ == "__main__":
    test_dir_size_sums_files()
    test_fraction_clamps_and_handles_zero_total()
    print("ALL PASS")
