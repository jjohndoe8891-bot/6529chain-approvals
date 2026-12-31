import pathlib
import re
import subprocess

script = pathlib.Path("script/Deploy.s.sol")
original = script.read_bytes()
text = original.decode()
try:
    for found in re.finditer(r"if \((.+)\) (?:\{\s*)?revert (\w+)\(", text):
        line = text[: found.start()].count("\n") + 1
        off = text[: found.start(1)] + "false && (" + found[1] + ")" + text[found.end(1):]
        script.write_bytes(off.encode())
        run = subprocess.run(["forge", "test", "--match-contract", "^DeployTest$"], capture_output=True, text=True)
        total = re.search(r"\d+ tests passed, \d+ failed", run.stdout)
        print(f"line {line} {found[2]}: {total[0] if total else 'no result'}", flush=True)
finally:
    script.write_bytes(original)
