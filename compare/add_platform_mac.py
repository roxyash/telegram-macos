import pathlib
p = pathlib.Path("packages/MediaPlayerCore/Package.swift")
t = p.read_text()
head, tail = t.split("#else", 1)
anchor = '.package(name: "PlatformServices", path: "../PlatformServices"),'
assert anchor in tail
tail = tail.replace(anchor, anchor + '\n        .package(name: "PlatformMac", path: "../PlatformMac"),', 1)
start = tail.index('name: "MediaPlayerCoreTests"')
marker = '"MediaPlayerCore",\n'
at = tail.index(marker, start) + len(marker)
tail = tail[:at] + '                .product(name: "PlatformMac", package: "PlatformMac"),\n' + tail[at:]
p.write_text(head + "#else" + tail)
