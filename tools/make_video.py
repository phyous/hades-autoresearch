#!/usr/bin/env python3
"""Turn a recorded episode (.ts of the game's own frames) into a sped-up MP4 with a caption.

usage: tools/make_video.py in.ts out.mp4 --speed 4 --caption "HadesBot · winning run · ..."
The recording is already at the simulation speed the episode ran at (e.g. 3x); --speed adds more on top.
"""
import argparse, subprocess
ap = argparse.ArgumentParser()
ap.add_argument("inp"); ap.add_argument("out")
ap.add_argument("--speed", type=float, default=4.0)
ap.add_argument("--caption", default="")
ap.add_argument("--height", type=int, default=1080)
a = ap.parse_args()
import os, tempfile
font = "/System/Library/Fonts/Supplemental/Arial Bold.ttf"
base = [f"setpts=PTS/{a.speed}", "crop=iw:iw*9/16:0:(ih-iw*9/16)/2", f"scale=-2:{a.height}"]
inputs = ["-i", a.inp]
if a.caption:
    # caption rendered with Pillow (this ffmpeg build has no drawtext/freetype)
    png = os.path.join(tempfile.gettempdir(), "hb_caption.png")
    subprocess.run(["uv", "run", "-q", "--with", "pillow", "python", "-c",
        "import sys;from PIL import Image,ImageDraw,ImageFont;f=ImageFont.truetype(sys.argv[1],30);t=sys.argv[2];"
        "b=ImageDraw.Draw(Image.new('RGBA',(10,10))).textbbox((0,0),t,font=f);w,h=b[2]-b[0]+28,b[3]-b[1]+22;"
        "im=Image.new('RGBA',(w,h),(0,0,0,150));ImageDraw.Draw(im).text((14,8-b[1]),t,font=f,fill=(255,255,255,255));im.save(sys.argv[3])",
        font, a.caption, png], check=True)
    inputs += ["-i", png]
    fc = f"[0:v]{','.join(base)}[v];[v][1:v]overlay=(W-w)/2:14[o]"
    vargs = ["-filter_complex", fc, "-map", "[o]"]
else:
    vargs = ["-vf", ",".join(base)]
cmd = ["ffmpeg", "-loglevel", "error", "-y", *inputs, *vargs, "-r", "30",
       "-c:v", "libx264", "-preset", "medium", "-crf", "22", "-pix_fmt", "yuv420p", "-movflags", "+faststart", "-an", a.out]
subprocess.run(cmd, check=True)
print("wrote", a.out)
