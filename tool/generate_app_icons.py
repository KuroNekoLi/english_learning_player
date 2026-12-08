"""Rebuild ELP launcher artwork without third-party dependencies."""
from pathlib import Path
import json
import math
import struct
import zlib

ROOT = Path(__file__).resolve().parents[1]
PALETTES = {
    "release": ("#08183C", "#00D6C4", "#02F0C2", "#008A99"),
    "debug": ("#35134F", "#FFAA16", "#FFD34F", "#CF740B"),
}

def arc(cx, cy, rx, ry, start, end, steps=36):
    return [(cx+rx*math.cos(math.radians(start+(end-start)*i/steps)),
             cy+ry*math.sin(math.radians(start+(end-start)*i/steps)))
            for i in range(steps+1)]

def rounded(x, y, w, h, r):
    return (arc(x+w-r,y+r,r,r,-90,0,8)
            +arc(x+w-r,y+h-r,r,r,0,90,8)
            +arc(x+r,y+h-r,r,r,90,180,8)
            +arc(x+r,y+r,r,r,180,270,8))

def curve(a,b,c,steps=24):
    return [((1-t)**2*a[0]+2*t*(1-t)*b[0]+t*t*c[0],
             (1-t)**2*a[1]+2*t*(1-t)*b[1]+t*t*c[1])
            for t in (i/steps for i in range(steps+1))]

def artwork(variant):
    bg, fg, play, dark = PALETTES[variant]
    shapes = [
        (fg, arc(50,49,32,33,180,360)+arc(50,49,25,26,360,180)),
        (fg, rounded(13,44,18,25,8)),
        (fg, rounded(69,44,18,25,8)),
        (play, [(43,34),(43,61),(66,47.5)]),
        (dark, curve((17,83),(34,75),(50,88))+curve((50,88),(32,81),(17,87))),
        (dark, curve((50,88),(66,75),(83,83))+curve((83,87),(68,81),(50,88))),
        (fg, curve((18,76),(36,69),(50,85))+curve((50,85),(36,77),(18,81))),
        (fg, curve((50,85),(64,69),(82,76))+curve((82,81),(64,77),(50,85))),
    ]
    if variant == "debug":
        # Reserve a compact high-contrast label; no tiny subtitle.
        shapes = [(color, [(x, 6+y*.79) for x,y in pts]) for color,pts in shapes]
        shapes.append((fg, rounded(22,78,56,14,4)))
        glyphs = {
            "D": ["1110","1001","1001","1001","1001","1001","1110"],
            "E": ["1111","1000","1000","1110","1000","1000","1111"],
            "B": ["1110","1001","1001","1110","1001","1001","1110"],
            "U": ["1001","1001","1001","1001","1001","1001","0110"],
            "G": ["0111","1000","1000","1011","1001","1001","0111"],
        }
        for i, char in enumerate("DEBUG"):
            for row,bits in enumerate(glyphs[char]):
                for col,bit in enumerate(bits):
                    if bit == "1":
                        x,y=32+i*7.5+col*1.45,80+row*1.4
                        shapes.append((bg,[(x,y),(x+1.45,y),(x+1.45,y+1.4),(x,y+1.4)]))
    return shapes

def scaled(points, scale):
    return [(50+(x-50)*scale,50+(y-50)*scale) for x,y in points]

def rgb(color):
    return bytes.fromhex(color[1:])

def chunk(kind, data):
    return struct.pack(">I",len(data))+kind+data+struct.pack(">I",zlib.crc32(kind+data)&0xffffffff)

def polygon(rows, size, points, color):
    pts=[(x*size/100,y*size/100) for x,y in points]
    edges=list(zip(pts,pts[1:]+pts[:1]))
    ymin=max(0,math.floor(min(y for x,y in pts)))
    ymax=min(size,math.ceil(max(y for x,y in pts)))
    for j in range(ymin,ymax):
        y=j+.5
        xs=sorted(x1+(y-y1)*(x2-x1)/(y2-y1)
                  for (x1,y1),(x2,y2) in edges
                  if min(y1,y2)<=y<max(y1,y2))
        for a,b in zip(xs[::2],xs[1::2]):
            lo=max(0,math.ceil(a-.5)); hi=min(size,math.ceil(b-.5))
            if hi>lo: rows[j][lo*3:hi*3]=color*(hi-lo)

