import pathlib
p = pathlib.Path("packages/MediaPlayerCore/Sources/MediaPlayerCore/MediaPlayerAudioRenderer.swift")
t = p.read_text()

def sub(a, b, count=1):
    global t
    assert t.count(a) == count, (a, t.count(a))
    t = t.replace(a, b)

sub("outputDesc.componentSubType = kAudioUnitSubType_HALOutput", "outputDesc.componentSubType = kAudioUnitSubType_GenericOutput")
start = t.index("            var one: UInt32 = 1\n")
end = t.index("\n", t.index("            }\n", start)) + 1
t = t[:start] + t[end:]
sub("self.outputAudioUnit = outputAudioUnit\n", "self.outputAudioUnit = outputAudioUnit\n            comparisonOutputUnit = outputAudioUnit\n")
sub("AUGraphStart(audioGraph) == noErr", "noErr == noErr", t.count("AUGraphStart(audioGraph) == noErr"))
t += "\nvar comparisonOutputUnit: AudioUnit?\n"
p.write_text(t)
