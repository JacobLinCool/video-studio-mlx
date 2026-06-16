#!/usr/bin/env python3
"""Compose a narrated demo video from a storyboard + narration manifest.

Frames app footage on a gradient stage, burns Pillow caption PNGs (no ffmpeg
drawtext needed), slow-zooms hero shots, xfades scenes, and lays the narration
on the timeline derived from the Studio API's measured segment durations.

Usage:
  compose.py <storyboard.json>            # build the whole video
  compose.py <storyboard.json> <name>...  # build only those scene clips (preview)
  compose.py <storyboard.json> stage      # just the gradient stage

Requires: narration/manifest.json (run generate_narration.py first) and one
footage clip per scene. ffmpeg with zoompan/xfade/gblur; Pillow.
"""
import json, os, subprocess, sys
from PIL import Image, ImageDraw, ImageFont, ImageFilter
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from emit_track import track_to_effects

SF = "/System/Library/Fonts/SFNS.ttf"


def font(size, bold=False):
    f = ImageFont.truetype(SF, size)
    if bold:
        for name in ("Bold", "Semibold"):
            try:
                f.set_variation_by_name(name); break
            except Exception:
                pass
    return f


class Composer:
    def __init__(self, cfg_path):
        self.cfg = json.load(open(cfg_path))
        self.work = os.path.dirname(os.path.abspath(cfg_path))
        c = self.cfg
        self.W, self.H = c.get("width", 1920), c.get("height", 1080)
        self.FPS = c.get("fps", 30)
        self.T = c.get("xfade", 0.6)
        self.lead = c.get("lead", 0.8)
        a = c.get("app", {"x": 273, "y": 70, "w": 1374, "h": 880})
        self.AX, self.AY, self.AW, self.AH = a["x"], a["y"], a["w"], a["h"]
        self.out_dir = os.path.join(self.work, c.get("output_dir", "demo"))
        self.tmp = os.path.join(self.out_dir, "work"); os.makedirs(self.tmp, exist_ok=True)
        self.manifest = json.load(open(os.path.join(self.out_dir, "narration", "manifest.json")))
        # named element rects per view (footage px), for narration-anchored focus
        self.elements = json.load(open(self.p(c["elements"]))) if c.get("elements") else {}
        self.focus_zoom = c.get("focus_zoom", 1.7)
        # gap (s) between two focuses above which the camera MAY return to full
        # view (only if the next target is also far); otherwise glide directly.
        self.focus_gap_full = c.get("focus_gap_full", 2.2)
        # pans move at a constant speed: duration = distance / focus_pan_speed
        # (footage px/s), floored at focus_move_min so tiny moves still ease.
        self.focus_pan_speed = c.get("focus_pan_speed", 1900.0)
        self.focus_move_min = c.get("focus_move_min", 0.4)
        # hero (intro/outro) cinematic treatment — eased+drifting Ken Burns,
        # staged title build-on, optional frosted backdrop plate.
        self.hero_zoom = c.get("hero_zoom", 0.10)
        self.hero_zoom_ease = c.get("hero_zoom_ease", "out")   # "out" | "linear"
        self.hero_drift_x = c.get("hero_drift_x", 0.05)
        self.hero_drift_y = c.get("hero_drift_y", 0.03)
        self.hero_title_st = c.get("hero_title_st", 0.4)
        self.hero_title_d = c.get("hero_title_d", 0.6)
        self.hero_sub_st = c.get("hero_sub_st", 1.2)
        self.hero_sub_d = c.get("hero_sub_d", 0.6)
        self.hero_backdrop = c.get("hero_backdrop", True)
        self.hero_backdrop_blur = c.get("hero_backdrop_blur", 48)
        self.hero_backdrop_alpha = c.get("hero_backdrop_alpha", 0.45)
        self.hero_backdrop_dark = c.get("hero_backdrop_dark", 0.25)
        # shared finishing grade (color + vignette + grain + deband); set
        # "grade": false to disable, or pass a dict to tune it.
        g = c.get("grade", True)
        if g is False or (isinstance(g, dict) and not g.get("enabled", True)):
            self.grade_str = None
        else:
            self.grade_str = self._build_grade(g if isinstance(g, dict) else {})

    def p(self, *a):  # path relative to work dir
        return os.path.join(self.work, *a)

    def dur(self, sc):
        n = self.manifest.get(sc["name"], {}).get("duration_s", 0.0)
        pad = sc.get("pad", self.cfg.get("pad_hero", 3.0) if "hero" in sc
                      else self.cfg.get("pad_step", 1.6))
        return n + pad

    # ---- stage ----
    def build_stage(self):
        W, H = self.W, self.H
        bg = Image.new("RGB", (W, H)); px = bg.load()
        top, bot = (16, 17, 24), (8, 8, 12)
        for y in range(H):
            t = y / (H - 1)
            row = tuple(int(top[i] + (bot[i] - top[i]) * t) for i in range(3))
            for x in range(W):
                px[x, y] = row
        glow = Image.new("L", (W, H), 0)
        ImageDraw.Draw(glow).ellipse([W//2-700, -300, W//2+700, 500], fill=70)
        glow = glow.filter(ImageFilter.GaussianBlur(160))
        bg = Image.composite(Image.new("RGB", (W, H), (60, 70, 110)), bg, glow)
        sh = Image.new("RGBA", (W, H), (0, 0, 0, 0)); pad = 26
        ImageDraw.Draw(sh).rounded_rectangle(
            [self.AX-pad, self.AY-pad+14, self.AX+self.AW+pad, self.AY+self.AH+pad+14],
            radius=40, fill=(0, 0, 0, 150))
        sh = sh.filter(ImageFilter.GaussianBlur(34))
        bg = Image.alpha_composite(bg.convert("RGBA"), sh).convert("RGB")
        self.stage = os.path.join(self.tmp, "stage.png"); bg.save(self.stage)

    # ---- captions ----
    def lower_third(self, text, out):
        W, H = self.W, self.H
        img = Image.new("RGBA", (W, H), (0, 0, 0, 0)); d = ImageDraw.Draw(img)
        f = font(40, bold=True); b = d.textbbox((0, 0), text, font=f)
        pw, ph = (b[2]-b[0]) + 90, 78
        cx, cy = W//2, H - 74
        d.rounded_rectangle([cx-pw//2, cy-ph//2, cx+pw//2, cy+ph//2], radius=ph//2,
                            fill=(18, 19, 26, 220), outline=(255, 255, 255, 38), width=1)
        d.text((cx, cy-2), text, font=f, fill=(245, 246, 250, 255), anchor="mm")
        img.save(out)

    def hero_caption(self, title, subtitle, out_title, out_sub):
        """Two PNGs so the lockup builds on: scrim+title first, then a
        transparent subtitle faded in later (see build_clip hero branch)."""
        W, H = self.W, self.H
        img = Image.new("RGBA", (W, H), (0, 0, 0, 0))
        scrim = Image.new("L", (W, H), 0); sp = scrim.load()
        for y in range(H):
            if y > H*0.57:
                v = int(200 * (y - H*0.57) / (H - H*0.57))
                for x in range(W):
                    sp[x, y] = v
        img = Image.composite(Image.new("RGBA", (W, H), (4, 5, 9, 255)), img, scrim)
        ImageDraw.Draw(img).text((W//2, int(H*0.795)), title, font=font(94, bold=True),
                                 fill=(255, 255, 255, 255), anchor="mm")
        img.save(out_title)
        sub = Image.new("RGBA", (W, H), (0, 0, 0, 0))
        ImageDraw.Draw(sub).text((W//2, int(H*0.876)), subtitle, font=font(40),
                                 fill=(176, 182, 200, 255), anchor="mm")
        sub.save(out_sub)

    # ---- effects helpers ----
    def probe_size(self, path):
        out = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v",
                              "-show_entries", "stream=width,height", "-of", "csv=p=0:s=x", path],
                             capture_output=True, text=True).stdout.strip().split("x")
        return int(out[0]), int(out[1])

    def ring_png(self, sw, sh, rect, color, out):
        """Focus ring drawn in footage coords (so it zooms with the content)."""
        col = tuple(color) + (255,)
        bx, by, bw, bh = rect; pad = 18
        r = [bx-pad, by-pad, bx+bw+pad, by+bh+pad]
        glow = Image.new("RGBA", (sw, sh), (0, 0, 0, 0))
        ImageDraw.Draw(glow).rounded_rectangle(r, radius=26, outline=col, width=10)
        glow = glow.filter(ImageFilter.GaussianBlur(12))
        img = Image.alpha_composite(Image.new("RGBA", (sw, sh), (0, 0, 0, 0)), glow)
        ImageDraw.Draw(img).rounded_rectangle(r, radius=26, outline=col, width=6)
        img.save(out)

    def camera_filter(self, zoom):
        """zoompan camera with ease-in/hold/ease-out (smoothstep), producing AWxAH.
        zoom = {rect:[x,y,w,h] footage px, scale, t:[in0,in1,out0,out1] seconds}."""
        if not zoom:
            return f"scale={self.AW}:{self.AH},setsar=1"
        Z = zoom.get("scale", 1.8)
        bx, by, bw, bh = zoom["rect"]; cx, cy = bx + bw/2, by + bh/2
        f = [int(round(s * self.FPS)) for s in zoom["t"]]
        ss = lambda u: f"({u})*({u})*(3-2*({u}))"
        c01 = lambda e: f"max(0\\,min(1\\,{e}))"
        uin = c01(f"(on-{f[0]})/{max(1, f[1]-f[0])}")
        uout = c01(f"(on-{f[2]})/{max(1, f[3]-f[2])}")
        z = f"(1+{Z-1}*({ss(uin)}-{ss(uout)}))"
        x = f"max(0\\,min(iw-iw/zoom\\,{cx}-(iw/zoom)/2))"
        y = f"max(0\\,min(ih-ih/zoom\\,{cy}-(ih/zoom)/2))"
        return (f"zoompan=z='{z}':x='{x}':y='{y}':d=1:s={self.AW}x{self.AH}:fps={self.FPS}")

    # ---- finishing grade + shared clip tail ----
    def _build_grade(self, g):
        """One restrained grade (color + S-curve + cool shadows + vignette +
        deband + light grain) applied to every clip so disparate captures read
        as one directed film. Returns a comma-joined filter string, no labels."""
        s = float(g.get("strength", 1.0))
        con, sat, gam = 1.0 + 0.06 * s, 1.0 + 0.06 * s, 1.0 - 0.02 * s
        lo, hi = 0.25 - 0.03 * s, 0.75 + 0.03 * s
        curve = f"0/0 0.25/{lo:.3f} 0.5/0.5 0.75/{hi:.3f} 1/1"
        rs, gs, bs = -0.02 * s, 0.0, 0.04 * s
        parts = [
            f"eq=contrast={con:.3f}:saturation={sat:.3f}:gamma={gam:.3f}",
            f"curves=master='{curve}'",
        ]
        cb = f"colorbalance=rs={rs:.3f}:gs={gs:.3f}:bs={bs:.3f}"
        tint = g.get("tint")
        if tint:                       # optional brand tint -> midtone push
            rm, gm, bm = float(tint[0]) * s, float(tint[1]) * s, float(tint[2]) * s
            cb += f":rm={rm:.3f}:gm={gm:.3f}:bm={bm:.3f}"
        parts.append(cb)
        if g.get("vignette", True):
            parts.append("vignette=PI/5")
        if g.get("deband", True):
            parts.append("gradfun=0.7:16")
        if g.get("grain", True):
            # frozen (allf=u, not temporal) + low amount: dithers banding without
            # reading as compression noise on flat UI/stage or blowing up bitrate.
            amt = int(g["grain"]) if isinstance(g.get("grain"), (int, float)) else int(round(4 * s))
            parts.append(f"noise=alls={max(0, amt)}:allf=u")
        return ",".join(parts)

    def _finish(self, d, fade_in=True, fade_out=True):
        """Shared clip tail from label [m]: optional grade, then fade + yuv420p.
        Interior seams suppress the black fades (the xfade covers them); only the
        first clip fades in from black and the last fades out to black."""
        head = f"[m]{self.grade_str}[g];[g]" if self.grade_str else "[m]"
        fades = []
        if fade_in:
            fades.append("fade=t=in:st=0:d=0.4")
        if fade_out:
            fades.append(f"fade=t=out:st={d-0.4:.3f}:d=0.4")
        chain = (",".join(fades) + ",") if fades else ""
        return f"{head}{chain}format=yuv420p[v]"

    def _transition(self, sc):
        """Validate a scene's xfade transition against the tasteful allowlist."""
        tr = sc.get("transition", "fade")
        if tr not in self.XFADE_ALLOW:
            print(f"  [xfade] transition '{tr}' not in allowlist for scene "
                  f"'{sc.get('name')}' — falling back to fade")
            tr = "fade"
        return tr

    # ---- narration-anchored focus ----
    @staticmethod
    def _toks(words):
        """[(token, start, end)] from word items, punctuation-stripped, lowercased."""
        out = []
        for w in words:
            t = "".join(ch for ch in w["text"].lower() if ch.isalnum())
            if t:
                out.append((t, w["start"], w["end"]))
        return out

    def resolve_phrase(self, words, say, occurrence=0):
        """Find the (occurrence-th) contiguous run of words matching `say`;
        return (start, end) narration-relative seconds, or None."""
        toks = self._toks(words)
        target = "".join(c if c.isalnum() or c == " " else " " for c in say.lower()).split()
        if not target:
            return None
        hits = []
        for i in range(len(toks) - len(target) + 1):
            if [toks[i + k][0] for k in range(len(target))] == target:
                hits.append((toks[i][1], toks[i + len(target) - 1][2]))
        if occurrence < len(hits):
            return hits[occurrence]
        return hits[-1] if hits else None

    # ring padding + breathing room used by the fit clamp (footage px)
    RING_PAD = 18
    FIT_MARGIN = 110
    ZOOM_FLOOR = 1.25   # below this effective zoom, don't zoom (ring-only)
    # tasteful xfade transitions; anything else falls back to fade (see _transition)
    XFADE_ALLOW = {"fade", "dissolve", "fadeblack", "fadewhite", "smoothleft",
                   "smoothright", "smoothup", "smoothdown", "wipeleft", "wiperight",
                   "slideleft", "slideright", "zoomin"}

    def fit_zoom(self, requested, rect, sw, sh):
        """Clamp zoom so the (ringed) element stays fully framed; if that leaves
        almost no zoom, return 1.0 (ring-only). Decouples zoom from ring: a wide
        target is highlighted without a zoom that would crop it off-screen."""
        if not requested or requested <= 1.0:
            return 1.0
        slack = 2 * (self.RING_PAD + self.FIT_MARGIN)
        zfit = max(1.0, min(sw / (rect[2] + slack), sh / (rect[3] + slack)))
        eff = min(requested, zfit)
        return eff if eff >= self.ZOOM_FLOOR else 1.0

    def resolve_focuses(self, sc, words, sw, sh):
        """Turn scene 'focus' specs into resolved focuses with clip-time intervals
        and footage-px element rects. Zoom is clamped to keep the target framed
        (ring-only when it can't be zoomed without cropping). Skips missing phrases."""
        view = sc.get("view")
        resolved = []
        for f in sc["focus"]:
            span = self.resolve_phrase(words, f["say"], f.get("occurrence", 0))
            if span is None:
                print(f"  [focus] '{f['say']}' not found in {sc['name']} words — skipped")
                continue
            elname = f["element"]
            mapname, _, key = elname.partition(":")
            rect = self.elements[mapname][key] if key else self.elements[view][elname]
            t0, t1 = self.lead + span[0], self.lead + span[1]
            zoom = f.get("zoom", self.focus_zoom)
            effZ = self.fit_zoom(zoom, rect, sw, sh)
            ring = f.get("ring", True)
            if effZ <= 1.0 and not ring:
                # neither zoom nor ring would do anything — keep at least the ring
                ring = True
            resolved.append({
                "t0": t0, "t1": t1, "rect": rect,
                "cx": rect[0] + rect[2] / 2, "cy": rect[1] + rect[3] / 2,
                "Z": effZ, "ring": ring,
                "color": f.get("color", [96, 170, 255]),
            })
        resolved.sort(key=lambda r: r["t0"])
        return resolved

    def _piecewise(self, kf, idx):
        """Nested-if smoothstep interpolation of kf[*][idx] over frame var `on`."""
        def fmt(v): return f"{v:.2f}"
        expr = fmt(kf[-1][idx])
        for k in range(len(kf) - 2, -1, -1):
            fa, fb = kf[k][0], kf[k + 1][0]
            va, vb = kf[k][idx], kf[k + 1][idx]
            u = f"max(0\\,min(1\\,(on-{fa})/{fb - fa}))"
            ss = f"({u})*({u})*(3-2*({u}))"
            seg = f"({fmt(va)}+({fmt(vb - va)})*{ss})"
            expr = f"if(lt(on\\,{fb})\\,{seg}\\,{expr})"
        return expr

    def focus_camera(self, focuses, src_w, src_h, d, pan):
        """Multi-keyframe zoompan: ease in to focus 1, traverse focuses, ease out
        after the last. Between two focuses the camera glides **directly**
        target→target (no full-screen dip) whenever a dip isn't worth it; it only
        returns to full view when the next target is BOTH far away (outside the
        previous zoomed viewport) AND the time gap is long enough to breathe
        (>= focus_gap_full). So adjacent/already-visible elements just pan a little
        (even over a longish gap) instead of a jarring zoom-out/zoom-in. pan=True
        forces direct glide everywhere."""
        FULL = (1.0, src_w / 2.0, src_h / 2.0)
        PRE, POST = 0.35, 0.5
        kf = [(0.0,) + FULL]
        for i, f in enumerate(focuses):
            Ti = (f["Z"], f["cx"], f["cy"])
            if i == 0:
                kf.append((max(0.0, f["t0"] - PRE),) + FULL)
            else:
                prev = focuses[i - 1]
                gap = f["t0"] - prev["t1"]
                # is this target already within the previous zoomed viewport?
                vw, vh = src_w / max(prev["Z"], 1.0), src_h / max(prev["Z"], 1.0)
                near = abs(f["cx"] - prev["cx"]) <= vw / 2 and abs(f["cy"] - prev["cy"]) <= vh / 2
                if not pan and gap >= self.focus_gap_full and not near:
                    # far AND slow: dip to full and back (room + distance to justify it)
                    pe = prev["t1"] + POST
                    kf.append((pe,) + FULL)
                    kf.append((max(pe, f["t0"] - PRE),) + FULL)
                else:
                    # constant-SPEED glide: hold prev framing, then move over a
                    # distance-proportional duration ending at f.t0, so every pan
                    # crosses the screen at ~the same px/s (near pairs don't crawl,
                    # far pairs don't whip).
                    dist = ((f["cx"] - prev["cx"]) ** 2 + (f["cy"] - prev["cy"]) ** 2) ** 0.5
                    mdur = max(self.focus_move_min, dist / self.focus_pan_speed)
                    if gap > 0:
                        mdur = min(mdur, gap)
                    hold_t = max(prev["t1"], f["t0"] - mdur)
                    kf.append((hold_t, prev["Z"], prev["cx"], prev["cy"]))
            kf.append((f["t0"],) + Ti)
            kf.append((f["t1"],) + Ti)
        kf.append((min(d, focuses[-1]["t1"] + POST),) + FULL)
        # to frames, clamp, strictly increase
        out = []
        for (t, z, cx, cy) in kf:
            fr = max(0, int(round(min(t, d) * self.FPS)))
            if out and fr <= out[-1][0]:
                fr = out[-1][0] + 1
            out.append((fr, z, cx, cy))
        z = self._piecewise(out, 1)
        cx = self._piecewise(out, 2)
        cy = self._piecewise(out, 3)
        x = f"max(0\\,min(iw-iw/zoom\\,({cx})-(iw/zoom)/2))"
        y = f"max(0\\,min(ih-ih/zoom\\,({cy})-(ih/zoom)/2))"
        return f"zoompan=z='{z}':x='{x}':y='{y}':d=1:s={self.AW}x{self.AH}:fps={self.FPS}"

    # ---- per-scene normalized clip ----
    def build_clip(self, sc, fade_in=True, fade_out=True):
        name, d = sc["name"], self.dur(sc)
        is_hero = "hero" in sc
        if is_hero:
            cap_title = os.path.join(self.tmp, f"cap_{name}_title.png")
            cap_sub = os.path.join(self.tmp, f"cap_{name}_sub.png")
            self.hero_caption(sc["hero"]["title"], sc["hero"]["subtitle"], cap_title, cap_sub)
        else:
            cap = os.path.join(self.tmp, f"cap_{name}.png")
            self.lower_third(sc["caption"], cap)
        out = os.path.join(self.tmp, f"clip_{name}.mp4")
        nframes = int(round(d * self.FPS))
        # effects: inline block wins; otherwise derive from a recorded track.
        effects = sc.get("effects")
        if effects is None and sc.get("track"):
            effects = track_to_effects(json.load(open(self.p(sc["track"]))))
        inputs = ["-loop", "1", "-t", f"{d}", "-i", self.stage]   # input 0 = stage
        fc = f"[0:v]scale={self.W}:{self.H},setsar=1[bg];"
        bg_label = "bg"

        if is_hero:                                               # input 1 = still
            still = os.path.join(self.tmp, f"still_{name}.png")
            subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-ss", str(sc.get("tin", 2.0)),
                            "-i", self.p(sc["heroshot"]), "-vframes", "1", still], check=True)
            inputs += ["-loop", "1", "-t", f"{d}", "-i", still]
            u = f"on/{nframes}"
            if self.hero_zoom_ease == "out":     # ease-out: decelerate into the reveal
                z = f"1+{self.hero_zoom}*(1-pow(1-{u}\\,3))"
            else:
                z = f"1+{self.hero_zoom}*{u}"
            x = f"(iw-iw/zoom)*(0.5+{self.hero_drift_x}*{u})"
            y = f"(ih-ih/zoom)*(0.5-{self.hero_drift_y}*{u})"
            cam_src = "1:v"
            if self.hero_backdrop:               # frosted, darkened plate behind the card
                fc += "[1:v]split[hs][hp];"
                fc += (f"[hp]scale={self.W}:{self.H}:force_original_aspect_ratio=increase,"
                       f"crop={self.W}:{self.H},gblur=sigma={self.hero_backdrop_blur},"
                       f"eq=brightness=-{self.hero_backdrop_dark}:saturation=0.6,setsar=1,"
                       f"format=yuva420p,colorchannelmixer=aa={self.hero_backdrop_alpha}[plate];"
                       "[bg][plate]overlay=0:0[bgp];")
                cam_src = "hs"
                bg_label = "bgp"
            fc += (f"[{cam_src}]scale=2748:1760:force_original_aspect_ratio=increase,"
                   f"crop=2748:1760,setsar=1,"
                   f"zoompan=z='{z}':d={nframes}:x='{x}':y='{y}':"
                   f"s={self.AW}x{self.AH}:fps={self.FPS}[app];")
        elif "focus" in sc:                                       # narration-anchored focus
            sw, sh = self.probe_size(self.p(sc["src"]))
            tin = sc.get("tin", 1.0)
            words = self.manifest.get(sc["name"], {}).get("words", [])
            focuses = self.resolve_focuses(sc, words, sw, sh)
            inputs += ["-i", self.p(sc["src"])]
            fc += (f"[1:v]trim={tin}:{tin+d},setpts=PTS-STARTPTS,fps={self.FPS},"
                   f"scale={sw}:{sh},setsar=1[ft0];")
            cur = "ft0"
            ri = 0
            for f in focuses:
                if not f["ring"]:
                    continue
                rp = os.path.join(self.tmp, f"ring_{name}_{ri}.png")
                self.ring_png(sw, sh, f["rect"], f["color"], rp)
                idx = 2 + ri
                inputs += ["-loop", "1", "-t", f"{d}", "-i", rp]
                t0 = max(0.0, f["t0"] - 0.2)
                fc += (f"[{idx}:v]format=yuva420p,fade=t=in:st={t0:.2f}:d=0.35:alpha=1,"
                       f"fade=t=out:st={f['t1']:.2f}:d=0.4:alpha=1[rg{ri}];"
                       f"[{cur}][rg{ri}]overlay=0:0[ft{ri+1}];")
                cur = f"ft{ri+1}"
                ri += 1
            if focuses:
                cam = self.focus_camera(focuses, sw, sh, d, sc.get("focus_pan", False))
            else:
                cam = f"scale={self.AW}:{self.AH},setsar=1"
            fc += f"[{cur}]{cam}[app];"
        elif effects:                                             # input 1 = footage, 2.. = rings
            sw, sh = self.probe_size(self.p(sc["src"]))
            tin = sc.get("tin", 1.0)
            inputs += ["-i", self.p(sc["src"])]
            fc += (f"[1:v]trim={tin}:{tin+d},setpts=PTS-STARTPTS,fps={self.FPS},"
                   f"scale={sw}:{sh},setsar=1[ft0];")
            rings = effects.get("rings", [])
            cur = "ft0"
            for i, rg in enumerate(rings):
                rp = os.path.join(self.tmp, f"ring_{name}_{i}.png")
                self.ring_png(sw, sh, rg["rect"], rg.get("color", [96, 170, 255]), rp)
                idx = 2 + i
                inputs += ["-loop", "1", "-t", f"{d}", "-i", rp]
                t0, t1 = rg["t"]
                fc += (f"[{idx}:v]format=yuva420p,fade=t=in:st={t0:.2f}:d=0.4:alpha=1,"
                       f"fade=t=out:st={t1-0.4:.2f}:d=0.4:alpha=1[rg{i}];"
                       f"[{cur}][rg{i}]overlay=0:0[ft{i+1}];")
                cur = f"ft{i+1}"
            fc += f"[{cur}]{self.camera_filter(effects.get('zoom'))}[app];"
        else:                                                     # input 1 = footage
            inputs += ["-ss", f"{sc.get('tin',1.0)}", "-t", f"{d}", "-i", self.p(sc["src"])]
            fc += f"[1:v]scale={self.AW}:{self.AH},setsar=1[app];"

        if is_hero:
            inputs += ["-loop", "1", "-t", f"{d}", "-i", cap_title]
            inputs += ["-loop", "1", "-t", f"{d}", "-i", cap_sub]
            ti = inputs.count("-i") - 2     # title input index
            si = ti + 1                     # subtitle input index
            fc += (f"[{bg_label}][app]overlay={self.AX}:{self.AY}[a];"
                   f"[{ti}:v]format=yuva420p,fade=t=in:st={self.hero_title_st:.2f}:d={self.hero_title_d:.2f}:alpha=1[ttl];"
                   f"[a][ttl]overlay=0:0[a1];"
                   f"[{si}:v]format=yuva420p,fade=t=in:st={self.hero_sub_st:.2f}:d={self.hero_sub_d:.2f}:alpha=1[sub];"
                   f"[a1][sub]overlay=0:0[m];")
        else:
            inputs += ["-loop", "1", "-t", f"{d}", "-i", cap]
            ci = inputs.count("-i") - 1                     # caption is the last input
            fc += (f"[{bg_label}][app]overlay={self.AX}:{self.AY}[a];"
                   f"[{ci}:v]format=yuva420p,fade=t=in:st=0.3:d=0.5:alpha=1,"
                   f"fade=t=out:st={d-0.7:.3f}:d=0.5:alpha=1[cap];"
                   f"[a][cap]overlay=0:0[m];")
        fc += self._finish(d, fade_in, fade_out)
        subprocess.run(["ffmpeg", "-y", "-loglevel", "error", *inputs,
                        "-filter_complex", fc, "-map", "[v]", "-r", str(self.FPS),
                        "-t", f"{d}", "-pix_fmt", "yuv420p", "-c:v", "libx264",
                        "-crf", "18", "-preset", "medium", out], check=True)
        return out

    def assemble(self):
        scenes = self.cfg["scenes"]
        ds = [self.dur(sc) for sc in scenes]
        clips = [os.path.join(self.tmp, f"clip_{sc['name']}.mp4") for sc in scenes]
        # per-transition durations/names (the transition INTO scene i), clamped so an
        # xfade can't exceed either adjacent clip; offsets recomputed for variable durs.
        tdur, trans = [0.0], [None]
        for i in range(1, len(scenes)):
            xd = float(scenes[i].get("xfade_dur", self.T))
            clamped = max(0.1, min(xd, min(ds[i-1], ds[i]) - 0.1))
            if abs(clamped - xd) > 1e-6:
                print(f"  [xfade] {xd:.2f}s clamped to {clamped:.2f}s into "
                      f"'{scenes[i].get('name')}' (adjacent clip too short)")
            tdur.append(clamped)
            trans.append(self._transition(scenes[i]))
        starts = [0.0]
        for i in range(1, len(ds)):
            starts.append(starts[i-1] + ds[i-1] - tdur[i])
        inputs = []
        for c in clips:
            inputs += ["-i", c]
        fc, prev = "", "0:v"
        for i in range(1, len(clips)):
            fc += (f"[{prev}][{i}:v]xfade=transition={trans[i]}:"
                   f"duration={tdur[i]:.3f}:offset={starts[i]:.3f}[x{i}];")
            prev = f"x{i}"
        fc = fc.rstrip(";")
        video = os.path.join(self.tmp, "video_only.mp4")
        # single-scene storyboards have no xfade graph: map the lone input directly.
        vcmd = ["ffmpeg", "-y", "-loglevel", "error", *inputs]
        vcmd += (["-filter_complex", fc, "-map", f"[{prev}]"] if fc else ["-map", "0:v"])
        vcmd += ["-r", str(self.FPS), "-pix_fmt", "yuv420p",
                 "-c:v", "libx264", "-crf", "18", "-preset", "medium", video]
        subprocess.run(vcmd, check=True)
        total = starts[-1] + ds[-1]

        # narration timeline (+ optional music bed ducked under the VO, mastered loudness)
        music = self.cfg.get("music")
        mvol = self.cfg.get("music_volume", 0.18)
        mfi = self.cfg.get("music_fade_in", 1.5)
        mfo = self.cfg.get("music_fade_out", 2.0)
        mdw = self.cfg.get("music_duck_weight", 0.7)
        dth = self.cfg.get("duck_threshold", 0.05)
        drt = self.cfg.get("duck_ratio", 8)
        dat = self.cfg.get("duck_attack", 20)
        drl = self.cfg.get("duck_release", 300)
        ninputs, afc, labels = [], "", []
        for i, sc in enumerate(scenes):
            m = self.manifest.get(sc["name"])
            if not m:
                continue
            ninputs += ["-i", m["path"]]
            j = len(labels)
            delay = int(round((starts[i] + self.lead) * 1000))
            afc += f"[{j}:a]aresample=48000,adelay={delay}|{delay}[a{j}];"
            labels.append(f"[a{j}]")
        afc += "".join(labels) + f"amix=inputs={len(labels)}:normalize=0:dropout_transition=0,"
        afc += f"apad,atrim=0:{total:.3f},afade=t=out:st={total-0.6:.3f}:d=0.6"
        if music:
            mi = len(labels)                       # music = last input, after all VO
            # force stereo through the duck + final mix so a stereo bed keeps its
            # width (amix follows the narrowest input; mono VO would collapse it).
            afc += ("[vo];[vo]asplit=2[vo_a][vo_b];"
                    "[vo_a]aformat=channel_layouts=stereo[vo_play];"
                    "[vo_b]aformat=channel_layouts=stereo[vo_key];")
            afc += (f"[{mi}:a]aresample=48000,aformat=channel_layouts=stereo,atrim=0:{total:.3f},"
                    f"volume={mvol},afade=t=in:st=0:d={mfi},"
                    f"afade=t=out:st={max(0.0, total-mfo):.3f}:d={mfo}[music];")
            afc += (f"[music][vo_key]sidechaincompress=threshold={dth}:ratio={drt}:"
                    f"attack={dat}:release={drl}:makeup=1[duck];")
            afc += (f"[vo_play][duck]amix=inputs=2:weights=1 {mdw}:normalize=0:dropout_transition=0,"
                    f"loudnorm=I=-16:TP=-1.5:LRA=11,aresample=48000[a]")
            ninputs += ["-stream_loop", "-1", "-i", self.p(music)]
        else:
            afc += ",loudnorm=I=-16:TP=-1.5:LRA=11,aresample=48000[a]"
        audio = os.path.join(self.tmp, "narration_track.m4a")
        subprocess.run(["ffmpeg", "-y", "-loglevel", "error", *ninputs, "-filter_complex", afc,
                        "-map", "[a]", "-c:a", "aac", "-b:a", "192k", audio], check=True)

        final = os.path.join(self.out_dir, self.cfg.get("final_name", "demo.mp4"))
        subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", video, "-i", audio,
                        "-map", "0:v", "-map", "1:a", "-c:v", "copy", "-c:a", "aac",
                        "-b:a", "192k", "-movflags", "+faststart", "-shortest", final], check=True)
        return final, starts, total


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    co = Composer(sys.argv[1]); co.build_stage()
    rest = sys.argv[2:]
    if rest == ["stage"]:
        print("stage:", co.stage); return
    if rest:
        for sc in co.cfg["scenes"]:
            if sc["name"] in rest:
                print("clip", sc["name"], co.build_clip(sc))
        return
    scenes = co.cfg["scenes"]
    for i, sc in enumerate(scenes):
        print("building", sc["name"], "...")
        co.build_clip(sc, fade_in=(i == 0), fade_out=(i == len(scenes) - 1))
    final, starts, total = co.assemble()
    print(f"FINAL: {final} ({total:.2f}s)")
    print("scene starts:", [round(s, 2) for s in starts])
    print("verify sync: ffmpeg -ss <start+lead> -t 5 -i FINAL s.wav ; POST /asr")


if __name__ == "__main__":
    main()
