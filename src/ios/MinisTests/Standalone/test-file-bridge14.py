#!/usr/bin/env python3
"""file-bridge14 contract audit + POSIX FD probe (not a device test)."""
from pathlib import Path
import hashlib
import os
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[4]

def read(rel):
    return (ROOT / rel).read_text(encoding="utf-8")

native_runtime = read("src/ios/DevelopmentKit/DevelopmentNativeExecution.swift")
native_input = read("src/ios/DevelopmentKit/DevelopmentNativeInput.swift")
runner = read("DevKit/Apelin/Apelind/Session/Agent/AgentRunCode.swift")
native_task = read("DevKit/Apelin/Apelind/Session/Agent/NativeExecution.swift")
router = read("src/ios/Agent/ISH/MinisFsRouter.swift")

checks = {
    "nativeRunStart advertises the output name and target": '"asRoot", "input", "outputName", "outputTarget"]' in native_runtime,
    "output target is limited to the two session buckets": '["attachments", "workspace"].contains(outputTarget)' in native_runtime,
    "a manual principal publishes into the shared area": 'sid == "manual"' in native_runtime and 'AIChatViewModel.minisSharedPersistentDir.appendingPathComponent(target' in native_runtime,
    "manual runs no longer reject a named output": 'sid != "manual"' not in native_runtime,
    "output descriptor travels beside the input descriptor": '(input.map { [$0] } ?? []) + (outputResource.map { [$0.descriptor] } ?? [])' in native_runtime,
    "app caps the staged output file": 'maxOutputBytes: off_t = 200 * 1024 * 1024' in native_runtime,
    "published link is only attached on task success": 'object["publishedOutput"] = published' in native_runtime,
    "runner maps input to stdin and FD3": 'posix_spawn_file_actions_adddup2(&actions, inherited, 3)' in runner,
    "runner maps output to FD4": 'posix_spawn_file_actions_adddup2(&actions, $0, 4)' in runner,
    "runner truncates an oversized output": 'ftruncate(output.rawValue, 50 * 1024 * 1024)' in runner,
    "tool keys are a closed whitelist": 'Set(fields.keys).isSubset(of: allowed)' in native_runtime,
    "sid router maps workspace by actual sid": '.appendingPathComponent(sid, isDirectory: true)' in router and '"workspace"' in router,
}
for label, ok in checks.items():
    print(("PASS" if ok else "FAIL") + " source: " + label)
if not all(checks.values()):
    raise SystemExit("source contract changed; review this audit")

# Real POSIX descriptor probe: a child writes one bounded payload through an
# inherited FD 4 into a caller-selected per-session staging file. The probe
# validates primitive semantics only; it does not execute Apelin/iOS code.
payload = (b"file-bridge14\x00" + bytes(range(256))) * 1024
limit = 50 * 1024 * 1024
assert len(payload) < limit
with tempfile.TemporaryDirectory(prefix="file-bridge14-") as tmp:
    base = Path(tmp)
    sid_a = base / "minis" / "sid-A" / "attachments" / "upload"
    sid_b = base / "minis" / "sid-B" / "attachments" / "upload"
    sid_a.mkdir(parents=True)
    sid_b.mkdir(parents=True)
    staged = sid_a / ".artifact.part"
    fd = os.open(staged, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    os.dup2(fd, 4, inheritable=True)
    if fd != 4:
        os.close(fd)
    child = "import os; d=(b'file-bridge14\\x00'+bytes(range(256)))*1024; n=os.write(4,d); os.fsync(4); assert n==len(d)"
    subprocess.run(["python3", "-c", child], check=True, pass_fds=(4,))
    os.close(4)
    expected = hashlib.sha256(payload).hexdigest()
    actual = hashlib.sha256(staged.read_bytes()).hexdigest()
    assert actual == expected
    final = sid_a / "report.zip"
    os.replace(staged, final)
    assert final.stat().st_size == len(payload)
    assert hashlib.sha256(final.read_bytes()).hexdigest() == expected
    assert not (sid_b / "report.zip").exists()
    try:
        os.open(final, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    except FileExistsError:
        exclusive = True
    else:
        exclusive = False
    assert exclusive
    print(f"PASS POSIX FD4 probe: bytes={len(payload)} sha256={expected} atomic-rename=ok exclusive-create=ok sid-isolation=ok")
print("LIMIT: POSIX probe is not daemon, app runtime, browser, or device validation.")
