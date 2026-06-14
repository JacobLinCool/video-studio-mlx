# Recording a website target with Playwright — operational notes

Two things bite every time. Both were learned the hard way; verify, don't assume.

## 1. Coordinate space — footage px == CSS px (no DPR)

Playwright records the video at the **viewport** size. Practical consequences:

- Set `recordVideo: { size: <same as viewport> }`. Then **`boundingBox()` returns
  footage pixels directly** — do **NOT** multiply by `deviceScaleFactor`.
- `deviceScaleFactor: 2` only sharpens the *rendering*; it does **not** enlarge the
  recorded video.
- Setting `recordVideo.size` **larger** than the viewport does **not** scale the page
  up to fill — Playwright renders the page top-left at 1× and **pads the rest black**.
  (This is the trap: you think you got a crisp 2× frame; you got a small frame in a
  black canvas, and every rect is off by 2×.)
- If you deliberately record at a different size, scale rects by
  `recordedSize / viewport` and re-verify.

**Always verify the mapping before recording all scenes** — extract one frame and
overlay a captured rect:

```python
# after recording one scene
subprocess.run(["ffmpeg","-y","-ss","3","-i","scene.mp4","-frames:v","1","f.png"])
im = Image.open("f.png"); d = ImageDraw.Draw(im)
x,y,w,h = rect            # what boundingBox() gave you
d.rectangle([x,y,x+w,y+h], outline=(255,0,0), width=5); im.save("check.png")
# look at check.png: the box must sit exactly on the element. If it's in the black
# void below/right, you fell into the padding trap — set recordVideo.size = viewport.
```

To get **oversampling** for crisp focus zoom, record at a viewport (and
`recordVideo.size`) *larger* than the on-stage card and present a sub-region — NOT by
bumping `deviceScaleFactor`.

## 2. Capture every rect at one settled scroll position

Focus rings are drawn in footage coords and must stay glued as the camera moves. So:
**do all scrolling first → settle → read every `boundingBox()` → then hold.** Never
`scrollIntoView` one element after you've already captured another (it invalidates the
earlier rects). One scroll state per scene.

Context setup that keeps footage clean:

```python
ctx = browser.new_context(viewport=VP, device_scale_factor=2,
        record_video_dir=tmp, record_video_size=VP,           # == viewport
        reduced_motion="reduce", color_scheme="light")
ctx.add_init_script("try{localStorage.setItem('app_token','...')}catch(e){}")  # auto-auth
page.add_style_tag(content="*{caret-color:transparent!important}"
    "*,*::before,*::after{transition:none!important;animation:none!important}"
    "::-webkit-scrollbar{width:0!important;display:none!important}")
```

## 3. Real-model footage — show genuine output, hide the wait

When a scene runs a slow model **live**, record the real flow but compress only the
model-wait windows (the user wants to see it really happen, just not wait 5–16s).

- **Warm the model first** on a throwaway request/event: a cold load can be 10–40× a
  warm call (e.g. a vision-language model ~38s cold → ~5s warm). Record against the
  warmed instance so the on-camera waits are short and uniform.
- **Mark each `click → result` window** in footage time with a monotonic clock taken
  at page start (the small offset vs the true video start is negligible against
  multi-second waits):

```python
t0 = time.monotonic(); page = ctx.new_page()           # footage_time ≈ monotonic − t0
clock = lambda: time.monotonic() - t0
ws = clock(); page.get_by_role("button", name="Run").click()
page.wait_for_selector(".result", timeout=120000)
waits.append((ws, clock()))                             # this window is the model wait
```

- **Time-warp:** keep the action at 1×, compress only the wait windows, then freeze
  the last frame so any scene duration plays out on the result:

```python
# segs = [(start,end,factor)]: factor 1.0 for action, (e-s)/TARGET for each wait
fc  = f"[0:v]split={n}" + "".join(f"[s{i}]" for i in range(n)) + ";"
fc += "".join(f"[s{i}]trim={a}:{b},setpts=(PTS-STARTPTS)/{f}[v{i}];" for i,(a,b,f) in enumerate(segs))
fc += "".join(f"[v{i}]" for i in range(n)) + f"concat=n={n}:v=1[cat];"
fc += "[cat]tpad=stop_mode=clone:stop_duration=26[out]"   # freeze tail
```

- Keep these scenes **plain-play** (no focus camera): the action carries the motion,
  and the result is held for the narration. Word + time the narration over the warped
  clip, and ASR-verify the line lands while the result is on screen.

## Cross-cutting

`tin` is per scene-TYPE, not one rule: hero = pick a still frame; focus-on-tail = use
the held tail; a UI **state-transition** scene (e.g. form → result) = span the
transition and prefer ONE unambiguous focus over fragile second-by-second timing;
plain-play flow = from the start. When precise timing across a transition is fragile
(render jitter), drop to the robust simple framing.

Shell gotchas seen in practice: zsh `noclobber` blocks `>` over an existing file (use
`>|`); `set -e` + `code=$(curl …)` health checks abort when the server isn't up yet
(guard with `|| true`); a `bash run.sh &` launched inside a background tool keeps
running after the tool reports "completed" — poll its log, don't trust the
notification.
