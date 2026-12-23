import pathlib, re

changed = 0
for path in pathlib.Path(".").glob("**/Package.swift"):
    if ".build" in path.parts:
        continue
    text = path.read_text()
    new = re.sub(r'\.macOS\((?:\.v10_\d+|\.v11|"1[01](?:\.\d+)*")\)', '.macOS("12.0")', text)
    if "platforms:" not in new:
        new = re.sub(r'(Package\(\s*name:\s*"[^"]*",)(?!\s*defaultLocalization)', r'\1 platforms: [.macOS("12.0")],', new)
    if new != text:
        path.write_text(new)
        changed += 1
print("raised the deployment target in", changed, "manifests")
