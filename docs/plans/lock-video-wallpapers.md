# Lock screen video wallpapers

## The spike, in short (2026-11-08)

Prototype in the session scratchpad, `video-spike/`. No repo was touched.

- **The sandbox can convert video, in two stages.**
  - Stage A decodes the user's file into raw frames.
  - Stage B encodes only those raw frames, so the lock plays a clip that no
    process reading user bytes produced.
  - Output: H.264 High, yuv420p, 30 fps, at most 60 s, with audio,
    subtitles, metadata and chapters removed.
- **Today's profile blocks ffmpeg:** threads need `clone`. Allowing
  `clone` only with `CLONE_THREAD` and no `CLONE_NEW*` flags, with `clone3`
  returning ENOSYS, works. fork, vfork, unshare, setns, mount, ptrace and
  bpf stay denied.
- **Cost:** a 3440×1440 60 s clip took 30 s wall with 4 threads (18 + 68 s
  CPU) and peaked at 307 and 783 MB. The output was 72 MB.
- **Playback in Quickshell works:**
  - It loops seamlessly and the first frame arrives about 45 ms after
    `play()`.
  - Errors are clean: a corrupt file gives `errorOccurred`.
  - Hardware decode (VAAPI) costs about 1 % of one core.
- **The risk:** decoding happens inside the shell. A decoder crash kills
  the lock client, and the session stays locked behind a dead screen.

## Decisions (user, 2026-11-08)

1. **Use multithreading** for the conversion.
2. **Clear limits**, shown to the user before anything runs.
3. **Picking a video shows a Convert button first.** Nothing converts on
   its own. The lock never converts.
4. **Play is opt-in** (`motion: "play"`); the default is the still frame.
   With Play off, the lock never decodes video.

## Limits

| | Limit |
|---|---|
| Input file | ≤ 2 GiB; MP4/MOV, MKV, WebM; video codecs H.264, HEVC, VP8, VP9, AV1; input ≤ 7680×4320 |
| Length used | the first 60 s (longer videos are cut, and the card says so) |
| Output | H.264, 30 fps (lower sources keep their rate), the largest connected screen's native size capped at 3840×2160, CRF 23 with a bitrate cap, ≤ 150 MiB, no audio or metadata |
| Jobs | one conversion at a time; cancel any time; at most 3 converted clips kept (oldest evicted) |
| Threads | `min(available cores − 2, 16)`, at idle priority (`nice 19`, idle I/O class) so the desktop stays responsive |
| Time | a 10-minute deadline per job; progress reported per frame |
| Memory | `RLIMIT_AS` per stage, measured (see Progress): stage A 768 MiB + 32 MiB per thread + 4 B per source pixel per decoder thread + 32 B per output pixel; stage B 768 MiB + 32 MiB per thread + 12 B per output pixel × (threads + 12); `glibc.malloc.arena_max=1` |

On this machine (20 threads), 3440×1440 for 60 s takes 12 to 15 s with 16
threads (measured in step 2; the 10 s guess was optimistic).

## Flow

1. **Choosing:** in Lock Studio's background page, "Choose picture or
   video…" uses the portal picker, now with video filters. An Omarchy
   wallpaper that is a video shows the same card.
2. **Probe.** The helper's new `video-probe` kind runs in the stage A
   sandbox. It returns duration, size, codec, a poster frame (sandboxed,
   as today) and whether the input is within limits. Nothing outside the
   sandbox parses the file.
3. **The card** shows:
   - the poster;
   - "4 min 12 s · 3840 × 2160 · HEVC · 412 MB";
   - what will happen: "Uses the first 60 s, scaled to 3440 × 1440,
     30 fps, no sound";
   - the estimated time;
   - a **Convert** button.

   Over a limit, the card says which one, and Convert is disabled.
4. **Convert** runs the helper's `video-convert` kind: stage A pipes into
   stage B, both sandboxed, with progress as frames done out of the total.
   The card shows a progress bar and **Cancel**. Cancelling or an error
   leaves nothing behind.
5. **Done:** "Ready · 72 MB". The **Still / Play** switch becomes
   available (Play marked experimental). Applying saves `motion` with the
   look.
6. **The lock:**
   - **When it plays:** only when `motion` is `play` and a converted clip
     for this exact file (content hash) and screen size exists in the
     helper's cache. Otherwise it shows the poster.
   - **How:** poster first; play only with GPU rendering; give up for the
     rest of the lock after the first error or a 2 s stall.
   - **Pausing:** while blanked, with reduced motion on, when not visible,
     and on battery (`pauseOnBattery`, default true).

## Risks

- **A decoder crash on the lock screen.**
  - **Mitigations:** opt-in Play, our clips only, give up after one error,
    poster first.
  - **Recovery:** Ctrl+Alt+F3, then `loginctl unlock-session`.
- **A kit release affects every foamy plugin.** The new profile is
  additive; existing profiles don't change.
- **Converting is CPU-heavy**, even at idle priority. It never happens
  without the Convert button.

## Manual checks

1. In Lock Studio (it hot-reloads; no new app files), Background → "Choose
   picture or video…", pick a video; check the card and press Convert
   (desktop stays responsive at idle priority; Cancel once to see nothing is
   kept), then Ready, Play (experimental).
2. Preview full screen goes to the running shell's Service.qml: it needs a
   shell running this branch (a shell restart, the user's call). It should
   show the poster, then play within a moment, loop without a seam, and
   hold still with reduced motion or on battery (Pause on battery).
3. Only then a real lock, with the recovery (Ctrl+Alt+F3, `loginctl
   unlock-session`) at hand.
