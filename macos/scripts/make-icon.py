#!/usr/bin/env python3
"""把 Resources/PromptShelfLogo.png 转成 macOS 应用图标 Resources/PromptShelf.icns。

logo 本身是白底 + 圆角深色边框。macOS 的图标要求形状之外透明，
所以这里从四角向内漫水填充，把边框外面的白色变成透明，
再按 16–1024 生成 iconset 交给 iconutil 打包。
"""
import os
import subprocess
import sys
from collections import deque

from PIL import Image

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SOURCE = os.path.join(ROOT, "Resources", "PromptShelfLogo.png")
OUTPUT = os.path.join(ROOT, "Resources", "PromptShelf.icns")
ICONSET = os.path.join(ROOT, "build", "PromptShelf.iconset")

# macOS 图标需要的十个尺寸（含 @2x）。
SIZES = [16, 32, 128, 256, 512]


def make_transparent(image: Image.Image) -> Image.Image:
    """把四角连通的近白像素变透明，保留边框内部的白色。"""
    rgb = image.convert("RGB")
    width, height = rgb.size
    pixels = rgb.load()
    alpha = Image.new("L", (width, height), 255)
    alpha_pixels = alpha.load()
    visited = bytearray(width * height)
    queue = deque()

    def is_background(x: int, y: int) -> bool:
        r, g, b = pixels[x, y]
        return r >= 244 and g >= 244 and b >= 244

    for x, y in ((0, 0), (width - 1, 0), (0, height - 1), (width - 1, height - 1)):
        if is_background(x, y):
            queue.append((x, y))
            visited[y * width + x] = 1

    while queue:
        x, y = queue.popleft()
        alpha_pixels[x, y] = 0
        for nx, ny in ((x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)):
            if 0 <= nx < width and 0 <= ny < height:
                index = ny * width + nx
                if not visited[index] and is_background(nx, ny):
                    visited[index] = 1
                    queue.append((nx, ny))

    result = rgb.convert("RGBA")
    result.putalpha(alpha)
    return result


# 图标内容占画布的比例。macOS 的图标网格是 1024 画布里放 824 的圆角方块，
# 直接满画布会显得比系统图标大一圈，所以按这个比例收进透明画布中央。
CONTENT_RATIO = 824 / 1024


def inset(image: Image.Image, canvas: int = 1024) -> Image.Image:
    target = round(canvas * CONTENT_RATIO)
    scaled = image.resize((target, target), Image.LANCZOS)
    result = Image.new("RGBA", (canvas, canvas), (0, 0, 0, 0))
    offset = (canvas - target) // 2
    result.paste(scaled, (offset, offset))
    return result


def main() -> int:
    if not os.path.exists(SOURCE):
        print(f"找不到 logo：{SOURCE}", file=sys.stderr)
        return 1

    art = make_transparent(Image.open(SOURCE))
    transparent = sum(1 for a in art.getchannel("A").getdata() if a == 0)
    ratio = transparent / (art.width * art.height)
    if ratio > 0.30:
        # 透明区域过大说明漫水填充漏进了图形内部，先停下来人工确认。
        print(f"透明度比例异常：{ratio:.0%}，可能把图形内部也抠掉了", file=sys.stderr)
        return 1

    art = inset(art)
    os.makedirs(ICONSET, exist_ok=True)
    for size in SIZES:
        for scale in (1, 2):
            pixels = size * scale
            name = f"icon_{size}x{size}" + ("@2x" if scale == 2 else "") + ".png"
            art.resize((pixels, pixels), Image.LANCZOS).save(os.path.join(ICONSET, name))

    final = sum(1 for a in art.getchannel("A").getdata() if a == 0) / (art.width * art.height)
    subprocess.run(["iconutil", "-c", "icns", ICONSET, "-o", OUTPUT], check=True)
    subprocess.run(["rm", "-rf", ICONSET], check=True)
    print(f"{OUTPUT}（边缘透明 {ratio:.0%}，含留白共 {final:.0%}）")
    return 0


if __name__ == "__main__":
    sys.exit(main())