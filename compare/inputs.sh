set -ex
cd "$RUNNER_TEMP/in"
say -o voice.aiff "This is a voice message that is played through the old path and through the new path. Every sample has to match, at normal speed, at one and a half, and at double speed, and after every seek. One two three four five six seven eight nine ten."
afconvert -f WAVE -d LEI16@48000 -c 1 voice.aiff voice48.wav
afconvert -f caff -d opus@48000 -c 1 voice48.wav voice.caf
afconvert -f WAVE -d LEI16@44100 -c 1 voice.caf voice44.wav
python3 -B -I - <<'PY'
import array, math, wave
with wave.open("music.wav", "wb") as out:
    out.setnchannels(2)
    out.setsampwidth(2)
    out.setframerate(44100)
    samples = array.array("h")
    for i in range(44100 * 10):
        t = i / 44100
        samples.append(int(13000 * math.sin(2 * math.pi * (220 + 40 * t) * t)))
        samples.append(int(9800 * math.sin(2 * math.pi * 330 * t) + 3200 * math.sin(2 * math.pi * 1870 * t)))
    out.writeframes(samples.tobytes())
PY
afconvert -f m4af -d aac -b 192000 music.wav music.m4a
afconvert -f WAVE -d LEI16@44100 -c 2 music.m4a music44.wav
python3 -B -I - <<'PY'
import array, wave
for name, channels in (("voice", 1), ("music", 2)):
    with wave.open(name + "44.wav", "rb") as source:
        assert source.getnchannels() == channels and source.getframerate() == 44100
        data = array.array("h", source.readframes(source.getnframes()))
    if channels == 1:
        data = array.array("h", (v for s in data for v in (s, s)))
    wanted = 44100 * 10 * 2
    while len(data) < wanted:
        data += data
    del data[wanted:]
    open(name + ".pcm", "wb").write(data.tobytes())
PY
afinfo voice.caf
afinfo music.m4a
ls -l
