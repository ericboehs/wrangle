import assert from "node:assert/strict";
import test from "node:test";
import { duration, parseVtt, seconds, timestamp, videoUrl } from "../extensions/lib/youtube.ts";

test("accepts seconds and minute or hour offsets, including VTT fractions", () => {
  assert.equal(seconds(0), 0);
  assert.equal(seconds("65.25"), 65.25);
  assert.equal(seconds("90:02"), 5402);
  assert.equal(seconds("01:02:03.456"), 3723.456);
  for (const bad of [-1, Infinity, NaN, "", "1:60", "1:60:00", "1:2", "1.5:20", "10s", "1:02:03:04"]) {
    assert.throws(() => seconds(bad), /Invalid time/);
  }
});

test("durations show total minutes and seconds, distinguishing missing from zero", () => {
  assert.equal(timestamp(5.9), "0:05");
  assert.equal(duration(3601), "60:01 (3601s)");
  assert.equal(duration(0), "0:00 (0s)");
  assert.equal(duration(null), "unknown duration");
});

test("canonicalizes only YouTube videos, stripping playlist and tracking parameters", () => {
  const id = "aqz-KE-bpKQ";
  const watch = `https://www.youtube.com/watch?v=${id}`;
  for (const input of [id, `${watch}&list=abc`, `https://youtu.be/${id}?t=5`, `https://m.youtube.com/shorts/${id}`]) {
    assert.equal(videoUrl(input), watch);
  }
  for (const bad of ["", "too-short", "https://notyoutube.com/watch?v=" + id, "https://youtube.com.example/watch?v=" + id,
    "https://youtube.com@evil.example/" + id, "file://youtube.com/watch?v=" + id, "https://youtu.be/not-an-id"]) {
    assert.throws(() => videoUrl(bad), /YouTube/);
  }
});

test("rolling captions retain first timestamps, later repetitions and decoded text", () => {
  const vtt = `WEBVTT
Kind: captions

1
00:00:01.100 --> 00:00:02.000 align:start position:0%
Hello<00:00:01.300><c> there</c>

00:00:02.000 --> 00:00:03.000
Hello there
A &amp; B

00:00:03.000 --> 00:00:04.000
A &amp; B

00:04.000 --> 00:05.000
A &amp; B
Hello there
`;
  assert.deepEqual(parseVtt(vtt.replaceAll("\n", "\r\n")), [
    { time: 1.1, text: "Hello there" }, { time: 2, text: "A & B" }, { time: 4, text: "Hello there" },
  ]);
  assert.deepEqual(parseVtt("WEBVTT\n"), []);
});
