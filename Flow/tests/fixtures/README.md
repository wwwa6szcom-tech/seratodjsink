# Synthetic tagged audio fixture

`tagged-tone.mp3` is an original, generated 5-second 440 Hz sine wave with
synthetic metadata. It is not a commercial song or sample. It is included
under the project's MIT license for reproducible decoder/tag tests.

Generate it using a development FFmpeg with the MP3 encoder (the shipped
read-only FFmpeg intentionally does not need an MP3 encoder):

```sh
ffmpeg -v error -f lavfi -i 'sine=frequency=440:sample_rate=8000:duration=5' \
  -c:a libmp3lame -b:a 8k -metadata 'title=Test Song' \
  -metadata 'artist=Test Artist' -metadata 'genre=Trap' \
  -metadata 'TBPM=130' -metadata 'TKEY=8A' tagged-tone.mp3
```

The tests copy this fixture to a temporary directory and verify that analysis
does not modify its bytes.