def png(size, variant, scale=1):
    # 2x supersampling yields sharp, anti-aliased raster assets at all sizes.
    n=size*2
    rows=[bytearray(rgb(PALETTES[variant][0])*n) for _ in range(n)]
    for color,points in artwork(variant):
        polygon(rows,n,scaled(points,scale),rgb(color))
    raw=bytearray()
    for i in range(size):
        a,b=rows[2*i:2*i+2]
        raw.append(0)
        for j in range(0,n*3,6):
            raw.extend((a[j+k]+a[j+3+k]+b[j+k]+b[j+3+k]+2)//4 for k in range(3))
    return (b"\x89PNG\r\n\x1a\n"+chunk(b"IHDR",struct.pack(">IIBBBBB",size,size,8,2,0,0,0))
            +chunk(b"IDAT",zlib.compress(raw,9))+chunk(b"IEND",b""))

def write(path,data):
    path.parent.mkdir(parents=True,exist_ok=True)
    path.write_bytes(data)

def vector(variant):
    paths=[]
    for color,points in artwork(variant):
        pts=scaled(points,.58)
        coords=" L".join(f"{x:.3f},{y:.3f}" for x,y in pts)
        paths.append(f'    <path android:fillColor="{color}" android:pathData="M{coords} Z"/>')
    return ('<vector xmlns:android="http://schemas.android.com/apk/res/android"\n'
            '    android:width="108dp" android:height="108dp"\n'
            '    android:viewportWidth="100" android:viewportHeight="100">\n'
            +"\n".join(paths)+"\n</vector>\n").encode()

def main():
    cache={}
    def image(path, size, variant, scale=1):
        key=(size,variant,scale)
        if key not in cache: cache[key]=png(*key)
        write(path,cache[key])
    for source,variant in [("main","release"),("debug","debug"),("profile","debug")]:
        res=ROOT/"android/app/src"/source/"res"
        for density,size in [("mdpi",48),("hdpi",72),("xhdpi",96),("xxhdpi",144),("xxxhdpi",192)]:
            image(res/f"mipmap-{density}/ic_launcher.png",size,variant)
        write(res/"drawable/ic_launcher_foreground.xml",vector(variant))
        write(res/"values/ic_launcher_colors.xml",f'<resources><color name="ic_launcher_background">{PALETTES[variant][0]}</color></resources>\n'.encode())
    write(ROOT/"android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml",
          b'<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n    <background android:drawable="@color/ic_launcher_background"/>\n    <foreground android:drawable="@drawable/ic_launcher_foreground"/>\n</adaptive-icon>\n')
    for platform in ("ios","macos"):
        catalog=ROOT/platform/"Runner/Assets.xcassets"
        template=(catalog/"AppIcon.appiconset/Contents.json").read_bytes()
        entries=json.loads(template)["images"]
        for variant,directory in [("release","AppIcon"),("debug","AppIconDebug")]:
            dest=catalog/(directory+".appiconset")
            write(dest/"Contents.json",template)
            for item in entries:
                if "filename" not in item: continue
                size=round(float(item["size"].split("x")[0])*int(item["scale"].rstrip("x")))
                image(dest/item["filename"],size,variant)
    for variant,prefix in [("release",""),("debug","debug-")]:
        image(ROOT/"web"/(prefix+"favicon.png"),32,variant)
        for size in (192,512):
            image(ROOT/"web/icons"/f"{prefix}Icon-{size}.png",size,variant)
            image(ROOT/"web/icons"/f"{prefix}Icon-maskable-{size}.png",size,variant,.75)

if __name__ == "__main__":
    main()
