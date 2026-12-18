"""Build the offline user guide exclusively from controlled sample data.

Run this script after changes to the UI. By default it renders the desktop
exercise on an isolated example dataset. No local Codex profile is accessed.
"""
import base64
import html
from pathlib import Path
import subprocess
import plistlib
import struct
import tempfile

ROOT = Path(__file__).resolve().parents[1]
VERSION = plistlib.loads((ROOT / "Resources/Info.plist").read_bytes())["CFBundleShortVersionString"].removesuffix(".0")
SCREENS = [
    ("monitor", "实时监控", "两轮任务正在进行，合计已记录 1.23 亿 Token。按图钉置顶会话，点会话直接查看最新一轮。"),

    ("overview", "用量概览", "切换耗时、Token 或费用，观察趋势和会话排名。点击柱形，查看对应时间段内的会话。"),
    ("overview-large", "亿级用量", "达到 1 亿的数值用「亿」显示，最多保留两位小数。悬停查看原始 Token 数，CSV 导出保留整数。"),
    ("timeline", "执行时间线", "蓝色代表已完成，橙色代表已中断。悬停查看起止时间，点击色条打开对应轮次。"),
    ("turns", "逐轮明细", "展开任务查看首 Token 等待、工具调用和费用。筛选只覆盖部分轮次时，可切换到完整会话。"),
    ("projects", "项目统计", "比较项目占比，点击条目查看相关会话。同名目录会带有必要的上级目录。"),
    ("models", "模型用量", "查看各模型在选定指标下的占比。涉及多个模型的同一轮任务会在各相关模型下显示。"),
    ("dark", "隐私与深色模式", "右上角的眼睛按钮可以隐藏会话和项目名称。Windows 可在「数据与计价」切换外观。"),
]


def render(folder):
    page = (ROOT / "Scripts/guide.template.html").read_text(encoding="utf-8")
    buttons, figures = [], []
    for i, (key, label, caption) in enumerate(SCREENS):
        data = (folder / (key + ".png")).read_bytes()
        if not data.startswith(b"\x89PNG\r\n\x1a\n") or len(data) < 15000:
            raise ValueError(f"Invalid screenshot {key}")
        width, height = struct.unpack(">II", data[16:24])
        if not (width >= 970 and height >= 600):
            raise ValueError(f"Unexpected dimensions for {key}: {width} x {height}")
        pressed = "true" if i == 0 else "false"
        buttons.append(f'<button aria-pressed="{pressed}" aria-controls="view-{key}">{html.escape(label)}</button>')
        source = "data:image/png;base64," + base64.b64encode(data).decode("ascii")
        figures.append(f'<figure id="view-{key}"{"" if i == 0 else " hidden"}>'
                       f'<img alt="Codex Stats {html.escape(label)}示例" src="{source}" width="{width}" height="{height}">'
                       f'<figcaption>{html.escape(caption)}</figcaption></figure>')
    return page.replace("{{version}}", VERSION).replace("<!-- buttons -->", "\n".join(buttons)).replace("<!-- figures -->", "\n".join(figures))


def main():
    with tempfile.TemporaryDirectory(prefix="codexstats-guide-") as directory:
        subprocess.run(["dotnet", "run", "--project", "Windows/DesktopTests", "-c", "Release", "--", directory],
                       check=True, cwd=ROOT)
        guide = render(Path(directory))
    target = ROOT / "Docs/使用指南.html"
    target.parent.mkdir(exist_ok=True)
    target.write_text(guide, encoding="utf-8")
    print(target)


if __name__ == "__main__":
    main()
