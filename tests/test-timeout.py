"""Check timeout behavior without ADB or boards."""
import pathlib
import subprocess
import time

source = (pathlib.Path(__file__).resolve().parent.parent / "uno-q-update.sh").read_text()
function = "run_with_timeout() {" + source.split("run_with_timeout() {", 1)[1].split("\n}", 1)[0] + "\n}\n"

started = time.monotonic()
result = subprocess.run(
    ["bash", "-c", function + "printf input | run_with_timeout 60 cat | cat"],
    capture_output=True, text=True, timeout=4,
)
assert result.returncode == 0 and result.stdout == "input", result
assert time.monotonic() - started < 4

result = subprocess.run(
    ["bash", "-c", function + "run_with_timeout 1 sleep 30"],
    capture_output=True, text=True, timeout=5,
)
assert result.returncode != 0, result
assert "Command timed out" in result.stderr, result
print("Timeout and stdin checks passed.")
